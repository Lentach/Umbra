import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:fireplace/models/profile_photo.dart';
import 'package:fireplace/models/user_model.dart';
import 'package:fireplace/providers/auth_provider.dart';
import 'package:fireplace/providers/connection_provider.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/providers/friends_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/services/api_service.dart';
import 'package:fireplace/services/auth_token_store.dart';
import 'package:fireplace/services/contacts/contact_backup.dart';
import 'package:fireplace/services/contacts/contact_backup_service.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:fireplace/services/socket_service.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/passcode_fakes.dart';

/// `ConnectionProvider` without I/O: the regression below needs the real
/// connect() sequence, not a socket.
class _MuteSocket extends SocketService {
  @override
  bool get isConnected => false;
  @override
  void connect({required String baseUrl, required String token}) {}
  @override
  void disconnect() {}
  @override
  void on(String event, void Function(dynamic) callback) {}
  @override
  void onConnect(void Function() callback) {}
  @override
  void onDisconnect(void Function(dynamic) callback) {}
}

/// A socket whose server a test plays: [serve] is an event from it.
class _PlayedSocket extends _MuteSocket {
  final _handlers = <String, List<void Function(dynamic)>>{};
  final connectTokens = <String>[];
  @override
  void connect({required String baseUrl, required String token}) {
    _handlers.clear();
    connectTokens.add(token);
  }

  @override
  void on(String event, void Function(dynamic) callback) =>
      _handlers.putIfAbsent(event, () => []).add(callback);

  void serve(String event, Object? data) {
    for (final handler in [...?_handlers[event]]) {
      handler(data);
    }
  }
}

/// Writes down whom each pass over the friends' device lists found.
class _Lists extends MessagingProvider {
  _Lists(this.people);
  final Iterable<int> Function() people;
  final passes = <List<int>>[];
  @override
  void refreshBoxDeviceLists() => passes.add([...people()]);
}

/// This install's keys: in order when a test says so ([come]).
class _Keys extends EncryptionProvider {
  _Keys({this.ready = true});
  bool ready;

  /// Words are at work here and the server has not said yes yet.
  bool restoring = false;
  final answers = <Object?>[];
  @override
  bool get restoreUnfinished => restoring && accountLocked == true;
  @override
  bool get keepKeysBusy => restoring && accountLocked == false;
  @override
  bool get isE2EReady => ready;
  @override
  Future<void> initializeE2E(int userId) async {}
  @override
  void onKeyBundleUploaded(dynamic data) => answers.add(data);
  void come() {
    ready = true;
    onE2EReady?.call();
  }
}

/// The server row, as a test drives it: one in-memory record with the same
/// rev/salt semantics `backend/src/backup/contact-backup.service.ts` enforces.
class _FakeBackend {
  Map<String, dynamic>? row;
  final List<Map<String, dynamic>> puts = [];
  int gets = 0;
  int getsInFlight = 0;
  int maxGetsInFlight = 0;

  /// The session the last get came with.
  String? lastGetBearer;

  /// Holds the NEXT get open until completed; [getHeld] fires when it is in.
  Completer<void>? holdNextGet;
  final Completer<void> getHeld = Completer<void>();

  /// Forces the NEXT put to answer 409 — the "another device wrote" case.
  bool nextPutIsStale = false;
  int? nextPutStatus;

  /// Forces the NEXT get to answer this status — the "we cannot tell what the
  /// server holds" case, which is NOT the same as a 404.
  int? nextGetStatus;

  /// Holds the NEXT put open until completed; [putHeld] fires when it is in.
  Completer<void>? holdNextPut;
  final Completer<void> putHeld = Completer<void>();

  http.Client client() => MockClient((request) async {
    if (request.url.path != '/backup/contacts') {
      return http.Response('not found', 404);
    }
    if (request.method == 'GET') {
      gets++;
      lastGetBearer = request.headers['Authorization'];
      getsInFlight++;
      if (getsInFlight > maxGetsInFlight) maxGetsInFlight = getsInFlight;
      try {
        final hold = holdNextGet;
        if (hold != null) {
          holdNextGet = null;
          getHeld.complete();
          await hold.future;
        }
        await Future<void>.delayed(Duration.zero);
      } finally {
        getsInFlight--;
      }
      final forcedGet = nextGetStatus;
      if (forcedGet != null) {
        nextGetStatus = null;
        return http.Response('{"message":"bad gateway"}', forcedGet);
      }
      final current = row;
      if (current == null) return http.Response('{}', 404);
      return http.Response(
        jsonEncode(current),
        200,
        headers: {'Content-Type': 'application/json'},
      );
    }
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    puts.add(body);
    final hold = holdNextPut;
    if (hold != null) {
      holdNextPut = null;
      putHeld.complete();
      await hold.future;
    }
    final forced = nextPutStatus;
    if (forced != null) {
      nextPutStatus = null;
      return http.Response(jsonEncode({'error': 'x'}), forced);
    }
    if (nextPutIsStale) {
      nextPutIsStale = false;
      return http.Response(
        jsonEncode({'error': 'stale_backup', 'rev': row?['rev'] ?? 0}),
        409,
      );
    }
    final current = row;
    if (current != null && body['baseRev'] != current['rev']) {
      return http.Response(
        jsonEncode({'error': 'stale_backup', 'rev': current['rev']}),
        409,
      );
    }
    if (current != null && body['salt'] != current['salt']) {
      return http.Response(jsonEncode({'error': 'salt_mismatch'}), 409);
    }
    final rev = ((current?['rev'] as int?) ?? 0) + 1;
    row = {
      'v': 1,
      'rev': rev,
      'salt': body['salt'],
      'ckId': body['ckId'],
      'wraps': body['wraps'],
      'blob': body['blob'],
      'updatedAt': '2026-09-20T00:00:00.000Z',
    };
    return http.Response(
      jsonEncode({'rev': rev, 'updatedAt': row!['updatedAt']}),
      200,
      headers: {'Content-Type': 'application/json'},
    );
  });
}

ContactRecord _friend(int id) => ContactRecord(
  userId: id,
  username: 'peer$id',
  tag: '0001',
  state: ContactState.friend,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeBackend backend;
  late FakePasscodeKdf kdf;
  late AuthTokenStore tokens;
  late ContactStore store;
  late ContentKv kv;

  Future<ContactBackupService> service() async => ContactBackupService(
    api: ApiService(baseUrl: 'http://t', httpClient: backend.client()),
    tokens: tokens,
    codec: ContactBackupCodec(kdf: kdf, sealer: FakeContentSealer()),
    uploadDebounce: Duration.zero,
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    backend = _FakeBackend();
    kdf = FakePasscodeKdf();
    tokens = AuthTokenStore(useSecureStorage: false);
    kv = await PrefsContentKv.open();
    store = ContactStore(
      open: () async => kv,
      lock: <T>(_, action) => action(),
      accepts: (_) => true,
    );
    await store.open(7);
  });

  /// Seeds a row the tests can then try to open, exactly the way a first
  /// device would have created it.
  Future<void> seedRow({
    required String password,
    String? phrase,
    List<ContactRecord> contacts = const [],
    UserModel? self,
  }) async {
    final codec = ContactBackupCodec(kdf: kdf, sealer: FakeContentSealer());
    final (ck, ckId) = ContactBackupCodec.mintContentKey();
    final salt = ContactBackupCodec.mintSalt();
    final wraps = <Map<String, dynamic>>[
      (await codec.wrap(
        kind: ContactWrapKind.password,
        wrapKey: await codec.deriveWrapKey(
          kind: ContactWrapKind.password,
          secret: password,
          salt: salt,
        ),
        ck: ck,
      )).toJson(),
      if (phrase != null)
        (await codec.wrap(
          kind: ContactWrapKind.phrase,
          wrapKey: await codec.deriveWrapKey(
            kind: ContactWrapKind.phrase,
            secret: phrase,
            salt: salt,
          ),
          ck: ck,
        )).toJson(),
    ];
    backend.row = {
      'v': 1,
      'rev': 3,
      'salt': salt,
      'ckId': ckId,
      'wraps': wraps,
      'blob': await codec.sealPayload(
        ck,
        ContactBackupPayload(
          userId: 7,
          self: self ?? UserModel(id: 7, username: 'me', tag: '0007'),
          contacts: contacts,
        ),
      ),
      'updatedAt': '2026-09-20T00:00:00.000Z',
    };
  }

  test(
    'a 404 mints a key and salt; nothing is written until the graph is',
    () async {
      final svc = await service();
      await svc.onSession(userId: 7, token: 'jwt', password: 'pw');

      expect(svc.state, ContactBackupState.ready);
      expect(
        backend.puts,
        isEmpty,
        reason: 'minting must not publish an empty contact list',
      );
      expect(await tokens.readContactBackupKey(7), isNotNull);
    },
  );

  test(
    'the password opens the row and the restore fills an EMPTY store',
    () async {
      await seedRow(password: 'pw', contacts: [_friend(41), _friend(42)]);
      final svc = await service();
      svc.attach(store);
      await svc.onSession(userId: 7, token: 'jwt', password: 'pw');

      expect(svc.state, ContactBackupState.ready);
      expect(await svc.applyRestore(), 2);
      expect(store.byUserId(41)?.username, 'peer41');
      expect(store.byUserId(42)?.username, 'peer42');
      expect(store.self?.username, 'me');
    },
  );

  group("the backup's own photo reference (decision 138)", () {
    ProfilePhotoRef photo(int rev) => ProfilePhotoRef(
      rev: rev,
      mediaId: '${'A' * 42}E',
      key: base64Encode(List.filled(32, 1)),
      iv: base64Encode(List.filled(12, 1)),
    );

    /// A new device: the login already filled the self row from the server
    /// profile (no end-to-end reference) before the restore runs.
    Future<ContactBackupService> loggedInThenRestored(
      UserModel inBackup,
    ) async {
      await seedRow(password: 'pw', contacts: [_friend(41)], self: inBackup);
      await store.setSelf(UserModel(id: 7, username: 'me', tag: '0007'));
      final svc = await service();
      svc.attach(store);
      await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
      return svc;
    }

    test(
      'a restore applies it although the login filled the self row first',
      () async {
        final backup = photo(500);
        final svc = await loggedInThenRestored(
          UserModel(id: 7, username: 'me', tag: '0007', avatar: backup),
        );

        await svc.applyRestore();

        expect(store.selfPhoto.avatar, backup);
        expect(store.selfPhoto.pending, isFalse);
        expect(store.self?.avatar, backup);
      },
    );

    test('a removal in the backup is applied too', () async {
      final svc = await loggedInThenRestored(
        UserModel(
          id: 7,
          username: 'me',
          tag: '0007',
          avatar: const ProfilePhotoRef.cleared(900),
        ),
      );

      await svc.applyRestore();

      expect(store.selfPhoto.avatar?.isCleared, isTrue);
    });

    test('a reference this device holds that is newer stays', () async {
      final svc = await loggedInThenRestored(
        UserModel(id: 7, username: 'me', tag: '0007', avatar: photo(500)),
      );
      final held = photo(900);
      await store.updateSelfPhoto(
        (_) => (avatar: held, pending: false),
      );

      await svc.applyRestore();

      expect(store.selfPhoto.avatar, held);
    });

    test('a lower reference published before the restore is replaced, '
        'and friends are owed the restored one', () async {
      final svc = await loggedInThenRestored(
        UserModel(id: 7, username: 'me', tag: '0007', avatar: photo(500)),
      );
      await store.updateSelfPhoto(
        (_) => (avatar: photo(1), pending: false),
      );

      await svc.applyRestore();

      expect(store.selfPhoto.avatar?.rev, 500);
      expect(store.selfPhoto.pending, isTrue);
    });
  });

  // Issue #208: a link empties the store the restore was already applied to.
  test(
    'an emptied store (a re-link) is filled again, and never uploaded empty',
    () async {
      await seedRow(password: 'pw', contacts: [_friend(41), _friend(42)]);
      final svc = await service();
      svc.attach(store);
      await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
      expect(await svc.applyRestore(), 2);

      store.close();
      for (final key in kv.getKeys().toList()) {
        if (key.startsWith('e2e_7_')) await kv.remove(key);
      }
      await svc.restartForEmptiedStore();
      await store.open(7);

      expect(await svc.uploadNow(), isFalse);
      expect(
        backend.puts,
        isEmpty,
        reason: 'an empty view must not replace the row',
      );
      expect(await svc.applyRestore(), 2);
      expect(store.byUserId(41)?.username, 'peer41');
      expect(store.byUserId(42)?.username, 'peer42');
    },
  );

  // Issue #208: a revoked device signed back in sits on the link gate with
  // the view of the device it used to be; published, that view replaced the
  // account's graph (dev 11-03: a friendship made since came back to the next
  // link as a pending invitation).
  test(
    'an install that may not publish (the link gate) never uploads its view, '
    'and the owed upload goes out once it may',
    () async {
      await seedRow(password: 'pw', contacts: [_friend(41)]);
      final svc = await service();
      svc.attach(store);
      await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
      await svc.applyRestore();
      var gated = true;
      svc.mayPublish = () => !gated;

      await store.update(42, (_) => _friend(42));
      await store.settled;
      expect(await svc.uploadNow(), isFalse);
      expect(backend.puts, isEmpty);

      gated = false;
      await svc.flushPending();
      expect(backend.puts, hasLength(1));
    },
  );

  test(
    'a restore never overwrites a record the device already holds',
    () async {
      await seedRow(password: 'pw', contacts: [_friend(41)]);
      await store.update(41, (_) => _friend(41).copyWith(username: 'local'));
      final svc = await service();
      svc.attach(store);
      await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
      await svc.applyRestore();

      expect(store.byUserId(41)?.username, 'local');
    },
  );

  test(
    'a cached content key opens the row with NO derivation at all',
    () async {
      await seedRow(password: 'pw');
      // First session caches it.
      final first = await service();
      await first.onSession(userId: 7, token: 'jwt', password: 'pw');
      expect(first.state, ContactBackupState.ready);

      kdf.calls = 0;
      final second = await service();
      await second.onSession(userId: 7, token: 'jwt');

      expect(second.state, ContactBackupState.ready);
      expect(
        kdf.calls,
        0,
        reason: 'the common login path must not pay PBKDF2-600k',
      );
    },
  );

  test('a cached key belonging to ANOTHER account is never adopted', () async {
    await seedRow(password: 'pw');
    final first = await service();
    await first.onSession(userId: 7, token: 'jwt', password: 'pw');

    expect(await tokens.readContactBackupKey(8), isNull);
  });

  test(
    'a session that cannot open the row is LOCKED and never overwrites it',
    () async {
      await seedRow(password: 'right', contacts: [_friend(41)]);
      final before = backend.row!['blob'];
      final svc = await service();
      svc.attach(store);
      await svc.onSession(userId: 7, token: 'jwt', password: 'wrong');

      expect(svc.state, ContactBackupState.locked);
      // The store then does what it always does on connect: write through.
      await store.update(99, (_) => _friend(99));
      await store.settled;
      await svc.uploadNow();

      expect(backend.puts, isEmpty);
      expect(
        backend.row!['blob'],
        before,
        reason: 'a locked session must leave a row others can still open',
      );
    },
  );

  test(
    'the phrase door recovers the key AND mints a wrap for the new password',
    () async {
      await seedRow(password: 'old', phrase: 'abandon ability able');
      final svc = await service();
      svc.attach(store);
      await svc.onSession(
        userId: 7,
        token: 'jwt',
        password: 'brand new',
        phrase: 'abandon ability able',
      );

      expect(svc.state, ContactBackupState.ready);
      // One PUT, carrying the SAME blob and a password wrap the new password
      // opens — without it the next ordinary login would be locked out.
      expect(backend.puts, hasLength(1));
      expect(backend.puts.single['blob'], isNotNull);

      final next = await service();
      await tokens.clearContactBackupKey();
      await next.onSession(userId: 7, token: 'jwt', password: 'brand new');
      expect(next.state, ContactBackupState.ready);
    },
  );

  test('a wrap-only write keeps the blob byte-identical', () async {
    await seedRow(password: 'old', contacts: [_friend(41)]);
    final original = backend.row!['blob'] as String;
    final svc = await service();
    svc.attach(store);
    await svc.onSession(userId: 7, token: 'jwt', password: 'old');
    // The store is deliberately NOT carrying the graph here — this is the
    // Settings password-change door, where nothing has hydrated yet.
    await svc.addWrap(kind: ContactWrapKind.password, secret: 'new');

    expect(backend.puts.single['blob'], original);
    expect(
      (backend.puts.single['wraps'] as List).length,
      2,
      reason: 'the old wrap must survive until other devices prove the new one',
    );
  });

  test(
    'a password login prunes the wrap the previous password opened',
    () async {
      await seedRow(password: 'old', contacts: [_friend(41)]);
      final changing = await service();
      changing.attach(store);
      await changing.onSession(userId: 7, token: 'jwt', password: 'old');
      await changing.addWrap(kind: ContactWrapKind.password, secret: 'new');
      expect((backend.row!['wraps'] as List).length, 2);

      await tokens.clearContactBackupKey();
      final fresh = await service();
      fresh.attach(store);
      await fresh.onSession(userId: 7, token: 'jwt', password: 'new');

      expect((backend.row!['wraps'] as List).length, 1);
      // And the pruned row still opens with the live password.
      await tokens.clearContactBackupKey();
      final again = await service();
      await again.onSession(userId: 7, token: 'jwt', password: 'new');
      expect(again.state, ContactBackupState.ready);
    },
  );

  // G2 regression (2026-09-21, review M2). The 409 re-read MERGES the
  // server's wrap set so a wrap being ADDED is never lost — and that same
  // merge used to revert every REMOVAL, republishing the superseded password
  // while answering `true`.
  test('a 409 does not resurrect the wrap a prune is removing', () async {
    await seedRow(password: 'old', contacts: [_friend(41)]);
    final changing = await service();
    changing.attach(store);
    await changing.onSession(userId: 7, token: 'jwt', password: 'old');
    await changing.addWrap(kind: ContactWrapKind.password, secret: 'new');
    expect((backend.row!['wraps'] as List).length, 2);

    await tokens.clearContactBackupKey();
    // The prune's PUT loses a race with another device, exactly once.
    backend.nextPutIsStale = true;
    final fresh = await service();
    fresh.attach(store);
    await fresh.onSession(userId: 7, token: 'jwt', password: 'new');

    expect(
      (backend.row!['wraps'] as List).length,
      1,
      reason: 'a superseded password must not survive a lost race',
    );
    // And the surviving wrap is the live one.
    await tokens.clearContactBackupKey();
    final again = await service();
    await again.onSession(userId: 7, token: 'jwt', password: 'new');
    expect(again.state, ContactBackupState.ready);
  });

  test('a 409 is re-read and retried once, and the write lands', () async {
    await seedRow(password: 'pw');
    final svc = await service();
    svc.attach(store);
    await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
    await svc.applyRestore();
    await store.update(41, (_) => _friend(41));
    await store.settled;

    backend.nextPutIsStale = true;
    expect(await svc.uploadNow(), isTrue);
    expect(backend.puts, hasLength(2));
    expect(backend.gets, greaterThan(1), reason: 'the retry must re-read');
  });

  test('a 409 on a wrap upload KEEPS the wrap being added', () async {
    // The password-change path: a wrap staged for the NEW password must
    // survive the re-read, or the row stays openable only by the password
    // `resetPassword` is about to destroy and the backup is gone for good.
    await seedRow(password: 'old', contacts: [_friend(41)]);
    final svc = await service();
    svc.attach(store);
    await svc.onSession(userId: 7, token: 'jwt', password: 'old');
    await svc.applyRestore();

    backend.nextPutIsStale = true;
    expect(
      await svc.addWrap(kind: ContactWrapKind.password, secret: 'new'),
      isTrue,
    );

    // The proof that matters: the NEW password opens the row afterwards.
    await tokens.clearContactBackupKey();
    final next = await service();
    await next.onSession(userId: 7, token: 'jwt', password: 'new');
    expect(next.state, ContactBackupState.ready);
  });

  test('a 409 on a wrap upload does not republish the pre-409 blob', () async {
    await seedRow(password: 'pw', contacts: [_friend(41)]);
    final svc = await service();
    svc.attach(store);
    await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
    await svc.applyRestore();

    // Another device publishes a NEWER graph while our wrap PUT is in flight.
    final newer = Map<String, dynamic>.from(backend.row!);
    newer['rev'] = 7;
    newer['blob'] = 'bmV3ZXItZ3JhcGg=';
    backend.row = newer;

    await svc.addWrap(kind: ContactWrapKind.password, secret: 'second');

    expect(
      backend.row!['blob'],
      'bmV3ZXItZ3JhcGg=',
      reason: 'a wrap-only write must never roll the graph back',
    );
  });

  test(
    'an upload is refused while the store still holds unreadable rows',
    () async {
      // The store's RAM view is smaller than the disk, and the blob is a FULL
      // replacement: publishing it would delete peers that still exist here.
      await seedRow(password: 'pw');
      await kv.setString('e2e_7_contact_v1_77', 'not json at all');
      final reopened = ContactStore(
        open: () async => kv,
        lock: <T>(_, action) => action(),
        accepts: (_) => true,
      );
      await reopened.open(7);
      expect(reopened.undeterminedCount, 1);

      final svc = await service();
      svc.attach(reopened);
      await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
      await svc.applyRestore();

      expect(await svc.uploadNow(), isFalse);
      expect(backend.puts, isEmpty);
    },
  );

  test('an unchanged graph is not re-uploaded, so no clock moves', () async {
    await seedRow(password: 'pw');
    final svc = await service();
    svc.attach(store);
    await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
    await svc.applyRestore();
    await store.update(41, (_) => _friend(41));
    await store.settled;

    expect(await svc.uploadNow(), isTrue);
    final after = backend.puts.length;

    // A fresh GCM IV makes every re-seal different bytes, so the SERVER's
    // byte compare can never catch this — the gate has to be here.
    expect(await svc.uploadNow(), isTrue);
    expect(backend.puts.length, after, reason: 'no PUT for an unchanged graph');
  });

  test(
    'a pure RESTORE publishes nothing — the wipe itself is not a clock',
    () async {
      await seedRow(password: 'pw', contacts: [_friend(42), _friend(41)]);
      final svc = await service();
      svc.attach(store);
      await svc.onSession(userId: 7, token: 'jwt', password: 'pw');

      expect(await svc.applyRestore(), 2);
      await store.settled;
      // `applyRestore`'s own writes fire `onChanged`; the graph they produce is
      // the one the server already holds, seeded as this session's fingerprint
      // when the blob was opened — including the reversed order it was sealed
      // in, which a non-canonical encoding would read as a change.
      expect(await svc.uploadNow(), isTrue);
      expect(
        backend.puts,
        isEmpty,
        reason: 'a storage-loss restore must not re-stamp updatedAt',
      );
      expect(backend.row!['rev'], 3);

      // A real change after the restore still publishes.
      await store.update(43, (_) => _friend(43));
      await store.settled;
      expect(await svc.uploadNow(), isTrue);
      expect(backend.puts, hasLength(1));
    },
  );

  test(
    'a row re-keyed behind our back LOCKS the session instead of clobbering',
    () async {
      await seedRow(password: 'pw');
      final svc = await service();
      svc.attach(store);
      await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
      await svc.applyRestore();
      await store.update(41, (_) => _friend(41));
      await store.settled;

      // Another device ran a phrase restore: new content key, new wraps.
      final survivor = Map<String, dynamic>.from(backend.row!);
      survivor['rev'] = 9;
      survivor['ckId'] = 'ZZZZZZZZZZZZZZZZZZZZZZ';
      backend.row = survivor;

      expect(await svc.uploadNow(), isFalse);
      expect(svc.state, ContactBackupState.locked);
      expect(backend.row!['ckId'], 'ZZZZZZZZZZZZZZZZZZZZZZ');
    },
  );

  test('an upload before the restore is applied is refused', () async {
    await seedRow(password: 'pw', contacts: [_friend(41), _friend(42)]);
    final svc = await service();
    svc.attach(store);
    await svc.onSession(userId: 7, token: 'jwt', password: 'pw');

    // applyRestore has NOT run: the store is empty and publishing it would
    // delete both peers server-side.
    expect(await svc.uploadNow(), isFalse);
    expect(backend.puts, isEmpty);
  });

  test('a 401 parks the upload and the next token flushes it', () async {
    await seedRow(password: 'pw');
    final svc = await service();
    svc.attach(store);
    await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
    await svc.applyRestore();
    await store.update(41, (_) => _friend(41));
    await store.settled;

    backend.nextPutStatus = 401;
    expect(await svc.uploadNow(), isFalse);
    final parked = backend.puts.length;

    svc.onToken('fresh-jwt');
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(backend.puts.length, greaterThan(parked));
    expect(backend.row!['rev'], 4);
  });

  // CONT-11: an upload in flight is not a failure of the NEXT write. The
  // password change reads a `false` here as "the backup would be orphaned"
  // and refuses the change.
  test('a wrap added while a debounced upload is in flight waits for it and '
      'lands', () async {
    await seedRow(password: 'old');
    final svc = await service();
    svc.attach(store);
    await svc.onSession(userId: 7, token: 'jwt', password: 'old');
    await svc.applyRestore();

    final release = backend.holdNextPut = Completer<void>();
    await store.update(41, (_) => _friend(41));
    await backend.putHeld.future;

    final rewrapped = svc.addWrap(
      kind: ContactWrapKind.password,
      secret: 'new',
    );
    await pumpEventQueue();
    release.complete();

    expect(await rewrapped, isTrue);
    expect(backend.puts, hasLength(2));
    expect(backend.row!['wraps'], hasLength(2));

    // The new password opens the row the server now holds.
    final other = await service();
    await other.onSession(userId: 7, token: 'jwt2', password: 'new');
    expect(other.holdsOpenableBackup, isTrue);
  });

  // CONT-10: two sessions queued behind one resolve must run one after the
  // other, not both at once on the same fields.
  test('two callers waiting on one resolve run one after the other', () async {
    await seedRow(password: 'pw');
    final svc = await service();
    svc.attach(store);
    final release = backend.holdNextGet = Completer<void>();
    final first = svc.onSession(userId: 7, token: 'jwt', password: 'pw');
    await backend.getHeld.future;
    final second = svc.onSession(userId: 7, token: 'jwt', password: 'pw');
    final third = svc.onSession(userId: 7, token: 'jwt', password: 'pw');
    await pumpEventQueue();
    release.complete();
    await Future.wait([first, second, third]);

    expect(backend.gets, 3);
    expect(
      backend.maxGetsInFlight,
      1,
      reason: 'a resolve started while another is still running',
    );
    expect(svc.state, ContactBackupState.ready);
  });

  test('logout destroys the cached content key', () async {
    await seedRow(password: 'pw');
    final svc = await service();
    await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
    expect(await tokens.readContactBackupKey(7), isNotNull);

    await svc.clear();
    expect(await tokens.readContactBackupKey(7), isNull);
  });

  // G2 regression (2026-09-21, review M1). `unreachable` covers two causes
  // that must NOT be treated alike: `resetPassword` aborts on ignorance (or
  // one transient 502 at login plus a password change locks the backup for
  // good) and must proceed on a known-absent row (or an account with no
  // backup cannot change its password from a token-resumed session).
  group('rowStatusUnknown', () {
    test('a GET that FAILED is unknown', () async {
      await seedRow(password: 'pw');
      backend.nextGetStatus = 502;
      final svc = await service();
      await svc.onSession(userId: 7, token: 'jwt', password: 'pw');

      expect(svc.state, ContactBackupState.unreachable);
      expect(svc.holdsOpenableBackup, isFalse);
      expect(svc.rowStatusUnknown, isTrue);
    });

    test('a 404 with no password to mint under is NOT unknown', () async {
      final svc = await service();
      // A session resumed from a stored token: no password was typed, so
      // `onSession` is called without one and the 404 cannot be minted over.
      await svc.onSession(userId: 7, token: 'jwt');

      expect(svc.state, ContactBackupState.unreachable);
      expect(
        svc.rowStatusUnknown,
        isFalse,
        reason: 'the server ANSWERED that there is no row',
      );
    });

    // `onSession` skips `_resetSession` for the SAME account, so a 404
    // answered earlier in the session must not make a LATER failed GET read
    // as "there is nothing to lose" — another device may have minted a row in
    // between, and a password change would then orphan it.
    test(
      'a later failed GET outranks a 404 from earlier in the session',
      () async {
        final svc = await service();
        await svc.onSession(userId: 7, token: 'jwt');
        expect(svc.rowStatusUnknown, isFalse, reason: 'the 404 is knowledge');

        backend.nextGetStatus = 502;
        await svc.onSession(userId: 7, token: 'jwt');

        expect(svc.state, ContactBackupState.unreachable);
        expect(
          svc.rowStatusUnknown,
          isTrue,
          reason: 'ignorance must outrank the stale 404',
        );
      },
    );

    test('an opened row is neither unknown nor absent', () async {
      await seedRow(password: 'pw');
      final svc = await service();
      await svc.onSession(userId: 7, token: 'jwt', password: 'pw');

      expect(svc.state, ContactBackupState.ready);
      expect(svc.rowStatusUnknown, isFalse);
      expect(svc.holdsOpenableBackup, isTrue);
    });
  });

  // Decision R76: a restored session cannot mint (no password), so the app
  // asks once. The typed string becomes the wrap, so a row minted from a wrong
  // one would open for nobody.
  group('mintFromPassword', () {
    test(
      'a restored session mints under the typed password and uploads',
      () async {
        await store.update(41, (_) => _friend(41));
        final svc = await service();
        svc.attach(store);
        await svc.onSession(userId: 7, token: 'jwt');
        expect(svc.awaitsPasswordToMint, isTrue);

        expect(await svc.mintFromPassword('pw'), isTrue);

        expect(svc.awaitsPasswordToMint, isFalse);
        expect(backend.puts, hasLength(1));
        // A later password login on another device opens the row it made.
        final other = await service();
        await other.onSession(userId: 7, token: 'jwt2', password: 'pw');
        expect(other.state, ContactBackupState.ready);
        expect(other.holdsOpenableBackup, isTrue);
      },
    );

    test('a row another device minted meanwhile is opened, never replaced, '
        "and gets this device's view after the restore", () async {
      await store.update(41, (_) => _friend(41));
      await store.update(42, (_) => _friend(42));
      final svc = await service();
      svc.attach(store);
      await svc.onSession(userId: 7, token: 'jwt');
      expect(svc.awaitsPasswordToMint, isTrue);
      await seedRow(password: 'pw', contacts: [_friend(41)]);
      final seededCkId = backend.row!['ckId'];
      final putsBefore = backend.puts.length;

      expect(
        await svc.mintFromPassword('pw'),
        isTrue,
        reason: 'the account holds its backup: the sheet must say saved',
      );
      expect(backend.row!['ckId'], seededCkId);
      expect(svc.state, ContactBackupState.ready);
      expect(backend.puts, hasLength(putsBefore), reason: 'restore first');

      // The next connect: the blob adds nothing (41 is held), so only the
      // owed write publishes 42, which the other device's row lacks.
      expect(await svc.applyRestore(), 0);
      await svc.flushPending();
      expect(backend.puts, hasLength(putsBefore + 1));
      expect(backend.row!['ckId'], seededCkId);
    });

    test('it does nothing unless the server said there is no row', () async {
      await seedRow(password: 'pw');
      final svc = await service();
      svc.attach(store);
      await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
      expect(svc.awaitsPasswordToMint, isFalse);
      final putsBefore = backend.puts.length;

      expect(await svc.mintFromPassword('other'), isFalse);
      expect(backend.puts, hasLength(putsBefore));

      // A failed GET is ignorance, not absence: no prompt, no mint.
      backend.nextGetStatus = 502;
      final blind = await service();
      await blind.onSession(userId: 7, token: 'jwt');
      expect(blind.awaitsPasswordToMint, isFalse);
      expect(await blind.mintFromPassword('pw'), isFalse);
    });

    test('a password login that minted publishes once the store is open, '
        'with no store change', () async {
      final svc = await service();
      svc.attach(store);
      await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
      expect(svc.state, ContactBackupState.ready);
      expect(backend.puts, isEmpty, reason: 'the mint alone writes nothing');

      await svc.flushPending();

      expect(backend.puts, hasLength(1));
      expect(backend.row, isNotNull);

      await svc.flushPending();
      expect(backend.puts, hasLength(1), reason: 'nothing more is owed');
    });
  });

  // G2 regression (2026-09-21). `_adopt` latches `_pendingRestore` on EVERY
  // session that opens the blob, and `uploadNow` refuses while it is set. The
  // only production caller of `applyRestore` lives in `ConnectionProvider`, so
  // this drives the real provider rather than calling `applyRestore` by hand
  // the way every test above does — that hand call is exactly what hid the
  // freeze: a populated store never reached it and published nothing again for
  // the life of the session.
  test(
    'an ordinary login on a POPULATED store still publishes later changes',
    () async {
      await seedRow(password: 'pw', contacts: [_friend(41)]);
      // The device already holds the graph: this is every login after the first.
      await store.update(41, (_) => _friend(41));
      await store.settled;

      final svc = await service();
      final connection = ConnectionProvider(socketService: _MuteSocket())
        ..setProviders(
          encryption: _Keys(),
          friends: FriendsProvider(),
          conversations: ConversationsProvider(),
          messaging: MessagingProvider(),
          contactStore: store,
          contactBackup: svc,
        );
      addTearDown(connection.disconnect);

      await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
      await connection.connect(7, 'jwt', 'http://t');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final before = backend.puts.length;

      // A new friend arrives mid-session — the graph changed and the server
      // copy must follow it, or a later storage loss restores a stale list.
      await store.update(42, (_) => _friend(42));
      await store.settled;
      final published = await svc.uploadNow();

      expect(
        published,
        isTrue,
        reason: 'a populated store must not freeze its own backup',
      );
      expect(backend.puts.length, greaterThan(before));
      // `FakeContentSealer` is `key[0..4] || plaintext`, and the plaintext is
      // the padded `uint32be(len) || json` frame, so the new peer is findable
      // in the decoded bytes — this asserts WHAT was published, not just that
      // a PUT happened.
      final sealed = utf8.decode(
        base64Decode(backend.puts.last['blob'] as String),
        allowMalformed: true,
      );
      expect(
        sealed.contains('peer42'),
        isTrue,
        reason: 'the published blob carries the new contact',
      );
    },
  );

  // G2 follow-up (2026-09-22), found on the iOS drive and invisible to every
  // test above. `AuthProvider.logout` calls `ContactBackupService.clear`
  // (`_clearLocalAuthState`, auth_provider.session.dart), which nulls BOTH `_store` and
  // `store.onChanged`. Logging in again only calls `onSession`
  // (`_resolveContactBackup`, auth_provider.dart); `attach` is reachable ONLY from
  // `ConnectionProvider.setProviders` (connection_provider.dart:158), which
  // runs once at widget wire-up. So a logout -> login inside one app instance
  // left the service holding no store at all: `uploadNow` bails on its
  // `store == null` guard and every mutation notifies nobody, freezing that
  // account's backup until the app is restarted. Same silent-freeze class as
  // B1, reached by the ordinary "log out, log back in" path a user takes.
  test('a re-login after logout still publishes later changes', () async {
    await seedRow(password: 'pw', contacts: [_friend(41)]);
    await store.update(41, (_) => _friend(41));
    await store.settled;

    final svc = await service();
    final connection = ConnectionProvider(socketService: _MuteSocket())
      ..setProviders(
        encryption: _Keys(),
        friends: FriendsProvider(),
        conversations: ConversationsProvider(),
        messaging: MessagingProvider(),
        contactStore: store,
        contactBackup: svc,
      );
    addTearDown(connection.disconnect);

    await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
    await connection.connect(7, 'jwt', 'http://t');
    await Future<void>.delayed(const Duration(milliseconds: 20));

    // Log out exactly the way `AuthProvider.logout` does, then log in again in
    // the SAME app instance — no second `setProviders`.
    connection.disconnect(isLogout: true);
    await svc.clear();
    await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
    // `immediate` skips the reconnect COOLDOWN, which would otherwise defer
    // this connect onto a timer and leave the session unstarted inside the
    // test. A real login is minutes after the logout, so it never waits.
    await connection.connect(7, 'jwt', 'http://t', immediate: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final before = backend.puts.length;

    // Asserted through the NOTIFICATION path, never `uploadNow()` by hand:
    // the production symptom is that `clear()` nulled `store.onChanged`, so
    // nothing scheduled an upload at all. A hand call would pass on a store
    // that notifies nobody — the same shortcut that hid B1 (see :627).
    await store.update(42, (_) => _friend(42));
    await store.settled;
    await pumpEventQueue();

    expect(
      backend.puts.length,
      greaterThan(before),
      reason: 'a re-login must not freeze the backup until the app restarts',
    );
  });

  // A page reload / app relaunch resumes from the stored refresh token, so
  // `AuthProvider` calls `onSession` with NO password
  // (`_loadSavedToken`, auth/auth_provider.session.dart, through
  // `_resolveContactBackup`). That is the session shape a PWA spends most of
  // its life in — on the 2026-09-22 drive every session after the first was
  // one of these. If it cannot publish, the backup only ever tracks the graph
  // immediately after a password login and silently misses everything else.
  test('a token-resumed session (no password) still publishes', () async {
    await seedRow(password: 'pw', contacts: [_friend(41)]);
    await store.update(41, (_) => _friend(41));
    await store.settled;

    // First run of the app: a password login caches the content key.
    final first = await service();
    await first.onSession(userId: 7, token: 'jwt', password: 'pw');
    expect(first.state, ContactBackupState.ready, reason: 'password session');

    // Relaunch: a NEW service instance over the SAME persisted token store,
    // resumed with a token and no password.
    final resumed = await service();
    final connection = ConnectionProvider(socketService: _MuteSocket())
      ..setProviders(
        encryption: _Keys(),
        friends: FriendsProvider(),
        conversations: ConversationsProvider(),
        messaging: MessagingProvider(),
        contactStore: store,
        contactBackup: resumed,
      );
    addTearDown(connection.disconnect);

    await resumed.onSession(userId: 7, token: 'jwt');
    await connection.connect(7, 'jwt', 'http://t', immediate: true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final before = backend.puts.length;

    await store.update(42, (_) => _friend(42));
    await store.settled;
    await pumpEventQueue();

    expect(
      backend.puts.length,
      greaterThan(before),
      reason: 'a resumed session must still publish graph changes',
    );
  });

  // Pins a property the 2026-09-22 drive made load-bearing. `uploadNow` is
  // the only thing that ever calls out, and the ONLY thing that calls IT is
  // the debounce Timer in `scheduleUpload`. Backgrounding a PWA freezes or
  // discards the page, so that timer can die with the change unpublished —
  // and nothing retries a dead timer. What saves the graph is that the NEXT
  // session republishes a local view already ahead of the blob, with no fresh
  // mutation needed to arm another timer.
  //
  // GREEN on its first run, so this characterises behaviour rather than
  // guarding a fix: it disproved the hypothesis that a lost debounce stranded
  // the change forever. Kept because it pins the recovery, which gating
  // uploads on "a mutation happened this session" would silently remove.
  test('a local graph AHEAD of the blob is republished on login', () async {
    // The server holds peer 41 unmuted...
    await seedRow(password: 'pw', contacts: [_friend(41)]);
    // ...while the device muted it and lost the upload to a dead timer.
    await store.update(
      41,
      (_) => _friend(41).copyWith(settings: const ContactSettings(muted: true)),
    );
    await store.settled;

    final svc = await service();
    final connection = ConnectionProvider(socketService: _MuteSocket())
      ..setProviders(
        encryption: _Keys(),
        friends: FriendsProvider(),
        conversations: ConversationsProvider(),
        messaging: MessagingProvider(),
        contactStore: store,
        contactBackup: svc,
      );
    addTearDown(connection.disconnect);

    await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
    await connection.connect(7, 'jwt', 'http://t', immediate: true);
    await pumpEventQueue();

    // No mutation happens this session: the republish is the only thing that
    // can carry the mute to the server.
    expect(
      backend.puts,
      isNotEmpty,
      reason: 'a change lost to a dead debounce must be republished on login',
    );
    final sealed = utf8.decode(
      base64Decode(backend.puts.last['blob'] as String),
      allowMalformed: true,
    );
    expect(
      sealed.contains('muted'),
      isTrue,
      reason: 'the republished blob carries the local mute',
    );
  });

  // A3 review (2026-11-16). A store that would not open at connect skips
  // 4c, so `_pendingRestore` stays latched and `uploadNow` refuses. The
  // retry above the chat list opens the store later; it must run 4c's tail
  // too, or every change after it parks in `_dirty` until a reconnect.
  test(
    'a store opened by the retry still publishes later changes (A3)',
    () async {
      await seedRow(password: 'pw', contacts: [_friend(41)]);
      await store.update(41, (_) => _friend(41));
      await store.settled;
      var fails = true;
      final flaky = ContactStore(
        open: () async {
          if (fails) throw const ContentStoreUnavailable('db-open');
          return kv;
        },
        lock: <T>(_, action) => action(),
        accepts: (_) => true,
      );

      final svc = await service();
      final connection = ConnectionProvider(socketService: _MuteSocket())
        ..setProviders(
          encryption: _Keys(),
          friends: FriendsProvider(),
          conversations: ConversationsProvider(),
          messaging: MessagingProvider(),
          contactStore: flaky,
          contactBackup: svc,
        );
      addTearDown(connection.disconnect);

      await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
      await connection.connect(7, 'jwt', 'http://t', immediate: true);
      await pumpEventQueue();
      expect(connection.contactStoreFailed, isTrue);

      fails = false;
      await connection.retryContactStore();
      await pumpEventQueue();
      final before = backend.puts.length;

      await flaky.update(42, (_) => _friend(42));
      await flaky.settled;
      await pumpEventQueue();

      expect(
        backend.puts.length,
        greaterThan(before),
        reason: 'a store opened by the retry must not freeze the backup',
      );
    },
  );

  group('jittered upload (F2)', () {
    const jitter = Duration(milliseconds: 300);

    Future<ContactBackupService> jittered() async => ContactBackupService(
      api: ApiService(baseUrl: 'http://t', httpClient: backend.client()),
      tokens: tokens,
      codec: ContactBackupCodec(kdf: kdf, sealer: FakeContentSealer()),
      uploadJitter: jitter,
      random: _MaxRandom(),
    );

    Future<ContactBackupService> readyService() async {
      final svc = await jittered();
      svc.attach(store);
      await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
      await svc.applyRestore();
      await pumpEventQueue();
      return svc;
    }

    test('two changes land in ONE upload, and not before the delay', () async {
      await seedRow(password: 'pw', contacts: [_friend(41)]);
      final svc = await readyService();
      addTearDown(svc.clear);
      final before = backend.puts.length;

      await store.update(42, (_) => _friend(42));
      await store.update(43, (_) => _friend(43));
      await pumpEventQueue();
      expect(backend.puts, hasLength(before), reason: 'held back, not 5 s');

      await Future<void>.delayed(jitter + const Duration(milliseconds: 150));
      await pumpEventQueue();
      expect(backend.puts, hasLength(before + 1));
    });

    test('a failed jittered upload does not swallow the next change', () async {
      await seedRow(password: 'pw', contacts: [_friend(41)]);
      final svc = await readyService();
      addTearDown(svc.clear);
      final before = backend.puts.length;

      backend.nextPutStatus = 500;
      await store.update(42, (_) => _friend(42));
      await Future<void>.delayed(jitter + const Duration(milliseconds: 150));
      await pumpEventQueue();
      expect(backend.puts, hasLength(before + 1), reason: 'tried, got a 500');
      final revAfterFailure = backend.row!['rev'];

      await store.update(43, (_) => _friend(43));
      await Future<void>.delayed(jitter + const Duration(milliseconds: 150));
      await pumpEventQueue();
      expect(
        backend.puts,
        hasLength(before + 2),
        reason: 'a fired timer must not keep absorbing changes',
      );
      expect(backend.row!['rev'], isNot(revAfterFailure));
    });

    test('a change that lands during the jittered PUT is not lost', () async {
      await seedRow(password: 'pw', contacts: [_friend(41)]);
      final svc = await readyService();
      addTearDown(svc.clear);
      final before = backend.puts.length;

      final release = backend.holdNextPut = Completer<void>();
      await store.update(42, (_) => _friend(42));
      await backend.putHeld.future; // the due fired; its PUT is in flight
      await store.update(43, (_) => _friend(43));
      await pumpEventQueue();
      release.complete();
      await pumpEventQueue();
      expect(backend.puts, hasLength(before + 1));

      await Future<void>.delayed(jitter + const Duration(milliseconds: 150));
      await pumpEventQueue();
      expect(
        backend.puts,
        hasLength(before + 2),
        reason: 'the PUT that snapshotted before 43 must not settle its due',
      );
    });

    // F4 (release-1 drive): a device linked while the jittered upload was
    // still owed restored a backup without the newest friend. The primary
    // writes the owed upload at once before it stages the link.
    test('flushOwedNow writes an owed upload at once', () async {
      await seedRow(password: 'pw', contacts: [_friend(41)]);
      final svc = await readyService();
      addTearDown(svc.clear);
      final before = backend.puts.length;

      await store.update(42, (_) => _friend(42));
      await pumpEventQueue();
      expect(backend.puts, hasLength(before), reason: 'still held back');

      await expectLater(svc.flushOwedNow(), completion(isTrue));
      expect(backend.puts, hasLength(before + 1));
    });

    test('flushOwedNow waits out a PUT in flight, then writes', () async {
      await seedRow(password: 'pw', contacts: [_friend(41)]);
      final svc = await readyService();
      addTearDown(svc.clear);
      final before = backend.puts.length;

      final release = backend.holdNextPut = Completer<void>();
      await store.update(42, (_) => _friend(42));
      await backend.putHeld.future; // the due fired; its PUT is in flight
      await store.update(43, (_) => _friend(43)); // the friend the link needs
      await pumpEventQueue();

      final flushed = svc.flushOwedNow();
      await pumpEventQueue();
      release.complete();

      await expectLater(flushed, completion(isTrue));
      expect(
        backend.puts,
        hasLength(before + 2),
        reason: 'the PUT in flight predates 43; the flush must write after it',
      );
    });

    test('a failed flush keeps the upload owed on its timer', () async {
      await seedRow(password: 'pw', contacts: [_friend(41)]);
      final svc = await readyService();
      addTearDown(svc.clear);
      final before = backend.puts.length;

      await store.update(42, (_) => _friend(42));
      await pumpEventQueue();
      backend.nextPutStatus = 500;
      await expectLater(svc.flushOwedNow(), completion(isFalse));
      expect(backend.puts, hasLength(before + 1), reason: 'tried, got a 500');

      await Future<void>.delayed(jitter + const Duration(milliseconds: 150));
      await pumpEventQueue();
      expect(
        backend.puts,
        hasLength(before + 2),
        reason: 'the due still fires',
      );
    });

    test('an owed upload survives a restart and is not sent at once', () async {
      await seedRow(password: 'pw', contacts: [_friend(41)]);
      final first = await readyService();
      final before = backend.puts.length;
      await store.update(42, (_) => _friend(42));
      await pumpEventQueue();
      await first.clear(); // the process dies; only the stored due time lives

      final second = await readyService();
      addTearDown(second.clear);
      await store.update(42, (_) => _friend(42));
      await pumpEventQueue();
      expect(backend.puts, hasLength(before), reason: 'no upload on start');

      await Future<void>.delayed(jitter + const Duration(milliseconds: 150));
      await pumpEventQueue();
      expect(backend.puts, hasLength(before + 1));
    });
  });

  // Program §10 row 47: the restore took "not on this device" for "lost here"
  // and brought back everybody taken out since the server's copy was written.
  group('a person taken out here stays out after a restart', () {
    // Six hours away: nothing uploads by itself while a test runs.
    const jitter = Duration(hours: 6);
    const due = 'contact_backup_due_7';
    int inFiveHours() =>
        DateTime.now().add(const Duration(hours: 5)).millisecondsSinceEpoch;

    /// The due time passes while the app is closed.
    Future<void> passDue() async =>
        (await SharedPreferences.getInstance()).setInt(due, 1);

    /// One start of the app: the real store, `FriendsProvider` and connect
    /// over the same disk (`kv`, prefs, tokens). [password]: a typed login.
    Future<
      ({
        ContactStore store,
        FriendsProvider friends,
        ContactBackupService backup,
        void Function() kill,
      })
    >
    start({String? password, Duration uploadJitter = jitter}) async {
      final opened = ContactStore(
        open: () async => kv,
        lock: <T>(_, action) => action(),
        accepts: (_) => true,
      );
      final svc = ContactBackupService(
        api: ApiService(baseUrl: 'http://t', httpClient: backend.client()),
        tokens: tokens,
        codec: ContactBackupCodec(kdf: kdf, sealer: FakeContentSealer()),
        uploadJitter: uploadJitter,
        random: _MaxRandom(),
      );
      final friends = FriendsProvider();
      final connection = ConnectionProvider(socketService: _MuteSocket())
        ..setProviders(
          encryption: _Keys(),
          friends: friends,
          conversations: ConversationsProvider(),
          messaging: MessagingProvider(),
          contactStore: opened,
          contactBackup: svc,
        );
      await svc.onSession(userId: 7, token: 'jwt', password: password);
      await connection.connect(7, 'jwt', 'http://t', immediate: true);
      await pumpEventQueue();
      expect(svc.state, ContactBackupState.ready);
      return (
        store: opened,
        friends: friends,
        backup: svc,
        kill: connection.disconnect,
      );
    }

    /// The people the server's copy names now.
    Future<Map<int, ContactState>> copy() async {
      final key = (await tokens.readContactBackupKey(7))!;
      final payload =
          await ContactBackupCodec(
            kdf: kdf,
            sealer: FakeContentSealer(),
          ).openPayload(
            base64Url.decode(key.ck.padRight((key.ck.length + 3) & ~3, '=')),
            backend.row!['blob'] as String,
          );
      return {for (final c in payload.contacts) c.userId: c.state};
    }

    /// 41 and 42 are on the device and in the server's copy.
    Future<void> bothKnown({ContactRecord? first}) async {
      final contacts = [first ?? _friend(41), _friend(42)];
      await seedRow(password: 'pw', contacts: contacts);
      for (final c in contacts) {
        await store.update(c.userId, (_) => c);
      }
      await store.settled;
    }

    test('unfriended, and the upload is not due yet', () async {
      await bothKnown();
      final a = await start(password: 'pw');
      expect(await a.friends.unfriend(41), isTrue);
      await a.store.settled;
      final puts = backend.puts.length;
      a.kill();

      final b = await start();
      addTearDown(b.kill);
      expect(b.store.byUserId(41), isNull);
      expect(b.friends.friends.map((f) => f.id), [42]);
      expect(
        backend.puts,
        hasLength(puts),
        reason: 'no upload at once: its moment would tell when (#346)',
      );
    });

    test('unblocked, and the copy still knows the block', () async {
      await bothKnown(
        first: _friend(41).copyWith(state: ContactState.blocked),
      );
      final a = await start(password: 'pw');
      a.friends.unblockUser(41);
      await a.store.settled;
      a.kill();

      final b = await start();
      addTearDown(b.kill);
      expect(b.friends.blockedUsers, isEmpty);
      expect(b.store.byUserId(41), isNull);
    });

    test('the upload fell due while the app was closed: it goes out at the '
        'start, without the person', () async {
      await bothKnown();
      final a = await start(password: 'pw');
      await a.friends.unfriend(41);
      await a.store.settled;
      await pumpEventQueue();
      a.kill();
      await passDue();

      final b = await start();
      addTearDown(b.kill);
      await pumpEventQueue();
      expect(b.store.byUserId(41), isNull);
      expect(await copy(), {42: ContactState.friend});
    });

    test('an upload that failed is made again after the start', () async {
      await bothKnown();
      final a = await start(password: 'pw');
      await a.friends.unfriend(41);
      await a.store.settled;
      backend.nextPutStatus = 500;
      expect(await a.backup.flushOwedNow(), isFalse);
      expect(await copy(), contains(41), reason: 'the server said 500');
      a.kill();
      await passDue();

      final b = await start();
      addTearDown(b.kill);
      await pumpEventQueue();
      expect(b.store.byUserId(41), isNull);
      expect(await copy(), {42: ContactState.friend});
    });

    test('signed out and in again', () async {
      await bothKnown();
      final a = await start(password: 'pw');
      await a.friends.unfriend(41);
      await a.store.settled;
      a.kill();
      await a.backup.clear();

      final b = await start(password: 'pw');
      addTearDown(b.kill);
      expect(b.store.byUserId(41), isNull);
      expect(b.store.byUserId(42)?.state, ContactState.friend);
    });

    test('a copy that still names the person, with no upload owed any more, '
        'owes one again, by the random delay', () async {
      await bothKnown();
      final a = await start(password: 'pw');
      await a.friends.unfriend(41);
      await a.store.settled;
      await pumpEventQueue();
      a.kill();
      // What a removal under a backup that could not be opened leaves behind:
      // it was owed in memory only.
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(due);

      final puts = backend.puts.length;
      final b = await start();
      addTearDown(b.kill);
      await pumpEventQueue();
      expect(backend.puts, hasLength(puts), reason: 'not at once');
      expect(prefs.getInt(due), greaterThan(inFiveHours()));
      expect(await b.backup.flushOwedNow(), isTrue);
      expect(await copy(), {42: ContactState.friend});
    });

    test('a start whose copy is right owes no upload', () async {
      await bothKnown();
      final a = await start(password: 'pw');
      await a.store.settled;
      await a.backup.flushOwedNow();
      a.kill();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getInt(due), isNull);

      final puts = backend.puts.length;
      final b = await start();
      addTearDown(b.kill);
      await b.store.settled;
      await pumpEventQueue();
      expect(b.store.all, hasLength(2));
      expect(prefs.getInt(due), isNull);
      expect(backend.puts, hasLength(puts));
    });

    test('short starts one after the other keep ONE due time', () async {
      await bothKnown();
      final a = await start(password: 'pw');
      await a.friends.unfriend(41);
      await a.store.settled;
      await pumpEventQueue();
      a.kill();
      final prefs = await SharedPreferences.getInstance();
      final owed = prefs.getInt(due);
      expect(owed, isNotNull);

      for (var i = 0; i < 3; i++) {
        // Any new draw would be earlier than the one that stands.
        final b = await start(uploadJitter: const Duration(hours: 1));
        await pumpEventQueue();
        expect(b.store.byUserId(41), isNull);
        expect(prefs.getInt(due), owed);
        b.kill();
      }
    });

    test('our other device writes its older copy after ours', () async {
      await bothKnown();
      final older = {...backend.row!};
      final a = await start(password: 'pw');
      await a.friends.unfriend(41);
      await a.store.settled;
      expect(await a.backup.flushOwedNow(), isTrue);
      expect(await copy(), {42: ContactState.friend});
      a.kill();
      backend.row = {...older, 'rev': (backend.row!['rev'] as int) + 1};

      final b = await start();
      addTearDown(b.kill);
      expect(b.store.byUserId(41), isNull);
      expect(b.store.byUserId(42)?.state, ContactState.friend);
    });

    test('made friends again on our other device, which this one never heard '
        'of: restored, and kept in the copy', () async {
      await bothKnown();
      final a = await start(password: 'pw');
      await a.friends.unfriend(41);
      await a.store.settled;
      a.kill();
      await seedRow(
        password: 'pw',
        contacts: [
          _friend(41).copyWith(
            boxOrigin: ContactBoxOrigin(
              at: DateTime.now().add(const Duration(seconds: 5)),
            ),
          ),
          _friend(42),
        ],
      );

      final b = await start(password: 'pw');
      addTearDown(b.kill);
      expect(b.store.byUserId(41)?.state, ContactState.friend);
      expect(await b.backup.flushOwedNow(), isTrue);
      expect(await copy(), contains(41));
    });

    test('a record that only waits for its queue to be deleted is in no copy, '
        'and one in an older copy is nobody', () async {
      await bothKnown();
      const queue = ContactQueue(
        rid: 'r',
        sid: 's',
        nid: 'n',
        authPriv: 'a',
        sealPriv: 'sp',
        sealPub: 'p',
      );
      final a = await start(password: 'pw');
      await a.store.update(
        41,
        (r) => r!.copyWith(state: ContactState.former, queues: [queue]),
        takenOut: true,
      );
      expect(await a.backup.flushOwedNow(), isTrue);
      expect(await copy(), {42: ContactState.friend});
      a.kill();
      await a.backup.clear();

      await seedRow(
        password: 'pw',
        contacts: [
          _friend(43).copyWith(state: ContactState.former),
          _friend(44),
        ],
      );
      final b = await start(password: 'pw');
      addTearDown(b.kill);
      expect(b.store.byUserId(44)?.state, ContactState.friend);
      expect(b.store.byUserId(43), isNull);
    });

    test('a mark is forgotten at a start 30 days later whose copy names the '
        'person no more', () async {
      await bothKnown();
      final a = await start(password: 'pw');
      await a.friends.unfriend(41);
      await a.store.settled;
      await pumpEventQueue();
      final book = ContactStore.friendLookupKey(7);
      final longAgo = DateTime.now().subtract(const Duration(days: 31));
      final stored = jsonDecode(kv.getString(book)!) as Map<String, dynamic>;
      stored['end'] = {'41': longAgo.millisecondsSinceEpoch};
      await kv.setString(book, jsonEncode(stored));
      a.kill();

      final b = await start();
      await b.store.settled;
      expect(kv.getString(book), contains('end'), reason: 'still named');
      expect(await b.backup.flushOwedNow(), isTrue);
      b.kill();

      final c = await start();
      addTearDown(c.kill);
      await c.store.settled;
      expect(kv.getString(book), isNot(contains('end')));
    });

    test('a restore the disk refused blocks every upload: the copy keeps who '
        'is missing here', () async {
      await seedRow(password: 'pw', contacts: [_friend(41), _friend(42)]);
      kv = _RefusingKv(kv, ContactStore.recordKey(7, 41));
      final a = await start(password: 'pw');
      addTearDown(a.kill);
      expect(a.store.byUserId(41), isNull);
      await a.store.update(43, (_) => _friend(43));
      expect(await a.backup.flushOwedNow(), isFalse);
      expect(await copy(), {
        41: ContactState.friend,
        42: ContactState.friend,
      });
    });

    // The worse mistake of the two: a store that was really lost is restored
    // whole, whatever is left of the time before.
    group('a lost store is still restored whole', () {
      Future<void> removedThenKilled() async {
        await bothKnown();
        final a = await start(password: 'pw');
        await a.friends.unfriend(41);
        await a.store.settled;
        await pumpEventQueue();
        a.kill();
        expect(
          (await SharedPreferences.getInstance()).getInt(due),
          isNotNull,
          reason: 'the owed upload outlives the store: it proves nothing',
        );
      }

      test('emptied storage, while the owed upload is still noted', () async {
        await removedThenKilled();
        for (final key in kv.getKeys().toList()) {
          if (key.startsWith('e2e_7_')) await kv.remove(key);
        }

        final b = await start();
        addTearDown(b.kill);
        expect(b.store.all.map((r) => r.userId), unorderedEquals([41, 42]));
      });

      test('rows nothing can read any more', () async {
        await removedThenKilled();
        for (final key in kv.getKeys().toList()) {
          if (key.startsWith('e2e_7_')) {
            await kv.setString(key, 'sealed under a key that is gone');
          }
        }

        final b = await start();
        expect(b.store.all.map((r) => r.userId), unorderedEquals([41, 42]));
        b.kill();
        // Nothing unreadable is left over: it would stop every later upload.
        final c = await start();
        addTearDown(c.kill);
        expect(c.store.undeterminedCount, 0);
      });
    });
  });

  // Program row 72: the app counts as signed in as soon as the tokens are
  // stored, and the shell connects at once, before the server has named the
  // profile. The copy needs its answer, an open store and the keys of this
  // install, and each can come last.
  group('a sign-in whose profile comes after the connect', () {
    // A phone out of the box: whether it holds keys can be read.
    setUp(() => FlutterSecureStorage.setMockInitialValues({}));

    http.Response json(Object body) => http.Response(
      jsonEncode(body),
      200,
      headers: {'Content-Type': 'application/json'},
    );

    /// Signs in the way the app does: whoever hears that somebody is signed in
    /// connects. [then] looks when the connect is through and the profile still
    /// out. [lost]: profile and answer are lost together, the door tries again.
    Future<_Keys> signIn({bool lost = false, void Function()? then}) async {
      final jwt = [
        {'alg': 'HS256', 'typ': 'JWT'},
        {'sub': 7, 'username': 'me', 'tag': '0007', 'exp': 9999999999},
      ].map((part) => base64Url.encode(utf8.encode(jsonEncode(part))));
      final keys = _Keys(ready: false);
      final svc = await service();
      final socket = _PlayedSocket();
      final connection = ConnectionProvider(socketService: socket)
        ..setProviders(
          encryption: keys,
          friends: FriendsProvider(),
          conversations: ConversationsProvider(),
          messaging: MessagingProvider(),
          contactStore: store,
          contactBackup: svc,
        );
      addTearDown(connection.disconnect);
      Future<void>? connected;
      var looked = false;
      final auth = AuthProvider(
        api: ApiService(
          baseUrl: 'http://t',
          httpClient: MockClient((request) async {
            if (request.url.path == '/users/me') {
              await connected;
              await pumpEventQueue();
              if (!looked) {
                looked = true;
                then?.call();
                if (lost) throw http.ClientException('gone');
              }
              return json({'id': 7, 'username': 'me', 'tag': '0007'});
            }
            return json({
              'access_token': '${jwt.join('.').replaceAll('=', '')}.sig',
              'refresh_token': 'opaque',
            });
          }),
        ),
        tokenStore: tokens,
        contactBackup: svc,
      );
      auth.addListener(() {
        if (auth.isLoggedIn) {
          // An account that asks no new phone for words.
          connected ??= connection
              .connect(7, auth.token!, 'http://t')
              .then(
                (_) => socket.serve('ownKeyBundleStatus', {
                  'exists': true,
                  'linkingEnabled': false,
                  'hasIdentityBackup': false,
                }),
              );
        }
      });
      if (lost) backend.nextGetStatus = 502;

      expect(await auth.login('me#0007', 'pw'), isTrue);
      expect(connected, isNotNull, reason: 'the tokens alone start the shell');
      await pumpEventQueue();
      return keys;
    }

    test('an empty phone shows its friends at the first picture', () async {
      await seedRow(password: 'pw', contacts: [_friend(41)]);

      ContactRecord? seen;
      await signIn(then: () => seen = store.byUserId(41));

      expect(seen?.username, 'peer41');
    });

    // The empty copy of an install that is not linked would stand under a key
    // the first phone does not have: that one could never write its own.
    test('nothing goes out before this install knows its keys', () async {
      await signIn();

      expect(backend.puts, isEmpty);
    });

    for (final lost in [false, true]) {
      final door = lost ? 'the second try' : 'a new account';
      test('$door has its copy on the server once the keys are in order, '
          'without a change', () async {
        (await signIn(lost: lost)).come();
        await pumpEventQueue();

        expect(backend.puts, hasLength(1));
      });
    }

    test('the second try brings the friends of an empty phone', () async {
      await seedRow(password: 'pw', contacts: [_friend(41)]);

      await signIn(lost: true);

      expect(store.byUserId(41)?.username, 'peer41');
    });
  });

  // A second key would replace the first on this device, and the row that
  // stands under the first would open for nobody here.
  test('asked again, and told "no row" when the copy has just landed, the key '
      'stays', () async {
    final svc = await service();
    svc.attach(store);
    await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
    await svc.flushPending();
    expect(backend.row, isNotNull);
    backend.nextGetStatus = 404; // read before the copy, answered behind it

    await svc.onSession(userId: 7, token: 'jwt', password: 'pw');

    // The next start has no password, only the key this phone keeps.
    final next = await service();
    await next.onSession(userId: 7, token: 'jwt');
    expect(next.state, ContactBackupState.ready);
  });

  test('signed out while a second question waits: no key is stored', () async {
    final svc = await service();
    final answer = backend.holdNextGet = Completer<void>();
    final first = svc.onSession(userId: 7, token: 'jwt', password: 'pw');
    await backend.getHeld.future;
    final second = svc.onSession(userId: 7, token: 'jwt', password: 'pw');

    await svc.clear();
    answer.complete();
    await Future.wait([first, second]);

    expect(await tokens.readContactBackupKey(7), isNull);
  });

  // A new phone reads the copy when the password is typed, before the words.
  // Until the server took the words it is nobody's phone: the contacts wait,
  // and are then read once more, so that nobody taken out meanwhile comes back
  // and nobody new is missing.
  group('a move with the 12 words', () {
    late _PlayedSocket socket;
    late _Keys keys;
    late _Lists lists;
    late FriendsProvider friends;
    late ContactBackupService svc;
    late ContactStore phone;
    late ConnectionProvider connection;

    // A phone out of the box: no keys on it.
    setUp(() => FlutterSecureStorage.setMockInitialValues({}));

    List<int> people() => [for (final r in phone.all) r.userId]..sort();

    /// The server's copy names [contacts] now, under the key it had.
    Future<void> copyBecomes(List<ContactRecord> contacts) async {
      final key = (await tokens.readContactBackupKey(7))!;
      final row = backend.row!;
      backend.row = {
        ...row,
        'rev': (row['rev'] as int) + 1,
        'blob':
            await ContactBackupCodec(
              kdf: kdf,
              sealer: FakeContentSealer(),
            ).sealPayload(
              base64Url.decode(key.ck.padRight((key.ck.length + 3) & ~3, '=')),
              ContactBackupPayload(
                userId: 7,
                self: UserModel(id: 7, username: 'me', tag: '0007'),
                contacts: contacts,
              ),
            ),
      };
    }

    /// The new phone, signed in with the password, at the page that asks for
    /// the words. The copy names 41 and 42.
    Future<void> atTheWords({bool locked = false}) async {
      await seedRow(password: 'pw', contacts: [_friend(41), _friend(42)]);
      phone = ContactStore(
        open: () async => kv,
        lock: <T>(_, action) => action(),
        accepts: (_) => true,
      );
      svc = await service();
      connection = ConnectionProvider(
        socketService: socket = _PlayedSocket(),
      )
        ..setProviders(
          encryption: keys = _Keys(ready: false),
          friends: friends = FriendsProvider(),
          conversations: ConversationsProvider(),
          messaging: lists = _Lists(people),
          contactStore: phone,
          contactBackup: svc,
        )
        ..onSessionRebound = (_) async {};
      addTearDown(() => connection.disconnect(isLogout: true));
      await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
      await connection.connect(7, 'jwt', 'http://t', immediate: true);
      socket
        ..serve('socketReady', {'deviceId': 1})
        ..serve('ownKeyBundleStatus', {
          'exists': true,
          'linkingEnabled': locked,
          'hasIdentityBackup': true,
        });
      await pumpEventQueue();
      expect(svc.state, ContactBackupState.ready, reason: 'precondition');
    }

    for (final (account, answer, bearer) in [
      (
        'locked',
        {
          'success': true,
          'restored': true,
          'deviceId': 2,
          'access_token': 'new',
          'refresh_token': 'r',
        },
        'Bearer new',
      ),
      ('not locked', {'success': true, 'restored': true}, 'Bearer jwt'),
    ]) {
      group('of a $account account', () {
        final locked = account == 'locked';

        /// The server takes the words; then the keys are in order.
        Future<void> theServerTakesThem() async {
          socket.serve('keyBundleUploaded', answer);
          await pumpEventQueue(times: 100);
          if (socket.connectTokens.length > 1) {
            socket.serve('socketReady', {'deviceId': 2});
            await pumpEventQueue();
          }
          expect(keys.answers, [answer], reason: 'the restore goes on');
          keys.come();
          await pumpEventQueue();
        }

        test('nobody is written before the server took the words', () async {
          await atTheWords(locked: locked);
          expect(people(), isEmpty);
        });

        test('the contacts are those of the newest copy', () async {
          await atTheWords(locked: locked);
          await copyBecomes([_friend(42), _friend(43)]);

          await theServerTakesThem();

          expect(people(), [42, 43]);
          expect([for (final f in friends.friends) f.id]..sort(), [42, 43]);
          expect(backend.lastGetBearer, bearer);
          expect(
            lists.passes.last,
            [42, 43],
            reason: 'a text goes only to a friend whose devices were looked up',
          );
        });

        test('the copy cannot be read again: the one from the password is '
            'used', () async {
          await atTheWords(locked: locked);
          backend.nextGetStatus = 502;

          await theServerTakesThem();

          expect(people(), [41, 42]);
        });

        test('a network that comes back before the server said yes brings '
            'nobody of the old copy', () async {
          await atTheWords(locked: locked);
          // The words opened the keys and they are on this phone already.
          keys.restoring = true;
          FlutterSecureStorage.setMockInitialValues({
            'e2e_7_identity_record_v1': 'the keys of the copy',
          });
          await connection.connect(7, 'jwt', 'http://t', immediate: true);
          socket
            ..connectTokens.clear()
            ..connectTokens.add('jwt')
            ..serve('socketReady', {'deviceId': 1})
            ..serve('ownKeyBundleStatus', {
              'exists': true,
              'linkingEnabled': locked,
              'hasIdentityBackup': true,
            });
          await pumpEventQueue();
          expect(people(), isEmpty);

          await copyBecomes([_friend(42), _friend(43)]);
          await theServerTakesThem();
          expect(people(), [42, 43]);
        });

        test('signed out while the copy is read again: signed out it stays',
            () async {
          await atTheWords(locked: locked);
          final read = backend.holdNextGet = Completer<void>();
          socket.serve('keyBundleUploaded', answer);
          await pumpEventQueue();

          connection.disconnect(isLogout: true);
          read.complete();
          await pumpEventQueue(times: 100);

          expect(connection.currentUserId, isNull);
          expect(socket.connectTokens, hasLength(1));
          expect(keys.answers, isEmpty);
        });
      });
    }

    test('a read that never ends does not hold the move up', () {
      fakeAsync((async) {
        unawaited(atTheWords());
        async.elapse(const Duration(seconds: 1));
        backend.holdNextGet = Completer<void>();

        socket.serve('keyBundleUploaded', {'success': true, 'restored': true});
        async.elapse(ConnectionProvider.kContactBackupRestoreBudget);
        async.flushMicrotasks();

        expect(keys.answers, hasLength(1));
        expect(people(), [41, 42]);
      });
    });

    test('a phone that lost its contacts and not its keys has them at once',
        () async {
      FlutterSecureStorage.setMockInitialValues({
        'e2e_7_identity_record_v1': 'its keys',
      });
      await atTheWords();
      expect(people(), [41, 42]);
    });

    test('contacts that come after the keys are looked up too', () async {
      await atTheWords();
      // The keys came another way (new keys, a code from the old phone).
      keys.come();
      await pumpEventQueue();
      expect(people(), [41, 42]);
      expect(lists.passes.last, [41, 42]);
    });
  });

  // Who makes new words is about to change the phone, or fears for this one:
  // the copy those words will open has to name everybody now, not in hours.
  group('new words, or a history file handed on', () {
    /// One start of the app on this device.
    ContactBackupService start() {
      final svc = ContactBackupService(
        api: ApiService(baseUrl: 'http://t', httpClient: backend.client()),
        tokens: tokens,
        codec: ContactBackupCodec(kdf: kdf, sealer: FakeContentSealer()),
        uploadJitter: const Duration(hours: 6),
        random: _MaxRandom(),
      )..attach(store);
      addTearDown(svc.clear);
      return svc..onAnswer = svc.applyRestore;
    }

    /// This device: 41 in the copy, 42 only here, its upload hours away.
    Future<ContactBackupService> owing() async {
      await seedRow(password: 'pw', contacts: [_friend(41)]);
      final svc = start();
      await svc.onSession(userId: 7, token: 'jwt', password: 'pw');
      await store.update(42, (_) => _friend(42));
      await pumpEventQueue();
      expect(backend.puts, isEmpty, reason: 'still held back');
      return svc;
    }

    List<String> kindsOf(Map<String, dynamic> put) => [
      for (final w in put['wraps'] as List) (w as Map)['kind'] as String,
    ];

    test('the owed change goes up at once, then the door for the words',
        () async {
      final svc = await owing();
      final before = backend.row!['blob'];

      await svc.phraseEnrolled('twelve words');

      expect(backend.puts, hasLength(2));
      expect(backend.puts.first['blob'], isNot(before));
      expect(kindsOf(backend.puts.first), ['password']);
      expect(kindsOf(backend.puts.last), ['password', 'phrase']);
      expect(backend.puts.last['blob'], backend.puts.first['blob']);
    });

    test('the door for the words is made also when the upload fails', () async {
      final svc = await owing();
      backend.nextPutStatus = 500;

      await svc.phraseEnrolled('twelve words');

      expect(kindsOf(backend.row!), ['password', 'phrase']);
    });

    test('a phone that was started without a network reads its row first',
        () async {
      await owing();
      final again = start();
      backend.nextGetStatus = 502;
      await again.onSession(userId: 7, token: 'jwt');
      expect(again.state, ContactBackupState.unreachable);

      await again.phraseEnrolled('twelve words');

      expect(kindsOf(backend.row!), ['password', 'phrase']);
      await again.onSession(userId: 7, token: 'jwt');
      expect(backend.puts.first['blob'], backend.row!['blob']);
      expect(backend.puts, hasLength(2), reason: 'the change, then the door');
    });

    test('another account signed in meanwhile gets no door for these words',
        () async {
      final svc = await owing();
      final release = backend.holdNextPut = Completer<void>();
      final enrolled = svc.phraseEnrolled('twelve words');
      await backend.putHeld.future;
      await svc.onSession(userId: 8, token: 'other', password: 'pw8');
      release.complete();
      await enrolled;
      expect(backend.puts, hasLength(1));
    });
  });
}

/// Refuses every write of [key].
class _RefusingKv implements ContentKv {
  _RefusingKv(this._inner, this.key);

  final ContentKv _inner;
  final String key;

  @override
  Future<void> reload() => _inner.reload();
  @override
  Future<Map<String, Object>?> authoritativeSnapshot() =>
      _inner.authoritativeSnapshot();
  @override
  String? getString(String key) => _inner.getString(key);
  @override
  int? getInt(String key) => _inner.getInt(key);
  @override
  bool containsKey(String key) => _inner.containsKey(key);
  @override
  Set<String> getKeys() => _inner.getKeys();
  @override
  Future<bool> setString(String key, String value) =>
      key == this.key ? Future.value(false) : _inner.setString(key, value);
  @override
  Future<bool> setInt(String key, int value) => _inner.setInt(key, value);
  @override
  Future<bool> remove(String key) => _inner.remove(key);
}

/// Always the top of the range, so the delay is the full jitter.
class _MaxRandom implements Random {
  @override
  bool nextBool() => true;
  @override
  double nextDouble() => 0.999;
  @override
  int nextInt(int max) => max - 1;
}

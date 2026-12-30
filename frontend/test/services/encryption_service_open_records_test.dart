import 'dart:async';
import 'dart:convert';

import 'package:fireplace/services/device_link/identity_backup.dart';
import 'package:fireplace/services/encryption/signal_stores.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Runs [then] once, before the first read of a key that ends with [key].
class _Interrupted extends FlutterSecureStorage {
  _Interrupted(this.key, this.then);

  final String key;
  void Function()? then;

  @override
  Future<String?> read({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    // Never inside the call itself: a phone's key store answers later.
    await null;
    if (key.endsWith(this.key)) {
      final now = then;
      then = null;
      now?.call();
    }
    return super.read(key: key);
  }
}

/// The records opened before a server has answered (#456): who may, that no
/// key is made, and that a start alone decides from its first moment on.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const a = 61;
  const b = 62;
  const id = kFirstLocalMessageId;
  const vault = FlutterSecureStorage();
  const none = ServerIdentityGuard(exists: false);

  Future<void> init(
    EncryptionService s,
    int user, {
    Future<ServerIdentityGuard?> Function()? server,
  }) => s.initialize(user, checkServerIdentity: server ?? () async => none);

  /// An install that holds [user]'s keys and one message of theirs.
  Future<void> installed(int user) async {
    final s = EncryptionService();
    await init(s, user);
    await s.saveDecryptedContent(id, {
      'content': 'of $user',
      'senderId': 2,
    }, conversationId: 10);
  }

  Future<List<Object?>> words(EncryptionService s) async => [
    for (final r in (await s.allLocalMessageRecords()).values) r['content'],
  ];

  Future<Map<String, String>> keysOf(int user) async => {
    for (final e in (await vault.readAll()).entries)
      if (e.key.startsWith('e2e_${user}_')) e.key: e.value,
  };

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });

  test('an install with its keys reads its messages; no key is made, changed '
      'or ready to be sent', () async {
    await installed(a);
    final before = await vault.readAll();
    final s = EncryptionService();

    expect(await s.openRecords(a), isTrue);
    expect(await words(s), ['of $a']);
    expect(s.isInitialized, isFalse);
    expect(s.needsKeyUpload, isFalse);
    expect(s.getKeysForUpload(), isNull);
    expect(await s.currentIdentityPublicKeyBase64(), isNull);
    expect(await vault.readAll(), before);

    await init(s, a, server: () async => fail('its keys are here'));
    expect(s.isInitialized, isTrue);
    expect(await words(s), ['of $a']);
  });

  test('only opened: nothing is encrypted or decrypted and no session goes, as '
      'before any start', () async {
    await installed(a);
    final s = EncryptionService();
    await expectLater(s.encrypt(2, 'x'), throwsStateError);
    await expectLater(s.deleteSession(2), throwsStateError);

    await s.openRecords(a);
    await expectLater(s.encrypt(2, 'x'), throwsStateError);
    await expectLater(s.decrypt(2, '{"type":2,"body":""}'), throwsA(anything));
    await expectLater(s.deleteSession(2), throwsStateError);

    await init(s, a);
    await s.deleteSession(2);
  });

  test('keys kept in the old two parts open as well, and only a start puts '
      'them together', () async {
    await installed(a);
    const key = 'e2e_${a}_identity_record_v1';
    final whole =
        jsonDecode((await vault.read(key: key))!) as Map<String, dynamic>;
    await vault.delete(key: key);
    await vault.write(
      key: 'e2e_${a}_identity_key_pair',
      value: whole['pair'] as String,
    );
    await vault.write(
      key: 'e2e_${a}_registration_id',
      value: '${whole['registrationId']}',
    );
    final s = EncryptionService();
    expect(await s.openRecords(a), isTrue);
    expect(await words(s), ['of $a']);
    expect(await vault.read(key: key), isNull);

    await init(s, a, server: () async => fail('its keys are here'));
    expect(jsonDecode((await vault.read(key: key))!), whole);
  });

  group('shut:', () {
    Future<void> isShut() async {
      final s = EncryptionService();
      expect(await s.openRecords(a), isFalse);
      expect(s.activeUserId, isNull);
      expect(await words(s), isEmpty);
    }

    test('no keys', isShut);

    test('half of them', () async {
      await vault.write(key: 'e2e_${a}_identity_key_pair', value: 'x');
      await isShut();
    });

    test('damaged ones', () async {
      await installed(a);
      await vault.write(key: 'e2e_${a}_identity_record_v1', value: '{"pa');
      await isShut();
      await vault.write(
        key: 'e2e_${a}_identity_record_v1',
        value: '{"pair":"AAAA","registrationId":7}',
      );
      await isShut();
    });

    test('those of a link or a restore that is not settled', () async {
      await installed(a);
      await vault.write(key: 'e2e_${a}_link_unsettled_v1', value: 'x');
      await isShut();
    });

    test('a kept list that cannot be read, which stops the start as '
        'well', () async {
      await installed(a);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('e2e_${a}_devicelist_pins_v1', '[');
      await isShut();
      await expectLater(init(EncryptionService(), a), throwsFormatException);
    });
  });

  test('its keys were erased after it was opened ("I forgot the code"): '
      'shut', () async {
    await installed(a);
    final s = EncryptionService();
    expect(await s.openRecords(a), isTrue);
    await s.revokeForPasscodeLock();
    await vault.deleteAll();

    expect(await s.openRecords(a), isFalse);
    expect(s.activeUserId, isNull);
  });

  test('once an account was started nobody is opened any more, and it is not '
      'touched', () async {
    await installed(b);
    final s = EncryptionService();
    await init(s, a);
    await s.saveDecryptedContent(id, {'content': 'of $a'}, conversationId: 10);

    expect(await s.openRecords(b), isFalse);
    expect(await s.openRecords(a), isFalse);
    expect(s.activeUserId, a);
    expect(s.isInitialized, isTrue);
    expect(await words(s), ['of $a']);
  });

  test('nor after a start that failed', () async {
    await installed(b);
    final s = EncryptionService();
    await expectLater(init(s, a, server: () async => null), throwsA(anything));

    expect(await s.openRecords(b), isFalse);
    expect(s.activeUserId, a);
  });

  test('an account that was only opened is let go when the next one asks, '
      'whether or not that one may open', () async {
    await installed(a);
    final s = EncryptionService();
    expect(await s.openRecords(a), isTrue);
    expect(await s.openRecords(b), isFalse);
    expect(s.activeUserId, isNull);
    expect(await words(s), isEmpty);

    await installed(b);
    expect(await s.openRecords(a), isTrue);
    expect(await s.openRecords(b), isTrue);
    expect(await words(s), ['of $b']);
  });

  test('B asks while A is being opened: B is refused, never given A', () async {
    await installed(a);
    await installed(b);
    final s = EncryptionService();
    final first = s.openRecords(a);

    expect(await s.openRecords(b), isFalse);
    expect(await first, isTrue);
    expect(await words(s), ['of $a']);
  });

  test('B asks while A makes its first keys: each keeps its own', () async {
    await installed(b);
    final kept = await keysOf(b);
    final server = Completer<ServerIdentityGuard?>();
    final s = EncryptionService();
    final start = init(s, a, server: () => server.future);
    await pumpEventQueue();

    expect(await s.openRecords(b), isFalse);
    server.complete(none);
    await start;
    expect(await keysOf(b), kept);
    expect(await keysOf(a), contains('e2e_${a}_identity_record_v1'));
  });

  test('B asks while A refills its one-time keys: they all go to A', () async {
    await installed(b);
    final kept = await keysOf(b);
    final s = EncryptionService();
    await init(s, a);
    final refill = s.generateMorePreKeys();
    await Future<void>.delayed(Duration.zero);

    expect(await s.openRecords(b), isFalse);
    expect(await refill, hasLength(100));
    expect(await keysOf(b), kept);
    expect(
      (await keysOf(a)).keys.where((k) => k.contains('_61_pre_key_')),
      hasLength(120),
    );
  });

  for (final (who, name) in [(a, 'its own'), (b, "another account's")]) {
    for (final at in ['link_unsettled_v1', 'identity_record_v1']) {
      test('$name start comes in the middle of the opening ($at)', () async {
        await installed(a);
        await installed(b);
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
          'e2e_${who}_peer_key_change_log_v1',
          '[{"peerId":2,"atMs":1000}]',
        );
        final s = EncryptionService();
        Future<void>? start;
        s.debugSetDualStorage(
          DualStorage(_Interrupted(at, () => start = init(s, who))),
        );

        await s.openRecords(a);
        await start;
        expect(s.isInitialized, isTrue);
        expect(s.activeUserId, who);
        expect(await words(s), ['of $who']);
        expect(s.keyChangeLogOf(2), [1000], reason: 'one line, once');
      });
    }
  }

  test('a start that failed and one that worked: one line per key change '
      '(twice before)', () async {
    await installed(a);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'e2e_${a}_peer_key_change_log_v1',
      '[{"peerId":2,"atMs":1000},{"peerId":2,"atMs":2000}]',
    );
    final record = (await vault.read(key: 'e2e_${a}_identity_record_v1'))!;
    await vault.delete(key: 'e2e_${a}_identity_record_v1');
    await vault.delete(key: 'e2e_${a}_identity_key_pair');
    await vault.delete(key: 'e2e_${a}_registration_id');
    final s = EncryptionService();
    await expectLater(init(s, a, server: () async => null), throwsA(anything));
    await vault.write(key: 'e2e_${a}_identity_record_v1', value: record);

    await init(s, a);
    expect(s.keyChangeLogOf(2), [1000, 2000]);
  });

  test('a restore after a failed start goes on although the opening is asked '
      'for in its middle', () async {
    final s = EncryptionService();
    await expectLater(init(s, a, server: () async => null), throwsA(anything));
    bool? opened;
    s.debugSetDualStorage(
      DualStorage(
        _Interrupted(
          'link_unsettled_v1',
          () => unawaited(s.openRecords(a).then((v) => opened = v)),
        ),
      ),
    );
    final pair = generateIdentityKeyPair();
    await s.adoptRestoredIdentity(
      userId: a,
      payload: IdentityBackupPayload(
        userId: a,
        identity: jsonEncode({
          'pair': base64Encode(pair.serialize()),
          'registrationId': 4242,
        }),
        dak: null,
      ),
    );
    await s.openRecords(a).then((v) => opened = v);

    expect(opened, isFalse);
    expect(
      await s.signRestoreProof(base64Encode(List.filled(32, 1))),
      isNotEmpty,
    );
  });

  test('a message deleted before the server answered does not come '
      'back', () async {
    await installed(a);
    final s = EncryptionService();
    await s.openRecords(a);
    await s.removeDecryptedContent([id]);

    final next = EncryptionService();
    await init(next, a);
    expect(await words(next), isEmpty);
  });

  test('a wipe of the account in the middle of its opening leaves nothing '
      'to show', () async {
    await installed(a);
    final s = EncryptionService();
    Future<void>? wipe;
    s.debugSetDualStorage(
      DualStorage(
        _Interrupted(
          'identity_record_v1',
          () => wipe = s.clearAllKeys(accountId: a),
        ),
      ),
    );
    await s.openRecords(a);
    await wipe;
    expect(await words(s), isEmpty);
    expect(await keysOf(a), isEmpty);
  });

  group('another account signs in:', () {
    test('nothing of the one before is answered, deleted or put away, and it '
        'has everything when it is back', () async {
      await installed(b);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'e2e_${a}_peer_key_change_log_v1',
        '[{"peerId":2,"atMs":1000}]',
      );
      final s = EncryptionService();
      await init(s, a);
      await s.saveDecryptedContent(id, {
        'content': 'of $a',
        'senderId': 2,
      }, conversationId: 10);
      await s.recordOwnIdentityReplaced('2026-12-29T10:00:00.000Z');
      expect(s.keyChangeLogOf(2), [1000]);

      s.dropOtherAccount(b);
      expect(s.activeUserId, isNull);
      expect(s.isInitialized, isFalse);
      expect(s.ownIdentityReplacedAt, isNull);
      expect(await words(s), isEmpty);
      expect(s.keyChangeLogOf(2), isEmpty);
      await s.removeDecryptedContent([id]);
      await s.clearDecryptedContentCache();
      await s.forgetKeyChangeLog();
      await s.dismissOwnIdentityReplaced();
      await expectLater(s.encrypt(2, 'x'), throwsStateError);
      expect(await s.openRecords(b), isFalse, reason: 'one was started');

      await init(s, b);
      expect(await words(s), ['of $b']);
      s.dropOtherAccount(a);
      await init(s, a);
      expect(await words(s), ['of $a']);
      expect(s.keyChangeLogOf(2), [1000]);
      expect(s.ownIdentityReplacedAt, '2026-12-29T10:00:00.000Z');
    });

    test('the same one again stays as it is', () async {
      final s = EncryptionService();
      await init(s, a);
      await s.saveDecryptedContent(id, {
        'content': 'of $a',
      }, conversationId: 10);
      s.dropOtherAccount(a);
      expect(s.activeUserId, a);
      expect(s.isInitialized, isTrue);
      expect(await words(s), ['of $a']);
    });

    test('one that was only opened makes room for it', () async {
      await installed(a);
      await installed(b);
      final s = EncryptionService();
      await s.openRecords(a);
      s.dropOtherAccount(b);
      expect(await words(s), isEmpty);
      expect(await s.openRecords(b), isTrue);
      expect(await words(s), ['of $b']);
    });

    test('in the middle of a refill of one-time keys: they all go to the one '
        'before', () async {
      await installed(b);
      final kept = await keysOf(b);
      final s = EncryptionService();
      await init(s, a);
      final refill = s.generateMorePreKeys();
      await Future<void>.delayed(Duration.zero);

      s.dropOtherAccount(b);
      expect(await refill, hasLength(100));
      expect(await keysOf(b), kept);
      final all = await vault.readAll();
      expect(
        all.keys.where((k) => !k.startsWith(RegExp('e2e_(61|62)_'))),
        isEmpty,
      );
      expect(
        (await keysOf(a)).keys.where((k) => k.contains('_61_pre_key_')),
        hasLength(120),
      );
    });

    test('it is deleted before it was started: its own keys and messages go, '
        'not those of the one before', () async {
      await installed(b);
      final s = EncryptionService();
      await init(s, a);
      await s.saveDecryptedContent(id, {
        'content': 'of $a',
        'senderId': 2,
      }, conversationId: 10);
      final kept = await keysOf(a);

      s.dropOtherAccount(b);
      await s.clearAllKeys(accountId: b);
      expect(await keysOf(b), isEmpty);
      expect(await keysOf(a), kept);
      await init(s, a);
      expect(await words(s), ['of $a']);
    });
  });
}

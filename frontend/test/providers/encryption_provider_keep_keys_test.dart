import 'dart:async';
import 'dart:convert';

import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/services/device_link/identity_backup.dart';
import 'package:fireplace/services/encryption/signal_stores.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/recovery_phrase.dart';
import 'package:fireplace/utils/account_lock_arming.dart';
import 'package:fireplace/utils/e2e_persistent_diag.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/passcode_fakes.dart';

/// Secure storage whose `readAll` can be made to fail: a wipe then cannot be
/// PROVEN.
class _ReadAllBreaker extends FlutterSecureStorage {
  bool failReadAll = false;

  @override
  Future<Map<String, String>> readAll({
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) {
    if (failReadAll) throw StateError('readAll refused');
    return super.readAll();
  }
}

/// The Web Lock origin two tabs share (what `adopt_rollback_test.dart` calls
/// `_FakeOriginLocks`): [ifAvailable] refuses while [hold] has the name.
class _OriginLocks {
  final Set<String> held = {};

  Future<void Function()> hold(String name) async {
    held.add(name);
    return () => held.remove(name);
  }

  Future<bool> ifAvailable(String name, Future<void> Function() action) async {
    if (held.contains(name)) return false;
    await action();
    return true;
  }
}

/// Lock by default (0.2.114), items 10 and 13, provider half: a fresh install
/// of a NOT-locked account whose keys the server holds sealed under the 12
/// words mints NOTHING until the person decides, and the right words keep the
/// account's identity (proof sent, no teardown, no enrolment).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const userId = 9;
  const secure = FlutterSecureStorage();
  final words = RecoveryPhrase.generate();
  final phrase = RecoveryPhrase.normalize(words.join(' '));
  final otherWords = RecoveryPhrase.normalize(
    RecoveryPhrase.generate().join(' '),
  );

  IdentityBackupCodec codec() =>
      IdentityBackupCodec(kdf: FakePasscodeKdf(), sealer: FakeContentSealer());

  late Map<String, dynamic> backupAnswer;
  late String publishedIdentity;
  late int copyRegistrationId;
  late String copyIdentity;

  /// Mints a real identity for [userId], seals it under [phrase] (what the
  /// server holds), remembers its public key as "what the server publishes",
  /// then WIPES the stores: the fresh install.
  Future<void> arrangeAccount({bool staleCopy = false}) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final original = EncryptionService();
    await original.initialize(
      userId,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    final payload = await original.exportIdentityForBackup();
    copyIdentity = original.backupIdentityPublicKey(payload)!;
    copyRegistrationId =
        (jsonDecode(payload.identity) as Map<String, dynamic>)['registrationId']
            as int;
    publishedIdentity = copyIdentity;
    if (staleCopy) {
      // The account re-minted after the copy was sealed: the server now
      // publishes ANOTHER identity.
      final newer = EncryptionService();
      FlutterSecureStorage.setMockInitialValues({});
      await newer.initialize(
        userId,
        checkServerIdentity: () async =>
            const ServerIdentityGuard(exists: false),
      );
      publishedIdentity = newer.backupIdentityPublicKey(
        await newer.exportIdentityForBackup(),
      )!;
    }
    final sealed = await codec().seal(payload, phrase);
    backupAnswer = {'exists': true, ...sealed.toWire()};
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    // The arrangement itself minted an identity: its records are not the
    // install's.
    await E2ePersistentDiag.clear();
    await E2ePersistentDiag.init();
  }

  late EncryptionProvider provider;
  late List<(String, dynamic)> sent;
  var restoreAck = (Map<String, dynamic> _) => <String, dynamic>{
    'success': true,
    'identityChanged': false,
    'restored': true,
  };
  Map<String, dynamic>? publishedBundle;
  var statusHasBackup = true;
  // Takes over the answer to `uploadKeyBundle` (null = answer like the server).
  void Function(EncryptionProvider p, Map<String, dynamic> upload)? onUpload;

  List<String> events() => [for (final e in sent) e.$1];
  Iterable<(String, dynamic)> uploads() =>
      sent.where((e) => e.$1 == 'uploadKeyBundle');

  /// The socket the provider talks to, answering like the server.
  void wire(EncryptionProvider p) {
    p.setEmitCallback((event, data) {
      sent.add((event, data));
      switch (event) {
        case 'checkOwnKeyBundle':
          scheduleMicrotask(
            () => p.onOwnKeyBundleStatus({
              'exists': true,
              'linkingEnabled': false,
              'hasIdentityBackup': statusHasBackup,
              'hasRecoveryPhrase': true,
            }),
          );
        case 'getIdentityBackup':
          scheduleMicrotask(() => p.onIdentityBackup(backupAnswer));
        case 'fetchPreKeyBundle':
          scheduleMicrotask(
            () => p.onPreKeyBundleResponse({
              'userId': userId,
              'deviceId': 1,
              'bundle': publishedBundle ?? {'identityPublicKey': publishedIdentity},
            }),
          );
        case 'getRegistrationLockNonce':
          scheduleMicrotask(
            () => p.onRegistrationLockNonce({'nonce': base64Encode([1, 2, 3])}),
          );
        case 'uploadKeyBundle':
          final upload = data as Map<String, dynamic>;
          final hook = onUpload;
          if (hook != null) {
            hook(p, upload);
            break;
          }
          scheduleMicrotask(
            () => p.onKeyBundleUploaded(
              upload.containsKey('restoreSignature')
                  ? restoreAck(upload)
                  : {'success': true, 'identityChanged': true},
            ),
          );
      }
    });
  }

  Future<EncryptionProvider> freshInstall() async {
    final p = EncryptionProvider(
      service: EncryptionService(),
      backupCodec: codec(),
    )..sessionRebuildPeers = () => [5, 6];
    wire(p);
    await p.initializeE2E(userId);
    return p;
  }

  setUp(() async {
    await E2ePersistentDiag.clear();
    await E2ePersistentDiag.init();
    sent = [];
    onUpload = null;
    restoreAck = (_) => {
      'success': true,
      'identityChanged': false,
      'restored': true,
    };
    publishedBundle = null;
    statusHasBackup = true;
    await arrangeAccount();
    provider = await freshInstall();
  });

  bool recorded(String name) =>
      E2ePersistentDiag.entries.any((e) => e.contains(name));

  // Mutation: drop the `hasIdentityBackup && !mintWithoutWords` deferral in
  // `EncryptionService._initialize` (the silent mint comes back).
  test('item 10: a sealed copy defers the verdict: nothing minted, nothing '
      'uploaded, no identity on disk', () async {
    expect(provider.keepKeysPending, isTrue);
    expect(provider.isE2EReady, isFalse);
    expect(events(), ['checkOwnKeyBundle']);
    expect(uploads(), isEmpty);
    expect(await secure.read(key: 'e2e_${userId}_identity_record_v1'), isNull);
    expect(recorded('IDENTITY_GUARD_UNLOCKED_REMINT'), isFalse);
    expect(recorded('IDENTITY_MINTED'), isFalse);
  });

  test('an account with no sealed copy still mints silently, as today',
      () async {
    statusHasBackup = false;
    await arrangeAccount();
    sent = [];
    final p = await freshInstall();

    expect(p.keepKeysPending, isFalse);
    expect(p.isE2EReady, isTrue);
    expect(recorded('IDENTITY_GUARD_UNLOCKED_REMINT'), isTrue);
    expect(uploads().single.$2, isNot(contains('restoreSignature')));
  });

  test('restart on the screen: the decision is asked again, nothing was '
      'remembered', () async {
    expect(provider.keepKeysPending, isTrue);
    sent = [];
    final restarted = await freshInstall();

    expect(restarted.keepKeysPending, isTrue);
    expect(uploads(), isEmpty);
  });

  test('"continue without" is exactly today\'s silent mint (same guard record, '
      'plain upload, no proof)', () async {
    await provider.continueWithoutWords();

    expect(provider.keepKeysPending, isFalse);
    expect(provider.isE2EReady, isTrue);
    expect(recorded('IDENTITY_GUARD_UNLOCKED_REMINT'), isTrue);
    expect(recorded('server-bundle-unlocked-remint'), isTrue);
    final upload = uploads().single.$2 as Map<String, dynamic>;
    expect(upload, isNot(contains('restoreSignature')));
    expect(
      upload['identityPublicKey'],
      isNot(copyIdentity),
      reason: 'new keys, as chosen',
    );
  });

  // Mutation: remove `await _encryptionService.adoptRestoredIdentity` or the
  // proof from `_publishKeyBundle(... proof:)`.
  test('item 10/3: right words keep the identity, publish WITH the restore '
      "proof and the copy's registrationId, never mint", () async {
    final result = await provider.restoreKeptKeys(words.join(' '));

    expect(result, KeepKeysResult.restored);
    expect(recorded('IDENTITY_GUARD_UNLOCKED_REMINT'), isFalse);
    expect(recorded('IDENTITY_MINTED'), isFalse);
    final proofUpload = uploads()
        .map((e) => e.$2 as Map<String, dynamic>)
        .firstWhere((u) => u.containsKey('restoreSignature'));
    expect(proofUpload['nonce'], isNotEmpty);
    expect(proofUpload['identityPublicKey'], copyIdentity);
    expect(proofUpload['registrationId'], copyRegistrationId);
    final stored = jsonDecode(
      (await secure.read(key: 'e2e_${userId}_identity_record_v1'))!,
    ) as Map<String, dynamic>;
    expect(stored['registrationId'], copyRegistrationId);
    expect(provider.isE2EReady, isTrue);
    expect(provider.owedEnrolment, isNull);
    // The ack has no deviceId: no list to publish, no enrolment, but peers are
    // asked to rebuild their sessions, as the gate's restore does.
    expect(events(), isNot(contains('updateDeviceList')));
    expect(events(), isNot(contains('enrollDeviceAuthority')));
    expect(
      sent.where((e) => e.$1 == 'requestSessionRebuild').map(
        (e) => (e.$2 as Map)['recipientId'],
      ),
      [5, 6],
    );
  });

  test('the identity is proven equal BEFORE any upload (the own pre-key '
      'bundle is read first, then nonce, then upload)', () async {
    await provider.restoreKeptKeys(words.join(' '));

    expect(
      events(),
      containsAllInOrder([
        'getIdentityBackup',
        'fetchPreKeyBundle',
        'getRegistrationLockNonce',
        'uploadKeyBundle',
      ]),
    );
    final fetch = sent.firstWhere((e) => e.$1 == 'fetchPreKeyBundle').$2 as Map;
    expect(fetch['userId'], userId, reason: "the account's OWN bundle (H5)");
  });

  // Mutation: delete the `publishedIdentity != copyIdentity` comparison.
  test('item 10/2: a copy holding an OLDER identity is never uploaded, never '
      'adopted; only the mint remains', () async {
    await arrangeAccount(staleCopy: true);
    sent = [];
    provider = await freshInstall();

    final result = await provider.restoreKeptKeys(words.join(' '));

    expect(result, KeepKeysResult.staleCopy);
    expect(events(), isNot(contains('getRegistrationLockNonce')));
    expect(uploads(), isEmpty);
    expect(await secure.read(key: 'e2e_${userId}_identity_record_v1'), isNull);
    expect(provider.keepKeysPending, isTrue);
    await provider.continueWithoutWords();
    expect(provider.isE2EReady, isTrue, reason: 'the mint is still offered');
    expect(recorded('IDENTITY_GUARD_UNLOCKED_REMINT'), isTrue);
  });

  // Mutation: let a wrong phrase through (skip the unseal failure branch).
  test('wrong words: only the fetch is sent, nothing adopted, still pending',
      () async {
    sent = [];
    final result = await provider.restoreKeptKeys(otherWords);

    expect(result, KeepKeysResult.wrongWords);
    expect(events(), ['getIdentityBackup']);
    expect(await secure.read(key: 'e2e_${userId}_identity_record_v1'), isNull);
    expect(provider.keepKeysPending, isTrue);
  });

  test('words that are not twelve valid words send nothing at all', () async {
    sent = [];
    expect(
      await provider.restoreKeptKeys('abandon ability'),
      KeepKeysResult.malformed,
    );
    expect(sent, isEmpty);
  });

  test('a copy fetch that fails is an error, never a mint', () async {
    backupAnswer = const {'exists': false, 'error': 'server_busy'};
    sent = [];

    final result = await provider.restoreKeptKeys(words.join(' '));

    expect(result, KeepKeysResult.fetchFailed);
    expect(uploads(), isEmpty);
    expect(provider.keepKeysPending, isTrue);
    expect(recorded('IDENTITY_MINTED'), isFalse);
  });

  test('a published-identity read that fails is an error, never an upload',
      () async {
    final p = provider;
    p.setEmitCallback((event, data) {
      sent.add((event, data));
      if (event == 'getIdentityBackup') {
        scheduleMicrotask(() => p.onIdentityBackup(backupAnswer));
      }
      if (event == 'fetchPreKeyBundle') {
        scheduleMicrotask(
          () => p.onPreKeyBundleResponse({
            'userId': userId,
            'deviceId': 1,
            'bundle': null,
          }),
        );
      }
    });
    sent = [];

    final result = await p.restoreKeptKeys(words.join(' '));

    expect(result, KeepKeysResult.fetchFailed);
    expect(uploads(), isEmpty);
    expect(await secure.read(key: 'e2e_${userId}_identity_record_v1'), isNull);
  });

  // Mutation: stop undoing the adopt on a refusal (`discardRestoredIdentity`).
  test('a refusal leaves the screen up with no identity on disk, and a retry '
      'with the right words works', () async {
    restoreAck = (_) => {'success': false, 'error': 'restore_refused'};

    final refused = await provider.restoreKeptKeys(words.join(' '));

    expect(refused, KeepKeysResult.refused);
    expect(provider.keepKeysPending, isTrue);
    expect(await secure.read(key: 'e2e_${userId}_identity_record_v1'), isNull);
    expect(recorded('IDENTITY_MINTED'), isFalse);

    restoreAck = (_) => {
      'success': true,
      'identityChanged': false,
      'restored': true,
    };
    expect(
      await provider.restoreKeptKeys(words.join(' ')),
      KeepKeysResult.restored,
    );
  });

  test('after a refusal "continue without" still mints exactly as before',
      () async {
    restoreAck = (_) => {'success': false, 'error': 'restore_refused'};
    await provider.restoreKeptKeys(words.join(' '));

    await provider.continueWithoutWords();

    expect(provider.isE2EReady, isTrue);
    expect(recorded('IDENTITY_GUARD_UNLOCKED_REMINT'), isTrue);
    final stored = jsonDecode(
      (await secure.read(key: 'e2e_${userId}_identity_record_v1'))!,
    ) as Map<String, dynamic>;
    expect(
      stored['registrationId'],
      isNot(copyRegistrationId),
      reason: 'a new identity, not the discarded copy',
    );
  });

  // P2-1. Mutation checked: drop the `_keepKeysBusy` early return in
  // `_initializeE2EInner` (the reconnect init loads the adopted identity and
  // uploads it plain).
  group('P2-1: a reconnect during the restore', () {
    /// The proof upload rides the dead socket: the server never answers it;
    /// the connection comes back and fires its `socketReady` init. A plain
    /// upload is acked as usual.
    void dropProofAndReconnect() {
      var reconnected = false;
      onUpload = (p, upload) {
        if (upload.containsKey('restoreSignature')) {
          if (!reconnected) {
            reconnected = true;
            scheduleMicrotask(() => unawaited(p.initializeE2E(userId)));
          }
          return;
        }
        scheduleMicrotask(
          () => p.onKeyBundleUploaded({
            'success': true,
            'identityChanged': false,
          }),
        );
      };
    }

    Iterable<Map<String, dynamic>> plainUploads() => uploads()
        .map((e) => e.$2 as Map<String, dynamic>)
        .where((u) => !u.containsKey('restoreSignature'));

    test('no init runs against the held store; the undo leaves the provider '
        'NOT ready with nothing on disk', () async {
      dropProofAndReconnect();

      final result = await provider.restoreKeptKeys(
        words.join(' '),
        ackWait: const Duration(milliseconds: 300),
      );

      expect(result, KeepKeysResult.failed);
      expect(plainUploads(), isEmpty, reason: 'no proof-less upload');
      expect(provider.isE2EReady, isFalse);
      expect(provider.keepKeysPending, isTrue);
      expect(
        await secure.read(key: 'e2e_${userId}_identity_record_v1'),
        isNull,
      );
    });

    test('after it, "continue without" still mints a real identity', () async {
      dropProofAndReconnect();
      await provider.restoreKeptKeys(
        words.join(' '),
        ackWait: const Duration(milliseconds: 300),
      );

      await provider.continueWithoutWords();

      expect(provider.isE2EReady, isTrue);
      expect(recorded('IDENTITY_GUARD_UNLOCKED_REMINT'), isTrue);
      expect(
        await secure.read(key: 'e2e_${userId}_identity_record_v1'),
        isNotNull,
      );
      expect(plainUploads().single['identityPublicKey'], isNot(copyIdentity));
    });

    test('after it, "retry with words" works', () async {
      dropProofAndReconnect();
      await provider.restoreKeptKeys(
        words.join(' '),
        ackWait: const Duration(milliseconds: 300),
      );
      onUpload = null;

      expect(
        await provider.restoreKeptKeys(words.join(' ')),
        KeepKeysResult.restored,
      );
      expect(provider.isE2EReady, isTrue);
    });

    // N1. Mutation checked (2026-11-29): drop the same `_keepKeysBusy` early
    // return. The P2-2 marker masks it in the tests above (the reconnect
    // init's marker discard wipes the adopt and they still see "nothing
    // uploaded, nothing on disk"); only a restore that then SUCCEEDS shows
    // it: `restored`, but no keys and the screen again.
    test('a reconnect init mid-run, then the restore IS acked: restored, '
        'ready, identity on disk', () async {
      onUpload = (p, upload) {
        if (upload.containsKey('restoreSignature')) {
          // The reconnect's socketReady init, while the answer is on its way.
          scheduleMicrotask(() async {
            await p.initializeE2E(userId);
            scheduleMicrotask(
              () => p.onKeyBundleUploaded({
                'success': true,
                'identityChanged': false,
                'restored': true,
              }),
            );
          });
          return;
        }
        scheduleMicrotask(
          () => p.onKeyBundleUploaded({
            'success': true,
            'identityChanged': false,
          }),
        );
      };

      final result = await provider.restoreKeptKeys(
        words.join(' '),
        ackWait: const Duration(seconds: 2),
      );

      expect(result, KeepKeysResult.restored);
      expect(provider.isE2EReady, isTrue);
      expect(
        await secure.read(key: 'e2e_${userId}_identity_record_v1'),
        isNotNull,
      );
    });
  });

  // P2-2. Mutation checked: drop `markRestoreUnsettled` after the adopt.
  group('P2-2: an adopt is unsettled until the restored ack', () {
    test('a restart between the adopt and the ack discards it and asks '
        'again; nothing is uploaded', () async {
      onUpload = (p, upload) {}; // the answer never comes (the app is killed)
      final run = provider.restoreKeptKeys(
        words.join(' '),
        ackWait: const Duration(seconds: 2),
      );
      while (uploads().isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(
        await secure.read(key: 'e2e_${userId}_identity_record_v1'),
        isNotNull,
        reason: 'the window is real: the identity is on disk',
      );

      sent = [];
      onUpload = null;
      final restarted = await freshInstall();

      expect(restarted.keepKeysPending, isTrue);
      expect(restarted.isE2EReady, isFalse);
      expect(uploads(), isEmpty, reason: 'no plain upload of the identity');
      expect(recorded('LINK_UNSETTLED_ADOPT_DISCARDED'), isTrue);
      expect(
        await secure.read(key: 'e2e_${userId}_identity_record_v1'),
        isNull,
      );
      await run; // the killed process's own timer: ends harmlessly
    });

    test('after the ack a restart loads the identity as its own', () async {
      expect(
        await provider.restoreKeptKeys(words.join(' ')),
        KeepKeysResult.restored,
      );
      sent = [];

      final restarted = await freshInstall();

      expect(restarted.keepKeysPending, isFalse);
      expect(restarted.isE2EReady, isTrue);
      expect(recorded('LINK_UNSETTLED_ADOPT_DISCARDED'), isFalse);
      expect(
        await secure.read(key: 'e2e_${userId}_identity_record_v1'),
        isNotNull,
      );
    });

    test('an undo that cannot prove the wipe keeps the marker: "continue '
        'without" discards the adopt and mints, never uploads it', () async {
      final storage = _ReadAllBreaker();
      final service = EncryptionService()
        ..debugSetDualStorage(DualStorage(storage));
      final p = EncryptionProvider(service: service, backupCodec: codec())
        ..sessionRebuildPeers = () => [5, 6];
      wire(p);
      await p.initializeE2E(userId);
      expect(p.keepKeysPending, isTrue);
      onUpload = (q, upload) {
        storage.failReadAll = true; // the wipe can no longer be listed
        scheduleMicrotask(
          () => q.onKeyBundleUploaded({
            'success': false,
            'error': 'restore_refused',
          }),
        );
      };
      expect(
        await p.restoreKeptKeys(words.join(' ')),
        KeepKeysResult.refused,
      );
      expect(
        await secure.read(key: 'e2e_${userId}_identity_record_v1'),
        isNotNull,
        reason: 'not proven wiped: the adopted identity is still there',
      );
      storage.failReadAll = false;
      onUpload = null;
      sent = [];

      await p.continueWithoutWords();

      expect(recorded('LINK_UNSETTLED_ADOPT_DISCARDED'), isTrue);
      expect(p.isE2EReady, isTrue);
      final stored = jsonDecode(
        (await secure.read(key: 'e2e_${userId}_identity_record_v1'))!,
      ) as Map<String, dynamic>;
      expect(stored['registrationId'], isNot(copyRegistrationId));
      expect(
        uploads().map((e) => (e.$2 as Map)['identityPublicKey']),
        everyElement(isNot(copyIdentity)),
      );
    });
  });

  // N2. Mutation checked: drop the `_holdLink` in `markRestoreUnsettled`.
  // Web, two tabs on ONE storage: the tab that wrote the unsettled marker
  // holds the link lock until it settles or discards, so another tab's init
  // can tell a live adopt from an abandoned one.
  group('N2: the keep-keys adopt holds the link lock', () {
    late _OriginLocks locks;
    final lockName = 'fireplace-e2e-link-$userId';

    Future<EncryptionProvider> tabOver({FlutterSecureStorage? storage}) async {
      final service = EncryptionService(
        linkLockHolder: locks.hold,
        linkLockIfAvailable: locks.ifAvailable,
      );
      if (storage != null) service.debugSetDualStorage(DualStorage(storage));
      final p = EncryptionProvider(service: service, backupCodec: codec())
        ..sessionRebuildPeers = () => [5, 6];
      wire(p);
      await p.initializeE2E(userId);
      return p;
    }

    Future<bool> identityOnDisk() async =>
        await secure.read(key: 'e2e_${userId}_identity_record_v1') != null;

    setUp(() => locks = _OriginLocks());

    test('a second tab that inits while the first waits for its ack is '
        'refused as check-unavailable and deletes nothing; the ack then '
        'settles and frees the lock', () async {
      final tab1 = await tabOver();
      void Function()? answer;
      onUpload = (p, upload) {
        if (upload.containsKey('restoreSignature')) {
          answer = () => p.onKeyBundleUploaded({
            'success': true,
            'identityChanged': false,
            'restored': true,
          });
        }
      };
      final run = tab1.restoreKeptKeys(
        words.join(' '),
        ackWait: const Duration(seconds: 5),
      );
      while (answer == null) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(locks.held, {lockName}, reason: 'held while the adopt is live');

      final tab2 = await tabOver();

      expect(tab2.isE2EReady, isFalse);
      expect(tab2.identityCheckUnavailable, isTrue);
      expect(recorded('LINK_UNSETTLED_HELD_ELSEWHERE'), isTrue);
      expect(recorded('LINK_UNSETTLED_ADOPT_DISCARDED'), isFalse);
      expect(await identityOnDisk(), isTrue, reason: 'tab 1 adopt untouched');

      answer!();
      expect(await run, KeepKeysResult.restored);
      expect(tab1.isE2EReady, isTrue);
      expect(await identityOnDisk(), isTrue);
      expect(locks.held, isEmpty, reason: 'settled: the lock is free');
    });

    test('a refusal (discard) frees the lock', () async {
      final tab1 = await tabOver();
      var heldAtUpload = false;
      onUpload = (p, upload) {
        heldAtUpload = locks.held.contains(lockName);
        scheduleMicrotask(
          () => p.onKeyBundleUploaded({
            'success': false,
            'error': 'restore_refused',
          }),
        );
      };

      expect(
        await tab1.restoreKeptKeys(words.join(' ')),
        KeepKeysResult.refused,
      );

      expect(heldAtUpload, isTrue);
      expect(locks.held, isEmpty);
      expect(await identityOnDisk(), isFalse);
    });

    test('an undo that cannot prove the wipe (the throw) still frees the '
        'lock, and the marker stays', () async {
      final storage = _ReadAllBreaker();
      final tab1 = await tabOver(storage: storage);
      onUpload = (p, upload) {
        storage.failReadAll = true;
        scheduleMicrotask(
          () => p.onKeyBundleUploaded({
            'success': false,
            'error': 'restore_refused',
          }),
        );
      };

      expect(
        await tab1.restoreKeptKeys(words.join(' ')),
        KeepKeysResult.refused,
      );

      expect(locks.held, isEmpty);
      expect(await identityOnDisk(), isTrue, reason: 'not proven wiped');
      expect(
        await secure.read(key: 'e2e_${userId}_link_unsettled_v1'),
        isNotNull,
      );
    });

    test('an exception inside the run frees the lock', () async {
      final tab1 = await tabOver();
      onUpload = (p, upload) => throw StateError('socket gone');

      await expectLater(
        tab1.restoreKeptKeys(words.join(' ')),
        throwsA(isA<StateError>()),
      );

      expect(locks.held, isEmpty);
    });

    test('logout (clearAll) under a waiting run frees the lock', () async {
      final tab1 = await tabOver();
      onUpload = (p, upload) {}; // never answered
      final run = tab1.restoreKeptKeys(
        words.join(' '),
        ackWait: const Duration(milliseconds: 300),
      );
      while (uploads().isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(locks.held, {lockName});

      tab1.clearAll();

      expect(locks.held, isEmpty);
      await run;
      expect(locks.held, isEmpty);
    });
  });

  // R1. Mutation checked: drop `_dropStashedOneTimePreKeyUpload` from the
  // undo. A success ack that arrives after the undo (later than the 45 s
  // wait) used to flush 20 one-time pre-keys whose private halves are gone.
  test('an undo drops the stashed one-time pre-keys: a late ack uploads '
      'none', () async {
    onUpload = (p, upload) {}; // the answer is too late
    final result = await provider.restoreKeptKeys(
      words.join(' '),
      ackWait: const Duration(milliseconds: 200),
    );
    expect(result, KeepKeysResult.failed);

    provider.onKeyBundleUploaded({
      'success': true,
      'identityChanged': false,
      'restored': true,
    });

    expect(events(), isNot(contains('uploadOneTimePreKeys')));
  });

  // Mutation: let the old-server ack be dropped (no `_owedEnrolment`), or
  // enrol from it.
  test("item 13: an OLD server's teardown ack is kept as an OFFER, never "
      'enrolled, never a list publish', () async {
    restoreAck = (_) => {
      'success': true,
      'identityChanged': false,
      'restored': true,
      'deviceId': 3,
      'access_token': 'a',
      'refresh_token': 'r',
      'nextListVersion': 1,
    };

    final result = await provider.restoreKeptKeys(words.join(' '));

    expect(result, KeepKeysResult.restoredOldServer);
    expect(provider.owedEnrolment, (deviceId: 3, version: 1));
    expect(events(), isNot(contains('enrollDeviceAuthority')));
    expect(events(), isNot(contains('updateDeviceList')));
  });

  test('the offer is held for an account known NOT locked, and spent by '
      'nobody but the arming sequence', () {
    provider.onOwnKeyBundleStatus(const {
      'exists': true,
      'linkingEnabled': false,
    });

    expect(provider.holdOwedEnrolmentOffer(4, 2), isTrue);
    expect(provider.owedEnrolment, (deviceId: 4, version: 2));
    provider.markAccountLocked();
    expect(provider.owedEnrolment, isNull);
  });

  test("an ENROLLED account's offer is not held: the §6.2 recovery "
      're-enrols as before', () {
    provider.onOwnKeyBundleStatus(const {
      'exists': true,
      'linkingEnabled': true,
    });
    // The decision is not in hand either (the account is locked).
    provider.finishKeepKeys();

    expect(provider.holdOwedEnrolmentOffer(4, 2), isFalse);
    expect(provider.owedEnrolment, isNull);
  });

  // Mutation: let `lockOfferPending` ignore `keepKeysPending`.
  test('the item-5 lock offer waits while the keep-keys decision is in hand '
      'and follows once it is over', () async {
    await provider.restoreKeptKeys(words.join(' '));
    await pumpEventQueue(times: 50);

    expect(provider.isE2EReady, isTrue, reason: 'precondition');
    expect(provider.ownIdentityConfirmedPublished, isTrue);
    expect(provider.accountLocked, isFalse);
    expect(lockOfferPending(provider), isFalse);

    provider.finishKeepKeys();
    expect(lockOfferPending(provider), isTrue);
  });

  // Mutation: let the guard defer on `exists && linkingEnabled` too.
  test("an ENROLLED account's fresh install still meets the link gate, "
      'never the keep-keys screen', () async {
    final p = EncryptionProvider(
      service: EncryptionService(),
      backupCodec: codec(),
    );
    p.setEmitCallback((event, data) {
      sent.add((event, data));
      if (event == 'checkOwnKeyBundle') {
        scheduleMicrotask(
          () => p.onOwnKeyBundleStatus(const {
            'exists': true,
            'linkingEnabled': true,
            'hasIdentityBackup': true,
            'hasRecoveryPhrase': true,
          }),
        );
      }
    });
    sent = [];

    await p.initializeE2E(userId);

    expect(p.keepKeysPending, isFalse);
    expect(p.needsDeviceLink, isTrue);
    expect(p.identityIncomplete, isTrue);
    expect(uploads(), isEmpty);
  });
}

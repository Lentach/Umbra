import 'dart:async';
import 'dart:convert';

import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/services/device_link/identity_backup.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/recovery_phrase.dart';
import 'package:fireplace/utils/account_lock_arming.dart';
import 'package:fireplace/utils/e2e_persistent_diag.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/passcode_fakes.dart';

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

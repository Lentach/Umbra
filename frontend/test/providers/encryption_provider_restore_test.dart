import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/device_link/identity_backup.dart';
import 'package:fireplace/services/device_list/device_list_canonical.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/utils/e2e_persistent_diag.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/passcode_fakes.dart';

/// The (lxxviii) clause-3 restore state machine, driven over a scripted
/// socket (the emit seam records every event and answers like the server).
///
/// The identity in the backup is REAL: a first EncryptionService mints it,
/// the payload is exported, the mock stores are wiped (the "lost device"),
/// and a second service + provider restore from the sealed blob. The restore
/// proof is verified with real XEdDSA — the exact §6.1 byte layout.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const userId = 9;
  const phrase = 'abandon ability able about above absent '
      'absorb abstract absurd abuse access accident';
  const wrongPhrase = 'zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo zoo wrong';

  IdentityBackupCodec codec() =>
      IdentityBackupCodec(kdf: FakePasscodeKdf(), sealer: FakeContentSealer());

  /// Mints a real identity + DAK for [userId], exports the backup payload,
  /// seals it, then WIPES the stores — the state a restoring install is in.
  Future<SealedIdentityBackup> arrangeSealedBackup({bool withDak = true}) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final original = EncryptionService();
    await original.initialize(
      userId,
      checkServerIdentity: () async =>
          const ServerIdentityGuard(exists: false),
    );
    var payload = await original.exportIdentityForBackup();
    if (withDak) {
      final dakPair = Curve.generateKeyPair();
      payload = IdentityBackupPayload(
        userId: payload.userId,
        identity: payload.identity,
        dak: jsonEncode({
          'userId': userId,
          'dakPub': base64Encode(dakPair.publicKey.serialize()),
          'dakPriv': base64Encode(dakPair.privateKey.serialize()),
          'createdAtMs': 1000,
        }),
      );
    }
    final sealed = await codec().seal(payload, phrase);
    // The lost device: nothing local survives.
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    return sealed;
  }

  /// Provider over a fresh service, `_currentUserId` seeded the way the gate
  /// seeds it (an init pass that could not ask the server).
  Future<EncryptionProvider> buildProvider() async {
    final provider = EncryptionProvider(
      service: EncryptionService(),
      backupCodec: codec(),
    );
    await provider.initializeE2E(userId);
    return provider;
  }

  String oldListCanonicalB64() => base64Encode(
    encodeCanonicalDeviceList(
      const DeviceList(
        userId: userId,
        version: 3,
        devices: [
          DeviceListEntry(deviceId: 1, platform: 'web', addedAtMs: 100),
          DeviceListEntry(deviceId: 2, platform: 'android', addedAtMs: 200),
        ],
      ),
    ),
  );

  // Issue #208 (owner 11-04): a phrase restore starts fresh only for a device
  // the account unlinked; a live secondary that signed out and back in keeps
  // its history. Mutation: drop the `revokedAtMs == null` test.
  test('only a stamped device the served list revoked counts as unlinked',
      () async {
    FlutterSecureStorage.setMockInitialValues({
      'e2e_${userId}_material_device_v1': '2',
    });
    SharedPreferences.setMockInitialValues({});
    // Seeded as the gate seeds it: since Phase 4 step 5 `getDeviceList` is
    // asked for the signed-in account's own id only.
    final provider = await buildProvider();
    Map<String, dynamic>? served;
    provider.setEmitCallback((event, _) {
      if (event != 'getDeviceList') return;
      scheduleMicrotask(
        () => provider.onDeviceList({
          'userId': userId,
          'authorization': served,
        }),
      );
    });
    String list({int? revokedAtMs}) => base64Encode(
      encodeCanonicalDeviceList(
        DeviceList(
          userId: userId,
          version: 3,
          devices: [
            const DeviceListEntry(deviceId: 1, platform: 'web', addedAtMs: 1),
            DeviceListEntry(
              deviceId: 2,
              platform: 'android',
              addedAtMs: 2,
              revokedAtMs: revokedAtMs,
            ),
          ],
        ),
      ),
    );

    served = {'listCanonical': list()};
    expect(await provider.stampedDeviceRevoked(userId), isFalse);
    served = {'listCanonical': list(revokedAtMs: 3)};
    expect(await provider.stampedDeviceRevoked(userId), isTrue);
    served = null;
    expect(
      await provider.stampedDeviceRevoked(userId),
      isTrue,
      reason: 'a never-enrolled account has no live secondary',
    );
  });

  // Issue #208 (owner 11-04): a restore on an install stamped for another
  // device id starts fresh only when the served list names that id revoked,
  // and fails, touching nothing, when the list does not answer. Mutations:
  // pass `freshDeviceLife: restoreMayStartFresh`; drop the `device_list`
  // failure.
  group('a phrase restore on a previous device life', () {
    Future<({EncryptionProvider provider, List<String> log, List<int> fresh})>
    staleRestore({
      required bool listAnswers,
      int? revokedAtMs = 3,
      bool mismatch = false,
      bool rebinds = false,
    }) async {
      final sealed = await arrangeSealedBackup();
      void answerKeyCheck(EncryptionProvider p) =>
          p.setEmitCallback((event, _) {
            if (event == 'checkOwnKeyBundle') {
              p.onOwnKeyBundleStatus({'exists': false});
            }
          });
      if (mismatch) {
        // The drive-3 shape: a previous life minted material as device 2.
        final life1 = EncryptionProvider(service: EncryptionService());
        answerKeyCheck(life1);
        life1.setOwnDeviceId(2);
        await life1.initializeE2E(userId);
        await pumpEventQueue(times: 200);
      } else {
        FlutterSecureStorage.setMockInitialValues({
          'e2e_${userId}_material_device_v1': '2',
        });
      }
      final provider = EncryptionProvider(
        service: EncryptionService(),
        backupCodec: codec(),
      )..storedSessionDeviceId = (() async => 7);
      if (mismatch) {
        answerKeyCheck(provider);
        provider.setOwnDeviceId(7);
      }
      await provider.initializeE2E(userId);
      await provider.checkPreviousDeviceLife(userId);
      if (mismatch) {
        await pumpEventQueue(times: 200);
        expect(provider.deviceMaterialMismatch, isTrue, reason: 'precondition');
      }
      final log = <String>[];
      final fresh = <int>[];
      provider.onFreshDeviceLife = () async => fresh.add(1);
      final served = base64Encode(
        encodeCanonicalDeviceList(
          DeviceList(
            userId: userId,
            version: 3,
            devices: [
              const DeviceListEntry(deviceId: 1, platform: 'web', addedAtMs: 1),
              DeviceListEntry(
                deviceId: 2,
                platform: 'web',
                addedAtMs: 2,
                revokedAtMs: revokedAtMs,
              ),
            ],
          ),
        ),
      );
      provider.setEmitCallback((event, data) {
        log.add(event);
        switch (event) {
          case 'getIdentityBackup':
            scheduleMicrotask(() => provider.onIdentityBackup({
                  'exists': true,
                  'blob': sealed.blob,
                  'salt': sealed.salt,
                  'iterations': sealed.iterations,
                  'version': sealed.version,
                }));
          case 'getDeviceList':
            scheduleMicrotask(
              listAnswers
                  ? () => provider.onDeviceList({
                        'userId': userId,
                        'authorization': {'listCanonical': served},
                      })
                  // The socket drops: every pending fetch fails at once.
                  : provider.onDisconnect,
            );
          case 'getRegistrationLockNonce':
            scheduleMicrotask(() => provider
                .onRegistrationLockNonce({'nonce': base64Encode([1, 2, 3])}));
          case 'uploadKeyBundle':
            scheduleMicrotask(() {
              if (!rebinds) {
                provider.onKeyBundleUploaded(
                    {'success': false, 'error': 'restore_refused'});
                return;
              }
              // The ConnectionProvider contract: adopt + reconnect FIRST.
              log.add('RECONNECTED');
              provider.onKeyBundleUploaded({
                'success': true,
                'identityChanged': false,
                'restored': true,
                'deviceId': 8,
                'nextListVersion': 4,
              });
            });
          case 'updateDeviceList':
            scheduleMicrotask(() => provider
                .onDeviceListUpdated({'success': true, 'listVersion': 4}));
        }
      });
      expect(provider.restoreMayStartFresh, isTrue, reason: 'precondition');
      await provider.restoreFromPhrase(phrase);
      return (provider: provider, log: log, fresh: fresh);
    }

    test('starts fresh when the list names the stamped device revoked',
        () async {
      final r = await staleRestore(listAnswers: true);
      expect(r.fresh, [1]);
      expect(r.log, contains('uploadKeyBundle'));
    });

    test('keeps its history when the list names the stamped device live',
        () async {
      final r = await staleRestore(listAnswers: true, revokedAtMs: null);
      expect(r.fresh, isEmpty);
      expect(r.log, contains('uploadKeyBundle'));
    });

    test('fails before adopting anything when the list does not answer',
        () async {
      final r = await staleRestore(listAnswers: false);
      expect(r.provider.restoreStage, IdentityRestoreStage.failed);
      expect(r.provider.restoreFailure, IdentityRestoreFailure.failed);
      expect(r.fresh, isEmpty);
      expect(r.log, isNot(contains('uploadKeyBundle')));
    });

    // Issue #208 drive 3: the (lxiv) mismatch flag outlived the rebind (the
    // restore's reconnect is a reconnect, so `onConnect` keeps it) and the
    // restore ack dropped the stashed one-time pre-keys; a kept-history
    // restore then had none at all. Mutation: drop the clear in
    // `_restoreObserveUploadAck`.
    for (final (shape, revokedAtMs) in [('fresh', 3), ('kept', null)]) {
      test('a mismatch-flagged $shape restore uploads its OTPs once, '
          'after the rebind', () async {
        final r = await staleRestore(
          listAnswers: true,
          revokedAtMs: revokedAtMs,
          mismatch: true,
          rebinds: true,
        );
        expect(r.provider.restoreStage, IdentityRestoreStage.done);
        expect(r.fresh, revokedAtMs == null ? isEmpty : [1]);
        final uploads = r.log.where((e) => e == 'uploadOneTimePreKeys');
        expect(uploads, hasLength(1));
        expect(
          r.log.indexOf('RECONNECTED'),
          lessThan(r.log.indexOf('uploadOneTimePreKeys')),
          reason: 'OTPs must ride the rebound device id',
        );
        expect(r.provider.deviceMaterialMismatch, isFalse);
      });
    }
  });

  test('happy path: nonce → proof upload → rebind → OTPs → list → rebuilds',
      () async {
    final sealed = await arrangeSealedBackup();
    final provider = await buildProvider();
    final nonce = base64Encode(List<int>.generate(24, (i) => i));

    final log = <String>[];
    final payloads = <String, dynamic>{};
    provider.sessionRebuildPeers = () => [11, 22];
    provider.setEmitCallback((event, data) {
      log.add(event);
      payloads[event] = data;
      switch (event) {
        case 'getIdentityBackup':
          scheduleMicrotask(() => provider.onIdentityBackup({
                'exists': true,
                'blob': sealed.blob,
                'salt': sealed.salt,
                'iterations': sealed.iterations,
                'version': sealed.version,
              }));
        case 'getRegistrationLockNonce':
          scheduleMicrotask(
            () => provider.onRegistrationLockNonce({'nonce': nonce}),
          );
        case 'uploadKeyBundle':
          // The ConnectionProvider contract: adopt + reconnect FIRST, only
          // then deliver the ack (which flushes the OTP stash).
          scheduleMicrotask(() {
            log.add('RECONNECTED');
            provider.onKeyBundleUploaded({
              'success': true,
              'identityChanged': false,
              'restored': true,
              'deviceId': 7,
              'access_token': 'a',
              'refresh_token': 'r',
              'nextListVersion': 4,
            });
          });
        case 'getDeviceList':
          scheduleMicrotask(() => provider.onDeviceList({
                'userId': userId,
                'authorization': {'listCanonical': oldListCanonicalB64()},
              }));
        case 'updateDeviceList':
          scheduleMicrotask(() => provider
              .onDeviceListUpdated({'success': true, 'listVersion': 4}));
      }
    });

    await provider.restoreFromPhrase(phrase);

    expect(provider.restoreStage, IdentityRestoreStage.done);
    expect(provider.restoreFailure, isNull);

    // Order: every stage's wire step in the spec's sequence, and the OTP
    // upload strictly AFTER the reconnect.
    int at(String e) => log.indexOf(e);
    expect(at('getIdentityBackup'), lessThan(at('getRegistrationLockNonce')));
    expect(at('getRegistrationLockNonce'), lessThan(at('uploadKeyBundle')));
    expect(at('uploadKeyBundle'), lessThan(at('RECONNECTED')));
    expect(
      at('RECONNECTED'),
      lessThan(at('uploadOneTimePreKeys')),
      reason: 'OTPs must ride the rebound device id, never the revoked one',
    );
    expect(at('uploadOneTimePreKeys'), lessThan(at('updateDeviceList')));
    expect(at('getDeviceList'), lessThan(at('updateDeviceList')));
    expect(at('updateDeviceList'), lessThan(at('requestSessionRebuild')));
    expect(
      log.where((e) => e == 'requestSessionRebuild'),
      hasLength(2),
      reason: 'one rebuild request per conversation peer',
    );

    // The upload carries the restore proof: real XEdDSA over
    // identityPublicKey ‖ userId ‖ nonce by the RESTORED (unchanged) key.
    final upload = payloads['uploadKeyBundle'] as Map<String, dynamic>;
    expect(upload['nonce'], nonce);
    final identityB64 = upload['identityPublicKey'] as String;
    final identityBytes = base64Decode(identityB64);
    final ok = Curve.verifySignature(
      Curve.decodePoint(Uint8List.fromList(identityBytes), 0),
      Uint8List.fromList([
        ...identityBytes,
        ...utf8.encode('$userId'),
        ...base64Decode(nonce),
      ]),
      Uint8List.fromList(
        base64Decode(upload['restoreSignature'] as String),
      ),
    );
    expect(ok, isTrue, reason: 'F7: the proof must verify under the §6.1 layout');

    // The new list: server-named version, every OLD device tombstoned, the
    // rebound device present and live.
    final signed = payloads['updateDeviceList'] as Map<String, dynamic>;
    final list = parseCanonicalDeviceList(
      base64Decode(signed['listCanonical'] as String),
    );
    expect(list.version, 4);
    expect(list.userId, userId);
    final byId = {for (final d in list.devices) d.deviceId: d};
    expect(byId.keys, containsAll([1, 2, 7]));
    expect(byId[1]!.revokedAtMs, isNotNull);
    expect(byId[2]!.revokedAtMs, isNotNull);
    expect(byId[7]!.revokedAtMs, isNull);
  });

  /// A restore over a scripted socket whose `uploadKeyBundle` answers with
  /// [acks], in order; returns the provider and the events it emitted.
  Future<(EncryptionProvider, List<String>)> restoreWithAck(
    List<Map<String, dynamic>> acks,
  ) async {
    final sealed = await arrangeSealedBackup();
    final provider = await buildProvider();
    addTearDown(provider.dispose);
    final nonce = base64Encode(List<int>.generate(24, (i) => i));
    final log = <String>[];
    provider.setEmitCallback((event, data) {
      log.add(event);
      switch (event) {
        case 'getIdentityBackup':
          scheduleMicrotask(() => provider.onIdentityBackup({
                'exists': true,
                'blob': sealed.blob,
                'salt': sealed.salt,
                'iterations': sealed.iterations,
                'version': sealed.version,
              }));
        case 'getRegistrationLockNonce':
          scheduleMicrotask(
            () => provider.onRegistrationLockNonce({'nonce': nonce}),
          );
        case 'uploadKeyBundle':
          scheduleMicrotask(() => acks.forEach(provider.onKeyBundleUploaded));
        case 'getDeviceList':
          scheduleMicrotask(() => provider.onDeviceList({
                'userId': userId,
                'authorization': {'listCanonical': oldListCanonicalB64()},
              }));
        case 'updateDeviceList':
          scheduleMicrotask(() => provider
              .onDeviceListUpdated({'success': true, 'listVersion': 4}));
      }
    });
    await provider.restoreFromPhrase(phrase);
    return (provider, log);
  }

  Map<String, dynamic> restoredAck({Object? deviceId = 7, Object? version = 4}) =>
      {
        'success': true,
        'identityChanged': false,
        'restored': true,
        'deviceId': deviceId,
        'access_token': 'a',
        'refresh_token': 'r',
        'nextListVersion': version,
      };

  // A2-ENC-B-02 / A2-ENC-C-4: the server names the version the restored list
  // is signed at; a number near the integer ceiling (or none, or no device id)
  // would freeze the account's list, so the restore fails before signing
  // anything. Mutations: delete the check, or raise its ceiling.
  for (final (shape, ack) in [
    ('a version past the ceiling', restoredAck(version: 1000001)),
    ('a version near the integer limit', restoredAck(version: 2147483000)),
    ('version zero', restoredAck(version: 0)),
    ('no version', restoredAck(version: null)),
    ('no device id', restoredAck(deviceId: null)),
  ]) {
    test('an implausible restore roster ($shape) fails the restore and '
        'signs no list', () async {
      await E2ePersistentDiag.clear();
      final (provider, log) = await restoreWithAck([ack]);
      await pumpEventQueue();

      expect(provider.restoreStage, IdentityRestoreStage.failed);
      expect(log, isNot(contains('updateDeviceList')));
      expect(
        E2ePersistentDiag.entries,
        anyElement(contains('implausible restore roster')),
      );
    });
  }

  test('a restore roster at the ceiling itself (version 1000000) is signed',
      () async {
    final (provider, log) = await restoreWithAck([
      restoredAck(version: 1000000),
    ]);

    expect(provider.restoreStage, IdentityRestoreStage.done);
    expect(log, contains('updateDeviceList'));
  });

  // A2-ENC-B-03: the reconnect init can race a plain same-identity re-upload
  // ack in while the restore waits; it is not the restore's answer.
  // Mutation: delete the `restored != true` filter in
  // `_restoreObserveUploadAck`, and the restore fails with `upload:null`.
  test('a plain re-upload ack arriving during the restore wait is ignored, '
      'and the restore still reaches done', () async {
    final (provider, log) = await restoreWithAck([
      {'success': true, 'identityChanged': false},
      restoredAck(),
    ]);

    expect(provider.restoreStage, IdentityRestoreStage.done);
    expect(provider.restoreFailure, isNull);
    expect(log, contains('updateDeviceList'));
  });

  test('F10: a wrong phrase emits NO nonce request and NO upload', () async {
    final sealed = await arrangeSealedBackup();
    final provider = await buildProvider();

    final log = <String>[];
    provider.setEmitCallback((event, data) {
      log.add(event);
      if (event == 'getIdentityBackup') {
        scheduleMicrotask(() => provider.onIdentityBackup({
              'exists': true,
              'blob': sealed.blob,
              'salt': sealed.salt,
              'iterations': sealed.iterations,
              'version': sealed.version,
            }));
      }
    });

    await provider.restoreFromPhrase(wrongPhrase);

    expect(provider.restoreStage, IdentityRestoreStage.failed);
    expect(provider.restoreFailure, IdentityRestoreFailure.wrongPhrase);
    expect(log, isNot(contains('getRegistrationLockNonce')));
    expect(log, isNot(contains('uploadKeyBundle')));
  });

  test('exists:false without an error rider is noBackup', () async {
    await arrangeSealedBackup();
    final provider = await buildProvider();
    provider.setEmitCallback((event, data) {
      if (event == 'getIdentityBackup') {
        scheduleMicrotask(() => provider.onIdentityBackup({'exists': false}));
      }
    });
    await provider.restoreFromPhrase(phrase);
    expect(provider.restoreFailure, IdentityRestoreFailure.noBackup);
  });

  test('exists:false with the fail-closed error rider is failed, not noBackup',
      () async {
    await arrangeSealedBackup();
    final provider = await buildProvider();
    provider.setEmitCallback((event, data) {
      if (event == 'getIdentityBackup') {
        scheduleMicrotask(() => provider.onIdentityBackup(
            {'exists': false, 'error': 'backup_failed'}));
      }
    });
    await provider.restoreFromPhrase(phrase);
    expect(provider.restoreFailure, IdentityRestoreFailure.failed);
  });

  test('a restore_refused ack fails as refused, no list mutation', () async {
    final sealed = await arrangeSealedBackup();
    final provider = await buildProvider();
    final log = <String>[];
    provider.setEmitCallback((event, data) {
      log.add(event);
      switch (event) {
        case 'getIdentityBackup':
          scheduleMicrotask(() => provider.onIdentityBackup({
                'exists': true,
                'blob': sealed.blob,
                'salt': sealed.salt,
                'iterations': sealed.iterations,
                'version': sealed.version,
              }));
        case 'getRegistrationLockNonce':
          scheduleMicrotask(() => provider
              .onRegistrationLockNonce({'nonce': base64Encode([1, 2, 3])}));
        case 'uploadKeyBundle':
          scheduleMicrotask(() => provider.onKeyBundleUploaded(
              {'success': false, 'error': 'restore_refused'}));
      }
    });
    await provider.restoreFromPhrase(phrase);
    expect(provider.restoreStage, IdentityRestoreStage.failed);
    expect(provider.restoreFailure, IdentityRestoreFailure.refused);
    expect(log, isNot(contains('updateDeviceList')));
    expect(log, isNot(contains('requestSessionRebuild')));
  });

  // Plan B7: a backup written before it (PBKDF2, and a server that sends no
  // `version`) must still open — the version defaults to 1, not to 2.
  test('a pre-B7 backup (v1 blob, no version field) still restores', () async {
    final sealed = await arrangeSealedBackup();
    final payload = await codec().unseal(
      blob: sealed.blob,
      salt: sealed.salt,
      iterations: sealed.iterations,
      version: sealed.version,
      phrase: phrase,
    );
    final salt = Uint8List.fromList(List<int>.generate(16, (i) => i + 3));
    final key = await FakePasscodeKdf().derive(
      passcode: phrase,
      salt: salt,
      iterations: kIdentityBackupKdfIterations,
    );
    final v1Blob = await FakeContentSealer().seal(
      key,
      utf8.encode(jsonEncode(payload.toJson())),
    );
    final provider = await buildProvider();
    final log = <String>[];
    provider.setEmitCallback((event, data) {
      log.add(event);
      switch (event) {
        case 'getIdentityBackup':
          scheduleMicrotask(() => provider.onIdentityBackup({
                'exists': true,
                'blob': base64Encode(v1Blob!),
                'salt': base64Encode(salt),
                'iterations': kIdentityBackupKdfIterations,
              }));
        case 'getRegistrationLockNonce':
          scheduleMicrotask(() => provider
              .onRegistrationLockNonce({'nonce': base64Encode([1, 2, 3])}));
        case 'uploadKeyBundle':
          scheduleMicrotask(() => provider.onKeyBundleUploaded(
              {'success': false, 'error': 'restore_refused'}));
      }
    });

    await provider.restoreFromPhrase(phrase);

    // It got past the unseal to the upload (which this test then refuses).
    expect(log, contains('uploadKeyBundle'));
    expect(provider.restoreFailure, IdentityRestoreFailure.refused);
  });

  test('recoveryKeyLegacy parses only an explicit bool, clears on a new key '
      'and on account switch (plan B7)', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final provider = EncryptionProvider(
      service: EncryptionService(),
      backupCodec: codec(),
    );
    expect(provider.recoveryKeyLegacy, isNull);
    provider.onOwnKeyBundleStatus({'exists': true});
    expect(provider.recoveryKeyLegacy, isNull,
        reason: 'an older server must read as UNKNOWN: nothing is asked');
    provider.onOwnKeyBundleStatus({'exists': true, 'recoveryKeyLegacy': true});
    expect(provider.recoveryKeyLegacy, isTrue);
    provider.onRecoveryKeySet(const {'success': false});
    expect(provider.recoveryKeyLegacy, isTrue,
        reason: 'a refused enrolment replaced nothing');
    provider.onRecoveryKeySet(const {'success': true});
    expect(provider.recoveryKeyLegacy, isFalse);
    provider.onOwnKeyBundleStatus({'exists': true, 'recoveryKeyLegacy': true});
    expect(provider.recoveryKeyLegacy, isTrue);
    provider.clearAll();
    expect(provider.recoveryKeyLegacy, isNull);
  });

  test('hasIdentityBackup parses only an explicit bool', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final provider = EncryptionProvider(
      service: EncryptionService(),
      backupCodec: codec(),
    );
    expect(provider.hasIdentityBackup, isNull);
    provider.onOwnKeyBundleStatus({'exists': true});
    expect(provider.hasIdentityBackup, isNull,
        reason: 'an older server must read as UNKNOWN, never false');
    provider.onOwnKeyBundleStatus({'exists': true, 'hasIdentityBackup': false});
    expect(provider.hasIdentityBackup, isFalse);
    provider.onOwnKeyBundleStatus({'exists': true, 'hasIdentityBackup': true});
    expect(provider.hasIdentityBackup, isTrue);
    provider.onOwnKeyBundleStatus({'exists': true});
    expect(provider.hasIdentityBackup, isTrue,
        reason: 'absence must not erase a known answer');
  });

  test('(lxxxiii) clause 4: hasRecoveryPhrase is its own explicit bool, both '
      'flags flip on a saved phrase, and both reset on account switch', () async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final provider = EncryptionProvider(
      service: EncryptionService(),
      backupCodec: codec(),
    );
    expect(provider.hasRecoveryPhrase, isNull);
    // goonboy's shape: a verifier-only phrase, no blob.
    provider.onOwnKeyBundleStatus({
      'exists': true,
      'hasRecoveryPhrase': true,
      'hasIdentityBackup': false,
    });
    expect(provider.hasRecoveryPhrase, isTrue);
    expect(provider.hasIdentityBackup, isFalse);
    // A 0.2.33 server sends no `hasRecoveryPhrase`: UNKNOWN, not false.
    provider.onOwnKeyBundleStatus({'exists': true, 'hasIdentityBackup': false});
    expect(provider.hasRecoveryPhrase, isTrue,
        reason: 'absence must not erase a known answer');

    provider.onOwnKeyBundleStatus({
      'exists': true,
      'hasRecoveryPhrase': false,
      'hasIdentityBackup': false,
    });
    provider.onRecoveryKeySet(const {'success': true});
    expect(provider.hasRecoveryPhrase, isTrue);
    expect(provider.hasIdentityBackup, isTrue);

    // A process singleton reused across logins: user A's answer must not
    // put the Chats line over user B's list until B's first status.
    provider.clearAll();
    expect(provider.hasRecoveryPhrase, isNull);
    expect(provider.hasIdentityBackup, isNull);
  });

  // The failure a code review caught, and the reason it was severe: the gate
  // that HOSTS this machine's progress and errors is mounted on
  // `needsDeviceLink`. Clearing `identityIncomplete` at adopt showed the shell
  // the instant the identity landed, so a failure in any later stage died on
  // an unmounted widget — invisible — while the freshly minted prekeys were
  // never published and peers kept fetching the stale server bundle.
  test('a failure AFTER adopt keeps the gate up, and the restore retries',
      () async {
    final sealed = await arrangeSealedBackup();
    final nonce = base64Encode(List<int>.generate(24, (i) => i));
    var failUpload = true;
    final log = <String>[];
    // Start from the REAL gated state, not the harness's deferred-init one:
    // no local identity + a server that says a bundle exists is what makes
    // the service refuse to mint, sets `identityIncomplete`, and mounts the
    // gate this machine's UI lives on. Asserting on a diag marker instead
    // would pin the marker, not the behaviour — a mutant that re-added the
    // early clear survived exactly that weaker assertion.
    final provider = EncryptionProvider(
      service: EncryptionService(),
      backupCodec: codec(),
    );
    addTearDown(provider.dispose);

    provider.setEmitCallback((event, data) {
      log.add(event);
      switch (event) {
        case 'checkOwnKeyBundle':
          scheduleMicrotask(() => provider.onOwnKeyBundleStatus(
              {'exists': true, 'linkingEnabled': true}));
        case 'getIdentityBackup':
          scheduleMicrotask(() => provider.onIdentityBackup({
                'exists': true,
                'blob': sealed.blob,
                'salt': sealed.salt,
                'iterations': sealed.iterations,
                'version': sealed.version,
              }));
        case 'getRegistrationLockNonce':
          scheduleMicrotask(
            () => provider.onRegistrationLockNonce({'nonce': nonce}),
          );
        case 'uploadKeyBundle':
          scheduleMicrotask(() {
            if (failUpload) {
              // A refusal stands in for every post-adopt way this can die:
              // the nonce wait, the 45 s ack timeout, the roster re-sign.
              provider.onKeyBundleUploaded(
                  {'success': false, 'error': 'restore_refused'});
            } else {
              provider.onKeyBundleUploaded({
                'success': true,
                'identityChanged': false,
                'restored': true,
                'deviceId': 7,
                'access_token': 'a',
                'refresh_token': 'r',
                'nextListVersion': 4,
              });
            }
          });
        case 'getDeviceList':
          scheduleMicrotask(() => provider.onDeviceList({
                'userId': userId,
                'authorization': {'listCanonical': oldListCanonicalB64()},
              }));
        case 'updateDeviceList':
          scheduleMicrotask(() => provider
              .onDeviceListUpdated({'success': true, 'listVersion': 4}));
      }
    });

    await provider.initializeE2E(userId);
    expect(
      provider.needsDeviceLink,
      isTrue,
      reason: 'precondition: this is the gated, keyless install',
    );

    await provider.restoreFromPhrase(phrase);
    expect(provider.restoreStage, IdentityRestoreStage.failed);
    expect(
      provider.needsDeviceLink,
      isTrue,
      reason: 'a half-done restore must not drop the gate that shows it',
    );

    // The retry re-adopts the SAME identity this device now holds. Refusing
    // that was what made the stuck state permanent.
    failUpload = false;
    await provider.restoreFromPhrase(phrase);

    expect(provider.restoreStage, IdentityRestoreStage.done);
    expect(provider.restoreFailure, isNull);
    expect(
      provider.needsDeviceLink,
      isFalse,
      reason: 'only a finished restore may drop the gate',
    );
    expect(log.where((e) => e == 'uploadKeyBundle'), hasLength(2));
  });

  // The case the FIRST version of the clause-6 fix still got wrong. Stages
  // after the rebind (`listing`, the session rebuilds) run once the reconnect
  // has re-run E2E init, and the init success path clears `identityIncomplete`
  // (:1384) behind the machine's back — so that flag alone cannot be what
  // holds the gate. This drives the predicate directly: a provider whose init
  // SUCCEEDED (so `identityIncomplete` is false) must still be gated while an
  // ADOPTED restore sits unfinished.
  test('an adopted, unfinished restore holds the gate even when init cleared '
      'the flag', () async {
    final sealed = await arrangeSealedBackup();
    final provider = await buildProvider();
    expect(
      provider.needsDeviceLink,
      isFalse,
      reason: 'precondition: nothing else is holding the gate',
    );

    provider.setEmitCallback((event, data) {
      switch (event) {
        case 'getIdentityBackup':
          scheduleMicrotask(() => provider.onIdentityBackup({
                'exists': true,
                'blob': sealed.blob,
                'salt': sealed.salt,
                'iterations': sealed.iterations,
                'version': sealed.version,
              }));
        case 'getRegistrationLockNonce':
          scheduleMicrotask(() => provider.onRegistrationLockNonce(
              {'nonce': base64Encode(List<int>.filled(24, 1))}));
        case 'uploadKeyBundle':
          // Adopted, then refused: the identity is held locally with
          // prekeys the server never saw.
          scheduleMicrotask(() => provider.onKeyBundleUploaded(
              {'success': false, 'error': 'restore_refused'}));
      }
    });
    await provider.restoreFromPhrase(phrase);

    expect(provider.restoreStage, IdentityRestoreStage.failed);
    expect(
      provider.needsDeviceLink,
      isTrue,
      reason: 'an adopted restore is itself a reason to keep the gate — the '
          'user has to see the failure and retry it',
    );
  });

  // (lxxx) clause 7: the hold above must NOT apply before anything was
  // adopted. A wrong phrase leaves the install exactly as it was; if the user
  // then takes another door (QR link, 72 h reset) the post-rebind init clears
  // `identityIncomplete` and the gate has to drop — a `failed` stage that
  // nobody ever resets would otherwise gate the install for the life of the
  // process, with nothing left to retry.
  test('a restore that failed BEFORE adopt does not hold the gate', () async {
    final sealed = await arrangeSealedBackup();
    final provider = await buildProvider();
    provider.setEmitCallback((event, data) {
      if (event == 'getIdentityBackup') {
        scheduleMicrotask(() => provider.onIdentityBackup({
              'exists': true,
              'blob': sealed.blob,
              'salt': sealed.salt,
              'iterations': sealed.iterations,
              'version': sealed.version,
            }));
      }
    });

    await provider.restoreFromPhrase(wrongPhrase);
    expect(provider.restoreStage, IdentityRestoreStage.failed);
    expect(provider.restoreFailure, IdentityRestoreFailure.wrongPhrase);
    expect(
      provider.needsDeviceLink,
      isFalse,
      reason: 'nothing was adopted, so nothing is half-done: the gate is '
          'held only by whatever brought the user to it',
    );
  });

  // (lxxx) clause 7: the machine belongs to the account. The provider is a
  // process singleton reused across logins, so user A's failed restore must
  // not gate user B — `clearAll()` is the logout / account-switch teardown.
  test('clearAll returns a failed, adopted restore to idle', () async {
    final sealed = await arrangeSealedBackup();
    final provider = await buildProvider();
    provider.setEmitCallback((event, data) {
      switch (event) {
        case 'getIdentityBackup':
          scheduleMicrotask(() => provider.onIdentityBackup({
                'exists': true,
                'blob': sealed.blob,
                'salt': sealed.salt,
                'iterations': sealed.iterations,
                'version': sealed.version,
              }));
        case 'getRegistrationLockNonce':
          scheduleMicrotask(() => provider.onRegistrationLockNonce(
              {'nonce': base64Encode(List<int>.filled(24, 1))}));
        case 'uploadKeyBundle':
          scheduleMicrotask(() => provider.onKeyBundleUploaded(
              {'success': false, 'error': 'restore_refused'}));
      }
    });
    await provider.restoreFromPhrase(phrase);
    expect(provider.needsDeviceLink, isTrue, reason: 'precondition');

    provider.clearAll();

    expect(provider.restoreStage, IdentityRestoreStage.idle);
    expect(provider.restoreFailure, isNull);
    expect(
      provider.needsDeviceLink,
      isFalse,
      reason: 'the next account must not inherit a gate it cannot clear',
    );
  });

  // A phone that is closed, cut off or reconnected in the middle of a restore.
  // Until the server has taken the signed list the restore is not this
  // phone's, and the next start has to show the words again; from then on it
  // is, and the next start opens the app.
  group('a restore cut off in the middle', () {
    /// What lies on the phone now, which is all a killed app leaves behind.
    Future<Map<String, String>> onDisk() async => {
      // A copy: the mock hands out the map it goes on writing to.
      ...await const FlutterSecureStorage().readAll(),
    };

    /// A provider over the server the restore talks to. [at] runs before an
    /// event is answered. The plain re-upload of a start is answered as the
    /// server does: success, and no word of a restore.
    EncryptionProvider onPhone({
      SealedIdentityBackup? sealed,
      List<String>? log,
      Future<void> Function(String event)? at,
      Map<String, dynamic> Function()? restoreAnswer,
      bool Function()? bundleExists,
    }) {
      final provider = EncryptionProvider(
        service: EncryptionService(),
        backupCodec: codec(),
      )..sessionRebuildPeers = () => [11];
      provider.setEmitCallback((event, data) {
        log?.add(event);
        unawaited(() async {
          await at?.call(event);
          switch (event) {
            case 'checkOwnKeyBundle':
              provider.onOwnKeyBundleStatus(
                {
                  'exists': bundleExists?.call() ?? true,
                  'linkingEnabled': true,
                },
              );
            case 'getIdentityBackup' when sealed != null:
              provider.onIdentityBackup({
                'exists': true,
                'blob': sealed.blob,
                'salt': sealed.salt,
                'iterations': sealed.iterations,
                'version': sealed.version,
              });
            case 'getRegistrationLockNonce':
              provider.onRegistrationLockNonce({
                'nonce': base64Encode([1, 2, 3]),
              });
            case 'uploadKeyBundle':
              final restores = (data as Map).containsKey('restoreSignature');
              provider.onKeyBundleUploaded(
                restores
                    ? restoreAnswer?.call() ?? restoredAck()
                    : {'success': true, 'identityChanged': false},
              );
            case 'getDeviceList':
              provider.onDeviceList({
                'userId': userId,
                'authorization': {'listCanonical': oldListCanonicalB64()},
              });
            case 'updateDeviceList':
              provider.onDeviceListUpdated({'success': true, 'listVersion': 4});
          }
        }());
      });
      return provider;
    }

    /// The phone at the page with the words, no keys on it.
    Future<EncryptionProvider> atTheWords(EncryptionProvider provider) async {
      await provider.initializeE2E(userId);
      expect(provider.needsDeviceLink, isTrue, reason: 'precondition');
      return provider;
    }

    /// Runs a whole restore and gives back what lay on the phone when [event]
    /// went out for the first time.
    Future<Map<String, String>> killedAt(
      String event,
      SealedIdentityBackup sealed,
    ) async {
      Map<String, String>? disk;
      final provider = await atTheWords(
        onPhone(
          sealed: sealed,
          at: (e) async => disk = e == event ? disk ?? await onDisk() : disk,
        ),
      );
      await provider.restoreFromPhrase(phrase);
      await pumpEventQueue(times: 200);
      expect(provider.restoreStage, IdentityRestoreStage.done);
      return disk!;
    }

    for (final (moment, event) in [
      ('before the server heard of it', 'uploadKeyBundle'),
      ('after its answer, before the signed list', 'updateDeviceList'),
    ]) {
      test('killed $moment: the next start shows the words, and they finish it',
          () async {
        final sealed = await arrangeSealedBackup();
        final disk = await killedAt(event, sealed);

        FlutterSecureStorage.setMockInitialValues(disk);
        final log = <String>[];
        final again = onPhone(sealed: sealed, log: log);
        await again.initializeE2E(userId);

        expect(again.needsDeviceLink, isTrue);
        expect(again.isE2EReady, isFalse);
        expect(await EncryptionService().holdsNoIdentity(userId), isTrue);
        expect(log, isNot(contains('uploadKeyBundle')));

        await again.restoreFromPhrase(phrase);
        await pumpEventQueue(times: 200);

        expect(again.restoreStage, IdentityRestoreStage.done);
        expect(again.needsDeviceLink, isFalse);
        expect(again.isE2EReady, isTrue);
      });
    }

    test('killed while the friends are asked: the restore is kept', () async {
      final sealed = await arrangeSealedBackup();
      final disk = await killedAt('requestSessionRebuild', sealed);

      FlutterSecureStorage.setMockInitialValues(disk);
      final again = onPhone();
      await again.initializeE2E(userId);

      expect(again.needsDeviceLink, isFalse);
      expect(again.isE2EReady, isTrue);
    });

    for (final (moment, stage) in [
      ('while the keys are taken over', IdentityRestoreStage.adopting),
      ('while the server answers', IdentityRestoreStage.rebinding),
    ]) {
      test('a reconnect $moment neither starts the phone nor undoes the '
          'restore; what it skipped runs once at the end', () async {
        final sealed = await arrangeSealedBackup();
        final log = <String>[];
        final provider = await atTheWords(onPhone(sealed: sealed, log: log));
        provider.onE2EReady = () => log.add('READY');
        var reconnected = false;
        provider.addListener(() {
          if (provider.restoreStage != stage || reconnected) return;
          reconnected = true;
          provider.onConnect(true);
          unawaited(provider.initializeE2E(userId));
        });

        await provider.restoreFromPhrase(phrase);
        await pumpEventQueue(times: 200);

        expect(reconnected, isTrue, reason: 'precondition');
        expect(provider.restoreStage, IdentityRestoreStage.done);
        expect(provider.isE2EReady, isTrue);
        expect(await EncryptionService().holdsNoIdentity(userId), isFalse);
        expect(log.where((e) => e == 'READY'), hasLength(1));
        expect(
          log.indexOf('READY'),
          greaterThan(log.indexOf('updateDeviceList')),
        );
        // The restore's own upload, and the start's: its answer sends the
        // one-time keys again, for the first batch may have met a socket that
        // was not signed in yet.
        expect(log.where((e) => e == 'uploadKeyBundle'), hasLength(2));
        expect(
          log.lastIndexOf('uploadOneTimePreKeys'),
          greaterThan(log.lastIndexOf('uploadKeyBundle')),
        );
      });
    }

    test('a reconnect after a failed restore publishes nothing; trying again '
        'finishes it', () async {
      final sealed = await arrangeSealedBackup();
      final log = <String>[];
      var refuse = true;
      final provider = onPhone(
        sealed: sealed,
        log: log,
        restoreAnswer: () => refuse
            ? {'success': false, 'error': 'server_error'}
            : restoredAck(),
      )..onE2EReady = () => log.add('READY');
      await atTheWords(provider);
      await provider.restoreFromPhrase(phrase);
      expect(provider.restoreStage, IdentityRestoreStage.failed);
      log.clear();

      provider.onConnect(true);
      await provider.initializeE2E(userId);
      await pumpEventQueue(times: 200);

      expect(log, isEmpty);
      expect(provider.isE2EReady, isFalse);
      expect(provider.needsDeviceLink, isTrue);

      refuse = false;
      await provider.restoreFromPhrase(phrase);
      await pumpEventQueue(times: 200);

      expect(provider.restoreStage, IdentityRestoreStage.done);
      expect(provider.isE2EReady, isTrue);
      expect(log.where((e) => e == 'READY'), hasLength(1));
    });

    test('signed out after a failed restore: the next account starts, and this '
        'one stands at the words again', () async {
      final sealed = await arrangeSealedBackup();
      var exists = true;
      final provider = await atTheWords(
        onPhone(
          sealed: sealed,
          restoreAnswer: () => {'success': false, 'error': 'server_error'},
          bundleExists: () => exists,
        ),
      );
      await provider.restoreFromPhrase(phrase);
      expect(provider.restoreStage, IdentityRestoreStage.failed);

      provider.clearAll();
      exists = false;
      await provider.initializeE2E(userId + 1);
      expect(provider.isE2EReady, isTrue);
      expect(provider.needsDeviceLink, isFalse);

      provider.clearAll();
      exists = true;
      await provider.initializeE2E(userId);
      expect(provider.needsDeviceLink, isTrue);
      expect(provider.isE2EReady, isFalse);
    });

    test('a phone with a history starts with the new keys, and keeps the '
        'history when the restore is cut off', () async {
      final sealed = await arrangeSealedBackup();
      // This phone's own keys were replaced elsewhere: the server refuses
      // them, and the words may take their place.
      final before = EncryptionService();
      await before.initialize(
        userId,
        checkServerIdentity: () async =>
            const ServerIdentityGuard(exists: false),
      );
      await before.saveDecryptedContent(501, {'content': 'an old text'});
      final contact = ContactStore.recordKey(userId, 11);
      await (await before.contentKv).setString(contact, '{"peerUserId":11}');

      Map<String, String>? disk;
      final log = <String>[];
      final provider = onPhone(
        sealed: sealed,
        log: log,
        at: (e) async => disk = e == 'updateDeviceList' ? await onDisk() : disk,
      )..onE2EReady = () => log.add('READY');
      await provider.initializeE2E(userId);
      await pumpEventQueue(times: 200);
      provider.onKeyBundleUploaded(
        {'success': false, 'error': 'identity_locked'},
      );
      expect(provider.needsDeviceLink, isTrue, reason: 'precondition');
      expect(provider.isE2EReady, isTrue, reason: 'up with the old keys');
      log.clear();
      await provider.restoreFromPhrase(phrase);
      await pumpEventQueue(times: 200);

      // Its encryption was up all along: it has to start again all the same.
      expect(log.where((e) => e == 'READY'), hasLength(1));
      expect(log.where((e) => e == 'uploadKeyBundle'), hasLength(2));

      FlutterSecureStorage.setMockInitialValues(disk!);
      final again = onPhone();
      await again.initializeE2E(userId);

      expect(again.needsDeviceLink, isTrue);
      final after = EncryptionService();
      await after.initialize(
        userId,
        checkServerIdentity: () async =>
            const ServerIdentityGuard(exists: false),
      );
      expect(
        await after.getDecryptedContent(501),
        containsPair('content', 'an old text'),
      );
      expect((await after.contentKv).getString(contact), isNotNull);
    });
  });
}

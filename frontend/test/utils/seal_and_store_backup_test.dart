import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/services/device_link/dak_store.dart';
import 'package:fireplace/services/device_link/identity_backup.dart';
import 'package:fireplace/services/device_list/device_authority_engine.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/recovery_phrase.dart';
import 'package:fireplace/utils/account_lock_arming.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/lock_server.dart';
import '../support/passcode_fakes.dart';

/// CONT-13: the answer to `setRecoveryKey` carries no request id, so "no answer
/// in time" is UNKNOWN, not "not stored". The server's own copy
/// (`getIdentityBackup`) decides; the words are never reported saved without a
/// positive answer or a copy that is byte-for-byte the one just sent.
void main() {
  const userId = 9;
  final phrase = RecoveryPhrase.normalize(RecoveryPhrase.generate().join(' '));

  late EncryptionProvider encryption;
  late IdentityBackupCodec codec;
  late List<String> events;
  late Map<String, dynamic> sent;

  /// What the server answers to `setRecoveryKey`; null = never.
  bool? setAnswer;

  /// The server's answer to `getIdentityBackup`, given what was sent; null =
  /// never answers.
  Map<String, dynamic>? Function(Map<String, dynamic> sent)? stateAnswer;

  /// When set, a `recoveryKeySet` answer (true/false) lands as the read is
  /// emitted.
  bool? duringRead;
  late List<String> minted;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    codec = IdentityBackupCodec(
      kdf: FakePasscodeKdf(),
      sealer: FakeContentSealer(),
    );
    final service = EncryptionService();
    await service.initialize(
      userId,
      checkServerIdentity: () async =>
          const ServerIdentityGuard(exists: false),
    );
    encryption = EncryptionProvider(service: service)..markE2EInitialized();
    events = [];
    sent = {};
    setAnswer = null;
    stateAnswer = null;
    duringRead = null;
    minted = [];
    encryption
      ..onRecoveryPhraseEnrolled = minted.add
      ..setEmitCallback((event, data) {
      events.add(event);
      // An account that is not locked, unless a test says otherwise.
      if (event == 'checkOwnKeyBundle') {
        scheduleMicrotask(
          () => encryption.onOwnKeyBundleStatus(
            const {'exists': true, 'linkingEnabled': false},
          ),
        );
      }
      if (event == 'setRecoveryKey') {
        sent = Map<String, dynamic>.from((data as Map)['backup'] as Map);
        final answer = setAnswer;
        if (answer != null) {
          scheduleMicrotask(() => encryption.onRecoveryKeySet({'success': answer}));
        }
      }
      if (event == 'getIdentityBackup') {
        final answer = stateAnswer?.call(sent);
        if (answer != null) {
          scheduleMicrotask(() => encryption.onIdentityBackup(answer));
        }
      }
      if (event == 'getIdentityBackup' && duringRead != null) {
        final landing = duringRead!;
        scheduleMicrotask(
          () => encryption.onRecoveryKeySet({'success': landing}),
        );
      }
    });
  });

  Future<BackupStoreOutcome> store() => sealAndStoreBackup(
    encryption: encryption,
    codec: codec,
    phrase: phrase,
    storeWait: const Duration(milliseconds: 50),
    statusWait: const Duration(milliseconds: 50),
  );

  test('a positive answer is stored, and the state is never read', () async {
    setAnswer = true;

    expect(await store(), BackupStoreOutcome.stored);
    expect(events, isNot(contains('getIdentityBackup')));
  });

  test('a real negative answer is notStored, and the state is never read',
      () async {
    setAnswer = false;
    // Even a copy that looks right must not overrule the server's "no".
    stateAnswer = (sent) => {'exists': true, ...sent};

    expect(await store(), BackupStoreOutcome.notStored);
    expect(events, isNot(contains('getIdentityBackup')));
  });

  test('no answer, but the server holds exactly the copy just sent: stored',
      () async {
    stateAnswer = (sent) => {'exists': true, ...sent};

    expect(await store(), BackupStoreOutcome.stored);
    expect(events, contains('getIdentityBackup'));
  });

  test('no answer and the server holds NO copy: notStored', () async {
    stateAnswer = (_) => {'exists': false};

    expect(await store(), BackupStoreOutcome.notStored);
  });

  test('no answer and the server holds an OLDER copy: never reported stored',
      () async {
    stateAnswer = (sent) => {
      'exists': true,
      ...sent,
      'blob': '${sent['blob']}-older',
    };

    expect(await store(), BackupStoreOutcome.notStored);
  });

  test('no answer and the state read fails on the server: unconfirmed',
      () async {
    stateAnswer = (_) => {'exists': false, 'error': 'backup_failed'};

    expect(await store(), BackupStoreOutcome.unconfirmed);
  });

  test('no answer and the state read gets no answer either: unconfirmed',
      () async {
    stateAnswer = null;

    expect(await store(), BackupStoreOutcome.unconfirmed);
  });

  test('a copy that matches only in the blob (another salt) is not ours',
      () async {
    stateAnswer = (sent) => {
      'exists': true,
      ...sent,
      'salt': '${sent['salt']}x',
    };

    expect(await store(), BackupStoreOutcome.notStored);
  });

  // Review: a real answer that lands while the server copy is being read must
  // not be thrown away.
  test('a positive answer landing during the read is stored (read says old '
      'copy)', () async {
    stateAnswer = (sent) => {
      'exists': true,
      ...sent,
      'blob': '${sent['blob']}-older',
    };
    duringRead = true;

    expect(await store(), BackupStoreOutcome.stored);
    expect(encryption.recoveryKeySetResult, isNull,
        reason: 'cleared as the on-time path does');
    expect(minted, [phrase]);
  });

  test('a positive answer landing while the read is silent is stored',
      () async {
    stateAnswer = null;
    duringRead = true;

    expect(await store(), BackupStoreOutcome.stored);
    expect(minted, [phrase]);
  });

  test('a negative answer landing during the read is notStored', () async {
    stateAnswer = null;
    duringRead = false;

    expect(await store(), BackupStoreOutcome.notStored);
    expect(minted, isEmpty);
  });

  // Review P3: the phrase wrap of the contact backup.
  test('a save confirmed only by the read mints the phrase wrap once',
      () async {
    stateAnswer = (sent) => {'exists': true, ...sent};

    expect(await store(), BackupStoreOutcome.stored);
    expect(minted, [phrase]);
  });

  test('a positive answer arriving after a read-confirmed save does not mint '
      'the wrap twice', () async {
    stateAnswer = (sent) => {'exists': true, ...sent};

    expect(await store(), BackupStoreOutcome.stored);
    encryption.onRecoveryKeySet(const {'success': true});

    expect(minted, [phrase]);
  });

  // The backend answers `success:false` only when nothing was written, so a
  // `false` beside a read that proves THIS exact copy belongs to another
  // attempt: the proven copy wins.
  test('the exact copy beats a late false: stored, wrap minted once',
      () async {
    stateAnswer = (sent) => {'exists': true, ...sent};
    duringRead = false;

    expect(await store(), BackupStoreOutcome.stored);
    expect(minted, [phrase]);
    expect(encryption.recoveryKeySetResult, isNull);
  });

  test('the exact copy beside a late true mints the wrap once', () async {
    stateAnswer = (sent) => {'exists': true, ...sent};
    duringRead = true;

    expect(await store(), BackupStoreOutcome.stored);
    expect(minted, [phrase]);
  });

  test('nothing is minted for notStored or unconfirmed', () async {
    stateAnswer = (_) => {'exists': false};
    expect(await store(), BackupStoreOutcome.notStored);
    stateAnswer = (_) => {'exists': false, 'error': 'backup_failed'};
    expect(await store(), BackupStoreOutcome.unconfirmed);
    expect(minted, isEmpty);
  });

  test('the pending phrase outlives the whole wait (answer wait + read '
      'wait)', () {
    fakeAsync((async) {
      encryption.setRecoveryKey(
        phrase,
        backup: const SealedIdentityBackup(blob: 'b', salt: 's', iterations: 0),
      );
      async.elapse(const Duration(seconds: 12));
      encryption.onRecoveryKeySet(const {'success': true});
      expect(minted, [phrase]);
    });
  });

  // Words can move a LOCKED account only when the sealed copy carries the key
  // it is locked with. After a start-over that key waits in its pending slot
  // until the server's answer; where the answer was lost, the signed device
  // list names it.
  group('a locked account', () {
    /// What the server says to the lock question; null = no answer.
    bool? locked;

    /// The own list as `getDeviceList` serves it; null = no answer comes.
    Map<String, dynamic>? list;

    /// A lock key of this account, signed by this install's identity, and the
    /// list that names it.
    Future<(DakRecord, Map<String, dynamic>)> lockKey() async {
      final engine = DeviceAuthorityEngine();
      final payload = engine.mintEnrollment(
        userId: userId,
        identity: await encryption.encryptionService.identityKeyPairForLinking(),
        createdAtMs: 1755600000000,
      );
      final dak = engine.exportDakForPersistence();
      return (
        DakRecord(
          userId: userId,
          dakPub: dak['dakPub']!,
          dakPriv: dak['dakPriv']!,
          createdAtMs: 1755600000000,
        ),
        FakeLockServer.authorizationFrom(payload),
      );
    }

    /// The public lock key inside the copy that was sent.
    Future<String?> sealedKey() async {
      final opened = await codec.unseal(
        blob: sent['blob'] as String,
        salt: sent['salt'] as String,
        iterations: sent['iterations'] as int,
        version: sent['version'] as int,
        phrase: phrase,
      );
      final dak = opened.dak;
      return dak == null
          ? null
          : (jsonDecode(dak) as Map<String, dynamic>)['dakPub'] as String;
    }

    setUp(() async {
      locked = true;
      list = null;
      setAnswer = true;
      encryption = EncryptionProvider(service: encryption.encryptionService);
      encryption.setEmitCallback((event, data) {
        events.add(event);
        scheduleMicrotask(() {
          switch (event) {
            case 'checkOwnKeyBundle' when locked != null:
              encryption.onOwnKeyBundleStatus(
                {'exists': true, 'linkingEnabled': locked},
              );
            case 'getDeviceList':
              final served = list;
              // No answer: the socket drops, every pending ask fails at once.
              if (served == null) return encryption.onDisconnect();
              encryption.onDeviceList(
                {'userId': userId, 'authorization': served},
              );
            case 'setRecoveryKey':
              sent = Map<String, dynamic>.from((data as Map)['backup'] as Map);
              encryption.onRecoveryKeySet({'success': setAnswer});
          }
        });
      });
      await encryption.initializeE2E(userId);
      await pumpEventQueue(times: 50);
      events.clear();
    });

    test('the waiting key is the one the list names: it becomes the live one '
        'and is sealed', () async {
      final (record, served) = await lockKey();
      await DakStore().persistPendingArmed(record);
      encryption.onOwnKeyBundleStatus(
        const {'exists': true, 'linkingEnabled': true},
      );
      list = served;

      expect(await store(), BackupStoreOutcome.stored);

      expect(await sealedKey(), record.dakPub);
      expect((await DakStore().read(userId: userId))!.dakPub, record.dakPub);
      expect(await DakStore().readPending(userId: userId), isNull);
    });

    test('a dead live key is replaced by the waiting one the list names',
        () async {
      final (dead, _) = await lockKey();
      final (record, served) = await lockKey();
      await DakStore().persistArmed(dead);
      await DakStore().persistPendingArmed(record);
      encryption.onOwnKeyBundleStatus(
        const {'exists': true, 'linkingEnabled': true},
      );
      list = served;

      expect(await store(), BackupStoreOutcome.stored);

      expect(await sealedKey(), record.dakPub);
    });

    test('the live key is the one the list names: sealed as before', () async {
      final (record, served) = await lockKey();
      await DakStore().persistArmed(record);
      encryption.onOwnKeyBundleStatus(
        const {'exists': true, 'linkingEnabled': true},
      );
      list = served;

      expect(await store(), BackupStoreOutcome.stored);

      expect(await sealedKey(), record.dakPub);
    });

    test('the list names a key this phone does not hold: nothing is sent',
        () async {
      final (mine, _) = await lockKey();
      final (_, served) = await lockKey();
      await DakStore().persistArmed(mine);
      encryption.onOwnKeyBundleStatus(
        const {'exists': true, 'linkingEnabled': true},
      );
      list = served;

      expect(await store(), BackupStoreOutcome.otherPhone);

      expect(events, isNot(contains('setRecoveryKey')));
    });

    test('the list cannot be had: nothing is sent', () async {
      final (record, _) = await lockKey();
      await DakStore().persistPendingArmed(record);
      encryption.onOwnKeyBundleStatus(
        const {'exists': true, 'linkingEnabled': true},
      );

      expect(await store(), BackupStoreOutcome.notNow);

      expect(events, isNot(contains('setRecoveryKey')));
      expect(
        await DakStore().readPending(userId: userId),
        isNotNull,
        reason: 'a key nobody judged is kept',
      );
    });

    test('nobody says whether it is locked: nothing is sent', () async {
      locked = null;
      encryption.clearAll();
      await encryption.initializeE2E(userId);
      expect(encryption.accountLocked, isNull, reason: 'precondition');

      expect(await store(), BackupStoreOutcome.notNow);

      expect(events, isNot(contains('setRecoveryKey')));
    });

    test('"not locked" from before a start-over is asked again when a key '
        'waits', () async {
      final (record, served) = await lockKey();
      await DakStore().persistPendingArmed(record);
      encryption.onOwnKeyBundleStatus(
        const {'exists': true, 'linkingEnabled': false},
      );
      locked = true;
      list = served;

      expect(await store(), BackupStoreOutcome.stored);

      expect(await sealedKey(), record.dakPub);
    });

    test('not locked: no list is asked for, and the copy goes as before',
        () async {
      encryption.onOwnKeyBundleStatus(
        const {'exists': true, 'linkingEnabled': false},
      );

      expect(await store(), BackupStoreOutcome.stored);

      expect(events, isNot(contains('getDeviceList')));
      expect(await sealedKey(), isNull);
    });
  });
}

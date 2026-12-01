import 'dart:async';

import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/services/device_link/dak_store.dart';
import 'package:fireplace/services/device_link/identity_backup.dart';
import 'package:fireplace/services/device_link/link_ceremony_controller.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/recovery_phrase.dart';
import 'package:fireplace/utils/account_lock_arming.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/lock_server.dart';

import '../support/passcode_fakes.dart';

/// Lock by default (0.2.114), item 6: "Mam swoje 12 słów". H3 (the typed words
/// are proven by opening the stored sealed copy BEFORE anything is uploaded),
/// H1 (the re-sealed copy is confirmed stored before the enrolment), H2, the
/// failed fetch that never falls through, and the stored copy that holds
/// other keys than this install.
void main() {
  const userId = 9;
  final words = RecoveryPhrase.generate();
  final phrase = RecoveryPhrase.normalize(words.join(' '));
  // Another valid phrase: well formed but WRONG for this account.
  final otherPhrase = RecoveryPhrase.normalize(
    RecoveryPhrase.generate().join(' '),
  );

  late EncryptionService service;
  late EncryptionProvider encryption;
  late LinkCeremonyController controller;
  late List<(String, dynamic)> emitted;
  late FakeLockServer server;
  late IdentityBackupCodec codec;
  SealedIdentityBackup? reSealed;

  /// What the fake server answers to `getIdentityBackup`.
  late Map<String, dynamic> backupAnswer;

  /// `setRecoveryKey` answer; null = never answers.
  bool? storeAnswer;
  Map<String, dynamic>? enrolAnswer;

  /// When set, what `getIdentityBackup` answers once the re-seal was sent.
  Map<String, dynamic> Function()? afterStore;

  List<String> events() => [for (final e in emitted) e.$1];

  Future<Map<String, dynamic>> answerFor(
    String sealUnder, {
    String? identity,
  }) async {
    final own = await service.exportIdentityForBackup();
    final sealed = await codec.seal(
      IdentityBackupPayload(
        userId: userId,
        identity: identity ?? own.identity,
        dak: null,
      ),
      sealUnder,
    );
    return {'exists': true, ...sealed.toWire()};
  }

  void wireServer() {
    server = FakeLockServer(userId: userId)
      ..encryption = encryption
      ..statusExtras = const {
        'hasRecoveryPhrase': true,
        'hasIdentityBackup': true,
      };
    emitted = server.emitted;
    encryption.setEmitCallback((event, data) {
      if (event != 'getIdentityBackup' && event != 'setRecoveryKey') {
        server.fromEncryption(event, data);
        return;
      }
      emitted.add((event, data));
      if (event == 'getIdentityBackup') {
        // After the re-seal went out, the state read may answer differently.
        final answer = reSealed != null && afterStore != null
            ? afterStore!()
            : backupAnswer;
        scheduleMicrotask(() => encryption.onIdentityBackup(answer));
      }
      if (event == 'setRecoveryKey') {
        final wire = (data as Map)['backup'] as Map;
        reSealed = SealedIdentityBackup(
          blob: wire['blob'] as String,
          salt: wire['salt'] as String,
          iterations: wire['iterations'] as int,
        );
        final ok = storeAnswer;
        if (ok != null) {
          scheduleMicrotask(
            () => encryption.onRecoveryKeySet({'success': ok}),
          );
        }
      }
    });
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    codec = IdentityBackupCodec(
      kdf: FakePasscodeKdf(),
      sealer: FakeContentSealer(),
    );
    service = EncryptionService();
    await service.initialize(
      userId,
      checkServerIdentity: () async =>
          const ServerIdentityGuard(exists: false),
    );
    encryption = EncryptionProvider(service: service)..markE2EInitialized();
    reSealed = null;
    afterStore = null;
    storeAnswer = true;
    enrolAnswer = null;
    wireServer();
    controller = LinkCeremonyController(
      userId: userId,
      emit: (event, data) {
        // A refusal of the enrolment, when a test asks for one.
        server
          ..enrolRefusal = enrolAnswer
          ..fromController(event, data);
      },
      identity: encryption.linkGateway(),
      adoptSession: (_) async {},
      reconnect: (_) async {},
    );
    server.controller = controller;
    // An existing account with saved words, not locked; this install's own
    // upload was acked, so its identity is the published one.
    encryption
      ..onOwnKeyBundleStatus(const {
        'exists': true,
        'linkingEnabled': false,
        'hasRecoveryPhrase': true,
        'hasIdentityBackup': true,
      })
      ..onKeyBundleUploaded(const {'success': true});
    backupAnswer = await answerFor(phrase);
  });

  /// A real identity record of ANOTHER install (another account's keys on
  /// this PC): parseable, and different from this install's own.
  Future<String> otherIdentityRecord() async {
    final other = EncryptionService();
    await other.initialize(
      77,
      checkServerIdentity: () async =>
          const ServerIdentityGuard(exists: false),
    );
    return (await other.exportIdentityForBackup()).identity;
  }

  tearDown(() {
    controller.dispose();
    resetAccountLockLatch();
  });

  Future<AccountLockResult> keep(
    String typed, {
    Future<bool> Function({required bool ownKeyUnreadable})? confirm,
    EncryptionProvider? on,
  }) => keepWordsAndArm(
    controller: controller,
    encryption: on ?? encryption,
    typedWords: typed,
    codec: codec,
    confirmReplaceCopy: confirm ?? ({required ownKeyUnreadable}) async => true,
    publishWait: const Duration(seconds: 2),
    enrolWait: const Duration(seconds: 2),
    statusWait: const Duration(milliseconds: 200),
    storeWait: const Duration(milliseconds: 300),
  );

  test('right words: the copy is opened, re-sealed under the SAME words with '
      'the DAK, stored, and only then enrolled', () async {
    final result = await keep(words.join(' '));

    expect(result.status, AccountLockStatus.armed);
    expect(encryption.accountLocked, isTrue);
    expect(
      events(),
      containsAllInOrder([
        'getIdentityBackup',
        'setRecoveryKey',
        'enrollDeviceAuthority',
      ]),
      reason: 'fetch, then store, then enrol: never the other way round',
    );
    final blob = reSealed!;
    final opened = await codec.unseal(
      blob: blob.blob,
      salt: blob.salt,
      iterations: blob.iterations,
      phrase: phrase,
      version: 2,
    );
    expect(opened.dak, isNotNull);
    expect(opened.dak, contains((await DakStore().read(userId: userId))!.dakPub));
    expect(
      (emitted.firstWhere((e) => e.$1 == 'setRecoveryKey').$2
          as Map)['authSecret'],
      RecoveryPhrase.deriveAuthSecret(phrase),
      reason: 'the verifier is the one of the words the person typed',
    );
    // H5: nothing here names a friend, a box or a lookup. `getDeviceList` is
    // the account's OWN roster re-read after the enrolment (no userId of a
    // friend), the one event beyond the three the sequence itself sends.
    expect(
      events(),
      everyElement(
        isIn(const [
          'getIdentityBackup',
          'setRecoveryKey',
          'enrollDeviceAuthority',
          'checkOwnKeyBundle',
          'getDeviceList',
        ]),
      ),
    );
    final roster = emitted.firstWhere((e) => e.$1 == 'getDeviceList').$2 as Map;
    expect(roster['userId'], userId);
  });

  test('typing is forgiving: case and extra spaces open the same copy',
      () async {
    final result = await keep('  ${words.join('   ').toUpperCase()} ');
    expect(result.status, AccountLockStatus.armed);
  });

  test('H3: wrong (but well-formed) words send nothing and mint nothing',
      () async {
    final result = await keep(otherPhrase);

    expect(result.status, AccountLockStatus.wrongWords);
    expect(events(), ['getIdentityBackup'],
        reason: 'only the fetch: no setRecoveryKey can replace a good copy');
    expect(reSealed, isNull);
    expect(await DakStore().read(userId: userId), isNull);
    expect(encryption.accountLocked, isFalse);
  });

  test('H3: words that are not twelve valid words are refused before even '
      'the fetch', () async {
    final result = await keep('abandon ability able');

    expect(result.status, AccountLockStatus.wrongWords);
    expect(emitted, isEmpty);
  });

  test('a fetch that fails is an error, never "new words" and never a mint',
      () async {
    backupAnswer = const {'exists': false, 'error': 'server_busy'};

    final result = await keep(words.join(' '));

    expect(result.status, AccountLockStatus.fetchFailed);
    expect(events(), ['getIdentityBackup']);
    expect(await DakStore().read(userId: userId), isNull);
  });

  test('a fetch that gets no answer at all (no socket) is the same error',
      () async {
    final silent = EncryptionProvider(service: service)
      ..markE2EInitialized()
      ..onOwnKeyBundleStatus(const {
        'exists': true,
        'linkingEnabled': false,
        'hasRecoveryPhrase': true,
        'hasIdentityBackup': true,
      })
      ..onKeyBundleUploaded(const {'success': true});

    final result = await keep(words.join(' '), on: silent);

    expect(result.status, AccountLockStatus.fetchFailed);
    expect(await DakStore().read(userId: userId), isNull);
  });

  test('legacy: no stored copy to open is told apart from a failure, and '
      'nothing is sent', () async {
    backupAnswer = const {'exists': false};

    final result = await keep(words.join(' '));

    expect(result.status, AccountLockStatus.noStoredCopy);
    expect(events(), ['getIdentityBackup']);
    expect(await DakStore().read(userId: userId), isNull);
  });

  test('a stored copy that cannot be parsed is not "wrong words" and sends '
      'nothing', () async {
    backupAnswer = const {
      'exists': true,
      'blob': '%%%',
      'salt': '%%%',
      'iterations': 0,
      'version': 2,
    };

    final result = await keep(words.join(' '));

    expect(result.status, AccountLockStatus.noStoredCopy);
    expect(events(), ['getIdentityBackup']);
  });

  group('the stored copy holds OTHER keys than this install', () {
    late String olderIdentity;

    setUp(() async {
      // The account signed in on this install after saving its words, which
      // minted new keys: the copy still holds the old identity.
      olderIdentity = await otherIdentityRecord();
      backupAnswer = await answerFor(phrase, identity: olderIdentity);
    });

    test('it is compared: a parseable older identity is asked as "older '
        'keys", never as "unreadable"', () async {
      bool? unreadableAsked;
      await keep(
        words.join(' '),
        confirm: ({required ownKeyUnreadable}) async {
          unreadableAsked = ownKeyUnreadable;
          return false;
        },
      );
      expect(unreadableAsked, isFalse);
    });

    test('P3-5: a copy whose keys cannot be compared is asked as '
        '"unreadable", not as "older keys"', () async {
      backupAnswer = await answerFor(phrase, identity: 'not-an-identity');
      bool? unreadableAsked;
      await keep(
        words.join(' '),
        confirm: ({required ownKeyUnreadable}) async {
          unreadableAsked = ownKeyUnreadable;
          return false;
        },
      );
      expect(unreadableAsked, isTrue);
    });

    test('it is said first, and "no" sends nothing', () async {
      var asked = 0;
      final result = await keep(
        words.join(' '),
        confirm: ({required ownKeyUnreadable}) async {
          asked++;
          return false;
        },
      );

      expect(asked, 1);
      expect(result.status, AccountLockStatus.cancelled);
      expect(events(), ['getIdentityBackup']);
      expect(await DakStore().read(userId: userId), isNull);
    });

    test('"yes": the words stay, the copy now holds THIS install\'s keys and '
        'the DAK', () async {
      final own = await service.exportIdentityForBackup();

      final result = await keep(
        words.join(' '),
        confirm: ({required ownKeyUnreadable}) async => true,
      );

      expect(result.status, AccountLockStatus.armed);
      final blob = reSealed!;
      final opened = await codec.unseal(
        blob: blob.blob,
        salt: blob.salt,
        iterations: blob.iterations,
        phrase: phrase,
        version: 2,
      );
      expect(opened.identity, own.identity);
      expect(opened.identity, isNot(olderIdentity));
      expect(opened.dak, isNotNull);
    });

    test('a copy that holds the SAME identity asks nothing', () async {
      backupAnswer = await answerFor(phrase);
      var asked = 0;
      await keep(
        words.join(' '),
        confirm: ({required ownKeyUnreadable}) async {
          asked++;
          return true;
        },
      );
      expect(asked, 0);
    });
  });

  test('H1: a refused re-seal ends NOT locked with nothing enrolled',
      () async {
    storeAnswer = false;

    final result = await keep(words.join(' '));

    expect(result.status, AccountLockStatus.storeFailed);
    expect(events(), isNot(contains('enrollDeviceAuthority')));
    expect(encryption.accountLocked, isFalse);
  });

  test('H1: a re-seal nobody answers ends NOT locked too', () async {
    storeAnswer = null;

    final result = await keep(words.join(' '));

    expect(result.status, AccountLockStatus.storeFailed);
    expect(events(), isNot(contains('enrollDeviceAuthority')));
  });

  // CONT-13: silence on the re-seal is UNKNOWN; the server's own copy decides.
  test('a re-seal nobody answered, but the server holds exactly it, arms',
      () async {
    storeAnswer = null;
    afterStore = () => {'exists': true, ...reSealed!.toWire()};

    final result = await keep(words.join(' '));

    expect(result.status, AccountLockStatus.armed);
    expect(
      events(),
      containsAllInOrder(['setRecoveryKey', 'getIdentityBackup', 'enrollDeviceAuthority']),
    );
  });

  test('a re-seal nobody answered, with the server copy unreadable, ends NOT '
      'locked with nothing enrolled', () async {
    storeAnswer = null;
    afterStore = () => {'exists': false, 'error': 'backup_failed'};

    final result = await keep(words.join(' '));

    expect(result.status, AccountLockStatus.storeFailed);
    expect(events(), isNot(contains('enrollDeviceAuthority')));
    expect(encryption.accountLocked, isFalse);
  });

  test('a refused enrolment after the copy was stored says so and is not '
      'armed', () async {
    enrolAnswer = const {'success': false, 'error': 'enroll_failed'};

    final result = await keep(words.join(' '));

    expect(result.status, AccountLockStatus.enrolFailed);
    expect(result.backupStored, isTrue);
    expect(encryption.accountLocked, isFalse);
  });

  test('H2: a locked account (a linked device lives there) is not offered '
      'this and nothing is sent', () async {
    encryption.onOwnKeyBundleStatus(const {
      'exists': true,
      'linkingEnabled': true,
    });

    final result = await keep(words.join(' '));

    expect(result.status, AccountLockStatus.notEligible);
    expect(emitted, isEmpty);
    expect(await DakStore().read(userId: userId), isNull);
  });

  test('H2: a device whose own list came back enrolled with a DAK it does '
      'not hold (reached by the real list answer) is a linked device',
      () async {
    server.authorization = FakeLockServer.otherInstallAuthorization(
      userId: userId,
      identityKeyPair: await encryption.linkGateway().ownIdentityKeyPair(),
    );
    controller.refreshDeviceList();
    await eventually(
      () =>
          controller.listState == DeviceListState.enrolled &&
          controller.holdsDak == false,
    );
    emitted.clear();

    final result = await keep(words.join(' '));

    expect(result.status, AccountLockStatus.notEligible);
    expect(emitted, isEmpty);
  });

  test('a device another login re-minted never seals ITS keys over the '
      'stored copy', () async {
    encryption.onOwnIdentityReplaced(const {});

    final result = await keep(words.join(' '));

    expect(result.status, AccountLockStatus.notEligible);
    expect(emitted, isEmpty);
  });
}

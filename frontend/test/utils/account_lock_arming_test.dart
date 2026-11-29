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

/// Lock by default (0.2.114): the ONE arming sequence. H1 (never armed before
/// the sealed copy is confirmed stored, a failure leaves the account not
/// locked and a retry works), H2 (a linked device is never run through it),
/// the wait for the first publish (the server answers `no_published_identity`
/// to an enrolment before it), and the review's P1-1 / P2-1: an enrolment is
/// never sent on a lock state that is unknown or stale, the held DAK is never
/// deleted or replaced, and only ONE run is ever in flight.
void main() {
  const userId = 9;
  const words = [
    'abandon', 'ability', 'able', 'about', 'above', 'absent',
    'absorb', 'abstract', 'absurd', 'abuse', 'access', 'accident',
  ];
  final phrase = RecoveryPhrase.normalize(words.join(' '));

  late EncryptionService service;
  late EncryptionProvider encryption;
  late LinkCeremonyController controller;
  late FakeLockServer server;
  late IdentityBackupCodec codec;
  SealedIdentityBackup? storedBlob;

  List<String> events() => server.events;

  setUp(() async {
    resetAccountLockLatch();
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
    storedBlob = null;
    server = FakeLockServer(userId: userId)
      ..encryption = encryption
      ..statusExtras = const {'hasRecoveryPhrase': false};
    encryption.setEmitCallback(server.fromEncryption);
    controller = LinkCeremonyController(
      userId: userId,
      emit: server.fromController,
      identity: encryption.linkGateway(),
      adoptSession: (_) async {},
      reconnect: (_) async {},
    );
    server.controller = controller;
    // A fresh registration, as the door's status says it.
    encryption.onOwnKeyBundleStatus(const {
      'exists': true,
      'linkingEnabled': false,
      'hasRecoveryPhrase': false,
    });
  });

  tearDown(() {
    controller.dispose();
    resetAccountLockLatch();
  });

  /// The words screen's contract: it returns true only after the server
  /// stored the sealed copy. [store] false models a refused upload.
  Future<bool?> Function() wordsScreen({bool store = true}) => () async {
    final payload = await service.exportIdentityForBackup();
    final sealed = await codec.seal(payload, phrase);
    encryption.setRecoveryKey(phrase, backup: sealed);
    if (!store) return false;
    storedBlob = sealed;
    encryption.onRecoveryKeySet(const {'success': true});
    return true;
  };

  Future<AccountLockResult> arm({
    Future<bool?> Function()? showWords,
    Duration publishWait = const Duration(seconds: 5),
    Duration enrolWait = const Duration(seconds: 5),
    Duration statusWait = const Duration(milliseconds: 200),
  }) => armAccountLock(
    controller: controller,
    encryption: encryption,
    requireKnownNotLocked: true,
    showWords: showWords ?? wordsScreen(),
    publishWait: publishWait,
    enrolWait: enrolWait,
    statusWait: statusWait,
  );

  Future<AccountLockResult> tail({
    Duration enrolWait = const Duration(seconds: 5),
    Duration statusWait = const Duration(milliseconds: 200),
  }) => enrolAfterBackup(
    controller: controller,
    encryption: encryption,
    enrolWait: enrolWait,
    statusWait: statusWait,
  );

  Future<String> heldDakPub() async =>
      (await DakStore().read(userId: userId))!.dakPub;

  /// One enrolment sent by the controller directly, with the answer lost: the
  /// row exists on the server and this install's caches know nothing.
  Future<void> controllerEnrolOnce() async {
    await controller.mintDak();
    final answered = server.answersEnrol;
    server.answersEnrol = false;
    await controller.enableLinking(platform: 'android');
    controller.abandonEnrolWait();
    server.answersEnrol = answered;
    expect(server.authorization, isNotNull);
  }

  test('sign-up ends locked: words stored, THEN enrolled, and the sealed '
      'copy carries the DAK', () async {
    encryption.onKeyBundleUploaded(const {'success': true});

    final result = await arm();

    expect(result.status, AccountLockStatus.armed);
    expect(encryption.accountLocked, isTrue);
    final order = events();
    expect(order, containsAllInOrder(['setRecoveryKey', 'enrollDeviceAuthority']));
    expect(order.where((e) => e == 'enrollDeviceAuthority'), hasLength(1));
    // H5: the sequence speaks of the account and nothing else: no request
    // names a friend, a box, a send gate or a lookup. Beyond the events it
    // sends itself, the enrolment makes the controller re-read the account's
    // OWN device list (`getDeviceList`, own userId) and the state is asked.
    expect(
      order,
      everyElement(
        isIn(const [
          'setRecoveryKey',
          'enrollDeviceAuthority',
          'checkOwnKeyBundle',
          'getDeviceList',
        ]),
      ),
    );
    final roster = server.emitted.firstWhere((e) => e.$1 == 'getDeviceList').$2
        as Map;
    expect(roster['userId'], userId, reason: 'only the own list of the account');
    // H1: the blob under the person's words holds identity AND the DAK that
    // the enrolment then pins.
    final blob = storedBlob!;
    final opened = await codec.unseal(
      blob: blob.blob,
      salt: blob.salt,
      iterations: blob.iterations,
      phrase: phrase,
      version: 2,
    );
    expect(opened.dak, isNotNull, reason: 'a lock whose blob lacks the DAK '
        'is a lock nobody can restore');
    expect(await DakStore().read(userId: userId), isNotNull);
  });

  test('H1: a refused sealed-copy upload ends NOT locked with nothing '
      'enrolled, and a retry works', () async {
    encryption.onKeyBundleUploaded(const {'success': true});

    final failed = await arm(showWords: wordsScreen(store: false));
    expect(failed.status, AccountLockStatus.cancelled);
    expect(failed.armed, isFalse);
    expect(events(), isNot(contains('enrollDeviceAuthority')),
        reason: 'the lock is never armed before the copy is confirmed');
    expect(encryption.accountLocked, isFalse);

    final retry = await arm();
    expect(retry.status, AccountLockStatus.armed);
    expect(events().where((e) => e == 'enrollDeviceAuthority'), hasLength(1));
    // The DAK minted by the failed run was kept, not re-minted: the blob and
    // the enrolment agree on one DAK.
    final blob = storedBlob!;
    final opened = await codec.unseal(
      blob: blob.blob,
      salt: blob.salt,
      iterations: blob.iterations,
      phrase: phrase,
      version: 2,
    );
    final record = await DakStore().read(userId: userId);
    expect(opened.dak, contains(record!.dakPub));
  });

  test('the enrolment waits for the first publish and goes out only after it',
      () async {
    var enrolledBeforePublish = false;
    final run = arm(
      showWords: () async {
        final done = await wordsScreen()();
        // Registration: the sealed copy is stored, the bundle is not up yet.
        Future<void>.delayed(const Duration(milliseconds: 100), () {
          enrolledBeforePublish = events().contains('enrollDeviceAuthority');
          encryption.onKeyBundleUploaded(const {'success': true});
        });
        return done;
      },
    );

    final result = await run;

    expect(enrolledBeforePublish, isFalse,
        reason: 'enrolling before the publish is no_published_identity');
    expect(result.status, AccountLockStatus.armed);
  });

  test('no publish in time: nothing is enrolled, the copy is kept and the '
      'tail alone retries', () async {
    final first = await armAccountLock(
      controller: controller,
      encryption: encryption,
      requireKnownNotLocked: true,
      showWords: wordsScreen(),
      publishWait: const Duration(milliseconds: 150),
      statusWait: const Duration(milliseconds: 200),
    );
    expect(first.status, AccountLockStatus.publishTimeout);
    expect(first.backupStored, isTrue);
    expect(events(), isNot(contains('enrollDeviceAuthority')));
    expect(encryption.accountLocked, isFalse);

    encryption.onKeyBundleUploaded(const {'success': true});
    final retry = await tail();
    expect(retry.status, AccountLockStatus.armed);
    expect(events().where((e) => e == 'setRecoveryKey'), hasLength(1),
        reason: 'a retry after stored words must not ask for new words');
  });

  test('a server refusal ends not locked and says why', () async {
    encryption.onKeyBundleUploaded(const {'success': true});
    server.enrolRefusal = const {
      'success': false,
      'error': 'no_published_identity',
    };

    final result = await arm();

    expect(result.status, AccountLockStatus.enrolFailed);
    expect(result.error, 'no_published_identity');
    expect(result.backupStored, isTrue);
    expect(encryption.accountLocked, isFalse);
  });

  test('a lost enrolment answer is settled by asking the server, never by a '
      'second enrolment', () async {
    encryption.onKeyBundleUploaded(const {'success': true});
    server.answersEnrol = false;

    final result = await arm(enrolWait: const Duration(milliseconds: 150));

    expect(result.status, AccountLockStatus.armed);
    expect(server.enrolments, 1);
    expect(controller.enrolling, isFalse);
    expect(controller.enrollError, isNull);
  });

  group('P1-1: an enrolment is never sent on a lock state that is unknown or '
      'stale, and the held DAK survives', () {
    test('the answer is lost, the state does not arrive in time, then Retry: '
        'no second enrolment, the DAK is still held, the result is armed',
        () async {
      encryption.onKeyBundleUploaded(const {'success': true});
      server
        ..answersEnrol = false
        // The row is written, the answer is lost, and the socket is down for
        // the status ask that follows.
        ..onEnrol = () => server.answersStatus = false;

      final first = await arm(enrolWait: const Duration(milliseconds: 100));

      expect(first.status, AccountLockStatus.lockStateUnknown,
          reason: 'no explicit answer: nothing may be said or sent');
      expect(first.backupStored, isTrue);
      expect(server.enrolments, 1);
      expect(encryption.accountLocked, isFalse,
          reason: 'the cached state is still the stale "not locked"');
      final held = await heldDakPub();

      // The state arrives after `statusWait`; the person taps Retry.
      server.answersStatus = true;
      final retry = await tail();

      expect(retry.status, AccountLockStatus.armed);
      expect(server.enrolments, 1,
          reason: 'Retry must ask, not send a second enrolment');
      expect(await heldDakPub(), held,
          reason: 'the held DAK is the one the row carries');
      expect(server.authorization!['dakPub'], held);
      expect(encryption.accountLocked, isTrue);
    });

    test('Retry on a stale "not locked" cache when the server says locked '
        'sends nothing', () async {
      encryption.onKeyBundleUploaded(const {'success': true});
      // An earlier run of this install enrolled; the cache never heard.
      await controllerEnrolOnce();
      expect(encryption.accountLocked, isFalse);
      final enrolmentsBefore = server.enrolments;

      final result = await tail();

      expect(result.status, AccountLockStatus.armed);
      expect(server.enrolments, enrolmentsBefore);
    });

    test('no answer to the state ask: NOTHING is sent, not even once',
        () async {
      encryption.onKeyBundleUploaded(const {'success': true});
      server.answersStatus = false;

      final result = await arm();

      expect(result.status, AccountLockStatus.lockStateUnknown);
      expect(events(), isNot(contains('enrollDeviceAuthority')));
    });

    test('the state ask survives a reconnect: the answer that the reconnect '
        'asks for completes the wait, and a stale cache never does',
        () async {
      encryption.onKeyBundleUploaded(const {'success': true});
      server.answersStatus = false;
      expect(encryption.accountLocked, isFalse, reason: 'the stale cache');

      final ask = encryption.requestAccountLockStatus(
        const Duration(seconds: 5),
      );
      // The socket drops and comes back: `socketReady` asks again, and this
      // time the server answers (the row exists).
      await Future<void>.delayed(const Duration(milliseconds: 50));
      server
        ..authorization = FakeLockServer.otherInstallAuthorization(
          userId: userId,
          identityKeyPair: await encryption.linkGateway().ownIdentityKeyPair(),
        )
        ..answersStatus = true;
      encryption.refreshOwnAccountStatus();

      expect(await ask, isTrue);
    });

    test('no explicit answer in time is null, never the cached state',
        () async {
      server.answersStatus = false;

      final answer = await encryption.requestAccountLockStatus(
        const Duration(milliseconds: 100),
      );

      expect(answer, isNull);
      expect(encryption.accountLocked, isFalse);
    });

    test('the account is locked by ANOTHER install: nothing is sent, the '
        'result says the key is not ours, and no DAK is deleted or minted '
        'over', () async {
      encryption.onKeyBundleUploaded(const {'success': true});
      server.authorization = FakeLockServer.otherInstallAuthorization(
        userId: userId,
        identityKeyPair: await encryption.linkGateway().ownIdentityKeyPair(),
      );

      final result = await tail();

      expect(result.status, AccountLockStatus.lockedWithoutKey);
      expect(events(), isNot(contains('enrollDeviceAuthority')));
      expect(result.armed, isFalse);
      expect(await DakStore().read(userId: userId), isNull,
          reason: 'no DAK is minted over a lock this phone does not hold');
    });

    test('the lock is verified before "armed": a list that does not arrive '
        'is unknown, not armed', () async {
      encryption.onKeyBundleUploaded(const {'success': true});
      await controllerEnrolOnce();
      server.answersList = false;

      final result = await tail(statusWait: const Duration(milliseconds: 150));

      expect(result.status, AccountLockStatus.lockStateUnknown);
      expect(server.enrolments, 1);
    });

    test('an already_enrolled refusal of a lost-then-repeated enrolment keeps '
        'the DAK this install enrolled with', () async {
      encryption.onKeyBundleUploaded(const {'success': true});
      // The row is ours but this install's cache still says "not locked": the
      // worst case the review described, with the status ask failing so the
      // enrolment IS sent a second time by a caller that skips the ask.
      await controllerEnrolOnce();
      final held = await heldDakPub();
      server.answersEnrol = true;
      await controller.enableLinking(platform: 'android');
      // The refusal arrives, then the list that says whose the row is.
      await eventually(
        () =>
            !controller.enrolling &&
            controller.enrollError == null &&
            controller.listState == DeviceListState.enrolled,
      );

      expect(await DakStore().read(userId: userId), isNotNull,
          reason: 'already_enrolled must not delete the DAK that IS the row');
      expect(await heldDakPub(), held);
      expect(controller.enrollError, isNull,
          reason: 'it was only our own earlier enrolment');
    });
  });

  group('P2-1: one in-flight latch for every caller', () {
    test('a second caller while a run is in flight is refused, never run in '
        'parallel', () async {
      encryption.onKeyBundleUploaded(const {'success': true});
      final gate = Completer<bool?>();

      final first = arm(showWords: () => gate.future);
      await eventually(() => accountLockInFlight.value);

      final second = await arm();
      final third = await tail();
      final fourth = await keepWordsAndArm(
        controller: controller,
        encryption: encryption,
        typedWords: words.join(' '),
        confirmReplaceCopy: ({required ownKeyUnreadable}) async => true,
      );

      expect(second.status, AccountLockStatus.busy);
      expect(third.status, AccountLockStatus.busy);
      expect(fourth.status, AccountLockStatus.busy);
      expect(events(), isNot(contains('enrollDeviceAuthority')));
      gate.complete(false);
      expect((await first).status, AccountLockStatus.cancelled);
      expect(accountLockInFlight.value, isFalse,
          reason: 'the latch is released when the run ends');
    });

    test('the latch is released after a failure, so Retry can run', () async {
      encryption.onKeyBundleUploaded(const {'success': true});
      server.answersStatus = false;

      final failed = await arm();
      expect(failed.status, AccountLockStatus.lockStateUnknown);
      expect(accountLockInFlight.value, isFalse);

      server.answersStatus = true;
      expect((await tail()).status, AccountLockStatus.armed);
    });
  });

  test('H2: a LINKED device (the account is locked, the DAK is not ours) is '
      'never run through enrolment', () async {
    encryption.onOwnKeyBundleStatus(const {
      'exists': true,
      'linkingEnabled': true,
    });
    var wordsShown = false;

    final result = await arm(
      showWords: () async {
        wordsShown = true;
        return true;
      },
    );

    expect(result.status, AccountLockStatus.notEligible);
    expect(wordsShown, isFalse);
    expect(server.emitted, isEmpty, reason: 'not one request names a linked device');
    expect(await DakStore().read(userId: userId), isNull,
        reason: 'no DAK is minted on a linked device');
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
    server.emitted.clear();

    final result = await armAccountLock(
      controller: controller,
      encryption: encryption,
      showWords: () async => true,
    );

    expect(result.status, AccountLockStatus.notEligible);
    expect(server.emitted, isEmpty);
  });

  test('the door refuses an account whose lock state the server has not '
      'said', () async {
    // `accountLocked` was explicit false from setUp; a fresh provider is not.
    final unknown = EncryptionProvider(service: service)..markE2EInitialized();

    final result = await armAccountLock(
      controller: controller,
      encryption: unknown,
      requireKnownNotLocked: true,
      showWords: () async => true,
    );

    expect(result.status, AccountLockStatus.notEligible);
  });
}

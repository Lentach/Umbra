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

import '../support/passcode_fakes.dart';

/// Lock by default (0.2.114): the ONE arming sequence. H1 (never armed before
/// the sealed copy is confirmed stored, a failure leaves the account not
/// locked and a retry works), H2 (a linked device is never run through it),
/// and the wait for the first publish (the server answers
/// `no_published_identity` to an enrolment before it).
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
  late List<(String, dynamic)> emitted;
  late IdentityBackupCodec codec;
  SealedIdentityBackup? storedBlob;

  /// How the fake server answers the enrolment: `null` = never answers.
  Map<String, dynamic>? enrolAnswer;

  List<String> events() => [for (final e in emitted) e.$1];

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
    emitted = [];
    storedBlob = null;
    enrolAnswer = const {'success': true, 'listVersion': 1};
    encryption.setEmitCallback((event, data) => emitted.add((event, data)));
    controller = LinkCeremonyController(
      userId: userId,
      emit: (event, data) {
        emitted.add((event, data));
        final answer = enrolAnswer;
        if (event == 'enrollDeviceAuthority' && answer != null) {
          scheduleMicrotask(
            () => controller.onDeviceAuthorityEnrolled(answer),
          );
        }
      },
      identity: encryption.linkGateway(),
      adoptSession: (_) async {},
      reconnect: (_) async {},
    );
    // A fresh registration, as the door's status says it.
    encryption.onOwnKeyBundleStatus(const {
      'exists': true,
      'linkingEnabled': false,
      'hasRecoveryPhrase': false,
    });
  });

  tearDown(() => controller.dispose());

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
    // names a friend, a box, a send gate or a lookup. Beyond the three events
    // it sends itself, the enrolment makes the controller re-read the
    // account's OWN device list (`getDeviceList`, own userId).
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
    final roster = emitted.firstWhere((e) => e.$1 == 'getDeviceList').$2 as Map;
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
    final first = await arm(publishWait: const Duration(milliseconds: 150));
    expect(first.status, AccountLockStatus.publishTimeout);
    expect(first.backupStored, isTrue);
    expect(events(), isNot(contains('enrollDeviceAuthority')));
    expect(encryption.accountLocked, isFalse);

    encryption.onKeyBundleUploaded(const {'success': true});
    final retry = await enrolAfterBackup(
      controller: controller,
      encryption: encryption,
    );
    expect(retry.status, AccountLockStatus.armed);
    expect(events().where((e) => e == 'setRecoveryKey'), hasLength(1),
        reason: 'a retry after stored words must not ask for new words');
  });

  test('a server refusal ends not locked and says why', () async {
    encryption.onKeyBundleUploaded(const {'success': true});
    enrolAnswer = const {'success': false, 'error': 'no_published_identity'};

    final result = await arm();

    expect(result.status, AccountLockStatus.enrolFailed);
    expect(result.error, 'no_published_identity');
    expect(result.backupStored, isTrue);
    expect(encryption.accountLocked, isFalse);
  });

  test('a lost enrolment answer is settled by asking the server, never by a '
      'second enrolment', () async {
    encryption.onKeyBundleUploaded(const {'success': true});
    enrolAnswer = null;
    // The server DID enrol; only the answer was lost. The status says so.
    encryption.setEmitCallback((event, data) {
      emitted.add((event, data));
      if (event == 'checkOwnKeyBundle') {
        scheduleMicrotask(
          () => encryption.onOwnKeyBundleStatus(const {
            'exists': true,
            'linkingEnabled': true,
          }),
        );
      }
    });

    final result = await arm(enrolWait: const Duration(milliseconds: 150));

    expect(result.status, AccountLockStatus.armed);
    expect(events().where((e) => e == 'enrollDeviceAuthority'), hasLength(1));
    expect(controller.enrolling, isFalse);
    expect(controller.enrollError, isNull);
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
    expect(emitted, isEmpty, reason: 'not one request names a linked device');
    expect(await DakStore().read(userId: userId), isNull,
        reason: 'no DAK is minted on a linked device');
  });

  test('H2: an enrolled list this install holds no DAK for is a linked '
      'device too', () async {
    // The devices screen's own view: a verified enrolled list, holdsDak false.
    controller
      ..listState = DeviceListState.enrolled
      ..holdsDak = false;
    encryption.onOwnKeyBundleStatus(const {'exists': true});

    final result = await armAccountLock(
      controller: controller,
      encryption: encryption,
      showWords: () async => true,
    );

    expect(result.status, AccountLockStatus.notEligible);
    expect(emitted, isEmpty);
  });

  test('the door refuses an account whose lock state the server has not '
      'said', () async {
    encryption.onOwnKeyBundleStatus(const {'exists': true});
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

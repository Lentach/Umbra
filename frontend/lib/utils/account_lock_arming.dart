import 'dart:async';

import 'package:flutter/foundation.dart';

import '../config/app_config.dart';
import '../providers/auth_provider.dart';
import '../providers/connection_provider.dart';
import '../providers/encryption_provider.dart';
import '../services/device_link/link_ceremony_controller.dart';

/// How an attempt to arm the account lock ended. Everything but [armed]
/// leaves the account NOT locked, and the screen says so (invariant H1).
enum AccountLockStatus {
  /// The server holds the enrolment: the account is locked.
  armed,

  /// Refused before anything was done: a LINKED device (the row exists and the
  /// DAK is not ours), an account that is already locked, or (door only) a
  /// status the server has not given yet. Invariant H2.
  notEligible,

  /// The DAK could not be minted and stored: no words were shown.
  mintFailed,

  /// The words screen closed without a confirmed stored copy.
  cancelled,

  /// The sealed copy is stored but the server never showed the first key
  /// bundle up (`no_published_identity` territory): nothing was enrolled.
  publishTimeout,

  /// The server refused the enrolment, or never answered it.
  enrolFailed,
}

/// The outcome of [armAccountLock] / [enrolAfterBackup].
@immutable
class AccountLockResult {
  const AccountLockResult(
    this.status, {
    this.error,
    this.backupStored = false,
  });

  final AccountLockStatus status;

  /// The server's refusal code (`already_enrolled`, `enroll_failed`, ...).
  final String? error;

  /// The sealed copy under the person's words is CONFIRMED stored, so a retry
  /// needs only [enrolAfterBackup] and must not ask for new words.
  final bool backupStored;

  bool get armed => status == AccountLockStatus.armed;
}

/// How long the sequence waits for the first key bundle to be published.
const Duration kLockPublishWait = Duration(seconds: 30);

/// How long it waits for the server's answer to the enrolment.
const Duration kLockEnrolWait = Duration(seconds: 20);

/// How long it waits for the status that settles a LOST enrolment answer.
const Duration kLockStatusWait = Duration(seconds: 6);

/// The ONE copy of the order of amendment (lxxviii) clause 4, used by the
/// Devices screen's "Włącz łączenie" and by the registration door:
///
///   words shown and one confirmed -> DAK minted and stored -> identity + DAK
///   sealed under the words and CONFIRMED stored by the server ([showWords]
///   returns true only then) -> the first key bundle is up -> ONLY THEN
///   `enrollDeviceAuthority`.
///
/// The DAK is minted BEFORE the words screen because the sealed copy carries
/// it. A failure at any step leaves the account not locked, never half-armed,
/// and a retry works: the minted DAK is kept (re-minting would orphan a blob
/// already sealed over it), and [enrolAfterBackup] re-runs only the tail.
///
/// [requireKnownNotLocked] (the door): refuse unless the server EXPLICITLY said
/// the account is not locked.
Future<AccountLockResult> armAccountLock({
  required LinkCeremonyController controller,
  required EncryptionProvider encryption,
  required Future<bool?> Function() showWords,
  bool requireKnownNotLocked = false,
  Duration publishWait = kLockPublishWait,
  Duration enrolWait = kLockEnrolWait,
  Duration statusWait = kLockStatusWait,
}) async {
  // H2: a linked device holds an identity a primary minted and never the DAK.
  // Linking needs the row, so `accountLocked == true` covers it, and a device
  // list that is enrolled while this install holds no DAK says the same.
  final locked = encryption.accountLocked;
  final linked =
      controller.listState == DeviceListState.enrolled &&
      controller.holdsDak == false;
  if (locked == true || linked || (requireKnownNotLocked && locked == null)) {
    return const AccountLockResult(AccountLockStatus.notEligible);
  }
  try {
    await controller.mintDak();
  } on Object catch (_) {
    // An unpersistable DAK must not walk the person through words whose
    // enrolment can only fail afterwards.
    return const AccountLockResult(AccountLockStatus.mintFailed);
  }
  final saved = await showWords();
  if (saved != true) {
    return const AccountLockResult(AccountLockStatus.cancelled);
  }
  return enrolAfterBackup(
    controller: controller,
    encryption: encryption,
    publishWait: publishWait,
    enrolWait: enrolWait,
    statusWait: statusWait,
  );
}

/// The tail of [armAccountLock], run once the sealed copy is confirmed stored:
/// wait for the first publish, enrol, and settle a lost answer by asking the
/// server instead of enrolling twice.
Future<AccountLockResult> enrolAfterBackup({
  required LinkCeremonyController controller,
  required EncryptionProvider encryption,
  Duration publishWait = kLockPublishWait,
  Duration enrolWait = kLockEnrolWait,
  Duration statusWait = kLockStatusWait,
}) async {
  // The server answers `no_published_identity` to an enrolment until the first
  // key bundle is up, and at sign-up the bundle is minted seconds before.
  final published = await _until(
    encryption,
    () => encryption.ownIdentityPublished,
    publishWait,
  );
  if (!published) {
    return const AccountLockResult(
      AccountLockStatus.publishTimeout,
      backupStored: true,
    );
  }
  await controller.enableLinking(platform: linkPlatformLabel());
  if (controller.enrolling) {
    await _until(controller, () => !controller.enrolling, enrolWait);
    // No answer came: free the marker so a retry can emit again.
    if (controller.enrolling) controller.abandonEnrolWait();
  }
  final error = controller.enrollError;
  if (error == null) {
    encryption.markAccountLocked();
    return const AccountLockResult(
      AccountLockStatus.armed,
      backupStored: true,
    );
  }
  // A lost answer is not a refusal: the row may exist. Ask, never re-enrol
  // blind (a second enrolment is `already_enrolled` and clears the DAK).
  if (error != 'already_enrolled') {
    encryption.refreshOwnAccountStatus();
    final settled = await _until(
      encryption,
      () => encryption.accountLocked == true,
      statusWait,
    );
    if (settled) {
      // The row exists: the lost answer was only the answer. Drop the error
      // line a screen would render, and re-read the list.
      controller
        ..enrollError = null
        ..refreshDeviceList();
      return const AccountLockResult(
        AccountLockStatus.armed,
        backupStored: true,
      );
    }
  }
  return AccountLockResult(
    AccountLockStatus.enrolFailed,
    error: error,
    backupStored: true,
  );
}

/// Builds the screen-scoped ceremony controller the arming sequence drives.
/// The caller registers it as the connection's provisioning sink (the
/// enrolment answer is routed there) and disposes it. Shared by the Devices
/// screen and the registration door so the two never differ.
LinkCeremonyController buildLinkCeremonyController({
  required ConnectionProvider connection,
  required EncryptionProvider encryption,
  required AuthProvider auth,
  required int userId,
}) {
  return LinkCeremonyController(
    userId: userId,
    emit: connection.emit,
    identity: encryption.linkGateway(),
    adoptSession: auth.adoptProvisionedSession,
    // (lxv)/(lxvii): the ceremony may dispose stale material — (lxiv)
    // mismatch or a lock-refused identity. Read live at blob time — the
    // predicate is the provider's, not a snapshot.
    staleDisposalAuthorized: () => encryption.linkDisposesStaleMaterial,
    reconnect: (accessToken) async {
      // `immediate`: the reconnect debounce would defer this to a timer and
      // return at once, so the rebind's await would resolve BEFORE the
      // socket carries the new device — the same reason the §6.2 rebind
      // passes it. Rate-limited by the ceremony itself, not the cooldown.
      await connection.connect(
        userId,
        accessToken,
        AppConfig.baseUrl,
        immediate: true,
      );
    },
  );
}

/// Completes true as soon as [done] holds (checked now and after every
/// notification of [source]), false when [limit] passes first. The timer is
/// always cancelled and the listener always removed.
Future<bool> _until(
  Listenable source,
  bool Function() done,
  Duration limit,
) {
  if (done()) return Future<bool>.value(true);
  final completer = Completer<bool>();
  Timer? timer;
  late final VoidCallback listener;
  void finish({required bool result}) {
    if (completer.isCompleted) return;
    source.removeListener(listener);
    timer?.cancel();
    completer.complete(result);
  }

  listener = () {
    if (done()) finish(result: true);
  };
  source.addListener(listener);
  timer = Timer(limit, () => finish(result: done()));
  return completer.future;
}

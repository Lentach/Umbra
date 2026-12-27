import 'dart:async';

import 'package:flutter/foundation.dart';

import '../config/app_config.dart';
import '../providers/auth_provider.dart';
import '../providers/connection_provider.dart';
import '../providers/encryption_provider.dart';
import '../services/device_link/dak_store.dart';
import '../services/device_link/identity_backup.dart';
import '../services/device_link/link_ceremony_controller.dart';
import '../services/recovery_phrase.dart';
import 'web_display_mode.dart';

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

  /// "Keep my words": the typed words do not open the stored copy (or are
  /// not twelve valid words). Nothing was sent.
  wrongWords,

  /// "Keep my words": the stored copy could not be fetched (network, server).
  /// Nothing was sent and nothing was minted.
  fetchFailed,

  /// "Keep my words": there is no stored copy these words could open.
  noStoredCopy,

  /// "Keep my words": the sealed copy under the words was not confirmed
  /// stored, so nothing was enrolled (H1).
  storeFailed,

  /// Another run of the arming sequence (the door, "Zabezpiecz konto", "keep
  /// my words" or the Devices button) is still going: nothing was done.
  busy,

  /// The server has not said, in time, whether the account is locked (or the
  /// own device list that would show whose key the lock holds did not
  /// verify). NOTHING was sent: an enrolment is never sent on a state that is
  /// unknown, because a second one over an enrolled account is refused and
  /// used to delete this phone's key.
  lockStateUnknown,

  /// The account IS locked, but the key that locks it is not this phone's
  /// (another install enrolled it, or this phone's key is gone). Nothing was
  /// sent; nothing here can be fixed by trying again.
  lockedWithoutKey,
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

/// How long the sequence waits for an EXPLICIT answer to "is the account
/// locked?" (before it sends anything, and after a lost enrolment answer).
/// Long enough to span a reconnect: every `socketReady` asks again, and the
/// answer to that completes the wait.
const Duration kLockStatusWait = Duration(seconds: 20);

/// True while ANY run of the arming sequence is going. The ONE in-flight
/// latch: the registration door, "Zabezpiecz konto", "keep my words" and the
/// Devices button all go through [armAccountLock] / [keepWordsAndArm] /
/// [enrolAfterBackup], and a second caller gets [AccountLockStatus.busy]
/// instead of a parallel run (two runs share ONE provisioning-sink slot and
/// could send two enrolments). Screens listen to it to show progress and to
/// hold back the entries that would start another run.
final ValueNotifier<bool> accountLockInFlight = ValueNotifier<bool>(false);

/// Test seam: a test that ends with a run still pending must not leave the
/// latch held for the next one.
@visibleForTesting
void resetAccountLockLatch() => accountLockInFlight.value = false;

Future<AccountLockResult> _latched(
  Future<AccountLockResult> Function() run,
) async {
  if (accountLockInFlight.value) {
    return const AccountLockResult(AccountLockStatus.busy);
  }
  accountLockInFlight.value = true;
  try {
    return await run();
  } finally {
    accountLockInFlight.value = false;
  }
}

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
}) => _latched(
  () => _armAccountLock(
    controller: controller,
    encryption: encryption,
    showWords: showWords,
    requireKnownNotLocked: requireKnownNotLocked,
    publishWait: publishWait,
    enrolWait: enrolWait,
    statusWait: statusWait,
  ),
);

Future<AccountLockResult> _armAccountLock({
  required LinkCeremonyController controller,
  required EncryptionProvider encryption,
  required Future<bool?> Function() showWords,
  required bool requireKnownNotLocked,
  required Duration publishWait,
  required Duration enrolWait,
  required Duration statusWait,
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
  return _enrolAfterBackup(
    controller: controller,
    encryption: encryption,
    publishWait: publishWait,
    enrolWait: enrolWait,
    statusWait: statusWait,
  );
}

/// The tail of [armAccountLock], run once the sealed copy is confirmed stored:
/// wait for the first publish, then ENROL ONLY ON A KNOWN "not locked".
///
/// Before anything is sent the server is asked, and an EXPLICIT fresh answer
/// is awaited (the cached state can predate an enrolment whose answer was
/// lost). Locked: nothing is sent; the lock is reported armed only when the
/// verified device list's DAK is the one THIS install holds, else
/// [AccountLockStatus.lockedWithoutKey]. No answer in time:
/// [AccountLockStatus.lockStateUnknown], nothing sent. A Retry runs this
/// again from the top, so it asks again too. The latch is shared with every
/// other run ([accountLockInFlight]).
Future<AccountLockResult> enrolAfterBackup({
  required LinkCeremonyController controller,
  required EncryptionProvider encryption,
  Duration publishWait = kLockPublishWait,
  Duration enrolWait = kLockEnrolWait,
  Duration statusWait = kLockStatusWait,
}) => _latched(
  () => _enrolAfterBackup(
    controller: controller,
    encryption: encryption,
    publishWait: publishWait,
    enrolWait: enrolWait,
    statusWait: statusWait,
  ),
);

Future<AccountLockResult> _enrolAfterBackup({
  required LinkCeremonyController controller,
  required EncryptionProvider encryption,
  required Duration publishWait,
  required Duration enrolWait,
  required Duration statusWait,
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
  // Never enrol blind: the account may already be enrolled, by an earlier
  // run of ours whose answer was lost, and a second enrolment would be
  // refused as `already_enrolled`.
  final before = await encryption.requestAccountLockStatus(statusWait);
  if (before == null) {
    return const AccountLockResult(
      AccountLockStatus.lockStateUnknown,
      backupStored: true,
    );
  }
  if (before) return _lockedAccountResult(controller, encryption, statusWait);
  // An old server's teardown after a keep-keys restore offered the device id
  // and list version the first enrolment must carry (item 13); otherwise the
  // first-enrolment defaults.
  final offer = encryption.owedEnrolment;
  await controller.enableLinking(
    platform: linkPlatformLabel(),
    deviceId: offer?.deviceId ?? 1,
    version: offer?.version ?? 1,
  );
  if (controller.enrolling) {
    await _until(controller, () => !controller.enrolling, enrolWait);
    // No answer came: free the marker so the state can be asked.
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
  // A lost answer is not a refusal: the row may exist. Ask and wait for an
  // explicit answer; never re-enrol on a guess.
  final after = await encryption.requestAccountLockStatus(statusWait);
  if (after == null) {
    return AccountLockResult(
      AccountLockStatus.lockStateUnknown,
      error: error,
      backupStored: true,
    );
  }
  if (after) return _lockedAccountResult(controller, encryption, statusWait);
  return AccountLockResult(
    AccountLockStatus.enrolFailed,
    error: error,
    backupStored: true,
  );
}

/// The account is locked: that is "armed" only when the key it is locked
/// with is the DAK THIS install holds (the verified own list says so). The
/// held DAK is never deleted here, and never replaced.
Future<AccountLockResult> _lockedAccountResult(
  LinkCeremonyController controller,
  EncryptionProvider encryption,
  Duration wait,
) async {
  final held = await controller.confirmHeldDakEnrolled(wait);
  if (held == true) {
    controller.enrollError = null;
    encryption.markAccountLocked();
    return const AccountLockResult(
      AccountLockStatus.armed,
      backupStored: true,
    );
  }
  return AccountLockResult(
    held == false
        ? AccountLockStatus.lockedWithoutKey
        : AccountLockStatus.lockStateUnknown,
    backupStored: true,
  );
}

/// Whether the "Zabezpiecz konto" offer (item 5) may be shown at all: a lock
/// platform, E2E up and the identity verdict settled, the server EXPLICITLY
/// said the account is not locked (H2: a linked device only exists on a
/// locked account), and THIS install's identity is the one the account
/// publishes ([EncryptionProvider.ownIdentityConfirmedPublished]: the server
/// acked this install's own upload and nothing replaced it since). A device
/// another login re-minted fails the last test, so it never seals ITS key
/// over the account's stored copy.
bool lockOfferPending(EncryptionProvider encryption) =>
    isLockPlatform() &&
    encryption.isE2EReady &&
    !encryption.needsDeviceLink &&
    !encryption.keepKeysPending &&
    !encryption.identityCheckUnavailable &&
    !encryption.awaitingIdentityVerdict &&
    encryption.accountLocked == false &&
    encryption.ownIdentityConfirmedPublished;

/// How long the sequence waits for the server's answer to `setRecoveryKey`.
const Duration kLockStoreWait = Duration(seconds: 6);

/// "Keep my words" (item 6): the account already has words and the person
/// types them instead of taking new ones.
///
/// H3: the typed words are PROVEN by opening the stored sealed copy locally
/// BEFORE anything is uploaded. A wrong word, a copy that cannot be opened
/// or a fetch that fails sends nothing and mints nothing (a failed fetch is
/// [AccountLockStatus.fetchFailed], never a fall-through to new words).
///
/// Then, in the order of [armAccountLock]: the DAK is minted, identity + DAK
/// are sealed under the SAME words and `setRecoveryKey` is CONFIRMED by the
/// server (H1), and only then [enrolAfterBackup]. Re-uploading restarts the
/// server's phrase-age clock (`createdAt`, `setRecoveryKey` in
/// `identity-reset.service.ts`): for 6 h the words cannot shorten a reset.
///
/// The stored copy may hold a DIFFERENT identity than this install (the
/// account signed in on a new install after saving its words, which minted
/// new keys). Opening it still proves the words, but sealing replaces the old
/// identity in the copy: [confirmReplaceCopy] is asked first (with `true` when
/// this install's own key could not be read, so the copy is not said to hold
/// OLDER keys) and a `false`
/// ends the run with nothing sent.
Future<AccountLockResult> keepWordsAndArm({
  required LinkCeremonyController controller,
  required EncryptionProvider encryption,
  required String typedWords,
  required Future<bool> Function({required bool ownKeyUnreadable})
  confirmReplaceCopy,
  IdentityBackupCodec? codec,
  Duration publishWait = kLockPublishWait,
  Duration enrolWait = kLockEnrolWait,
  Duration statusWait = kLockStatusWait,
  Duration storeWait = kLockStoreWait,
}) => _latched(
  () => _keepWordsAndArm(
    controller: controller,
    encryption: encryption,
    typedWords: typedWords,
    confirmReplaceCopy: confirmReplaceCopy,
    codec: codec,
    publishWait: publishWait,
    enrolWait: enrolWait,
    statusWait: statusWait,
    storeWait: storeWait,
  ),
);

Future<AccountLockResult> _keepWordsAndArm({
  required LinkCeremonyController controller,
  required EncryptionProvider encryption,
  required String typedWords,
  required Future<bool> Function({required bool ownKeyUnreadable})
  confirmReplaceCopy,
  required IdentityBackupCodec? codec,
  required Duration publishWait,
  required Duration enrolWait,
  required Duration statusWait,
  required Duration storeWait,
}) async {
  final locked = encryption.accountLocked;
  final linked =
      controller.listState == DeviceListState.enrolled &&
      controller.holdsDak == false;
  if (locked != false || linked || !encryption.ownIdentityConfirmedPublished) {
    return const AccountLockResult(AccountLockStatus.notEligible);
  }
  final phrase = RecoveryPhrase.normalize(typedWords);
  if (!RecoveryPhrase.isValid(phrase)) {
    return const AccountLockResult(AccountLockStatus.wrongWords);
  }
  final answer = await encryption.requestIdentityBackup();
  if (answer == null || (answer['exists'] != true && answer['error'] != null)) {
    // Unknown is not "no copy": nothing is sent, nothing is minted.
    return const AccountLockResult(AccountLockStatus.fetchFailed);
  }
  if (answer['exists'] != true) {
    return const AccountLockResult(AccountLockStatus.noStoredCopy);
  }
  final blob = answer['blob'];
  final salt = answer['salt'];
  final iterations = answer['iterations'];
  if (blob is! String || salt is! String || iterations is! int) {
    return const AccountLockResult(AccountLockStatus.fetchFailed);
  }
  final backupCodec = codec ?? IdentityBackupCodec();
  final IdentityBackupPayload opened;
  try {
    opened = await backupCodec.unseal(
      blob: blob,
      salt: salt,
      iterations: iterations,
      version: answer['version'] is int ? answer['version'] as int : 1,
      phrase: phrase,
    );
  } on IdentityBackupWrongPhrase {
    return const AccountLockResult(AccountLockStatus.wrongWords);
  } on Object catch (_) {
    return const AccountLockResult(AccountLockStatus.noStoredCopy);
  }
  final holdsOwn = await encryption.encryptionService.backupHoldsOwnIdentity(
    opened,
  );
  if (holdsOwn != true &&
      !await confirmReplaceCopy(ownKeyUnreadable: holdsOwn == null)) {
    return const AccountLockResult(AccountLockStatus.cancelled);
  }
  try {
    await controller.mintDak();
  } on Object catch (_) {
    return const AccountLockResult(AccountLockStatus.mintFailed);
  }
  final outcome = await sealAndStoreBackup(
    encryption: encryption,
    codec: backupCodec,
    phrase: phrase,
    storeWait: storeWait,
  );
  if (outcome != BackupStoreOutcome.stored) {
    return const AccountLockResult(AccountLockStatus.storeFailed);
  }
  return _enrolAfterBackup(
    controller: controller,
    encryption: encryption,
    publishWait: publishWait,
    enrolWait: enrolWait,
    statusWait: statusWait,
  );
}

/// How long [armAfterKeptKeys] waits for this install's re-uploaded bundle to
/// be acknowledged before it gives up.
const Duration kKeptKeysConfirmWait = Duration(seconds: 20);

/// Item 11: after a keep-keys restore on a lock platform, lock the account
/// with the SAME words, without asking for them twice. [typedWords] stay in
/// the caller's memory for this call only. It is [keepWordsAndArm] (H3 proof
/// of the words against the stored copy, DAK minted, identity + DAK re-sealed
/// and CONFIRMED stored, then the enrolment), after the restored identity is
/// confirmed published again (the restore's init pass asks the server once
/// more, and the offer to lock needs that answer).
Future<AccountLockResult> armAfterKeptKeys({
  required LinkCeremonyController controller,
  required EncryptionProvider encryption,
  required String typedWords,
  IdentityBackupCodec? codec,
  Duration confirmWait = kKeptKeysConfirmWait,
  Duration publishWait = kLockPublishWait,
  Duration enrolWait = kLockEnrolWait,
  Duration statusWait = kLockStatusWait,
  Duration storeWait = kLockStoreWait,
}) async {
  final confirmed = await _until(
    encryption,
    () => encryption.ownIdentityConfirmedPublished,
    confirmWait,
  );
  if (!confirmed) return const AccountLockResult(AccountLockStatus.notEligible);
  return keepWordsAndArm(
    controller: controller,
    encryption: encryption,
    typedWords: typedWords,
    // The copy was just adopted: it holds this install's own identity, so
    // there is nothing to replace and nothing to ask.
    confirmReplaceCopy: ({required ownKeyUnreadable}) async => false,
    codec: codec,
    publishWait: publishWait,
    enrolWait: enrolWait,
    statusWait: statusWait,
    storeWait: storeWait,
  );
}

/// Whether twelve words made on this phone now can move the account.
enum WordsCheck {
  /// They can: the account is not locked, or this phone holds the key it is
  /// locked with.
  ready,

  /// Nothing is known: the server did not say whether the account is locked,
  /// or the signed device list could not be had.
  unknown,

  /// The account is locked with a key this phone does not hold (a second
  /// device). Words made here would replace the good copy with one that opens
  /// nothing.
  otherPhone,
}

/// Says whether words made now can move the account, and makes this phone able
/// to where it can: after a start-over the new lock key waits in its pending
/// slot until the server's answer, and where that answer was lost the signed
/// device list is what names it. Asked BEFORE words are shown
/// (`RecoveryKeyScreen`) and again before they are sealed
/// ([sealAndStoreBackup]).
Future<WordsCheck> checkWordsCanMove({
  required EncryptionProvider encryption,
  Duration statusWait = kLockStatusWait,
}) async {
  final userId = encryption.encryptionService.activeUserId;
  if (userId == null) return WordsCheck.unknown;
  final store = DakStore();
  try {
    var locked = encryption.accountLocked;
    // A waiting key means an enrolment whose answer was never read, so a "not
    // locked" from before it may be old.
    if (locked == null ||
        (!locked && await store.readPending(userId: userId) != null)) {
      locked = await encryption.requestAccountLockStatus(statusWait);
    }
    if (locked == null) return WordsCheck.unknown;
    if (!locked) return WordsCheck.ready;
    final list = await encryption.getVerifiedDeviceList(
      userId,
      forceRefresh: true,
    );
    final dakPub = list.authorization?['dakPub'];
    if (dakPub is! String) return WordsCheck.unknown;
    final held = await store.promotePendingNamed(
      userId: userId,
      dakPub: dakPub,
    );
    return held == null ? WordsCheck.otherPhone : WordsCheck.ready;
  } on Object catch (_) {
    // No list, one that does not verify, a store that does not answer.
    return WordsCheck.unknown;
  }
}

/// How [sealAndStoreBackup] ended.
enum BackupStoreOutcome {
  /// The server CONFIRMED it stored verifier + sealed copy.
  stored,

  /// The server REFUSED the copy, or its state shows it does not hold this one.
  notStored,

  /// No answer came and the server's own copy could not be read either: the
  /// copy may or may not be stored. UNKNOWN, never "saved" (CONT-13).
  unconfirmed,

  /// The identity could not be exported or sealed: nothing was sent.
  sealFailed,

  /// [sealAndStoreBackup]'s `stillWanted` went false while sealing (the
  /// screen was closed): nothing was sent.
  abandoned,

  /// [checkWordsCanMove] could not tell ([WordsCheck.unknown]): nothing was
  /// sealed or sent.
  notNow,

  /// The account's lock key is on another phone ([WordsCheck.otherPhone]):
  /// nothing was sealed or sent.
  otherPhone,
}

/// The ONE copy of "seal the identity (+ DAK) under [phrase], send it with the
/// verifier, and wait for the server's confirmation" (H1: nothing is armed
/// before this returns [BackupStoreOutcome.stored]). Used by the words screen
/// (new words) and by [keepWordsAndArm] (the same words again).
///
/// Enrolment and later verification must derive from byte-identical strings,
/// so [phrase] is expected already normalised by the caller.
Future<BackupStoreOutcome> sealAndStoreBackup({
  required EncryptionProvider encryption,
  required IdentityBackupCodec codec,
  required String phrase,
  Duration storeWait = kLockStoreWait,
  Duration statusWait = kLockStatusWait,
  bool Function()? stillWanted,
}) async {
  switch (await checkWordsCanMove(
    encryption: encryption,
    statusWait: statusWait,
  )) {
    case WordsCheck.ready:
      break;
    case WordsCheck.unknown:
      return BackupStoreOutcome.notNow;
    case WordsCheck.otherPhone:
      return BackupStoreOutcome.otherPhone;
  }
  final SealedIdentityBackup sealed;
  try {
    final payload = await encryption.encryptionService
        .exportIdentityForBackup();
    sealed = await codec.seal(payload, phrase);
  } on Object catch (_) {
    return BackupStoreOutcome.sealFailed;
  }
  // Left during the seal (the route was closed under us): the person can no
  // longer see this phrase, so it must not replace the one they hold.
  if (stillWanted != null && !stillWanted()) return BackupStoreOutcome.abandoned;
  encryption
    ..clearRecoveryKeySetResult()
    ..setRecoveryKey(phrase, backup: sealed);
  final answered = await _until(
    encryption,
    () => encryption.recoveryKeySetResult != null,
    storeWait,
  );
  final result = encryption.recoveryKeySetResult;
  encryption.clearRecoveryKeySetResult();
  if (answered) {
    return result == true
        ? BackupStoreOutcome.stored
        : BackupStoreOutcome.notStored;
  }
  // No answer is UNKNOWN, not "not stored": the answer carries no request id
  // and the server may have stored the copy. Decide from the server's own
  // copy; if that cannot be read either, say so (CONT-13).
  final fromCopy = await _outcomeFromServerCopy(encryption, sealed, storeWait);
  final late = encryption.recoveryKeySetResult;
  encryption.clearRecoveryKeySetResult();
  // The read PROVED the server holds this exact seal (blob and salt): stored,
  // whatever a late answer says. The backend answers `success:false` only
  // when nothing was written, so a `false` beside this copy belongs to
  // another attempt (e.g. attempt A's insert losing to attempt B on first
  // enrolment). The phrase wrap is handed over once: not again when a late
  // `true` already minted it in `onRecoveryKeySet`.
  if (fromCopy == BackupStoreOutcome.stored) {
    encryption.recoveryKeyStoredByServerCopy(phrase, alreadyMinted: late == true);
    return BackupStoreOutcome.stored;
  }
  // Only when the read did NOT prove the copy does a late answer decide: true
  // is stored (`onRecoveryKeySet` already handled the wrap), false is not.
  // ACCEPTED RESIDUAL: a late `true` from an EARLIER attempt arriving during
  // this attempt's read counts as success although the read saw another
  // copy. That is harmless where the phrase is the same (the screen and
  // keep-words reuse the same words across retries), and the answer has no
  // request id to tell the attempts apart.
  if (late != null) {
    return late ? BackupStoreOutcome.stored : BackupStoreOutcome.notStored;
  }
  return fromCopy;
}

/// Reads the copy the server holds (`getIdentityBackup`) and compares it with
/// [sent]. Only a copy byte-for-byte the one just sent counts as stored: an
/// older copy proves nothing, and a read that fails or never answers is
/// [BackupStoreOutcome.unconfirmed].
Future<BackupStoreOutcome> _outcomeFromServerCopy(
  EncryptionProvider encryption,
  SealedIdentityBackup sent,
  Duration wait,
) async {
  final Map<String, dynamic>? answer;
  try {
    answer = await encryption.requestIdentityBackup(wait: wait);
  } on Object catch (_) {
    return BackupStoreOutcome.unconfirmed;
  }
  if (answer == null || answer['error'] != null) {
    return BackupStoreOutcome.unconfirmed;
  }
  if (answer['exists'] == true &&
      answer['blob'] == sent.blob &&
      answer['salt'] == sent.salt) {
    // The status flags learn of it at the next status; ask now.
    encryption.refreshOwnAccountStatus();
    return BackupStoreOutcome.stored;
  }
  return BackupStoreOutcome.notStored;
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
    // F4: the new device restores the server's contact backup; a friend
    // added within the 0-6 h upload delay must be in it.
    flushContactBackup: () => auth.contactBackup.flushOwedNow(),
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

/// Runs [run] with a screen-scoped ceremony controller registered as the
/// connection's provisioning sink (the enrolment answer is routed there) and
/// disposes it afterwards. The ONE copy of that wrapper for the screens that
/// drive [armAccountLock], [keepWordsAndArm] and [armAfterKeptKeys].
Future<T> withLockCeremony<T>({
  required ConnectionProvider connection,
  required AuthProvider auth,
  required EncryptionProvider encryption,
  required Future<T> Function(LinkCeremonyController controller) run,
}) async {
  final userId = connection.currentUserId ?? auth.currentUser!.id;
  final controller = buildLinkCeremonyController(
    connection: connection,
    encryption: encryption,
    auth: auth,
    userId: userId,
  );
  // A run already in flight owns the one sink slot ([accountLockInFlight]):
  // the run below is refused as busy by the same latch and must not displace
  // the sink the live run is waiting on.
  if (!accountLockInFlight.value) {
    connection.registerProvisioningSink(controller);
  }
  try {
    return await run(controller);
  } finally {
    connection.unregisterProvisioningSink(controller);
    controller.dispose();
  }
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

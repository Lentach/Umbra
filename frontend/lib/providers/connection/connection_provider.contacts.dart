part of '../connection_provider.dart';

// Extension methods on ConnectionProvider's own state: notifyListeners() is legitimate here.
// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

/// The contact store under a live session: open, re-open, the backup's
/// settle and the chat list's retry.
extension ConnectionContacts on ConnectionProvider {
  /// Opens the contact store for [userId], diagnosing and surviving a
  /// refusal: the session goes on with empty lists, and [contactStoreFailed]
  /// puts the reason above the chat list. Retried on every connect (a locked
  /// web vault opens after the unlock) and by [retryContactStore]; the
  /// durable diag is written once per distinct stage so reconnect churn
  /// cannot flood the 80-entry ring.
  Future<void> _openContactStore(int userId) async {
    final store = _contactStore;
    if (store == null) return;
    final before = _contactStoreUnavailable;
    try {
      await store.open(userId);
      _contactStoreUnavailable = null;
    } on ContactStoreUnavailable catch (e) {
      if (e.stage != _contactStoreUnavailable) {
        E2ePersistentDiag.record('CONTACT_STORE_UNAVAILABLE', {
          'stage': e.stage,
        });
      }
      _contactStoreUnavailable = e.stage;
    }
    if (_contactStoreUnavailable != before) notifyListeners();
  }

  /// Re-opens a contact store that is closed under a live session — a web
  /// vault unlocked after a re-lock or a locked boot, or a store that would
  /// not open ([retryContactStore]) — and lets everything that found it
  /// closed read it again. An open store is left alone: Android never
  /// revokes (wrapping is web-only), so an unlock there does no re-read.
  Future<void> _reopenContactStore() async {
    final uid = _currentUserId;
    final store = _contactStore;
    if (uid == null || store == null || store.isOpen) return;
    await _openContactStore(uid);
    // A slow one may outlive its sign-in: the store is another account's then.
    if (_currentUserId != uid || !store.isOpen) return;
    // A vault that booted locked left the box without a request queue.
    contactsArrived();
    // The connect skipped 4c on the closed store: without this the backup's
    // pending restore stays latched and nothing uploads until a reconnect.
    unawaited(_settleContactBackup());
    // Nor could it show the chats' messages.
    unawaited(_openRecordsEarly(uid, _connectGeneration));
  }

  /// Contacts were written, or could be read, later than this connect looked:
  /// everything that found none looks again. The lists show them, the box
  /// makes their queues, their devices are looked up (a text waits for that
  /// lookup), and what waited goes out.
  void contactsArrived() {
    _friendsProvider?.onContactsChanged();
    _conversationsProvider?.hydrateFromStore();
    _box?.storeOpened();
    _refreshBoxDeviceLists();
    _messagingProvider?.kickSendPumps();
  }

  /// A history file was read in: its contacts are looked at ([contactsArrived])
  /// and each chat gets the last line the file brought, as at a start.
  void historyArrived() {
    contactsArrived();
    unawaited(_messagingProvider?.applyStoredBoxLastMessages(again: true));
  }

  /// The server took a restore with the words ([token]: the session it goes on
  /// under). The copy of the contacts was read when the password was typed;
  /// the old phone may have written a newer one since. It is read again, and
  /// only then are the contacts written: they are added and never taken away,
  /// so somebody taken out meanwhile would come back. A read that fails or
  /// takes too long leaves the first copy.
  Future<void> _contactsAfterRestore(int userId, String? token) async {
    final backup = _contactBackup;
    if (backup != null && token != null) {
      await ConnectionProvider._withinBudget(
        backup.onSession(userId: userId, token: token),
        ConnectionProvider.kContactBackupRestoreBudget,
      );
    }
    if (_currentUserId == userId) await _settleContactBackup(restored: true);
  }

  /// Whether a page may still ask this install for the 12 words or for a code
  /// from the old phone. Only an install without keys gets one, and the app
  /// stays hidden until that is settled; none comes once the server said that
  /// the account is neither locked nor has its keys sealed under words. Words
  /// at work count too: their keys are on this phone before the server takes
  /// them, and a network that comes back in between must change nothing.
  Future<bool> _wordsMayBeAsked() async {
    final encryption = _encryptionProvider;
    final userId = _currentUserId;
    if (encryption == null || userId == null) return false;
    if (encryption.restoreUnfinished || encryption.keepKeysBusy) return true;
    if (encryption.isE2EReady) return false;
    if (encryption.accountLocked == false &&
        encryption.hasIdentityBackup == false) {
      return false;
    }
    return encryption.encryptionService.holdsNoIdentity(userId);
  }

  /// Applies the backup's pending restore (upgrade-only), then publishes what
  /// the store owes; until the restore is applied the backup refuses every
  /// upload. It needs the server's answer, an open store and the keys of this
  /// install. Each can come last, so each calls this when it has come
  /// ([ContactBackupService.onAnswer], every way a store opens, `onE2EReady`),
  /// and a call that is too early does nothing. So is one while a page may ask
  /// for the words ([_wordsMayBeAsked]): the copy is read again when they are
  /// taken ([restored]).
  Future<void> _settleContactBackup({bool restored = false}) async {
    final backup = _contactBackup;
    if (backup == null) return;
    if (!restored && await _wordsMayBeAsked()) return;
    final generation = _connectGeneration;
    if (await backup.applyRestore() > 0) {
      if (_connectGeneration != generation) return;
      contactsArrived();
    }
    if (_connectGeneration != generation) return;
    await backup.flushPending();
  }

  /// The contact store would not open this session for a reason other than
  /// a locked web vault (which the passcode gate already covers): on Android
  /// that is the encrypted store failing closed (hardening plan A3), and the
  /// lists are empty until it opens.
  bool get contactStoreFailed =>
      _contactStoreUnavailable != null && _contactStoreUnavailable != 'locked';

  /// The chat list's "try again" for [contactStoreFailed]. The E2E init of
  /// this connect (run at `socketReady`) read the same store, so it
  /// failed with it and is run again once the store is open. Before
  /// `socketReady` nothing is re-run: that event starts the init itself, and
  /// one earlier would emit before the server finished authenticating. A tap while a
  /// retry runs joins it: a second open overtaking the first would clear
  /// the failure while the store is still closed.
  Future<void> retryContactStore() =>
      _contactStoreRetry ??= _retryContactStore().whenComplete(
        () => _contactStoreRetry = null,
      );

  Future<void> _retryContactStore() async {
    await _reopenContactStore();
    final encryption = _encryptionProvider;
    if (_contactStore?.isOpen != true ||
        !_accountReady ||
        encryption == null ||
        encryption.isE2EReady) {
      return;
    }
    await encryption.retryE2EInit();
  }
}

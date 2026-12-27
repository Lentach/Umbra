import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/message_model.dart';
import '../services/account_enrolled_hint.dart';
import '../services/audio_cache_store.dart';
import '../services/auth_token_store.dart';
import '../services/box/box_media_store.dart';
import '../services/contacts/contact_backup_service.dart';
import '../services/box/box_media_url.dart';
import '../services/contacts/contact_store.dart' show kBoxRedeliveryWindow;
import '../services/e2e_lock_revoker.dart';
import '../services/encryption/prekey_identity.dart' show FriendFrameIdentity;
import '../services/encryption_service.dart';
import '../services/device_link/dak_store.dart';
import '../services/device_link/identity_backup.dart';
import '../services/device_link/link_ceremony_controller.dart'
    show EncryptionServiceLinkGateway, linkPlatformLabel;
import '../services/device_list/device_list_cache.dart';
import '../services/device_list/device_list_canonical.dart';
import '../services/device_list/device_authority_engine.dart';
import '../services/passcode_unlock_gate.dart';
import '../services/recovery_phrase.dart';
import '../services/server_clock.dart';
import '../utils/e2e_diag_log.dart';
import '../utils/e2e_persistent_diag.dart';
import '../utils/message_expiry.dart' show kExpiryPurgeGrace;
import '../utils/message_ids.dart';
import '../utils/boot_markers.dart';
import '../utils/secure_store_probe.dart';

part 'encryption/encryption_provider.keep_keys.dart';

/// E114m: the shortest gap between two lookups of one friend's list that a
/// PEER-driven event buys (a rebuild request, a newer-list claim), per process.
/// One minute is the cooldown amendment (xvi) gave the in-band refetch.
/// EVERY lookup sets the floor the
/// next one meets, the first of the process and a carried one included
/// (E114o). A person's act (the verify dialog, acknowledging a key) is paced
/// by the person and meets neither floor nor cap.
const Duration kBoxRelookupFloor = Duration(minutes: 1);

/// E114m: how many handle lookups of one friend's list PEER- or SERVER-DRIVEN
/// events may buy in one process, besides the first-sight lookup and the
/// carried one (E114l). A reset recovery costs about three, all but the first
/// a person's act and not counted here; the cap only has to stop a loop from
/// spending one-time pre-keys of the friend's devices without end.
const int kBoxRelookupCap = 6;

/// E114p: how many times in a row a friend's list lookup that NOBODY ANSWERED
/// (a timeout, a dropped socket) is asked again by the next fetch, with no
/// token, no floor and no cap: it is the same lookup, and the event that
/// bought it had already dropped the list. Three reaches past the box
/// refresh's first backoff steps (5 s, 30 s, 2 min); the next lookup an event
/// buys starts the count over.
const int kBoxLookupRetries = 3;

/// Issue #208: the stored session's device id and the one this install's
/// material is stamped for, when they differ (a previous device life).
typedef _DeviceLifeIds = ({int session, int stamped});

/// EncryptionProvider — owns all E2E encryption state, initialization,
class EncryptionProvider extends ChangeNotifier {
  EncryptionProvider({
    EncryptionService? service,
    IdentityBackupCodec? backupCodec,
    DakStore? dakStore,
    DateTime Function()? clock,
  }) : _encryptionService = service ?? EncryptionService(),
       _clock = clock ?? DateTime.now,
       _backupCodec = backupCodec ?? IdentityBackupCodec(),
       _dakStore = dakStore ?? DakStore() {
    // Register on the process-wide lock seam. Last one built wins, which in
    // production means the only one; [dispose] deregisters itself so a widget
    // test cannot leave a torn-down provider wired to the next test's lock.
    _revoker
      ..onRevoke = revokeForPasscodeLock
      ..onRestore = restoreAfterPasscodeUnlock;
    // Decision 152: an unverified friend's new key was accepted from an
    // artifact. The address that artifact just built a session for is fresh;
    // the friend's other addresses were keyed to the replaced identity.
    // The service writes the durable rebuild intents BEFORE the anchor moves
    // (it asks which addresses we know); this hook does the in-RAM half.
    _encryptionService.knownAddressesOf = (peerId) => {
      ...?_deviceListCache.cached(peerId)?.liveDeviceIds,
    };
    _encryptionService.onPeerAutoAccepted = (peerId, deviceId) {
      final others = <int>{1, ...?_deviceListCache.cached(peerId)?.liveDeviceIds}
        ..remove(deviceId);
      // The tap's own accept (`confirmCalmKey`) just refreshed this list:
      // dropping it again would owe a second lookup of the friend, and each
      // lookup spends one of its one-time pre-keys. On the SEND path (no tap
      // is running) the drop is an ordinary event's, under the floor and the
      // cap: only a tap is a person's act that may owe an unfloored lookup.
      if (!_calmConfirming.contains(peerId)) {
        invalidateDeviceList(peerId);
      }
      for (final other in others) {
        markSessionRebuild(peerId, deviceId: other);
      }
      _e2eFlowLog('PEER_IDENTITY_AUTO_ACCEPTED', {
        'peerId': peerId,
        'deviceId': deviceId,
      });
    };
  }

  final E2eLockRevoker _revoker = E2eLockRevoker.instance;

  /// Seals/unseals the (lxxviii) phrase backup. Injectable: the test binding
  /// has no webcrypto native, and the restore tests are about the state
  /// machine, not the cipher.
  final IdentityBackupCodec _backupCodec;

  /// The persisted DAK, for the restore's post-rebind list re-sign.
  final DakStore _dakStore;

  /// The clock the friend-lookup floor ([kBoxRelookupFloor], E114m) reads;
  /// injectable so a test can move time.
  final DateTime Function() _clock;

  static void _e2eFlowLog(String step, [Map<String, dynamic>? data]) {
    E2eDiagLog.add(step, data ?? {});
    if (kDebugMode) debugPrint('[E2E-FLOW] $step | ${data ?? {}}');
  }

  // ---------- E2E Encryption State ----------
  final EncryptionService _encryptionService;

  /// The one EncryptionService instance, for the §5.1 link ceremony's
  /// identity gateway (services/device_link). Screens must not use this to
  /// bypass provider state.
  EncryptionService get encryptionService => _encryptionService;
  bool _e2eInitialized = false;
  final Map<(int, int), Completer<Map<String, dynamic>>> _pendingPreKeyFetches =
      {};

  /// In-flight `ensureSession` fetch-and-build per (userId, deviceId). A
  /// second caller joins it until the session is BUILT, not just until the
  /// bundle arrived: a caller arriving between the two used to see no session
  /// and no pending fetch, fetch again, and the server refuses a repeat fetch
  /// for the same pair inside its interval without an answer — a 10 s timeout
  /// that cost a wiped device its first queue handoff (native, 10-27).
  final Map<(int, int), Future<void>> _sessionBuilds = {};

  /// In-flight identity PROBES (amendment (xlvii) clause 3) — a raw bundle read
  /// that builds no session.
  ///
  /// Deliberately NOT [_pendingPreKeyFetches]. `ensureSession` joins an
  /// in-flight build and returns once it built the session; a probe owner
  /// builds nothing, so sharing the map would leave a joiner with no session
  /// AND with its force-rebuild flag already consumed.
  final Map<(int, int), Completer<Map<String, dynamic>>>
  _pendingIdentityProbes = {};
  bool _generatingMoreKeys = false;

  /// (userId, deviceId) addresses whose sessions should be force-rebuilt on
  /// the next ensureSession call for that address.
  final Set<(int, int)> _forceSessionRebuild = {};

  /// Cache of decrypted messages by id. Used when history decrypt hits
  /// DuplicateMessageException (session already advanced by live messages).
  final Map<int, MessageModel> _decryptedContentCache = {};

  /// Callback to emit socket events. Set by [ConnectionProvider] via [setEmitCallback].
  void Function(String event, dynamic data)? _emit;

  int? _currentUserId;

  /// Called after E2E init/re-upload completes so [MessagingProvider] can retry history decrypt.
  void Function()? onE2EReady;

  /// Called whenever a verified device list is dropped
  /// ([invalidateDeviceList]: a rebuild request, an adopted identity, the
  /// own `deviceListChanged`, a restore, a decrypt-time recheck). Set by
  /// `ConnectionProvider`: a box send never looks a list up
  /// (metadata-privacy decision 21), so the box refresh looks it up again.
  void Function(int userId)? onDeviceListInvalidated;

  /// Called with the box attachment urls (`box:<id>`) of records a purge
  /// destroyed — timer, delete-for-me, clear history: every path
  /// ends in [purgeLocalPlaintext]. The record held the only key, so this
  /// device's copy goes too (item 3 / media wiring, decision 40). Set by
  /// `MessagingProvider`, which owns the copies.
  void Function(List<String> boxMediaUrls)? onBoxMediaDestroyed;

  // ---------- Public Getters ----------

  /// Whether the E2E encryption layer has been initialized for the current user.
  bool get isE2EReady => _e2eInitialized;

  /// Whether more one-time pre-keys are currently being generated.
  bool get isGeneratingMoreKeys => _generatingMoreKeys;

  /// True when this session generated a brand-new Signal identity (fresh install or
  /// storage loss). All messages encrypted for the old identity are unrecoverable.
  bool get hadIdentityReset => _encryptionService.needsKeyUpload;

  /// Whether a new account identity was minted since this was last asked
  /// (our queues must be handed to every friend again, decision B); asking
  /// consumes it.
  bool takeIdentityMinted() {
    final minted = _encryptionService.identityMinted;
    _encryptionService.identityMinted = false;
    return minted;
  }

  /// True when initialization REFUSED to start because the server already
  /// holds a bundle for this login's device while the stored identity is
  /// missing or damaged. E2E is down and stays down until the device is linked
  /// from the primary (§5.1) or a reset completes (§6.2) — there is no local
  /// remedy (amendment (lxxi)). Distinct from a transient init failure
  /// precisely so the UI can say so and offer the way out instead of looping
  /// forever on `[encrypted]`.
  bool get identityIncomplete => _identityIncomplete;
  bool _identityIncomplete = false;

  // ---------- Keep-keys decision (lock by default, item 10) ----------

  /// True while a fresh install of a NOT-locked account whose keys the server
  /// holds sealed under the 12 words waits for the person to type them or to
  /// continue without. No identity is minted and nothing is uploaded while it
  /// holds; it is memory only, so a restart asks again. Cleared by
  /// [continueWithoutWords] and [finishKeepKeys].
  bool get keepKeysPending => _keepKeysPending;
  bool _keepKeysPending = false;

  /// "Continue without the words" was chosen: the next init mints as before.
  bool _mintWithoutWords = false;

  /// A [restoreKeptKeys] run is going.
  bool get keepKeysBusy => _keepKeysBusy;
  bool _keepKeysBusy = false;

  /// The device id and list version the server OFFERED for an enrolment of an
  /// account that is not locked (an old server's teardown after a restore). It
  /// is never enrolled from automatically: only the arming sequence, with the
  /// words in hand, spends it.
  ({int deviceId, int version})? get owedEnrolment => _owedEnrolment;
  ({int deviceId, int version})? _owedEnrolment;

  /// (lxxiii) clause 3: the guard's UNKNOWN outcome, previously flagless. The
  /// server could not be asked whether this account already has keys, so
  /// neither minting nor declaring the identity damaged is safe — the gate
  /// renders its "checking" state instead of a keyless shell. Set in the
  /// UNKNOWN catch of the E2E init, cleared by any other init outcome and by
  /// a disconnect (the next connect re-runs the init anyway).
  bool get identityCheckUnavailable => _identityCheckUnavailable;
  bool _identityCheckUnavailable = false;
  void _setIdentityCheckUnavailable(bool value) {
    if (_identityCheckUnavailable == value) return;
    _identityCheckUnavailable = value;
    notifyListeners();
  }

  /// Re-runs the E2E init the connect path runs — the gate's "Try again"
  /// for the UNKNOWN state. Same serialized entry as a reconnect, so a retry
  /// racing a connect simply waits its turn.
  Future<void> retryE2EInit() async {
    final userId = _currentUserId;
    if (userId == null) return;
    await initializeE2E(userId);
  }

  /// Peers whose Signal identity key changed under us. A reinstall looks
  /// identical to a server swapping the bundle, so the user is told rather
  /// than silently re-trusted.
  Set<int> get peersWithChangedIdentity =>
      _encryptionService.peersWithChangedIdentity;

  /// Peers whose session build the (xxxix)/(lv) account-anchor gate REFUSED
  /// this run. Renders the red pill regardless of the (lxxix) demotion
  /// setting: a refusal blocks sending, so it must always have a visible
  /// door to the ceremony. Change notifications ride the service's
  /// onPeerIdentityChanged wire, same as the warning set.
  Set<int> get peersRefusedIdentity => _encryptionService.peersRefusedIdentity;

  /// Friends with a frame held unread under an identity other than their
  /// pinned one (plan B3): the chat says messages wait until it is accepted.
  Set<int> get peersWithHeldMessages => _encryptionService.peersHeldForIdentity;

  /// Called once the user accepted a friend's changed identity while frames
  /// of it were held, after the session state the old key poisoned was
  /// dropped: the box reader offers the journal again.
  FutureOr<void> Function(int peerId)? onHeldFramesReleased;

  /// The account anchor of `peerId` moved (the person confirmed the key): an
  /// address tagged with the new identity may now be current, so the send
  /// pump looks again.
  void Function(int peerId)? onAnchorMoved;

  /// Reads the frames a confirmed calm hold of [peerId] kept back, and
  /// completes once they are read (the friend's handoff included).
  Future<void> drainReleasedFrames(int peerId) async =>
      onHeldFramesReleased?.call(peerId);

  /// Delegates to [EncryptionService.holdForeignFrame].
  Future<void> holdForeignFrame(int userId, String ciphertext) =>
      _encryptionService.holdForeignFrame(userId, ciphertext);

  /// Friends whose new-key PreKey frame is held CALMLY (decision 152, option
  /// C): the chat shows a neutral "tap to receive" line, never the red bar.
  Set<int> get peersCalmHeld => _encryptionService.peersCalmHeld;

  /// Delegates to [EncryptionService.calmHoldEligible].
  Future<bool> calmHoldEligible(int userId) =>
      _encryptionService.calmHoldEligible(userId);

  /// Delegates to [EncryptionService.holdCalm].
  void holdCalm(int userId) {
    _encryptionService.holdCalm(userId);
    notifyListeners();
  }

  /// Delegates to [EncryptionService.releaseCalm]: the calm hold ended
  /// without a confirmed key (the friendship ended).
  void releaseCalm(int userId) {
    _encryptionService.releaseCalm(userId);
    notifyListeners();
  }

  /// Friends whose calm key is being confirmed by the person's tap right now:
  /// the lookup that tap made is the one lookup it owes.
  final Set<int> _calmConfirming = <int>{};

  /// The tap on a calm hold: CONFIRMS [frameIdentityBase64] for [peerId] from a
  /// fresh served bundle for [deviceId] — a person's act, so the only place a
  /// foreign-key frame may cause a lookup (decision 153). Nothing is accepted
  /// unless the served bundle carries exactly the frame's key AND its signed
  /// pre-key verifies under it (M2); then the session is built from that same
  /// bundle through `buildSession`'s trust point (pre-swap note stamped
  /// [noteAtMs]) and the held frames drain. [CalmConfirm.refused]: the held
  /// frame must turn into the visible hold. [CalmConfirm.transient]: nothing
  /// could be checked; the calm hold stays.
  Future<CalmConfirm> confirmCalmKey(
    int peerId,
    int deviceId,
    String frameIdentityBase64, {
    required int noteAtMs,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    if (!_e2eInitialized || _currentUserId == null) return CalmConfirm.transient;
    // Account-scoped: a switch while the tap waits abandons its result.
    final epoch = _initEpoch;
    final Map<String, dynamic> bundle;
    try {
      if (isBoxOnlyPeer?.call(peerId) ?? false) {
        // A person's act owes one fresh handle lookup (no floor, no cap, not
        // counted against the peer-event cap); it refreshes the served
        // bundles BEFORE anything reads one.
        invalidateDeviceList(peerId, byPerson: true);
        await getVerifiedDeviceList(peerId, forceRefresh: true);
        final served = servedBundleFor?.call(peerId, deviceId);
        if (served == null) return CalmConfirm.refused; // the device is absent
        bundle = served;
      } else {
        bundle = await _fetchBundleAnswer(peerId, deviceId, timeout);
      }
    } on DeviceListVerificationException {
      return CalmConfirm.refused;
    } on Object catch (e) {
      _e2eFlowLog('CALM_CONFIRM_FAILED', {'peerId': peerId, 'error': '$e'});
      return CalmConfirm.transient;
    }
    if (epoch != _initEpoch) return CalmConfirm.transient;
    // M2: the served key must BE the frame's key, proven by its signature,
    // before any session work.
    if (!_encryptionService.bundleProvesIdentity(bundle, frameIdentityBase64)) {
      return CalmConfirm.refused;
    }
    var refused = false;
    _calmConfirming.add(peerId);
    try {
      await _encryptionService.buildSession(
        peerId,
        bundle,
        deviceId: deviceId,
        expectedIdentityBase64: await _accountIdentityAnchor(
          peerId,
          skipDeviceId: deviceId,
        ),
        acceptNoteAtMs: noteAtMs,
      );
    } on AccountIdentityMismatch {
      refused = true;
    } on Object catch (e) {
      // A libsignal-internal failure after the accept leaves the proven key
      // pinned; the next ensureSession builds against it (S6).
      _e2eFlowLog('CALM_CONFIRM_BUILD_FAILED', {'peerId': peerId, 'error': '$e'});
    } finally {
      _calmConfirming.remove(peerId);
    }
    if (epoch != _initEpoch) return CalmConfirm.transient;
    if (await _encryptionService.peerTofuIdentityBase64(peerId) !=
        frameIdentityBase64) {
      return refused ? CalmConfirm.refused : CalmConfirm.transient;
    }
    if (epoch != _initEpoch) return CalmConfirm.transient;
    _encryptionService.releaseCalm(peerId);
    _e2eFlowLog('CALM_CONFIRMED', {'peerId': peerId, 'deviceId': deviceId});
    // The held frames are drained by the caller once it dropped its calm
    // hold ([drainReleasedFrames]): the drain answers on the friend's queue.
    notifyListeners();
    return CalmConfirm.confirmed;
  }

  /// Whether the user verified [peerId]'s current key (key-bound).
  Future<bool> isPeerVerified(int peerId) =>
      _encryptionService.isPeerVerified(peerId);

  /// The user compared [peerId]'s fingerprints and confirms them.
  Future<bool> markPeerVerified(
    int peerId, {
    required String expectedIdentityBase64,
  }) async {
    final marked = await _encryptionService.markPeerVerified(
      peerId,
      expectedIdentityBase64: expectedIdentityBase64,
    );
    notifyListeners();
    return marked;
  }

  /// The instants (ms) of key changes accepted automatically for [peerId],
  /// drawn in the chat as permanent system lines.
  List<int> peerKeyChangeLog(int peerId) =>
      _encryptionService.keyChangeLogOf(peerId);

  /// Removes [peerId]'s (or every) accepted-key-change line with the chat's
  /// local messages.
  Future<void> forgetKeyChangeLog({int? peerId}) =>
      _encryptionService.forgetKeyChangeLog(peerId: peerId);

  /// One-shot muted key-change notes (amendment (lxxix)): peerId → ISO-8601
  /// instant of the auto-acknowledged change. Rendered as a calm system line
  /// while [keyChangeWarnings] is off; persisted so it survives a reload.
  Map<int, String> get peerKeyChangeNotes =>
      _encryptionService.peerKeyChangeNotes;

  /// (lxxxiv): the chat moved past [peerId]'s muted note recorded at
  /// [occurredAt]; forget it durably (compare-and-remove — a fresher note
  /// survives). The service's callback (`onPeerIdentityChanged`) notifies.
  Future<void> dismissPeerKeyChangeNote(
    int peerId, {
    required String occurredAt,
  }) => _encryptionService.dismissPeerKeyChangeNote(
    peerId,
    occurredAt: occurredAt,
  );

  /// (lxxix): whether the user opted back into manual key-change
  /// confirmation. Wired from `SettingsProvider` (ConversationsScreen
  /// initState); default matches the spec default (warnings demoted).
  set keyChangeWarnings(bool Function() predicate) {
    _encryptionService.keyChangeWarnings = predicate;
  }

  /// ISO-8601 instant of the last server-reported replacement of this
  /// account's key bundle by ANOTHER session (Phase 0a takeover alarm), or
  /// null. Drives the account-level notice; persisted until dismissed.
  String? get ownIdentityReplacedAt => _encryptionService.ownIdentityReplacedAt;

  /// The pending pre-key fetch completers, keyed by (userId, deviceId).
  Map<(int, int), Completer<Map<String, dynamic>>> get pendingPreKeyFetches =>
      _pendingPreKeyFetches;

  // ---------- Emit Callback ----------

  /// Wire the socket emit callback so EncryptionProvider can send events
  /// without depending on SocketService directly.
  void setEmitCallback(void Function(String event, dynamic data) emit) {
    _emit = emit;
  }

  // ---------- Public Interface ----------

  /// Encrypt plaintext for the given recipient [deviceId] (default 1).
  /// Delegates to [EncryptionService.encrypt].
  Future<String> encrypt(
    int recipientId,
    String plaintext, {
    int deviceId = 1,
    bool Function(String? remoteIdentity)? admit,
  }) async {
    try {
      return await _encryptionService.encrypt(
        recipientId,
        plaintext,
        deviceId: deviceId,
        admit: admit,
      );
    } catch (_) {
      notifyListeners();
      rethrow;
    }
  }

  /// Decrypt ciphertext from the given sender's [deviceId]. [messageId] binds
  /// the one-shot Signal decrypt to its durable raw replay record.
  ///
  /// [deviceId] is the SENDING device (the row's `originDeviceId`), because the
  /// pairwise session is keyed by the address that produced the ciphertext.
  /// Defaulting it to 1 would decrypt a linked device's envelope against the
  /// wrong ratchet — a Bad MAC, or a PreKey message clobbering the device-1
  /// session. Delegates to [EncryptionService.decrypt].
  Future<String> decrypt(
    int senderId,
    String ciphertext, {
    int? messageId,
    int deviceId = 1,
    void Function(String? remoteIdentity)? onIdentity,
  }) async {
    try {
      return await _encryptionService.decrypt(
        senderId,
        ciphertext,
        messageId: messageId,
        deviceId: deviceId,
        onIdentity: onIdentity,
      );
    } catch (_) {
      notifyListeners();
      rethrow;
    }
  }

  /// Whether [ciphertext] may come from one of this account's own devices —
  /// the check a sibling frame passes BEFORE [decrypt] (a request queue is
  /// public). Delegates to [EncryptionService.carriesOwnIdentity].
  Future<bool> carriesOwnIdentity(String ciphertext) =>
      _encryptionService.carriesOwnIdentity(ciphertext);

  /// Whether [ciphertext] from [userId]'s [deviceId] would replace this
  /// device's session with it — the check a sibling's PreKey message and a
  /// friend's on the box pass before [decrypt] (decision 37, item 5).
  /// Delegates to [EncryptionService.preKeyWouldReplaceSession].
  Future<bool> preKeyWouldReplaceSession(
    int userId,
    int deviceId,
    String ciphertext,
  ) => _encryptionService.preKeyWouldReplaceSession(
    userId,
    deviceId,
    ciphertext,
  );

  /// Whether [ciphertext] from [userId]'s [deviceId] is a PreKey message
  /// from a device that minted a new identity since our session with it was
  /// built — a friend's device that lost its storage (decision 88). Asked
  /// before [decrypt]. Delegates to
  /// [EncryptionService.preKeyFromNewIdentitySession].
  Future<bool> preKeyFromNewIdentity(
    int userId,
    int deviceId,
    String ciphertext,
  ) => _encryptionService.preKeyFromNewIdentitySession(
    userId,
    deviceId,
    ciphertext,
  );

  /// Who can have sealed friend [userId]'s frame on our public request
  /// queue — the check a friend's queue handoff passes BEFORE [decrypt]
  /// (item 5). Delegates to [EncryptionService.friendFrameIdentityOf].
  Future<FriendFrameIdentity> friendFrameIdentity(
    int userId,
    String ciphertext,
  ) => _encryptionService.friendFrameIdentityOf(userId, ciphertext);

  /// The remote identity (base64) of the session with [peerId]'s [deviceId]:
  /// for a whisper, the identity it was authenticated under. Delegates to
  /// [EncryptionService.sessionRemoteIdentity].
  Future<String?> sessionRemoteIdentity(int peerId, {int deviceId = 1}) =>
      _encryptionService.sessionRemoteIdentity(peerId, deviceId: deviceId);

  /// [peerId]'s pinned account identity (base64) without an await; null when
  /// none. Delegates to [EncryptionService.accountAnchorSync].
  String? accountAnchorSync(int peerId) =>
      _encryptionService.accountAnchorSync(peerId);

  /// Wires [EncryptionService.onBeforeAnchorMoves] (stamp-before-move) and
  /// [EncryptionService.onAccountAnchorPinned] (tag at first pin).
  void wireAnchorTags({
    required Future<bool> Function(int peerId, String oldAnchorBase64)
    beforeAnchorMoves,
    required void Function(int peerId, String identityBase64) anchorPinned,
  }) {
    _encryptionService
      ..onBeforeAnchorMoves = beforeAnchorMoves
      ..onAccountAnchorPinned = anchorPinned;
  }

  /// Ensure a Signal session exists with [recipientId]'s [deviceId]
  /// (default 1 — the pre-multi-device address). If not, fetches that
  /// device's pre-key bundle from the server (via emit callback) and builds a
  /// session. Uses a Completer with 10s timeout.
  Future<void> ensureSession(int recipientId, {int deviceId = 1}) async {
    if (!_e2eInitialized || _currentUserId == null) {
      throw StateError('E2E not initialized or user not authenticated');
    }
    final addressKey = (recipientId, deviceId);
    final needsRebuild = _forceSessionRebuild.remove(addressKey);
    final hasSession = await _encryptionService.hasSession(
      recipientId,
      deviceId: deviceId,
    );
    _e2eFlowLog('SESSION_ENSURE', {
      'recipientId': recipientId,
      'deviceId': deviceId,
      'hasSession': hasSession,
      'needsRebuild': needsRebuild,
    });
    if (hasSession && !needsRebuild) {
      // The force-rebuild mark was consumed by the caller whose
      // rebuild is still in flight, so this caller sees a session and no
      // intent. That session is the one being replaced: wait for the rebuild
      // instead of handing it back.
      final rebuilding = _sessionBuilds[addressKey];
      if (rebuilding != null) await rebuilding;
      return;
    }

    // Rebuild = build OVER the existing record, never delete it first.
    // libsignal's processPreKeyBundle archives the current ratchet state
    // itself (libsignal_protocol_dart 0.7.4 session_builder.dart:139) and
    // persists the record in one storeSession write, so the peer's in-flight
    // messages on the old state still decrypt via the archived-states
    // iteration in decryptFromSignal. The deleteSession that used to live
    // here wiped current + all 40 archived states and turned every in-flight
    // old-session message into a permanent Bad-MAC loss (msg 8489 class).
    if (needsRebuild && hasSession) {
      _e2eFlowLog('SESSION_ARCHIVED_FOR_REBUILD', {'recipientId': recipientId});
    }

    // A friendship made over the box (owner decision 52) is never named to
    // the server by a bundle fetch: its sessions are built from the bundle a
    // search answer served ([servedBundleFor]), under the same anchor check
    // as a fetched one. None held: the session cannot be built — never a
    // fetch.
    if (isBoxOnlyPeer?.call(recipientId) ?? false) {
      // Same single flight as the fetch path: a second caller
      // during a forced rebuild joins it instead of sealing on the old session.
      final inFlight = _sessionBuilds[addressKey];
      final build = inFlight ?? _buildServedSession(recipientId, deviceId);
      if (inFlight == null) {
        _sessionBuilds[addressKey] = build;
        build
            .whenComplete(
              () => _sessionBuilds.removeWhere(
                (key, running) => key == addressKey && identical(running, build),
              ),
            )
            .ignore();
      }
      try {
        await build;
      } catch (_) {
        if (needsRebuild) _forceSessionRebuild.add(addressKey);
        rethrow;
      }
      return;
    }

    final inFlight = _sessionBuilds[addressKey];
    final build = inFlight ?? _fetchAndBuildSession(recipientId, deviceId);
    if (inFlight == null) {
      _sessionBuilds[addressKey] = build;
      build
          .whenComplete(
            () => _sessionBuilds.removeWhere(
              (key, running) => key == addressKey && identical(running, build),
            ),
          )
          .ignore();
    }
    // (lix) The in-memory intent is consumed at the top of this method for
    // dedup, but that consumption is scoped to THIS ATTEMPT. A throw used to
    // leave `needsRebuild` false for every later call in the process, so
    // `hasSession` short-circuited at the early return above and handed back
    // the very session the rebuild existed to replace. A malicious server
    // reaches that deterministically by never answering `fetchPreKeyBundle`,
    // and the (lvi) refusal now throws here by design. A joiner keeps its own
    // intent the same way. The DURABLE intent is untouched: it was already
    // correct, and it is what makes the next PROCESS safe.
    try {
      await build;
    } catch (_) {
      if (needsRebuild) _forceSessionRebuild.add(addressKey);
      rethrow;
    }
  }

  /// The served-bundle half of [ensureSession] for a box-only peer, run once
  /// per address at a time ([_sessionBuilds]).
  Future<void> _buildServedSession(int recipientId, int deviceId) async {
    final bundle = servedBundleFor?.call(recipientId, deviceId);
    if (bundle == null) {
      throw StateError(
        'no served bundle for box peer $recipientId device $deviceId',
      );
    }
    await _encryptionService.buildSession(
      recipientId,
      bundle,
      deviceId: deviceId,
      expectedIdentityBase64: await _accountIdentityAnchor(
        recipientId,
        skipDeviceId: deviceId,
      ),
    );
    _e2eFlowLog('SESSION_BUILT_SERVED', {
      'recipientId': recipientId,
      'deviceId': deviceId,
    });
    await _encryptionService.clearSessionRebuild(recipientId, deviceId);
  }

  /// The fetch-and-build half of [ensureSession], run once per address at a
  /// time ([_sessionBuilds]).
  Future<void> _fetchAndBuildSession(int recipientId, int deviceId) async {
    final addressKey = (recipientId, deviceId);
    final completer = Completer<Map<String, dynamic>>();
    _pendingPreKeyFetches[addressKey] = completer;

    _e2eFlowLog('SESSION_FETCH_EMIT', {
      'recipientId': recipientId,
      'deviceId': deviceId,
    });
    // deviceId is omitted for 1 (the server default), so an older server that
    // predates the field keeps answering — rollout order is server first.
    _emit?.call('fetchPreKeyBundle', {
      'userId': recipientId,
      if (deviceId != 1) 'deviceId': deviceId,
    });

    // The timeout fails the SHARED completer: every caller that joined this
    // build fails with it instead of waiting forever ([_expireShared]).
    _expireShared(
      completer,
      const Duration(seconds: 10),
      drop: () {
        if (identical(_pendingPreKeyFetches[addressKey], completer)) {
          _pendingPreKeyFetches.remove(addressKey);
        }
      },
      error: () => TimeoutException(
        'Pre-key bundle fetch timed out for user $recipientId '
        'device $deviceId',
      ),
    );
    final bundle = await completer.future;

    await _encryptionService.buildSession(
      recipientId,
      bundle,
      deviceId: deviceId,
      expectedIdentityBase64: await _accountIdentityAnchor(
        recipientId,
        skipDeviceId: deviceId,
      ),
    );
    debugPrint(
      '[E2E] Session established with userId=$recipientId deviceId=$deviceId',
    );
    _e2eFlowLog('SESSION_BUILT', {
      'recipientId': recipientId,
      'deviceId': deviceId,
    });
    // Only NOW is the durable intent satisfied (amendment (xlviii) clause 1).
    // The in-memory flag is consumed at the top of [ensureSession] so
    // concurrent callers do not each rebuild, but the persisted one must
    // survive until a session actually exists — a throw or a kill between
    // those two points has to leave the intent standing, or the poisoned
    // session is reused silently on the next launch.
    await _encryptionService.clearSessionRebuild(recipientId, deviceId);
  }

  /// Builds a FRESH session with [userId]'s device [deviceId] from a
  /// [bundle] a SEARCH answer served (metadata-privacy slice (f), E15b) —
  /// under the same anchor check [ensureSession] applies to a fetched
  /// bundle — so the next message to it is a PreKey message whatever an
  /// earlier friendship left (libsignal archives that state, it is not
  /// lost). A friendship made over the box never fetches a bundle: the
  /// server does not know the pair, and a fetch would name it.
  Future<void> buildSessionFromServedBundle(
    int userId,
    int deviceId,
    Map<String, dynamic> bundle,
  ) async {
    if (!_e2eInitialized || _currentUserId == null) {
      throw StateError('E2E not initialized or user not authenticated');
    }
    await _encryptionService.buildSession(
      userId,
      bundle,
      deviceId: deviceId,
      expectedIdentityBase64: await _accountIdentityAnchor(
        userId,
        skipDeviceId: deviceId,
      ),
    );
    _e2eFlowLog('SESSION_BUILT_SERVED', {
      'recipientId': userId,
      'deviceId': deviceId,
    });
  }

  /// The identity key already trusted for [recipientId] — from any of its
  /// devices other than [skipDeviceId], else from the ACCOUNT anchor — or null
  /// only when this device has never trusted this account at all.
  ///
  /// This is the anchor [EncryptionService.buildSession] checks the served
  /// bundle against (spec §12 amendments (xxxix) and (lvi)). §3 guarantees every
  /// device of an account shares one identity key, so ANY key we have already
  /// trusted for the account answers for all of them.
  ///
  /// Sourced from the VERIFIED device list, never from a fixed device slot:
  /// ids are never reused and a post-§6.2 account has no device 1, so anchoring
  /// on device 1 would find nothing exactly for the accounts that just survived
  /// a takeover — handing the attacker back the silent-trust path this check
  /// exists to close. Falls back to the cached list only; deliberately does NOT
  /// fetch, because this runs inside session setup and a network round trip
  /// here would deadlock against the fetch that triggered it.
  ///
  /// [skipDeviceId] is excluded FROM THE PER-DEVICE SCAN because that is the
  /// very address being built: on a REBUILD it already holds the old key, and
  /// comparing the bundle to itself would make the check vacuous while also
  /// blocking the legitimate account-wide key rotation that the same-address
  /// alarm exists to report. It does NOT apply to the account anchor, which is
  /// account-scoped by (xlvi) and so has no device to skip.
  ///
  /// A null return means genuine first contact with the ACCOUNT, which is
  /// irreducibly TOFU. A failed READ is not an absence and throws ((lxii)).
  Future<String?> _accountIdentityAnchor(
    int recipientId, {
    required int skipDeviceId,
  }) async {
    // (lxi) THE ACCOUNT ANCHOR WINS. (lvi) had this backwards — it scanned
    // per-device rows first and used the anchor only as a fallback — and the
    // reason for that order is OBSOLETE, not merely arguable: (xxxix) preferred
    // the scan because this helper was then a hardcoded `(peer, device 1)` slot,
    // and (xlvi) has since made it account-scoped.
    //
    // The two sources have opposite trust properties. The account anchor moves
    // ONLY on human acknowledgement. A per-device row is overwritten
    // unconditionally by `saveIdentity` from inside `isTrustedIdentity`, which
    // is TOFU and accepts any key an admitted inbound ciphertext presents. So
    // scanning first let a server-delivered ciphertext CHOOSE the expectation
    // this gate then compares the served bundle against — poison `(P, 2)`,
    // trigger a rebuild of `(P, 1)`, and the gate compares the attacker's key
    // to the attacker's key and BUILDS, with only a dismissible banner. That is
    // the disposition (xxxix) and (lvi) both reject in writing, and it
    // contradicts `isTrustedIdentity`'s own rule that a forged key "can never
    // quietly become the thing the I7 chain trusts".
    final anchor = await _encryptionService.peerAccountAnchorForGate(
      recipientId,
    );
    if (anchor != null) return anchor;

    // No account anchor: fall back to a per-device row. Reached for a peer this
    // device knew before (xlvi) made the anchor account-scoped, and for one
    // whose anchor never landed. Weaker, but strictly better than no
    // expectation at all — which is what made the gate vacuous for almost
    // every send before (lvi).
    final verified = cachedDeviceList(recipientId);
    final candidates = <int>[
      for (final device in verified?.devices ?? const [])
        if (device.deviceId != skipDeviceId) device.deviceId,
    ];
    for (final candidateId in candidates) {
      final identity = await _encryptionService.peerIdentityAt(
        recipientId,
        candidateId,
      );
      if (identity != null) return identity;
    }
    return null;
  }

  /// Whether the session for [recipientId]'s [deviceId] should be force-rebuilt.
  bool needsSessionRebuild(int recipientId, {int deviceId = 1}) {
    return _forceSessionRebuild.contains((recipientId, deviceId));
  }

  /// Remove [recipientId]'s [deviceId] from the force-rebuild set.
  void clearSessionRebuild(int recipientId, {int deviceId = 1}) {
    _forceSessionRebuild.remove((recipientId, deviceId));
  }

  /// Mark [recipientId]'s [deviceId] for session force-rebuild on next
  /// ensureSession.
  void markSessionRebuild(int recipientId, {int deviceId = 1}) {
    _forceSessionRebuild.add((recipientId, deviceId));
  }

  // ---------- Verified device lists (T4 C2, spec §5.2) ----------

  /// Per-account verified device lists (I7-chain-checked, rollback-pinned).
  final DeviceListCache _deviceListCache = DeviceListCache();

  /// Pending `getDeviceList` answers, keyed by userId — only the caller's own.
  /// The completer carries the raw `authorization` map (null = non-enrolled) —
  /// verification happens in [DeviceListCache.adopt], never on the server's
  /// bare word.
  final Map<int, Completer<Map<String, dynamic>?>> _pendingDeviceListFetches =
      {};

  /// Which device THIS session is, as the server reported it on `socketReady`
  /// (spec §5.3). Defaults to 1 — a token predating the claim, and every
  /// single-device account, is device 1 (§8).
  int _ownDeviceId = 1;

  int get ownDeviceId => _ownDeviceId;

  /// Whether [ownDeviceId] is the SERVER's answer rather than the §8 default.
  ///
  /// Load-bearing for self-sync (spec §12 amendment (xii)): between connect and
  /// `socketReady` a real device 2 still reads [ownDeviceId] as 1, so any
  /// device-scoped decision taken in that window mis-scopes. A row whose origin
  /// cannot yet be compared must be left alone — deferring a render is safe,
  /// guessing is not, because treating this device's OWN send as a foreign-origin
  /// row would attempt to decrypt a ciphertext this device produced and burn the
  /// only plaintext copy on `[Decryption failed]`.
  bool _ownDeviceIdConfirmed = false;

  bool get ownDeviceIdConfirmed => _ownDeviceIdConfirmed;

  /// Records the server's answer. The client cannot derive this itself, and a
  /// fan-out send needs it: it addresses every OTHER device of the account for
  /// self-sync and must NEVER address its own origin device (the server
  /// refuses that as `self_envelope_for_origin_device`).
  void setOwnDeviceId(int deviceId) {
    // Set BEFORE the no-op guard: device 1 being told it is device 1 is still
    // the server confirming the value.
    _ownDeviceIdConfirmed = true;
    if (deviceId != _ownDeviceId) _ownDeviceId = deviceId;
    // (lxiv) clause 2: the confirmed id must agree with the id this install's
    // material was provisioned for — checked on EVERY confirm because the
    // reconnect path skips _initializeE2EInner and its gate.
    unawaited(_verifyMaterialDeviceStamp(deviceId));
  }

  /// True when the server-confirmed device id contradicts the (lxiv)
  /// material-device stamp: this install's Signal material was provisioned
  /// for a DIFFERENT device id (the revoked-device-signs-back-in shape).
  /// E2E duty is refused while set; the way out is the §5.1 link ceremony.
  bool get deviceMaterialMismatch => _deviceMaterialMismatch;
  bool _deviceMaterialMismatch = false;

  Future<void> _verifyMaterialDeviceStamp(int deviceId) async {
    if (!_e2eInitialized) return; // the init path runs its own gate
    final ok = await _encryptionService.confirmMaterialDeviceId(deviceId);
    if (ok) return;
    _deviceMaterialMismatch = true;
    _e2eInitialized = false;
    E2ePersistentDiag.record('E2E_DEVICE_MISMATCH', {
      'sessionDeviceId': deviceId,
    });
    _e2eFlowLog('E2E_DEVICE_MISMATCH', {'sessionDeviceId': deviceId});
    notifyListeners();
  }

  /// The device id the STORED session names (`AuthTokenStore`, shared by
  /// every tab of a web install). The one reader for both providers:
  /// `ConnectionProvider.setProviders` may replace it (a test seam).
  Future<int?> Function() storedSessionDeviceId = () =>
      AuthTokenStore().readSessionDeviceId();

  /// Issue #208: this install's material is stamped for a device id the
  /// stored session does not name — the device it used to be (revoked, or
  /// signed out and back in onto the primary's id). Both ids, or null when
  /// the install is not a previous life. Read from local storage only, so it
  /// is known before the socket, and without the TOFU stamp of
  /// [EncryptionService.confirmMaterialDeviceId]. Unreadable = not stale.
  Future<_DeviceLifeIds?> _previousDeviceLifeIds(
    int userId,
  ) async {
    final session = await storedSessionDeviceId();
    if (session == null) return null;
    final stamped = await _encryptionService.materialDeviceStamp(userId);
    if (stamped == null || stamped == session) return null;
    return (session: session, stamped: stamped);
  }

  /// Issue #208: whether this install is a previous device life of the
  /// signed-in account ([_previousDeviceLifeIds]). It gates like a (lxiv)
  /// mismatch ([needsDeviceLink], [linkDisposesStaleMaterial]) but is known
  /// from local storage at once, so `AuthGate` shows the link gate from the
  /// first frame instead of the chat list until `socketReady`. Kept apart
  /// from [deviceMaterialMismatch] because every fresh connect clears that
  /// one; this one belongs to the account and the stored session, is
  /// re-read by every E2E init (a link or a reset disposal clears the stamp)
  /// and forgotten at logout ([forgetPreviousDeviceLife]).
  bool get previousDeviceLife => _previousLife?.stale ?? false;

  /// The account [previousDeviceLife] was last read for; `AuthGate` keeps
  /// the shell hidden until it names the signed-in user.
  int? get previousLifeCheckedFor => _previousLife?.userId;

  /// The last verdict and whom it is for; null = not read since logout.
  ({int userId, bool stale})? _previousLife;
  Future<void>? _previousLifeCheck;

  /// Issue #208: the install held no identity for the signed-in account
  /// when its life was read ([EncryptionService.holdsNoIdentity]) — a
  /// brand-new install, or one that lost its keys. Its gate verdict needs
  /// the server, so `AuthGate` keeps the shell hidden behind the boot
  /// honeycomb until E2E is ready, the gate is due, or the check is
  /// unavailable; [kIdentityVerdictWait] caps the wait. Without it a
  /// password login on a new device painted the chat list for a few
  /// seconds before the gate.
  bool get awaitingIdentityVerdict =>
      _keylessBootFor != null &&
      _keylessBootFor == _previousLife?.userId &&
      !_identityVerdictWaitSpent &&
      !_identityVerdictIn;
  bool get _identityVerdictIn =>
      _e2eInitialized || needsDeviceLink || identityCheckUnavailable;
  static const Duration kIdentityVerdictWait = Duration(seconds: 20);
  int? _keylessBootFor;
  bool _identityVerdictWaitSpent = false;
  Timer? _identityVerdictTimer;

  /// Reads [previousDeviceLife] for [userId] once (joins a read in flight).
  /// Local reads only, bounded, so a storage read that hangs costs the boot
  /// screen three seconds, never the app.
  Future<void> checkPreviousDeviceLife(int userId) {
    return _previousLifeCheck ??= () async {
      try {
        final ids = await _previousDeviceLifeIds(
          userId,
        ).timeout(const Duration(seconds: 3), onTimeout: () => null);
        final keyless = await _encryptionService
            .holdsNoIdentity(userId)
            .timeout(const Duration(seconds: 3), onTimeout: () => false);
        if (keyless) _awaitIdentityVerdict(userId);
        _notePreviousDeviceLife(userId, ids);
      } finally {
        _previousLifeCheck = null;
      }
    }();
  }

  void _awaitIdentityVerdict(int userId) {
    if (_identityVerdictIn) return;
    _keylessBootFor = userId;
    _identityVerdictWaitSpent = false;
    _identityVerdictTimer?.cancel();
    _identityVerdictTimer = Timer(kIdentityVerdictWait, () {
      _identityVerdictWaitSpent = true;
      notifyListeners();
    });
  }

  /// The keyless boot wait ends for good at the first verdict (E2E ready,
  /// gate due, check unavailable): its timer must not outlive it.
  @override
  void notifyListeners() {
    if (_identityVerdictTimer != null && _identityVerdictIn) {
      _identityVerdictTimer!.cancel();
      _identityVerdictTimer = null;
      _keylessBootFor = null;
    }
    super.notifyListeners();
  }

  void _notePreviousDeviceLife(
    int userId,
    _DeviceLifeIds? ids,
  ) {
    final stale = ids != null;
    final found = stale && !previousDeviceLife;
    if (found) {
      _e2eFlowLog('E2E_PREVIOUS_DEVICE_LIFE', {
        'userId': userId,
        'sessionDeviceId': ids.session,
        'materialDeviceId': ids.stamped,
      });
    }
    if (_previousLife == (userId: userId, stale: stale)) return;
    _previousLife = (userId: userId, stale: stale);
    notifyListeners();
    if (found) onPreviousDeviceLife?.call();
  }

  /// Issue #208: set by `ConnectionProvider` — this install was just found
  /// to be a previous device life ([previousDeviceLife]); its old queues are
  /// deleted at once, not at the link.
  void Function()? onPreviousDeviceLife;

  /// Re-reads, from local storage, whether this install is still a previous
  /// device life of [userId] — the delete's last word before it runs.
  Future<bool> stillPreviousDeviceLife(int userId) async =>
      await _previousDeviceLifeIds(userId) != null;

  /// Issue #208 (owner, 2026-11-04): whether the device id this install's
  /// material is stamped for is revoked — what makes a previous device life
  /// a NEW device. A live secondary that signed out and back in gates too
  /// ([previousDeviceLife]) but was never unlinked: its phrase restore keeps
  /// its history and its queues stay until it is linked. From the account's
  /// SERVED list, unverified, as the restore's tombstone read takes it: it
  /// only chooses whether this install keeps its own store. An account with
  /// no list (never enrolled) has no live secondary. Null: no answer.
  Future<bool?> stampedDeviceRevoked(int userId) async {
    final stamped = await _encryptionService.materialDeviceStamp(userId);
    if (stamped == null) return false;
    try {
      final answer = await _fetchDeviceListAnswer(
        userId,
        const Duration(seconds: 10),
      );
      final canonical = answer?['listCanonical'];
      if (canonical is! String || canonical.isEmpty) return true;
      return !parseCanonicalDeviceList(base64Decode(canonical)).devices.any(
        (d) => d.deviceId == stamped && d.revokedAtMs == null,
      );
    } on Object {
      return null;
    }
  }

  /// Logout: the next session may name another device.
  void forgetPreviousDeviceLife() {
    _previousLife = null;
    _keylessBootFor = null;
    _identityVerdictTimer?.cancel();
    _identityVerdictTimer = null;
  }

  /// Issue #208: tears down everything the app holds of this account's
  /// current device life (box and its queues, contact store, chat lists) —
  /// set by `ConnectionProvider` — before the link adopt, a restore or a
  /// reset's disposal wipes its storage; the reconnect that follows starts
  /// the new life from an empty store, as a fresh install does.
  Future<void> Function()? onFreshDeviceLife;

  /// The `beforeWipe` of every path into a new device life (the link
  /// adopt, a stale restore, a reset's disposal): see [onFreshDeviceLife].
  /// The decrypt caches and the peer lists name records of the old life.
  /// The voice-note cache — old plaintext that no wipe of the account
  /// namespace reaches — goes best effort: local ids never repeat across
  /// lives (`ContactStore.localIdCounterKey`), so a file left behind is old
  /// plaintext on disk, never a new message's audio.
  Future<void> prepareFreshDeviceLife() async {
    await onFreshDeviceLife?.call();
    try {
      await AudioCacheStore.clear();
    } on Object catch (e) {
      E2ePersistentDiag.record('FRESH_LIFE_AUDIO_CLEAR_FAILED', {
        'error': e.runtimeType.toString(),
      });
    }
    _decryptedContentCache.clear();
    _forceSessionRebuild.clear();
    _deviceListCache.clear();
    _forgetFriendLookups();
    _e2eFlowLog('E2E_FRESH_DEVICE_LIFE', {});
  }

  /// The §5.1 link ceremony's identity gateway, for every screen that runs
  /// one: the adopt starts a fresh device life ([prepareFreshDeviceLife]).
  EncryptionServiceLinkGateway linkGateway() => EncryptionServiceLinkGateway(
    _encryptionService,
    beforeWipe: prepareFreshDeviceLife,
  );

  /// The cached verified list for [userId], or null when none is held.
  VerifiedDeviceList? cachedDeviceList(int userId) =>
      _deviceListCache.cached(userId);

  /// Drop the cached list (e.g. on `deviceListChanged` for the own account).
  /// The rollback pin survives. No send refetches it: every drop goes through
  /// here so [onDeviceListInvalidated] sees it, and the box refresh behind
  /// that callback does the refetch.
  ///
  /// A FRIEND's list ([listIsByHandle]) is refetched by one handle lookup, which
  /// spends a one-time pre-key of every live device of the friend (E114a), so
  /// the drop is only made when that lookup is owed and may be made: an event
  /// buys one more per friend, floored and capped (E114m, [_owedRelookup]).
  /// Where none may be, the held list stands — a dropped one would leave the
  /// friend with none until a restart — and the box refresh still runs.
  /// [byPerson]: a person's act caused it (acknowledging a new key): the held
  /// list is known wrong, so it is dropped whatever the budget says, and the
  /// lookup it owes has no floor.
  void invalidateDeviceList(int userId, {bool byPerson = false}) {
    if (listIsByHandle(userId) && !_owedRelookup(userId, byPerson: byPerson)) {
      _e2eFlowLog('DEVICE_LIST_KEPT', {'userId': userId});
    } else {
      _deviceListCache.invalidate(userId);
    }
    onDeviceListInvalidated?.call(userId);
  }

  /// The verified device list for [userId] — cached, else fetched
  /// (`getDeviceList` for the caller's own id, one handle lookup for a peer,
  /// [_fetchDeviceListAnswer]), I7-verified BEFORE anything is trusted, and
  /// cached.
  ///
  /// Fail-closed (falsification 9): a timeout, a missing TOFU identity, a peer
  /// that cannot be looked up, or a failed chain THROWS. The caller must fail
  /// the send — an enrolled peer must never silently degrade to device 1. The
  /// only single-device answer is the server's explicit `authorization: null`
  /// (non-enrolled account).
  Future<VerifiedDeviceList> getVerifiedDeviceList(
    int userId, {
    bool forceRefresh = false,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    if (!_e2eInitialized || _currentUserId == null) {
      throw StateError('E2E not initialized or user not authenticated');
    }
    if (!forceRefresh) {
      final held = _deviceListCache.cached(userId);
      if (held != null) return held;
    }
    final answer = await _fetchDeviceListAnswer(userId, timeout);
    return _adoptDeviceListAnswer(userId, answer);
  }

  /// Accounts whose carried list could not be judged without the server and
  /// already cost this process its one lookup (E50a).
  final Set<int> _carriedLookupSpent = {};

  /// Friends owed one more handle lookup of their list (E114m): an event
  /// dropped it ([invalidateDeviceList]) or the verify dialog wants the key the
  /// server serves now, and no lookup has answered it yet. The value is whether
  /// a PERSON caused it, which has no floor. One token per friend however many
  /// events arrive; a lookup in flight answers the events that arrive meanwhile.
  final Map<int, bool> _relookupOwed = {};

  /// When each friend's last event-bought lookup went out, and how many this
  /// process made ([kBoxRelookupFloor], [kBoxRelookupCap]).
  final Map<int, DateTime> _relookupAt = {};
  final Map<int, int> _relookups = {};

  /// How many lookups of each friend's list in a row got no answer, until one
  /// does or the next one an event buys starts the count over (E114p).
  final Map<int, int> _lookupFailures = {};

  /// The account identity each friend's last handle lookup served this
  /// process, and when: what the verify dialog shows without asking again
  /// ([_servedIdentityByHandle]). UNTRUSTED, like every served identity.
  final Map<int, ({String identity, DateTime at})> _servedIdentity = {};

  /// Whether an event may buy friend [userId] another lookup now: under the cap
  /// and past the floor. A PERSON's act ([byPerson]: acknowledging a key, the
  /// verify dialog) is never refused: it is paced by the person (a key compared
  /// out of band), it cannot loop, and a refusal after the acknowledgement had
  /// dropped the list would leave the friend with none until a restart (found
  /// on the step 4 drive, after six events had spent the cap).
  bool _relookupAvailable(int userId, {bool byPerson = false}) {
    if (byPerson) return true;
    if ((_relookups[userId] ?? 0) >= kBoxRelookupCap) return false;
    final at = _relookupAt[userId];
    return at == null || _clock().difference(at) >= kBoxRelookupFloor;
  }

  /// An event dropped, or wants, friend [userId]'s list. True: a handle lookup
  /// is owed it (the first of the process needs no token), so the held list may
  /// go; false: none may be made now, the held list stands. A person's act is
  /// always owed (the list is known wrong) and always allowed.
  bool _owedRelookup(int userId, {bool byPerson = false}) {
    if (!_boxListLookupSpent.contains(userId)) return true;
    if (!_relookupAvailable(userId, byPerson: byPerson)) return false;
    _relookupOwed[userId] = byPerson || (_relookupOwed[userId] ?? false);
    return true;
  }

  /// Whether a handle lookup of friend [userId] may go out now, spending its
  /// budget (E114a, E114m): the first of the process always may; every later
  /// one needs an event that owes it and [_relookupAvailable]. Only the
  /// lookups events bought count toward [kBoxRelookupCap]; EVERY one — the
  /// first and a carried one too — sets the floor the next peer-driven event
  /// meets (E114o). A lookup nobody answered is asked again with none of
  /// that, [kBoxLookupRetries] times in a row (E114p): it is the same lookup,
  /// and the event that bought it may already have dropped the list.
  bool _takeLookup(int userId) {
    final unanswered = _lookupFailures[userId];
    if (unanswered != null && unanswered <= kBoxLookupRetries) {
      _relookupOwed.remove(userId);
      return true;
    }
    if (_boxListLookupSpent.add(userId)) {
      _relookupOwed.remove(userId);
    } else {
      final byPerson = _relookupOwed[userId];
      if (byPerson == null || !_relookupAvailable(userId, byPerson: byPerson)) {
        return false;
      }
      _relookupOwed.remove(userId);
      if (!byPerson) _relookups[userId] = (_relookups[userId] ?? 0) + 1;
      E2ePersistentDiag.record('BOX_LIST_RELOOKUP', {
        'userId': userId,
        'n': _relookups[userId] ?? 0,
        if (byPerson) 'by': 'person',
      });
    }
    _relookupAt[userId] = _clock();
    _lookupFailures.remove(userId);
    return true;
  }

  /// Friend [userId]'s lookup got no answer (a timeout, a dropped socket): the
  /// next fetch asks again, [kBoxLookupRetries] times in a row at most
  /// ([_takeLookup]). The durable line: `n` the lookups in a row nobody
  /// answered, `retry` whether another is owed.
  void _lookupUnanswered(int userId) {
    final n = (_lookupFailures[userId] ?? 0) + 1;
    _lookupFailures[userId] = n;
    E2ePersistentDiag.record('BOX_LIST_LOOKUP_UNANSWERED', {
      'userId': userId,
      'n': n,
      'retry': n <= kBoxLookupRetries,
    });
  }

  /// A new account: no lookup budget, owed lookup or served identity of the
  /// last one carries over.
  void _forgetFriendLookups() {
    _carriedLookupSpent.clear();
    _boxListLookupSpent.clear();
    _relookupOwed.clear();
    _relookupAt.clear();
    _relookups.clear();
    _lookupFailures.clear();
    _servedIdentity.clear();
  }

  /// Whether a peer's verified list is kept across restarts (decision 51:
  /// a box peer's). Wired by `ConnectionProvider` from the contact store;
  /// unwired, nothing a server served is kept.
  bool Function(int userId)? keepsDeviceListFor;

  /// Whether `userId` is a friendship made over the box, or a request
  /// pending over it (metadata-privacy slice (f), owner decision 52): the
  /// server does not know the pair, and no lookup of this device may name it
  /// — no `fetchPreKeyBundle`, no `getDeviceList`. Wired by
  /// `ConnectionProvider` from the contact store.
  bool Function(int userId)? isBoxOnlyPeer;

  /// Whether `userId`'s device list is never asked of the server by id: a
  /// friend (decision 114, E114a), box-made or from before the box. Its list
  /// is the one held, else one search of its handle ([lookupBoxPeerList]).
  /// Bundles are not touched by this — [isBoxOnlyPeer] still decides those.
  /// Wired by `ConnectionProvider` from the contact store; unwired,
  /// [isBoxOnlyPeer] alone decides.
  bool Function(int userId)? listsByHandle;

  /// Whether [userId]'s list is looked up by handle and never by id: a friend
  /// ([listsByHandle]) or a box-only peer ([isBoxOnlyPeer]).
  bool listIsByHandle(int userId) =>
      (listsByHandle?.call(userId) ?? false) ||
      (isBoxOnlyPeer?.call(userId) ?? false);

  /// The bundle a search answer served for a box-only peer's device
  /// (`ContactBoxOrigin.bundles`), which [ensureSession] builds from.
  Map<String, dynamic>? Function(int userId, int deviceId)? servedBundleFor;

  /// A friend's `authorization` record (E114a: box-made or not), from one
  /// `searchUsers` of its handle — the one lookup design §4.2 keeps for a
  /// friend whose list this device does not hold (E15h). Throws when nothing
  /// answered.
  Future<Map<String, dynamic>?> Function(int userId)? lookupBoxPeerList;

  final Map<int, Future<Map<String, dynamic>?>> _boxListLookups = {};

  /// [userId]'s account as a search answer served it — or as an own
  /// sibling relayed that answer (metadata-privacy slice (f), E15b/E15d/
  /// E15e): its [identityKey] and DAK-signed [authorization], the server's
  /// word, which is what the old path trusts when it fetches a bundle. The
  /// list is I7-verified under [identityKey] — or under the anchor held, which
  /// must BE [identityKey] — adopted as the list the server served (E50a's
  /// DAK pin), and kept across restarts (decision 51). Then [identityKey]
  /// becomes the account anchor when none is held — BEFORE the list is
  /// adopted, so a key another answer pinned meanwhile refuses this one
  /// without leaving its list (and version floor) behind. Throws, adopting
  /// nothing, when another key is pinned (a key change is a human's call,
  /// (xlvi)), the list does not verify, or the account changed meanwhile —
  /// unless [replaceStaleAnchor]: the caller knows the account is no longer a
  /// contact at all (decision 112), so a pinned key is a leftover of a
  /// friendship that ended, and the served key replaces it once the list
  /// verifies under it. One exception to "adopting nothing": a list refused on
  /// a version floor that another answer raised during the pin throws with
  /// the anchor already pinned.
  Future<VerifiedDeviceList> adoptServedAccount(
    int userId, {
    required String identityKey,
    required Map<String, dynamic>? authorization,
    bool replaceStaleAnchor = false,
  }) async {
    if (!_e2eInitialized ||
        _currentUserId == null ||
        userId == _currentUserId) {
      throw StateError('served account $userId: E2E not ready');
    }
    // The account this answer was read for: a switch during the awaits below
    // (the anchor read, the pin) must not land its list in the next account.
    final epoch = _initEpoch;
    // One spelling for the comparison and the pin: the stored anchor is the
    // canonical base64 of the key's bytes, a served one may be spelled
    // otherwise (padding, url-safe) and must not read as a key change.
    final String served;
    try {
      served = base64Encode(base64Decode(base64.normalize(identityKey)));
    } on FormatException {
      throw DeviceListVerificationException(userId, 'served_identity_invalid');
    }
    // What the server serves for this friend NOW, kept before any check: the
    // verify dialog shows it after the very lookup that refused it (a key
    // change is exactly the mismatch below), without a lookup of its own.
    if (listIsByHandle(userId)) {
      _servedIdentity[userId] = (identity: served, at: _clock());
    }
    final held = await _encryptionService.peerAccountAnchorForGate(userId);
    final stale = held != null && held != served;
    if (stale && !replaceStaleAnchor) {
      throw DeviceListVerificationException(userId, 'served_identity_mismatch');
    }
    // No key held: pin the served key first, once its list passes the checks
    // adopting would make. Adopting first left a refused key's list cached,
    // and its version floor stored, when another answer's key won the pin in
    // between, so the pinned key's own (lower) list read as a rollback. A list
    // that fails the checks is left to the adopt below, which throws.
    if (held == null && _listPassesAdoptChecks(userId, authorization, served)) {
      if (!await _encryptionService.stageAccountAnchor(userId, served)) {
        throw DeviceListVerificationException(
          userId,
          'served_identity_mismatch',
        );
      }
    }
    if (epoch != _initEpoch) {
      throw StateError('served account $userId: account changed');
    }
    final verified = await _adoptDeviceListAnswer(
      userId,
      authorization,
      anchor: served,
    );
    if (stale) {
      await _encryptionService.replaceStaleAccountAnchor(userId, served);
      // The pinned identity moved, as under an acknowledgement: the send
      // pump looks again for what waited on the old pin.
      onAnchorMoved?.call(userId);
    }
    unawaited(_encryptionService.recordPeerDeviceList(userId, authorization));
    return verified;
  }

  /// Whether [_deviceListCache] would adopt [authorization] under [anchor] now,
  /// as far as a pure check can tell: the I7 chain, the version floor and the
  /// enrolled-to-not-enrolled rule, nothing cached.
  bool _listPassesAdoptChecks(
    int userId,
    Map<String, dynamic>? authorization,
    String anchor,
  ) {
    final pinned = _deviceListCache.pinnedVersion(userId);
    if (authorization == null) return pinned == null;
    return DeviceAuthorityEngine.verifyPeerDeviceList(
      authorization: authorization,
      tofuIdentityKeyBase64: anchor,
      expectedUserId: userId,
      previousVersion: pinned == null ? null : pinned - 1,
    ).ok;
  }

  /// Decision 51 / E50c: when this device finds itself off the box longer
  /// than the box TTL — at start or on a reconnect of a long-lived process —
  /// an announcement may have expired unread, so each box peer's list is
  /// asked of the server once. [_boxGapSince] is when that was noticed;
  /// null while the stamp is fresh.
  DateTime? _boxGapSince;

  /// When the server last verified each peer's list, this process.
  final Map<int, DateTime> _serverVerifiedAt = {};

  DateTime? _boxListsStampedAt;

  void _noteBoxGap() {
    if (_boxGapSince != null) return;
    final readyAt = _encryptionService.boxListsReadyAtMs;
    final now = DateTime.now();
    if (readyAt == null ||
        now.millisecondsSinceEpoch - readyAt >
            kBoxRedeliveryWindow.inMilliseconds) {
      _boxGapSince = now;
    }
  }

  /// Whether the box's connect refresh must ask the server for [userId]'s
  /// list rather than keep the one held (decision 51): only after a gap
  /// longer than the box TTL, and only until the server has answered for
  /// it since.
  bool peerListOwedByServer(int userId) {
    _noteBoxGap();
    final gap = _boxGapSince;
    if (gap == null) return false;
    final at = _serverVerifiedAt[userId];
    return at == null || at.isBefore(gap);
  }

  /// The box's lookups for [peers] (every box-covered peer) are done: the
  /// stamp the next check reads (E50c). Written only once none of them is
  /// still owed a server answer after a gap — a stamp written first would
  /// waive the re-check for good — and then at most once an hour.
  void markBoxListsReady(Iterable<int> peers) {
    if (peers.any(peerListOwedByServer)) return;
    final now = DateTime.now();
    final last = _boxListsStampedAt;
    if (_boxGapSince == null &&
        last != null &&
        now.difference(last) < const Duration(hours: 1)) {
      return;
    }
    _boxGapSince = null;
    _boxListsStampedAt = now;
    unawaited(
      _encryptionService.markBoxListsReady(now.millisecondsSinceEpoch),
    );
  }

  /// The own list this device last announced to every friend (E50d).
  ({int version, List<int> live})? get announcedOwnList =>
      _encryptionService.announcedOwnList;

  Future<void> recordAnnouncedOwnList(int version, List<int> live) =>
      _encryptionService.recordAnnouncedOwnList(version, live);

  /// Adopts a list [userId]'s device carried inside E2E — a `list_update`,
  /// or a new device's `queue_handoff` (metadata-privacy slice (e),
  /// decisions 50–51). No server lookup, as long as it is signed under the
  /// DAK the server last served for [userId] (E50a): every linked device,
  /// a revoked one too, holds the account identity key and could endorse a
  /// DAK of its own. A list under any other DAK — or for an account this
  /// device never verified from the server — costs ONE lookup per account
  /// per process, which then decides, and only when the pinned identity
  /// endorsed that DAK and the list verifies under it: an unvouched list is
  /// refused with no lookup, or the server could probe which accounts are
  /// our box friends (BOX-CARRIED-LIST-ORACLE). A carried list never raises
  /// the I7 surface (the peer is its source, not the server).
  Future<CarriedListOutcome> adoptCarriedDeviceList(
    int userId,
    Object? authorization,
  ) async {
    if (!_e2eInitialized || userId == _currentUserId) {
      return CarriedListOutcome.refused;
    }
    final tofu = await _encryptionService.peerTofuIdentityBase64(userId);
    final result = _deviceListCache.adoptCarried(
      userId: userId,
      authorization: authorization,
      tofuIdentityKeyBase64: tofu,
    );
    switch (result.outcome) {
      case CarriedAdoption.adopted:
        final list = result.list!;
        _e2eFlowLog('DEVICE_LIST_CARRIED', {
          'userId': userId,
          'version': list.version,
          'liveDevices': list.liveDeviceIds,
        });
        unawaited(
          _encryptionService.recordPeerDeviceList(userId, list.authorization),
        );
        return CarriedListOutcome.adopted;
      case CarriedAdoption.stale:
        return CarriedListOutcome.stale;
      case CarriedAdoption.refused:
        _e2eFlowLog('DEVICE_LIST_CARRIED_REFUSED', {
          'userId': userId,
          'reason': result.reason,
        });
        return CarriedListOutcome.refused;
      case CarriedAdoption.unpinned:
        if (!_carriedLookupSpent.add(userId)) {
          _e2eFlowLog('DEVICE_LIST_CARRIED_REFUSED', {
            'userId': userId,
            'reason': 'unpinned_lookup_spent',
          });
          return CarriedListOutcome.refused;
        }
        // The carried lookup is its own once-per-process budget
        // ([_carriedLookupSpent]), not the initial one: a friend's list is
        // normally fetched by handle at first sight, and that fetch had
        // spent the very lookup this one needs — the friend's new device
        // was then refused `not_live` until the next restart (E114l).
        _boxListLookupSpent.remove(userId);
        try {
          await getVerifiedDeviceList(userId, forceRefresh: true);
        } on Object {
          // The held list stands; the caller re-reads the cache either way.
        }
        return CarriedListOutcome.refetched;
    }
  }

  Future<VerifiedDeviceList> _adoptDeviceListAnswer(
    int userId,
    Map<String, dynamic>? authorization, {
    String? anchor,
  }) async {
    // The chain anchors on the identity THIS device holds: own identity for
    // the own account's list, the TOFU-pinned peer key otherwise — or, for a
    // first contact's served account ([adoptServedAccount]), the identity
    // the same answer served, which the caller checked against any pin.
    final tofu =
        anchor ??
        (userId == _currentUserId
            ? await _encryptionService.currentIdentityPublicKeyBase64()
            : await _encryptionService.peerTofuIdentityBase64(userId));
    try {
      final verified = _deviceListCache.adopt(
        userId: userId,
        authorization: authorization,
        tofuIdentityKeyBase64: tofu,
      );
      _e2eFlowLog('DEVICE_LIST_VERIFIED', {
        'userId': userId,
        'enrolled': verified.enrolled,
        'version': verified.version,
        'liveDevices': verified.liveDeviceIds,
      });
      if (userId != _currentUserId) {
        _serverVerifiedAt[userId] = DateTime.now();
        // Kept only where [keepsDeviceListFor] says so (a box peer, decision
        // 51): any other account's list stays memory-only and is looked up
        // again after a restart.
        if (keepsDeviceListFor?.call(userId) ?? false) {
          unawaited(
            _encryptionService.recordPeerDeviceList(userId, authorization),
          );
        }
      }
      return verified;
    } on DeviceListVerificationException catch (e) {
      // The server answered, even if the answer is refused: the gap check
      // (E50c) is about whether the server was asked, and one peer whose
      // list does not verify must not keep every restart asking again.
      if (userId != _currentUserId) _serverVerifiedAt[userId] = DateTime.now();
      E2ePersistentDiag.record('DEVICE_LIST_REJECTED', {
        'userId': userId,
        'reason': e.reason,
      });
      // Amendment (lii). I7 says an invalid chain or a rollback IS a loud
      // identity-changed surface, and nothing implemented that: this failure
      // used to be a diagnostic and a rethrow, which is why a peer who was
      // OFFLINE during a §6.2 recovery ended up permanently and silently
      // locked out. Their list cannot verify against the anchor they still
      // hold, the accept gate withholds the recovering device's ciphertext
      // before Signal can stage a candidate, so the warning set that gates
      // BOTH recovery doors stayed empty.
      //
      // ALLOW-LIST of exactly two, never a deny-list: raising on every reason
      // would let a server flag every contact as identity-changed by answering
      // junk, which trades a silent lockout for a server-driven false alarm on
      // the same surface. `malformed_answer`, `invalid_canonical`,
      // `user_mismatch` and `version_mismatch` all mean "the server sent
      // garbage", which is none of I7's conditions and is not evidence about
      // anyone's key. `invalid_list_signature` is excluded too: the enrollment
      // DID verify under our pinned anchor, so the identity is right and only
      // the inner DAK signature failed. `no_tofu_identity` is definitionally
      // not a change — we hold no anchor, so there is nothing to have changed.
      //
      // Our OWN list is excluded: it says nothing about a peer's identity.
      const raisesI7Surface = {
        'invalid_enrollment_signature',
        'version_rollback',
      };
      if (userId != _currentUserId && raisesI7Surface.contains(e.reason)) {
        // The recorder carries the (xlviii) clause-2 anchor gate, dedupes, and
        // persists. Fire-and-forget: the send below still fails closed, and the
        // alarm must not be blocked on a storage write.
        unawaited(
          _encryptionService.recordPeerIdentityChangedFromServer(
            userId,
            source: 'device_list_${e.reason}',
          ),
        );
      }
      rethrow;
    }
  }

  /// One in-flight list answer per userId; concurrent callers share it. Only
  /// the caller's OWN id is ever named to `getDeviceList`: the server answers
  /// no other id. Any other account comes from one search of its handle
  /// ([lookupBoxPeerList]) — each spends a one-time pre-key of every device of
  /// the peer and names the pair (E15h) — so it is bounded: the first per
  /// process, then one per event that owes it, floored and capped
  /// ([_takeLookup], E114m), and a lookup nobody answered is asked again a few
  /// times in a row (E114p). Past that the fetch throws `lookup spent` and the
  /// caller keeps what it holds. A peer that cannot be looked up by handle
  /// ([listIsByHandle] false, nothing wired) fails closed the same way.
  Future<Map<String, dynamic>?> _fetchDeviceListAnswer(
    int userId,
    Duration timeout,
  ) {
    if (userId != _currentUserId) {
      final lookup = lookupBoxPeerList;
      if (lookup == null || !listIsByHandle(userId)) {
        return Future.error(StateError('peer $userId: no handle lookup'));
      }
      final pending = _boxListLookups[userId];
      if (pending != null) {
        // An event that arrives while a lookup is in flight is answered by it,
        // and a token left over would buy a second lookup for nothing (E114m).
        _relookupOwed.remove(userId);
        return pending;
      }
      if (!_takeLookup(userId)) {
        return Future.error(StateError('box peer $userId: lookup spent'));
      }
      _e2eFlowLog('DEVICE_LIST_BOX_LOOKUP', {'userId': userId});
      final account = _currentUserId;
      final answer = lookup(userId).timeout(timeout);
      _boxListLookups[userId] = answer;
      // Counted before any caller sees the answer: a failure one of them
      // retries at once finds the retry owed (E114p). A lookup of an account
      // that has since gone says nothing about the one that came.
      answer
          .then<void>(
            (_) {
              if (_currentUserId == account) _lookupFailures.remove(userId);
            },
            onError: (Object _) {
              if (_currentUserId == account) _lookupUnanswered(userId);
            },
          )
          .ignore();
      answer.whenComplete(() => _boxListLookups.remove(userId)).ignore();
      return answer;
    }
    final existing = _pendingDeviceListFetches[userId];
    if (existing != null) return existing.future;
    final completer = Completer<Map<String, dynamic>?>();
    _pendingDeviceListFetches[userId] = completer;
    _e2eFlowLog('DEVICE_LIST_FETCH_EMIT', {'userId': userId});
    _emit?.call('getDeviceList', {'userId': userId});
    // Fail closed: an unanswered fetch means "cannot verify", never "no
    // devices" (I5). The caller surfaces a send failure — every caller,
    // including each that joined this fetch ([_expireShared]).
    _expireShared(
      completer,
      timeout,
      drop: () {
        if (identical(_pendingDeviceListFetches[userId], completer)) {
          _pendingDeviceListFetches.remove(userId);
        }
      },
      error: () =>
          TimeoutException('Device list fetch timed out for user $userId'),
    );
    return completer.future;
  }

  /// Friends whose list this process has looked up by handle ([_takeLookup]).
  /// A spent one may be looked up again when an event buys it
  /// ([_owedRelookup]).
  final Set<int> _boxListLookupSpent = {};

  /// Handler for the `deviceList` server event (answer to `getDeviceList`).
  /// Runs alongside the provisioning sink's copy of the same event; each
  /// consumer keys on its own pending state, so double routing is harmless.
  void onDeviceList(dynamic data) {
    if (data is! Map) return;
    final userId = data['userId'];
    if (userId is! int) return;
    final completer = _pendingDeviceListFetches.remove(userId);
    if (completer == null || completer.isCompleted) return;
    final authorization = data['authorization'];
    completer.complete(
      authorization is Map ? authorization.cast<String, dynamic>() : null,
    );
  }

  /// Handler for `deviceListChanged` (own-account broadcast): drop the
  /// cached own list; the box refresh ([onDeviceListInvalidated]) re-fetches
  /// and re-verifies it.
  void onDeviceListChanged(dynamic data) {
    if (data is! Map || data['userId'] is! int) return;
    final userId = data['userId'] as int;
    invalidateDeviceList(userId);
  }

  /// Whether a Signal session exists with [peerUserId]. Diagnostic + policy
  /// input; false when E2E is not initialized.
  Future<bool> hasSessionWith(int peerUserId, {int deviceId = 1}) async {
    if (!_e2eInitialized) return false;
    return _encryptionService.hasSession(peerUserId, deviceId: deviceId);
  }

  /// Issue #208: whether [peerUserId]'s device [deviceId] has answered our
  /// session ([EncryptionService.hasAnsweredSession]); false when E2E is not
  /// initialized. A handoff over an unanswered one is refused unasked.
  Future<bool> friendAnsweredSession(
    int peerUserId, {
    required int deviceId,
  }) async {
    if (!_e2eInitialized) return false;
    return _encryptionService.hasAnsweredSession(
      peerUserId,
      deviceId: deviceId,
    );
  }

  /// Get a previously cached decrypted message by message ID.
  MessageModel? getCachedDecryption(int messageId) {
    return _decryptedContentCache[messageId];
  }

  /// Cache a decrypted message by its ID.
  void cacheDecryption(int messageId, MessageModel msg) {
    _decryptedContentCache[messageId] = msg;
  }

  /// Persist decrypted message content to local cache.
  /// Delegates to [EncryptionService.saveDecryptedContent].
  /// Silent on failure (matches service behavior).
  Future<void> saveDecryptedContent(
    int messageId,
    Map<String, dynamic> data, {
    int? conversationId,
    DateTime? createdAt,
    DateTime? expiresAt,
    int? disappearAfterSeconds,
    WireKey? wire,
  }) async {
    await _encryptionService.saveDecryptedContent(
      messageId,
      data,
      conversationId: conversationId,
      createdAt: createdAt,
      expiresAt: expiresAt,
      disappearAfterSeconds: disappearAfterSeconds,
      wire: wire,
    );
  }

  /// Seed the persisted decrypt ledger for an account that predates it.
  /// Runs before the first history pass.
  Future<void> loadDecryptedLedger() =>
      _encryptionService.backfillLedgerFromStore();

  /// Persist ids buffered during a decrypt pass. Called at pass boundaries.
  Future<void> flushDecryptedLedger() =>
      _encryptionService.flushDecryptedLedger();

  /// Diagnostic snapshot of the three persisted id sets, for the hacker-mode
  /// Privacy & Safety panel. Read-only; disk truth, for the field where the
  /// owner has no devtools (iOS Safari PWA). Metadata only: message ids,
  /// never content.
  Future<({Set<int> retired, Set<int> ledger, Set<int> stored})>
  diagStorageSets() async {
    return (
      retired: await _encryptionService.retiredMessageIds(),
      ledger: await _encryptionService.decryptedLedgerIds(),
      stored: await _encryptionService.storedMessageIds(),
    );
  }

  /// Destroy the local plaintext for every message stored under
  /// [conversationIds] — not only the rows currently loaded in memory.
  Future<PlaintextPurgeResult> purgeConversations(
    Iterable<int> conversationIds,
  ) async {
    // The account the user cleared the chat under: the scan below awaits a
    // store read, and a sign-in of another account in that gap must not turn
    // these ids into that account's obligation (local ids restart at the same
    // base for every account).
    final account = _encryptionService.activeUserId;
    if (account == null) return const PlaintextPurgeResult.empty();
    final ids = await _encryptionService.messageIdsForConversations(
      conversationIds,
    );
    if (ids.isEmpty) return const PlaintextPurgeResult.empty();
    return purgeLocalPlaintext(ids, account: account);
  }

  /// True when the previous sweep found nothing to destroy. The sweep ticks
  /// once a minute, so logging every empty pass would churn the 200-entry
  /// ring and evict actual evidence — the exact noise-evicts-evidence failure
  /// the durable-log dedupe fixed in 0.1.6, one level down. Instead the ring
  /// gets one `PLAINTEXT_SWEEP {expired: 0, ...}` entry per TRANSITION into
  /// "nothing due": liveness stays visible ("the sweep ran and found
  /// nothing"), consecutive empty ticks stay silent.
  bool _lastSweepFoundNothing = false;

  /// Ring-entry id-list cap for [sweepDestroyablePlaintext]. A retention
  /// sweep after a long absence can condemn hundreds of ids; the diag dump
  /// copies the whole ring, so unbounded lists would bloat it for no
  /// diagnostic gain beyond "which rows died" on a normal-sized sweep.
  static const int _sweepDiagIdCap = 30;

  /// Destroy plaintext whose message has expired, or aged past retention.
  ///
  /// No-op unless the server clock can be confirmed. Both rules destroy the
  /// only copy of a message, so "cannot confirm" must never become "go ahead":
  /// a device with a wrong clock would otherwise wipe live messages, or its
  /// whole store, with nothing to restore from.
  ///
  /// Every acting pass logs `PLAINTEXT_SWEEP` to the RING (never the cap-80
  /// durable log — success is routine, the durable log is failure evidence):
  /// expired/retired counts, the removed count from the purge, and the
  /// condemned ids (capped). Failures inside the purge keep their existing
  /// `PLAINTEXT_PURGE_INCOMPLETE` / `PLAINTEXT_PURGE_LOST` channels.
  Future<void> sweepDestroyablePlaintext() async {
    final serverNow = ServerClock.instance.estimatedNow;
    if (serverNow == null) return;
    // The account this pass belongs to: a login of another account while it
    // runs must not let it act on that account's rows.
    final account = _encryptionService.activeUserId;
    if (account == null) return;

    final due = await _encryptionService.destroyableMessageIds(
      serverNow: serverNow,
      expiryGrace: kExpiryPurgeGrace,
    );
    if (due.expired.isEmpty && due.retired.isEmpty) {
      if (!_lastSweepFoundNothing) {
        _lastSweepFoundNothing = true;
        _e2eFlowLog('PLAINTEXT_SWEEP', {'expired': 0, 'retired': 0});
      }
      return;
    }
    _lastSweepFoundNothing = false;

    // Mark retired BEFORE destroying. Retention removes plaintext for rows the
    // server still serves, so losing the marking would turn a deliberate state
    // into an undecryptable "[Decryption failed]" the user reads as corruption.
    if (due.retired.isNotEmpty) {
      await _encryptionService.markRetired(due.retired, forUser: account);
    }
    final result = await purgeLocalPlaintext({
      ...due.expired,
      ...due.retired,
    }, account: account);
    final condemned = [...due.expired, ...due.retired]..sort();
    _e2eFlowLog('PLAINTEXT_SWEEP', {
      'expired': due.expired.length,
      'retired': due.retired.length,
      'removed': result.removed,
      'ids': condemned.take(_sweepDiagIdCap).toList(),
      if (condemned.length > _sweepDiagIdCap)
        'idsTruncated': condemned.length - _sweepDiagIdCap,
    });
    notifyListeners();
  }

  /// Retrieve persisted decrypted message content, or null if not cached.
  /// Delegates to [EncryptionService.getDecryptedContent].
  Future<Map<String, dynamic>?> getDecryptedContent(int messageId) async {
    return _encryptionService.getDecryptedContent(messageId);
  }

  /// Tri-state: `true` on disk, `false` definitely absent, `null` unknown.
  /// Delegates to [EncryptionService.recordExists]. Never treat `null` as
  /// absence — that is how a transient storage error becomes permanent loss.
  Future<bool?> recordExists(int messageId) =>
      _encryptionService.recordExists(messageId);

  /// True when the raw replay cache can still serve [messageId] without any
  /// ratchet work. Delegates to [EncryptionService.rawReplayExists]. A missing
  /// `_decrypted_` record is NOT proof of loss while this answers true.
  Future<bool?> rawReplayExists(int messageId) =>
      _encryptionService.rawReplayExists(messageId);

  /// Delegates to [EncryptionService.wireHeldByOther] (box dedup).
  Future<bool?> wireHeldByOther(WireKey wire, int messageId) =>
      _encryptionService.wireHeldByOther(wire, messageId);

  /// Delegates to [EncryptionService.wireHolder] (box reply quotes).
  Future<int?> wireHolder(WireKey wire) => _encryptionService.wireHolder(wire);

  /// Delegates to [EncryptionService.boxTombstoned] (item 4, E19g).
  Future<bool> boxTombstoned(WireKey wire) =>
      _encryptionService.boxTombstoned(wire);

  /// Delegates to [EncryptionService.boxTombstoneOf] (honest ticks).
  Future<BoxTombstone?> boxTombstoneOf(WireKey wire) =>
      _encryptionService.boxTombstoneOf(wire);

  /// Delegates to [EncryptionService.addBoxTombstone] (item 4, E19g).
  Future<void> addBoxTombstone(WireKey wire) =>
      _encryptionService.addBoxTombstone(wire);

  /// Delegates to [EncryptionService.boxTombstoneSnapshot] (item 4, E19g).
  Future<bool Function(WireKey wire)> boxTombstoneSnapshot() =>
      _encryptionService.boxTombstoneSnapshot();

  /// Delegates to [EncryptionService.boxSeenMarks] (decision 73, E73a).
  Future<BoxSeenMarks?> boxSeenMarks() => _encryptionService.boxSeenMarks();

  /// Delegates to [EncryptionService.markBoxChatSeen] (decision 73, E73a).
  Future<void> markBoxChatSeen(int conversationId, DateTime upTo) =>
      _encryptionService.markBoxChatSeen(conversationId, upTo);

  /// Delegates to [EncryptionService.boxOwedDelivered] (honest ticks).
  Future<Map<int, Map<String, int>>> boxOwedDelivered(int userId) =>
      _encryptionService.boxOwedDelivered(userId);

  /// Delegates to [EncryptionService.oweBoxDelivered] (honest ticks).
  Future<void> oweBoxDelivered(int userId, int peer, String wireId) =>
      _encryptionService.oweBoxDelivered(userId, peer, wireId);

  /// Delegates to [EncryptionService.dropBoxOwedDelivered] (honest ticks).
  Future<void> dropBoxOwedDelivered(
    int userId,
    int peer,
    Iterable<String> wireIds,
  ) => _encryptionService.dropBoxOwedDelivered(userId, peer, wireIds);

  /// Delegates to [EncryptionService.dropBoxOwedOfPeer] (honest ticks).
  Future<void> dropBoxOwedOfPeer(int userId, int peer) =>
      _encryptionService.dropBoxOwedOfPeer(userId, peer);

  /// Delegates to [EncryptionService.parkBoxAction] (item 4, E19k).
  Future<void> parkBoxAction(
    int conversationId,
    WireKey wire,
    Map<String, Object?> action, {
    required DateTime receivedAt,
  }) => _encryptionService.parkBoxAction(
    conversationId,
    wire,
    action,
    receivedAt: receivedAt,
  );

  /// Delegates to [EncryptionService.parkedBoxActions] (item 4, E19k).
  Future<List<Map<String, dynamic>>> parkedBoxActions(
    int conversationId,
    WireKey wire,
  ) => _encryptionService.parkedBoxActions(conversationId, wire);

  /// Delegates to [EncryptionService.dropParkedBoxActions] (item 4, E19k).
  Future<void> dropParkedBoxActions(int conversationId, WireKey wire) =>
      _encryptionService.dropParkedBoxActions(conversationId, wire);

  /// Delegates to [EncryptionService.saveBoxUnsent] (decision 104).
  Future<void> saveBoxUnsent(
    int userId,
    String tempId,
    Map<String, Object?> entry,
  ) => _encryptionService.saveBoxUnsent(userId, tempId, entry);

  /// Delegates to [EncryptionService.boxUnsent] (decision 104).
  Future<Map<String, Map<String, dynamic>>> boxUnsent(
    int userId,
    int conversationId,
  ) => _encryptionService.boxUnsent(userId, conversationId);

  /// Delegates to [EncryptionService.dropBoxUnsent] (decision 104).
  Future<void> dropBoxUnsent(int userId, String tempId) =>
      _encryptionService.dropBoxUnsent(userId, tempId);

  /// Delegates to [EncryptionService.boxUnsentWaiting].
  Future<Map<String, Map<String, dynamic>>> boxUnsentWaiting(int userId) =>
      _encryptionService.boxUnsentWaiting(userId);

  /// Delegates to [EncryptionService.setBoxUnsentWaiting].
  Future<void> setBoxUnsentWaiting(
    int userId,
    String tempId, {
    required bool waiting,
    int? queuedAt,
  }) => _encryptionService.setBoxUnsentWaiting(
    userId,
    tempId,
    waiting: waiting,
    queuedAt: queuedAt,
  );

  /// Delegates to [EncryptionService.clearBoxUnsent] (decision 104).
  Future<void> clearBoxUnsent(int userId) =>
      _encryptionService.clearBoxUnsent(userId);

  /// Delegates to [EncryptionService.localMessageRecords].
  Future<Map<int, Map<String, dynamic>>> localMessageRecords(
    int conversationId,
  ) => _encryptionService.localMessageRecords(conversationId);

  /// Delegates to [EncryptionService.allLocalMessageRecords].
  Future<Map<int, Map<String, dynamic>>> allLocalMessageRecords() =>
      _encryptionService.allLocalMessageRecords();

  /// Delegates to [EncryptionService.removeRawReplay].
  Future<void> removeRawReplay(int messageId) =>
      _encryptionService.removeRawReplay(messageId);

  /// Destroy every locally persisted plaintext record for this account.
  ///
  /// IRREVERSIBLE — see [EncryptionService.clearDecryptedContentCache]. Signal
  /// identity, sessions and pre-keys survive; only readable message content
  /// dies. Callers MUST check [LocalHistoryWipeResult.isComplete] before
  /// reporting success: a refused commit leaves plaintext on disk, and this is
  /// the primitive behind a button that promises the opposite.
  Future<LocalHistoryWipeResult> clearLocalDecryptedContentCache() async {
    final result = await _encryptionService.clearDecryptedContentCache();
    _decryptedContentCache.clear();
    // The service already marked the wiped ids retired and dropped them from
    // the persisted ledger.
    // Scope on record: plaintext cache only — identity, sessions and pre-keys
    // are untouched. If a user report says "cleared cache" and sessions died,
    // it was NOT this path (browser site-data clear / reinstall wipes those).
    _e2eFlowLog('CACHE_CLEAR', {
      'scope': 'decryptedContent',
      'removed': result.removed,
      'failed': result.failedKeys.length,
    });
    notifyListeners();
    return result;
  }

  /// Destroy the persisted plaintext for [messageIds].
  ///
  /// IRREVERSIBLE — see [EncryptionService.removeDecryptedContent]. The RAM
  /// cache is dropped FIRST so no in-flight reader can re-persist a purged id
  /// from memory while the disk work is still running.
  Future<PlaintextPurgeResult> purgeLocalPlaintext(
    Iterable<int> messageIds, {
    int? account,
  }) async {
    final ids = messageIds.toSet();
    const cts = <String>{};
    // Pinned to the account current NOW unless the caller started earlier.
    final pinned = account ?? _encryptionService.activeUserId;

    // Write the obligation down FIRST. Everything below can be interrupted by
    // a tab close or a refused commit, and once the row is gone from memory
    // nothing else would ever come looking for its residue. The backlog is
    // what makes this at-least-once.
    final recorded = await _encryptionService.enqueuePurge(
      ids,
      cts,
      forUser: pinned,
    );

    final result = await _runPurge(ids, cts, account: pinned);
    if (result.isComplete) {
      await _encryptionService.resolvePurged(ids, cts, forUser: pinned);
    } else if (!recorded) {
      // Worst case, and worth separating from an ordinary failure: the purge
      // did not finish AND the obligation was never written down, so nothing
      // will come back for it. "Failed, will retry" and "failed, now lost" are
      // very different for a promise that plaintext eventually dies.
      _e2eFlowLog('PLAINTEXT_PURGE_LOST', {
        'requested': ids.length,
        'failedIds': result.failedIds.length,
      });
    }
    return result;
  }

  /// Retry every purge that was recorded but never confirmed complete.
  ///
  /// Runs at startup and after each `socketReady`. Entries survive until a
  /// purge confirms, so a device that was closed mid-delete finishes the job
  /// on its next launch rather than keeping the plaintext forever.
  Future<void> drainPurgeBacklog() async {
    // One-time upgrade amnesty (marker-guarded, cheap after the first run):
    // obligations enqueued by the pre-0.1.4 fallback-expiry sweep must not be
    // replayed against records the fixed sweep refuses to condemn.
    await _encryptionService.amnestyUnstampedPurgeObligations();
    // Nothing writes pending-send records any more; the ones an older build
    // left hold outgoing plaintext, so the old 72 h TTL still applies to them.
    await _encryptionService.prunePendingSendRecords();
    final account = _encryptionService.activeUserId;
    final backlog = await _encryptionService.purgeBacklog(forUser: account);
    if (backlog.ids.isEmpty && backlog.ciphertexts.isEmpty) return;
    final result = await _runPurge(
      backlog.ids,
      backlog.ciphertexts,
      account: account,
    );
    final settledIds = backlog.ids.difference(result.failedIds);
    final settledCiphertexts = backlog.ciphertexts.difference(
      result.failedCiphertexts,
    );
    await _encryptionService.resolvePurged(
      settledIds,
      settledCiphertexts,
      forUser: account,
    );
    _e2eFlowLog('PURGE_BACKLOG_DRAINED', {
      'owed': backlog.ids.length,
      'settled': settledIds.length,
    });
  }

  /// True once the account a long-running pass started under is no longer the
  /// current one (a null [account] is an unpinned pass).
  bool _accountMoved(int? account) =>
      account != null && _encryptionService.activeUserId != account;

  /// [account] is the account the pass started under. Every destructive step
  /// re-checks it: local ids restart at the same base for every account, so a
  /// pass that kept going after a switch would destroy the new account's rows.
  Future<PlaintextPurgeResult> _runPurge(
    Set<int> ids,
    Set<String> ciphertexts, {
    required int? account,
  }) async {
    for (final id in ids) {
      _decryptedContentCache.remove(id);
    }
    // Read before the records go: only a box record (local id) can name a
    // box attachment, and nothing else would remember its url.
    final boxMedia = <int, String>{};
    for (final id in ids) {
      if (!isLocalMessageId(id)) continue;
      try {
        final url = (await _encryptionService.getDecryptedContent(
          id,
        ))?['mediaUrl'];
        if (url is String && isBoxMediaUrl(url)) boxMedia[id] = url;
      } on Object {
        // Unreadable: the copy stays, ciphertext without a key.
      }
    }

    final failedCiphertexts = <String>{};
    for (final ciphertext in ciphertexts) {
      if (!await _encryptionService.removePendingSendRecord(
        ciphertext,
        forUser: account,
      )) {
        failedCiphertexts.add(ciphertext);
      }
    }

    // A peer's box message destroyed here alone is tombstoned FIRST, so a
    // copy arriving while the purge runs is dropped, not shown again; the
    // sender is still owed its arrival confirmation (honest ticks).
    if (!_accountMoved(account)) {
      await _encryptionService.tombstoneDestroyed(ids, forUser: account);
    }
    final disk = await _encryptionService.removeDecryptedContent(
      ids,
      forUser: account,
    );

    // Voice notes are cached on native (sealed), in the account's own
    // directory, keyed by the same message id. Purging them here rather than
    // at the call sites means no caller can destroy a message's text and
    // leave its audio behind — and that directory is swept into iCloud /
    // Android auto-backup. The pass names its own account's directory, so a
    // switch meanwhile cannot reach the new account's notes. With no account
    // at all the ids stay owed: nothing says whose audio is on disk.
    final owner = account ?? _encryptionService.activeUserId;
    final failedAudio = owner == null
        ? ids
        : await AudioCacheStore.remove(owner, ids);

    // Ledger hygiene for DELIBERATE destruction: an id purged on purpose must
    // not read as unexpected loss when the server briefly serves the row
    // again. Only ids whose disk removal CONFIRMED are forgotten — a failed
    // removal leaves readable plaintext, and its ledger entry must keep
    // protecting it. Failed audio does not gate this: the ledger tracks the
    // text record, and audio failures already fail the purge result.
    final settled = ids.difference(disk.failedIds);
    if (settled.isNotEmpty) {
      await _encryptionService.forgetDecryptedMany(settled, forUser: account);
    }
    final released = [
      for (final MapEntry(key: id, value: url) in boxMedia.entries)
        if (settled.contains(id)) url,
    ];
    if (released.isNotEmpty) onBoxMediaDestroyed?.call(released);

    final result = PlaintextPurgeResult(
      removed: disk.removed,
      failedIds: {...disk.failedIds, ...failedAudio},
      failedCiphertexts: failedCiphertexts,
    );
    if (!result.isComplete) {
      _e2eFlowLog('PLAINTEXT_PURGE_INCOMPLETE', {
        'requested': ids.length,
        'removed': result.removed,
        'failedIds': result.failedIds.length,
        'failedCiphertexts': result.failedCiphertexts.length,
      });
    }
    return result;
  }

  /// Clear pending pre-key fetches for [recipientId] (e.g. on send failure
  /// so retry gets a fresh fetch). [deviceId] narrows to one address; absent,
  /// every device's pending fetch for that user is dropped — the send-failure
  /// caller cannot know which device's fetch died. The in-flight build waiting
  /// on it is dropped too, so the retry starts its own instead of joining it.
  void clearPendingPreKeyFetch(int recipientId, {int? deviceId}) {
    if (deviceId != null) {
      _pendingPreKeyFetches.remove((recipientId, deviceId));
      _sessionBuilds.removeWhere((key, _) => key == (recipientId, deviceId));
      return;
    }
    _pendingPreKeyFetches.removeWhere((key, _) => key.$1 == recipientId);
    _sessionBuilds.removeWhere((key, _) => key.$1 == recipientId);
  }

  // ---------- Boot-marker forensics (kept: see _recordBootMarkersOnce) ----------

  /// Logged once per app run.
  static bool _bootMarkersProbed = false;

  /// Boot-marker forensics (§5.3 of the 08-16 handoff): read which of the
  /// three in-bucket stores still hold last boot's marker, THEN replant all
  /// three, and record the read durably. All three absent on a container that
  /// ran before = whole-bucket eviction; IDB or Cache alive while
  /// localStorage reads empty = localStorage-only loss = ours. Must run
  /// BEFORE the keystore is opened so the evidence predates any writes.
  Future<void> _recordBootMarkersOnce() async {
    if (_bootMarkersProbed) return;
    _bootMarkersProbed = true;
    try {
      // Bounded: IndexedDB/CacheStorage can hang (a second live context on
      // this origin is a proven state here — Morion). Boot must not; a
      // timeout records ERROR on every arm, which is honest: inconclusive.
      final triple = await readAndPlantBootMarkers().timeout(
        const Duration(seconds: 4),
        onTimeout: () => const BootMarkerTriple(
          localStorage: BootMarkerState.error,
          indexedDb: BootMarkerState.error,
          cacheStorage: BootMarkerState.error,
        ),
      );
      final payload = triple.toDiagnosticPayload();
      _e2eFlowLog('BOOT_MARKERS', payload);
      if (kIsWeb) {
        // Deduped on the WHOLE triple: field data (owner's device, 08-16..18)
        // showed ~25 healthy identical records/day — the durable log is an
        // 80-entry FIFO, so healthy boots alone would evict the very history
        // this forensic exists to preserve. Only TRANSITIONS carry
        // information; an unchanged triple re-records only after eviction
        // re-arms it, which also timestamps "still healthy" every cycle.
        E2ePersistentDiag.recordDeduped(
          'BOOT_MARKERS',
          payload,
          matchAll: [
            'ls: ${payload['ls']},',
            'idb: ${payload['idb']},',
            'cache: ${payload['cache']}',
          ],
        );
      }
    } catch (_) {}
    try {
      // Read-only look at the web secure store (owner's iPhone, 2026-12-07:
      // `keys-unavailable` with every storage marker present). Recorded
      // durably only when the store is not fully readable.
      final probe = await probeSecureStore().timeout(
        const Duration(seconds: 4),
        onTimeout: () => const <String, Object>{'key': 'timeout'},
      );
      if (probe == null) return;
      if (secureStoreProbeUnhealthy(probe)) {
        E2ePersistentDiag.recordDeduped(
          'SECURE_STORE_PROBE',
          probe,
          matchAll: [
            'key: ${probe['key']},',
            'ok: ${probe['ok']},',
            'fail: ${probe['fail']},',
            'malformed: ${probe['malformed']},',
          ],
        );
      } else {
        _e2eFlowLog('SECURE_STORE_PROBE', probe);
      }
    } catch (_) {}
  }

  // ---------- E2E Initialization ----------

  /// Initialize E2E encryption for the current user. On fresh connect,
  /// generates/loads keys and uploads them. On reconnect (same user),
  /// skips re-initialization but still re-uploads the key bundle.
  ///
  /// Re-entrancy latch (review finding, 0.1.10): this is fired on every
  /// `socketReady`, and the identity guard's server round-trip widened the
  /// window in which a reconnect enters a second concurrent init — hanging
  /// on the shared bundle check or racing a double `_generateKeys()`.
  /// Concurrent calls for the same user share one run; a different user
  /// waits its turn.
  Future<void> initializeE2E(int userId) async {
    // A new connection proves nothing yet about which identity the account
    // publishes; the upload ack of this pass says it again.
    _ownIdentityConfirmed = false;
    while (true) {
      final inFlight = _e2eInitInFlight;
      if (inFlight == null) break;
      if (_currentUserId == userId) {
        await inFlight;
        // A run superseded by a revoke ends without initializing; the caller
        // asked for E2E to be up, so start a fresh one.
        if (_e2eInitInFlightEpoch == _initEpoch) return;
        continue;
      }
      await inFlight;
    }
    final run = _initializeE2EInner(userId);
    _e2eInitInFlight = run;
    _e2eInitInFlightEpoch = _initEpoch;
    try {
      await run;
    } finally {
      _e2eInitInFlight = null;
    }
  }

  Future<void>? _e2eInitInFlight;

  /// Bumped by every teardown an init in flight must not survive.
  int _initEpoch = 0;
  int _e2eInitInFlightEpoch = 0;

  /// Skips `_encryptionService.initialize()` when `_e2eInitialized = true`
  /// (reconnect path) to prevent transient mobile storage errors from
  /// setting `_e2eInitialized = false`.
  /// Never throws — every failure mode is caught and logged inside.
  Future<void> _initializeE2EInner(int userId) async {
    final epoch = _initEpoch;
    // True once the account changed or the stores were revoked under this run
    // ([clearAll], [onConnect] fresh, [revokeForPasscodeLock]): a superseded
    // run sets no flag and emits nothing, so it cannot mark the next account
    // ready or publish this one's bundle on the next account's socket.
    bool superseded() => epoch != _initEpoch;
    _currentUserId = userId;
    // P2-1: a keep-keys run holds the store (adopt .. ack). A reconnect's
    // init would load the adopted identity, flip the ready flag and upload it
    // without the proof; the run's own end decides what happens next.
    if (_keepKeysBusy ||
        _restoreAdopted ||
        _restoreStage == IdentityRestoreStage.adopting) {
      _e2eFlowLog('E2E_INIT_SKIPPED_KEEP_KEYS_BUSY', const {});
      return;
    }
    _e2eFlowLog('E2E_INIT_START', {'alreadyInitialized': _e2eInitialized});
    try {
      // Boot-marker forensics BEFORE the keystore is created, so the evidence
      // predates any write. Once per run; touches no key material, so it is
      // safe while locked.
      await _recordBootMarkersOnce();
      if (superseded()) return;
      // Phase 2: wait for the passcode unlock before the FIRST key read. The
      // markers above are safe while locked (they touch no key material), but
      // `initialize` reads the identity, and on a wrapped device that read is
      // undecryptable until the vault opens. The valve is open by default, so
      // a device without a passcode is unchanged, and an already-initialised
      // session never waits — a reconnect while the UI is locked must still do
      // its housekeeping instead of parking on a user who may be away for
      // hours.
      if (!_e2eInitialized && !PasscodeUnlockGate.instance.isOpen) {
        _e2eFlowLog('E2E_INIT_AWAIT_UNLOCK', const {});
        await PasscodeUnlockGate.instance.waitUntilOpen();
      }
      if (superseded()) return;
      if (!_e2eInitialized) {
        // Rebuild the UI when a peer's identity key changes so the warning can
        // appear without waiting for the next message.
        _encryptionService.onPeerIdentityChanged = (_) => notifyListeners();
        // Same for the account-level own-identity-replaced alarm.
        _encryptionService.onOwnIdentityReplaced = notifyListeners;
        // Fresh session: load keys from storage (or generate on first install).
        await _encryptionService.initialize(
          userId,
          checkServerIdentity: _checkServerIdentity,
          mintWithoutWords: _mintWithoutWords,
        );
        if (superseded()) return;
        _identityIncomplete = false;
        _setIdentityCheckUnavailable(false);
        // Seed the decrypt ledger BEFORE flipping the ready flag: decrypting
        // requires E2E to be ready, so nothing can start while this await is
        // outstanding.
        await loadDecryptedLedger();
        if (superseded()) return;
        // Rebuild intents recorded by a PREVIOUS process (amendment (xlviii)
        // clause 1). Seeded before the flag flips, for the same reason as the
        // two loads above: a send that wins the race would otherwise reuse a
        // session the last run already knew was poisoned. Seeding the
        // in-memory set keeps the hot path in ensureSession untouched — one
        // membership test, no storage read per send.
        _forceSessionRebuild.addAll(_encryptionService.pendingSessionRebuilds);
        // Rollback floors from previous launches, and the write-through that
        // keeps them durable (amendment (xlviii) clause 3). Seeded BEFORE the
        // flag flips: the (xix) refusal inside DeviceListCache.adopt reads this
        // floor, so a list adopted against an empty one would accept a
        // rollback this device had already ruled out.
        _deviceListCache.seedPins(_encryptionService.deviceListPins);
        _deviceListCache.onPinAdvanced = (peerId, version) {
          _encryptionService.recordDeviceListPin(peerId, version);
        };
        // Decision 51 / E50c: the peers' lists kept by the last process, each
        // re-verified against the identity this device holds now — a peer
        // whose key changed since drops out and is looked up again. Straight
        // into the cache: a kept list that no longer verifies is not news
        // about anyone's key (no I7 surface).
        for (final MapEntry(:key, :value)
            in _encryptionService.peerDeviceLists.entries) {
          try {
            _deviceListCache.adopt(
              userId: key,
              authorization: value,
              tofuIdentityKeyBase64: value == null
                  ? null
                  : await _encryptionService.peerTofuIdentityBase64(key),
            );
          } on DeviceListVerificationException {
            // Looked up from the server at the next connect instead.
          }
        }
        if (superseded()) return;
        // Off the box past the TTL (or never stamped) at start: every box
        // peer is owed one server answer this process (E50c).
        _boxGapSince = null;
        _serverVerifiedAt.clear();
        _noteBoxGap();
        _e2eInitialized = true;
        debugPrint('[E2E] Encryption service initialized');
        _e2eFlowLog('E2E_INIT_DONE', {
          'needsKeyUpload': _encryptionService.needsKeyUpload,
        });
        // (lxviii) clause 1: this pass may have just turned a keyless install
        // into a linked one — `identityIncomplete` flipped at the load above
        // and `isE2EReady` flips here — and NOTHING below this line notifies
        // on the success path. Observed live: the "no keys" banner and the
        // devices screen's keyless CTA stayed painted for ~20 s after the
        // ceremony reported done, until an unrelated notify repainted them.
        notifyListeners();
      } else {
        // Reconnect: stores are already valid — skip re-initialization to avoid
        // the window where _identityStore._identityKeyPair is null and to prevent
        // a transient storage error from incorrectly setting _e2eInitialized = false.
        debugPrint('[E2E] Reconnect: skipping re-init, E2E already active');
        _e2eFlowLog('E2E_RECONNECT_SKIP_INIT', {});
        _setIdentityCheckUnavailable(false);
      }

      // (lxiv) clause 2 gate: refuse E2E duty when the session's device id
      // contradicts the id this install's material was provisioned for —
      // placed before ANY publish so a mismatched install never uploads.
      // Issue #208: the STORED session decides too, because a server that
      // sends no `deviceId` in `socketReady` leaves the id unconfirmed when
      // this init runs — an unconfirmed stale install used to come up
      // E2E-ready here and start the box on the queues of the device it used
      // to be.
      final previous = await _previousDeviceLifeIds(userId);
      final mismatched =
          previous != null ||
          _ownDeviceIdConfirmed &&
              !await _encryptionService.confirmMaterialDeviceId(_ownDeviceId);
      if (superseded()) return;
      _notePreviousDeviceLife(userId, previous);
      if (mismatched) {
        _deviceMaterialMismatch = true;
        _e2eInitialized = false;
        // The stored session's id when the previous life decided: before
        // `socketReady` [_ownDeviceId] is only the unconfirmed default.
        final diag = {
          'sessionDeviceId': previous?.session ?? _ownDeviceId,
          'materialDeviceId': ?previous?.stamped,
        };
        E2ePersistentDiag.record('E2E_DEVICE_MISMATCH', diag);
        _e2eFlowLog('E2E_DEVICE_MISMATCH', diag);
        notifyListeners();
        return;
      }
      if (_deviceMaterialMismatch) {
        // A healthy confirm (e.g. after re-linking) clears the standing flag.
        _deviceMaterialMismatch = false;
        notifyListeners();
      }
      if (_encryptionService.needsKeyUpload) {
        final keys = _encryptionService.getKeysForUpload();
        if (keys != null) {
          final keyBundle = keys['keyBundle'] as Map<String, dynamic>;
          final identity = keyBundle['identityPublicKey'];
          if (identity is! String || identity.isEmpty) {
            const reason = 'identity_epoch_required';
            debugPrint('[E2E] Key upload deferred: $reason');
            E2ePersistentDiag.record('KEY_UPLOAD_DEFERRED', {'reason': reason});
            _e2eFlowLog('E2E_KEYS_UPLOAD_DEFERRED', {'reason': reason});
            return;
          }
          // Publish the identity FIRST and let its ack release the keys: a
          // one-time pre-key is material FOR an identity, so the server (which
          // refuses keys tagged with an identity it does not publish) must
          // never have to judge them before this device's own bundle landed.
          // Emitting both back to back raced them — the keys frequently
          // arrived first.
          _publishKeyBundle(keys, identity);
          debugPrint('[E2E] Key bundle emitted; pre-keys wait for its ack');
          _e2eFlowLog('E2E_KEYS_UPLOADED', {});
        }
      } else {
        // Always re-upload key bundle so server has our keys (e.g. after DB restart).
        final keyBundle = await _encryptionService.getKeyBundleForReupload();
        if (superseded()) return;
        if (keyBundle != null) {
          _emit?.call('uploadKeyBundle', keyBundle);
          debugPrint('[E2E] Re-uploaded key bundle on connect');
          _e2eFlowLog('E2E_KEYS_REUPLOADED', {});
        } else {
          debugPrint(
            '[E2E] Re-upload skipped: could not build key bundle from storage',
          );
        }
      }
    } on E2eIdentityCheckUnavailableException {
      if (superseded()) return;
      // UNKNOWN is transient by contract: the server could not be asked
      // whether this account already has a bundle, so neither generating keys
      // nor declaring the identity damaged is safe. E2E stays down for this
      // session; the next connect re-runs initializeE2E because
      // _e2eInitialized is still false. Treating UNKNOWN as "no bundle" would
      // re-mint an identity on every flaky boot — the exact data-loss bug.
      debugPrint('[E2E] Identity check unavailable — deferring E2E init');
      _e2eFlowLog('E2E_INIT_GUARD_UNKNOWN', {});
      _e2eInitialized = false;
      // (lxxiii) clause 3: today's flagless UNKNOWN gets a surface — the gate
      // shows a spinner + retry instead of a keyless shell.
      _setIdentityCheckUnavailable(true);
    } on E2eKeepKeysPendingException {
      if (superseded()) return;
      // The account's keys are held sealed under the 12 words and this
      // install has none: nothing is minted until the person decides.
      _e2eInitialized = false;
      _setIdentityCheckUnavailable(false);
      _e2eFlowLog('E2E_INIT_KEEP_KEYS_PENDING', {});
      _keepKeysPending = true;
      notifyListeners();
    } on E2eIdentityIncompleteException catch (e) {
      if (superseded()) return;
      // NOT a transient failure and NOT recoverable by retrying: the account
      // already published an identity this install does not hold, and we
      // refused to mint over it. Surface it so the UI can explain and offer
      // the link, instead of leaving the user staring at "[encrypted]" every
      // boot.
      debugPrint('[E2E] $e');
      _identityIncomplete = true;
      _setIdentityCheckUnavailable(false);
      _e2eInitialized = false;
      _e2eFlowLog('E2E_INIT_IDENTITY_INCOMPLETE', {});
      notifyListeners();
    } catch (e) {
      if (superseded()) return;
      debugPrint('[E2E] Initialization failed: $e');
      // Never undo a working init: a reconnect whose re-upload attempt threw
      // keeps `_e2eInitialized` as it was.
      _setIdentityCheckUnavailable(false);
      _e2eFlowLog('E2E_INIT_FAIL', {'error': e.toString()});
    } finally {
      if (_e2eInitialized && !superseded()) {
        onE2EReady?.call();
      }
    }
  }

  // ---------- Key Exchange Event Handlers ----------

  /// Handler for `keyBundleUploaded` server event.
  ///
  /// Phase 0b: a `success:false` answer with `identity_locked` means the
  /// registration lock refused to replace this account's stored identity key.
  /// That is terminal for this attempt — retrying mints nothing and would just
  /// loop. The user's route forward is the device link gate: the flag feeds
  /// [linkDisposesStaleMaterial], so [needsDeviceLink] offers the link.
  ///
  /// A `success:true` answer carrying `identityChanged:true` means THIS
  /// upload is what replaced the stored identity, so the audit row the server
  /// just wrote is this device's own doing. Watermarking it here — rather than
  /// from a flag set before the emit — is what keeps the 0a alarm quiet on the
  /// designed recovery path, where the upload that finally lands is a routine
  /// reconnect re-upload spending a completed ceremony, not the refused
  /// self-publish that started it.
  void onKeyBundleUploaded(dynamic data) {
    // (lxxviii): the restore machine, when one is waiting, reads this ack
    // too — a `restored:true` advances it, a refusal fails it. Observed
    // BEFORE the generic handling so a refusal is attributed even though the
    // generic path returns early.
    _restoreObserveUploadAck(data);
    if (data is Map && data['success'] == false) {
      _ownIdentityConfirmed = false;
      final error = data['error'];
      if (error == 'identity_locked') {
        // This is the dangerous case for a user who just re-minted keys after
        // losing theirs: the local device now believes it is healthy, but the
        // server still publishes the PREVIOUS identity, so peers keep
        // encrypting to keys this device cannot read. Recording it
        // ([_identityUploadLocked]) opens the link gate, which disposes of
        // this identity and adopts the live one, instead of leaving the
        // account silently unreachable behind a "recovered" UI.
        _e2eFlowLog('KEY_BUNDLE_IDENTITY_LOCKED', {});
        E2ePersistentDiag.record('KEY_BUNDLE_IDENTITY_LOCKED', {});
        _identityUploadLocked = true;
        // The pre-keys of an identity the account does not publish are dropped,
        // never uploaded: peers can only be served material for the PUBLISHED
        // identity, and depositing these would overwrite the pool the live
        // identity is still serving from. They come back with the upload that
        // finally lands (a completed ceremony), or via `preKeysLow`.
        _dropStashedOneTimePreKeyUpload('identity_locked');
        notifyListeners();
        return;
      }
      debugPrint('[E2E] Key bundle upload refused: $error');
      _dropStashedOneTimePreKeyUpload(error is String ? error : 'refused');
      return;
    }
    _identityUploadLocked = false;
    // Lock by default (0.2.114): the enrolment that arms the account lock is
    // refused `no_published_identity` until this ack, so the arming sequence
    // waits for it ([ownIdentityPublished]).
    final firstAck = !_ownBundleAcked;
    _ownBundleAcked = true;
    if (firstAck || !_ownIdentityConfirmed) {
      _ownIdentityConfirmed = true;
      notifyListeners();
    }
    // Only an upload that actually CHANGED the stored identity produces an
    // audit row, so only that one may stamp the watermark. Stamping on every
    // routine same-identity re-upload would keep a fresh watermark alive at
    // all times and mute a genuine replacement by someone else.
    if (data is Map && data['identityChanged'] == true) {
      unawaited(_encryptionService.markOwnIdentityPublished());
      // (lxxxvi): the audit row this upload just wrote is the edge of what the
      // new identity can read. The connect-time status was answered before
      // it existed, so ask now — the minting session is the one the user
      // reads first.
      refreshOwnAccountStatus();
    }
    debugPrint('[E2E] Key bundle uploaded to server');
    // The identity is published now, so its one-time pre-keys may follow.
    final released = _flushStashedOneTimePreKeyUpload();
    // A REPLACED identity starts with an empty pool: the upsert purges every
    // row of the superseded epoch, and the reconnect re-upload that spends a
    // completed ceremony carries no keys of its own. Left alone, the first peer
    // to fetch this account gets a bundle with no one-time pre-key (weaker
    // initial-message properties) and only THEN triggers `preKeysLow`. The
    // device that just recovered is exactly the one that must not look
    // half-published, so mint the new epoch's pool right here.
    if (!released && data is Map && data['identityChanged'] == true) {
      _replenishOneTimePreKeys(reason: 'identity_published');
    }
  }

  /// One-time pre-keys waiting for their identity to be published, plus the
  /// identity that owns them. Replaced by a newer stash, consumed by the next
  /// `keyBundleUploaded`, dropped when that answer is a refusal.
  ///
  /// A LOST ack loses nothing permanently: the next connect re-uploads the
  /// bundle and the fresh ack releases whatever is stashed then, and a depleted
  /// pool is refilled by `preKeysLow` on the first peer fetch.
  Map<String, dynamic>? _pendingOneTimePreKeyUpload;

  void _stashOneTimePreKeyUpload(
    List<Map<String, dynamic>> keys,
    String identityPublicKey, {
    int? registrationId,
  }) {
    _pendingOneTimePreKeyUpload = {
      'keys': keys,
      'identityPublicKey': identityPublicKey,
      // (lxiv) install proof: lets the server refuse a foreign install's
      // deposit even when the identity tag matches.
      'registrationId': ?registrationId,
    };
  }

  /// Emits the stashed batch, if any. Returns whether something was released,
  /// so the caller can tell "keys already on their way" from "this epoch has no
  /// pool yet".
  bool _flushStashedOneTimePreKeyUpload() {
    final pending = _pendingOneTimePreKeyUpload;
    if (pending == null) return false;
    if (_deviceMaterialMismatch) {
      // (lxiv): a mismatched install must not deposit OTPs it minted for a
      // different device id into the session device's pool.
      _dropStashedOneTimePreKeyUpload('device_material_mismatch');
      return false;
    }
    _pendingOneTimePreKeyUpload = null;
    _emit?.call('uploadOneTimePreKeys', pending);
    final count = (pending['keys'] as List).length;
    debugPrint('[E2E] Uploaded $count one-time pre-keys after the bundle ack');
    _e2eFlowLog('OTP_UPLOAD_AFTER_ACK', {'count': count});
    return true;
  }

  void _dropStashedOneTimePreKeyUpload(String reason) {
    if (_pendingOneTimePreKeyUpload == null) return;
    _pendingOneTimePreKeyUpload = null;
    E2ePersistentDiag.record('OTP_UPLOAD_DROPPED', {'reason': reason});
    _e2eFlowLog('OTP_UPLOAD_DROPPED', {'reason': reason});
  }

  /// Test-only: seeds the stash the way `initializeE2E` and the recovery path
  /// do, so the ORDERING contract (keys wait for the bundle's ack, and a
  /// refusal drops them) can be pinned without standing up a live socket and a
  /// full Signal store.
  @visibleForTesting
  void stashOneTimePreKeysForTest(
    List<Map<String, dynamic>> keys,
    String identityPublicKey,
  ) => _stashOneTimePreKeyUpload(keys, identityPublicKey);

  // ---------- Identity restore ((lxxviii) clause 3) ----------

  IdentityRestoreStage _restoreStage = IdentityRestoreStage.idle;
  IdentityRestoreFailure? _restoreFailure;

  /// (lxxx) clause 7: true from the moment `adoptRestoredIdentity` returned
  /// until `done`. This — not the stage — is what holds the gate: before it,
  /// nothing is half-done; after it, the install holds an identity whose
  /// prekeys the server has never seen.
  bool _restoreAdopted = false;

  /// Where the phrase restore currently stands. Drives the gate's restore
  /// section; a terminal state may be retried by calling [restoreFromPhrase]
  /// again.
  IdentityRestoreStage get restoreStage => _restoreStage;

  /// Why the last restore failed, while [restoreStage] is `failed`.
  IdentityRestoreFailure? get restoreFailure => _restoreFailure;

  /// Conversation peer ids for the post-restore `requestSessionRebuild`
  /// sweep. Wired by ConnectionProvider (which holds ConversationsProvider);
  /// a provider must not read another provider directly.
  List<int> Function()? sessionRebuildPeers;

  Completer<Map<String, dynamic>>? _pendingIdentityBackupAnswer;
  Completer<String>? _pendingLockNonce;
  Completer<Map<String, dynamic>>? _pendingRestoreUploadAck;
  Completer<Map<String, dynamic>>? _pendingDeviceListUpdateAck;

  void _setRestoreStage(IdentityRestoreStage stage) {
    if (_restoreStage == stage) return;
    _restoreStage = stage;
    notifyListeners();
  }

  void _failRestore(IdentityRestoreFailure failure, String why) {
    E2ePersistentDiag.record('RESTORE_FAILED', {
      'stage': _restoreStage.name,
      'why': why,
    });
    _e2eFlowLog('RESTORE_FAILED', {'stage': _restoreStage.name, 'why': why});
    _restoreFailure = failure;
    _setRestoreStage(IdentityRestoreStage.failed);
  }

  /// (lxxx) clause 7: the machine belongs to the ACCOUNT. Called from the
  /// logout / account-switch teardowns, never from the restore's own rebind
  /// (that is a reconnect of the same user).
  void _resetRestoreMachine() {
    _restoreFailure = null;
    _restoreAdopted = false;
    _restoreStage = IdentityRestoreStage.idle;
  }

  /// The (lxxviii) clause-3 restore: fetch the phrase-sealed backup, unseal
  /// it locally, reinstall identity + DAK, upload the bundle with the restore
  /// proof, ride the (xxviii) rebind, re-sign the device list at the
  /// server-named version and ask every conversation peer to re-key.
  ///
  /// A GCM open failure stops the machine BEFORE any nonce request or upload
  /// (falsification F10): a wrong phrase spends nothing server-side.
  Future<void> restoreFromPhrase(String phrase) async {
    if (_restoreStage != IdentityRestoreStage.idle &&
        _restoreStage != IdentityRestoreStage.done &&
        _restoreStage != IdentityRestoreStage.failed) {
      return;
    }
    final userId = _currentUserId;
    if (userId == null || _emit == null) {
      return _failRestore(IdentityRestoreFailure.failed, 'no_session');
    }
    _restoreFailure = null;
    _setRestoreStage(IdentityRestoreStage.fetching);
    final answer = await requestIdentityBackup();
    if (answer == null) {
      return _failRestore(IdentityRestoreFailure.failed, 'backup_fetch');
    }
    if (answer['exists'] != true) {
      // `exists:false` with an error rider is the fail-closed UNKNOWN — never
      // tell the user they have no backup on the server's bad day.
      return _failRestore(
        answer['error'] == null
            ? IdentityRestoreFailure.noBackup
            : IdentityRestoreFailure.failed,
        'no_backup',
      );
    }
    final blob = answer['blob'];
    final salt = answer['salt'];
    final iterations = answer['iterations'];
    if (blob is! String || salt is! String || iterations is! int) {
      return _failRestore(IdentityRestoreFailure.failed, 'backup_shape');
    }
    // Plan B7: an absent `version` is a pre-B7 server, whose blob is v1.
    final version = answer['version'] is int ? answer['version'] as int : 1;
    _setRestoreStage(IdentityRestoreStage.unsealing);
    final IdentityBackupPayload payload;
    try {
      payload = await _backupCodec.unseal(
        blob: blob,
        salt: salt,
        iterations: iterations,
        version: version,
        phrase: phrase,
      );
    } on IdentityBackupWrongPhrase {
      return _failRestore(IdentityRestoreFailure.wrongPhrase, 'wrong_phrase');
    } catch (_) {
      return _failRestore(IdentityRestoreFailure.failed, 'backup_corrupt');
    }
    // Issue #208: only a device the account unlinked starts fresh.
    var freshDeviceLife = false;
    if (restoreMayStartFresh) {
      final revoked = await stampedDeviceRevoked(userId);
      if (revoked == null) {
        return _failRestore(IdentityRestoreFailure.failed, 'device_list');
      }
      freshDeviceLife = revoked;
    }
    _setRestoreStage(IdentityRestoreStage.adopting);
    try {
      await _encryptionService.adoptRestoredIdentity(
        userId: userId,
        payload: payload,
        // Same authorization as the §5.1 ceremony's disposal: a held identity
        // is only disposed when the server already stated it will never serve
        // ((lxv)/(lxvii)); with no identity there is nothing to authorize.
        // Issue #208: an install stamped for a revoked device id becomes a
        // new device, from an empty store; a lock refusal alone, or a live
        // secondary that signed out and back in, keeps its history.
        disposeStaleMaterial: linkDisposesStaleMaterial,
        freshDeviceLife: freshDeviceLife,
        beforeWipe: prepareFreshDeviceLife,
      );
    } catch (e) {
      return _failRestore(
        IdentityRestoreFailure.failed,
        'adopt:${e.runtimeType}',
      );
    }
    _restoreAdopted = true;
    // Settled once the server took the signed list: a death from here to
    // there is undone by the next start, which shows the words again.
    try {
      await _encryptionService.markRestoreUnsettled(userId);
    } on Object catch (_) {
      return _failRestore(IdentityRestoreFailure.failed, 'marker');
    }
    // `_identityIncomplete` is deliberately NOT cleared here. It drives
    // `needsDeviceLink`, which is what keeps the gate — and this machine's own
    // progress and error surface — mounted. Clearing it at adopt showed the
    // shell the instant the identity landed, so a failure in any REMAINING
    // stage (a 20 s nonce wait, the 45 s upload ack, the roster re-sign) died
    // on an unmounted widget: invisible, and with the fresh prekeys never
    // published while peers kept fetching the stale server bundle. It is
    // cleared at `done` instead, below.
    _setRestoreStage(IdentityRestoreStage.uploading);
    final nonce = await _requestLockNonce();
    if (nonce == null) {
      return _failRestore(IdentityRestoreFailure.failed, 'nonce');
    }
    final String proof;
    try {
      proof = await _encryptionService.signRestoreProof(nonce);
    } catch (_) {
      return _failRestore(IdentityRestoreFailure.failed, 'sign');
    }
    final keys = _encryptionService.getKeysForUpload();
    final keyBundle = keys?['keyBundle'];
    final identity = keyBundle is Map<String, dynamic>
        ? keyBundle['identityPublicKey']
        : null;
    if (keys == null || identity is! String || identity.isEmpty) {
      return _failRestore(IdentityRestoreFailure.failed, 'no_keys');
    }
    final ack = Completer<Map<String, dynamic>>();
    _pendingRestoreUploadAck = ack;
    // Same builder as the init upload: OTPs are STASHED and released by the
    // ack — which ConnectionProvider delivers only AFTER adopting the rebound
    // session and reconnecting, so they ride the fresh device id.
    _publishKeyBundle(
      keys,
      identity,
      proof: {'restoreSignature': proof, 'nonce': nonce},
    );
    _setRestoreStage(IdentityRestoreStage.rebinding);
    final Map<String, dynamic> uploaded;
    try {
      uploaded = await ack.future.timeout(const Duration(seconds: 45));
    } on TimeoutException {
      _pendingRestoreUploadAck = null;
      return _failRestore(IdentityRestoreFailure.failed, 'ack_timeout');
    }
    if (uploaded['restored'] != true) {
      return _failRestore(
        uploaded['error'] == 'restore_refused'
            ? IdentityRestoreFailure.refused
            : IdentityRestoreFailure.failed,
        'upload:${uploaded['error']}',
      );
    }
    E2ePersistentDiag.record('RESTORE_REBOUND', {
      'deviceId': '${uploaded['deviceId']}',
    });
    _setRestoreStage(IdentityRestoreStage.listing);
    try {
      await _publishRestoredDeviceList(
        userId: userId,
        deviceId: uploaded['deviceId'] is int
            ? uploaded['deviceId'] as int
            : null,
        version: uploaded['nextListVersion'] is int
            ? uploaded['nextListVersion'] as int
            : null,
        hadDak: payload.dak != null,
      );
    } catch (e) {
      return _failRestore(IdentityRestoreFailure.failed, 'list:$e');
    }
    try {
      await _encryptionService.settleRestoredIdentity(userId);
    } on Object catch (_) {
      return _failRestore(IdentityRestoreFailure.failed, 'settle');
    }
    await _requestSessionRebuilds();
    // ONLY NOW: the identity is adopted, published, rebound and re-rostered,
    // so dropping the gate cannot hide an unfinished restore.
    _identityIncomplete = false;
    // Recorded because "the recovery gate closed" is the one restore step a
    // field report cannot otherwise place: every earlier stage has its own
    // record, and this is the boundary a premature clear used to cross early.
    E2ePersistentDiag.record('RESTORE_GATE_RELEASED', {});
    _restoreAdopted = false;
    _setRestoreStage(IdentityRestoreStage.done);
    // The start that waited while the restore ran (see [initializeE2E]): it
    // loads the keys, sends the one-time keys and connects the box.
    unawaited(retryE2EInit());
  }

  /// Emits `getIdentityBackup` and awaits the `identityBackup` answer, or
  /// null on timeout ([wait]) / no socket. The answer map is returned raw; the
  /// blob is useless without the phrase, so nothing here is trust-bearing.
  Future<Map<String, dynamic>?> requestIdentityBackup({
    Duration wait = const Duration(seconds: 20),
  }) async {
    final emit = _emit;
    if (emit == null) return null;
    final completer = Completer<Map<String, dynamic>>();
    _pendingIdentityBackupAnswer = completer;
    emit('getIdentityBackup', const <String, dynamic>{});
    try {
      return await completer.future.timeout(wait);
    } on TimeoutException {
      return null;
    } finally {
      _pendingIdentityBackupAnswer = null;
    }
  }

  /// Handler for the `identityBackup` server event.
  void onIdentityBackup(dynamic data) {
    final pending = _pendingIdentityBackupAnswer;
    if (pending == null || pending.isCompleted) return;
    pending.complete(
      data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{},
    );
  }

  /// Emits `getRegistrationLockNonce` and awaits `registrationLockNonce`.
  Future<String?> _requestLockNonce() async {
    final emit = _emit;
    if (emit == null) return null;
    final completer = Completer<String>();
    _pendingLockNonce = completer;
    emit('getRegistrationLockNonce', const <String, dynamic>{});
    try {
      return await completer.future.timeout(const Duration(seconds: 20));
    } on TimeoutException {
      return null;
    } finally {
      _pendingLockNonce = null;
    }
  }

  /// Handler for the `registrationLockNonce` server event.
  void onRegistrationLockNonce(dynamic data) {
    final pending = _pendingLockNonce;
    if (pending == null || pending.isCompleted) return;
    final nonce = data is Map ? data['nonce'] : null;
    if (nonce is String && nonce.isNotEmpty) pending.complete(nonce);
  }

  /// Resolves the restore machine's pending upload ack, when one is waiting.
  /// A plain same-identity re-upload ack (`success:true` without `restored`)
  /// is NOT the restore's answer — the reconnect init can race one in.
  void _restoreObserveUploadAck(dynamic data) {
    final pending = _pendingRestoreUploadAck;
    if (pending == null || pending.isCompleted || data is! Map) return;
    if (data['success'] == true && data['restored'] != true) return;
    _pendingRestoreUploadAck = null;
    if (data['success'] == true) {
      // Issue #208: the adopt cleared the (lxiv) stamp. On an ENROLLED
      // account this ack is the rebind onto a fresh device id (a not-enrolled
      // restore keeps its id), so the mismatch is over. The restore's
      // reconnect is a reconnect (`onConnect` keeps the flag), and left set
      // it dropped the stashed OTPs this same ack is about to release.
      _deviceMaterialMismatch = false;
    }
    pending.complete(Map<String, dynamic>.from(data));
  }

  /// Re-signs the account's device list after the restore rebind: every
  /// previously listed device is tombstoned (the teardown already revoked
  /// them server-side; the SIGNED list is what tells peers) and this device
  /// is added, at the server-named [version]. `updateDeviceList`, not a
  /// re-enrolment — the identity did not change, so E still verifies.
  Future<void> _publishRestoredDeviceList({
    required int userId,
    required int? deviceId,
    required int? version,
    required bool hadDak,
  }) async {
    if (!hadDak) {
      // A never-enrolled account has no DAK and no list to re-sign.
      E2ePersistentDiag.record('RESTORE_LIST_SKIPPED', {'why': 'no_dak'});
      return;
    }
    if (deviceId == null ||
        version == null ||
        version < 1 ||
        version > 1000000) {
      // Same plausibility ceiling as the §6.2 re-enrollment: a hostile server
      // naming a number near the integer ceiling would freeze the list.
      throw StateError('implausible restore roster ($deviceId@$version)');
    }
    final dak = await _dakStore.read(userId: userId);
    if (dak == null) {
      throw StateError('restored dak record missing');
    }
    // The OLD list names the devices to tombstone. Best-effort: an unanswered
    // fetch cannot name rows, and the teardown already revoked them
    // server-side, so the new list simply starts from this device alone.
    List<DeviceListEntry> previous = const [];
    try {
      final answer = await _fetchDeviceListAnswer(
        userId,
        const Duration(seconds: 15),
      );
      final canonical = answer?['listCanonical'];
      if (canonical is String) {
        previous = parseCanonicalDeviceList(base64Decode(canonical)).devices;
      }
    } catch (_) {}
    final now = DateTime.now().millisecondsSinceEpoch;
    final devices = [
      for (final d in previous)
        if (d.deviceId != deviceId)
          DeviceListEntry(
            deviceId: d.deviceId,
            platform: d.platform,
            addedAtMs: d.addedAtMs,
            name: d.name,
            revokedAtMs: d.revokedAtMs ?? now,
          ),
      DeviceListEntry(
        deviceId: deviceId,
        platform: linkPlatformLabel(),
        addedAtMs: now,
      ),
    ]..sort((a, b) => a.deviceId.compareTo(b.deviceId));
    final engine = DeviceAuthorityEngine()
      ..restoreDak(dakPubBase64: dak.dakPub, dakPrivBase64: dak.dakPriv);
    final signed = engine.signList(
      DeviceList(userId: userId, version: version, devices: devices),
    );
    final ack = Completer<Map<String, dynamic>>();
    _pendingDeviceListUpdateAck = ack;
    _emit?.call('updateDeviceList', signed);
    try {
      final answer = await ack.future.timeout(const Duration(seconds: 20));
      if (answer['success'] != true) {
        throw StateError('updateDeviceList refused: ${answer['error']}');
      }
    } on TimeoutException {
      throw StateError('updateDeviceList unanswered');
    } finally {
      _pendingDeviceListUpdateAck = null;
    }
    invalidateDeviceList(userId);
    E2ePersistentDiag.record('RESTORE_LIST_PUBLISHED', {
      'version': '$version',
      'revoked': '${devices.length - 1}',
    });
  }

  /// Handler for the `deviceListUpdated` server event (answer to
  /// `updateDeviceList`). Only the restore machine emits that request from
  /// this provider, but a device rename from the ceremony controller is
  /// answered on this same event, which the connection provider forwards to
  /// both listeners; each ignores an answer it has nothing in flight for.
  void onDeviceListUpdated(dynamic data) {
    final pending = _pendingDeviceListUpdateAck;
    if (pending == null || pending.isCompleted) return;
    pending.complete(
      data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{},
    );
  }

  /// Asks every conversation peer to rebuild its sessions to this account —
  /// paced and capped under the handler's 30/15 min throttle, so the first
  /// message after a restore is not lost.
  Future<void> _requestSessionRebuilds() async {
    final peers = sessionRebuildPeers?.call() ?? const <int>[];
    final capped = peers.take(25).toList();
    for (var i = 0; i < capped.length; i++) {
      if (i > 0) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      _emit?.call('requestSessionRebuild', {'recipientId': capped[i]});
    }
    E2ePersistentDiag.record('RESTORE_SESSION_REBUILDS', {
      'count': '${capped.length}',
    });
  }

  /// Stashes the one-time pre-keys and emits the key bundle — the shared
  /// publisher of the init upload and the restore upload. [proof] rides extra
  /// wire fields on the bundle (the (lxxviii) restore proof).
  void _publishKeyBundle(
    Map<String, dynamic> keys,
    String identityPublicKey, {
    Map<String, dynamic> proof = const {},
  }) {
    final keyBundle = keys['keyBundle'] as Map<String, dynamic>;
    _stashOneTimePreKeyUpload(
      (keys['oneTimePreKeys'] as List).cast<Map<String, dynamic>>(),
      identityPublicKey,
      registrationId: keyBundle['registrationId'] as int?,
    );
    _emit?.call(
      'uploadKeyBundle',
      proof.isEmpty ? keyBundle : <String, dynamic>{...keyBundle, ...proof},
    );
  }

  /// True once the server refused an identity replacement for this account.
  /// Cleared by a successful upload (which a completed ceremony enables).
  bool _identityUploadLocked = false;
  bool get identityUploadLocked => _identityUploadLocked;

  /// (lxvii) clause 2: the shapes of EXISTING identity the §5.1 ceremony may
  /// dispose before adopting — material stamped for a revoked device id
  /// ((lxiv) mismatch, or #208's [previousDeviceLife] known before
  /// `socketReady`) and an identity the registration lock refused. All are
  /// server-stated facts that this identity will never serve this session.
  /// Owned here so the devices screen's CTA gate and the ceremony's disposal
  /// authorization cannot drift apart.
  bool get linkDisposesStaleMaterial =>
      deviceMaterialMismatch || identityUploadLocked || previousDeviceLife;

  /// Issue #208 (owner, 2026-11-03/04): a phrase restore MAY start this
  /// install fresh — the whole account namespace goes — only when its
  /// material is stamped for another device id; it does when that id is
  /// revoked ([stampedDeviceRevoked]). A lock refusal alone, or a live
  /// secondary that signed out and back in, keeps the install's history:
  /// only its Signal material is disposed ([linkDisposesStaleMaterial]).
  bool get restoreMayStartFresh => deviceMaterialMismatch || previousDeviceLife;

  /// True while a (lxxviii) phrase restore has ADOPTED the backup identity
  /// and not finished — including a FAILED one, which is exactly the state
  /// the user has to be able to see and retry.
  ///
  /// This is a SECOND reason to hold the gate, not a duplicate of
  /// `identityIncomplete`: the restore's own rebind reconnect re-runs E2E init,
  /// and the init success path clears `identityIncomplete` (`:1384`). So a
  /// failure at the LISTING or session-rebuild stages — both of which happen
  /// after the rebind — would otherwise drop the gate that hosts this
  /// machine's progress and errors, which is the (lxxx) clause-6 defect one
  /// step later in the sequence.
  ///
  /// (lxxx) clause 7: keyed on the adopt, NOT on the stage. A restore that
  /// failed before adopting anything (wrong phrase, no backup) left the
  /// install as it was; holding on that would gate the other two doors — a
  /// user who mistyped the phrase and then linked by QR stayed gated with
  /// nothing left to retry.
  bool get restoreUnfinished => _restoreAdopted;

  /// True while this install cannot do E2E duty under its session's device id
  /// and the §5.1 device-side flow is its way out: no identity at all,
  /// stale material per [linkDisposesStaleMaterial], or a restore that has
  /// not finished.
  bool get needsDeviceLink =>
      identityIncomplete || linkDisposesStaleMaterial || restoreUnfinished;

  // ---------- Identity reset ceremony (Phase 0b, spec §6.2) ----------

  DateTime? _identityResetDeadline;
  bool _identityResetShortened = false;
  String? _identityResetRequestStatus;

  /// Deadline of the pending ceremony, or null when none is running. Server
  /// authoritative: re-hydrated from `ownKeyBundleStatus` on every connect, so
  /// it never needs local persistence.
  DateTime? get identityResetDeadline => _identityResetDeadline;

  /// Whether the pending ceremony used a recovery key (1 h instead of 72 h).
  bool get identityResetShortened => _identityResetShortened;

  /// Last answer to a reset request: 'pending', 'existing', 'cooldown',
  /// 'invalid_phrase', 'locked', 'not_enrolled', or one of the two synthetic values
  /// ([identityResetNoAnswerStatus], [identityResetPhraseTooNewStatus]).
  /// Null once consumed by the UI.
  String? get identityResetRequestStatus => _identityResetRequestStatus;

  /// A completed ceremony is waiting to be spent by a key upload.
  bool _identityResetCompleted = false;
  bool get identityResetCompleted => _identityResetCompleted;

  void clearIdentityResetRequestStatus() {
    if (_identityResetRequestStatus == null) return;
    _identityResetRequestStatus = null;
    notifyListeners();
  }

  /// Answer the server owes us for a reset request we just sent.
  ///
  /// Silence is itself an answer the user needs: without this the request
  /// button looks broken (or worse, looks successful) when the socket is down.
  Timer? _identityResetAnswerTimeout;
  static const Duration _identityResetAnswerWindow = Duration(seconds: 6);

  /// Re-reads the ceremony state while one is displayed.
  ///
  /// The deadline is server-authoritative but was fetched ONLY at `socketReady`
  /// (`refreshOwnAccountStatus`), and no server event announces a ceremony
  /// LEAVING 'pending' by completing — `completeDueResets` deliberately fans
  /// out no notification, and `identityResetCancelled` covers only cancels. So
  /// a session that stays connected across the transition kept rendering a
  /// countdown for a ceremony that is already over, until a reload. Observed on
  /// a real device.
  ///
  /// This re-asks instead of guessing locally: whatever ended the ceremony
  /// (completed, cancelled elsewhere, row gone), the next answer is the truth,
  /// and the existing `_hydrateIdentityResetState` already handles every case.
  /// It runs ONLY while a deadline is held, so a normal session pays nothing,
  /// and the period matches the backend's own EVERY_MINUTE sweep — the client
  /// converges within about one tick of the state actually changing.
  Timer? _identityResetRefreshTimer;
  static const Duration _identityResetRefreshPeriod = Duration(minutes: 1);

  /// Starts the re-read while a ceremony is held, stops it when none is.
  /// Idempotent: safe to call from every path that touches the deadline.
  void _syncIdentityResetRefresh() {
    if (_identityResetDeadline == null && !_identityResetCompleted) {
      _identityResetRefreshTimer?.cancel();
      _identityResetRefreshTimer = null;
      return;
    }
    _identityResetRefreshTimer ??= Timer.periodic(
      _identityResetRefreshPeriod,
      (_) => refreshOwnAccountStatus(),
    );
  }

  /// The synthetic status used when the server never answered. Not a server
  /// value — the UI maps it like any refusal, because nothing was started.
  static const String identityResetNoAnswerStatus = 'no_answer';

  /// The synthetic status for a ceremony that DID start, on a phrase that was
  /// correct but too young to shorten it (amendment (xlii)).
  ///
  /// Synthetic for the same reason as [identityResetNoAnswerStatus]: the wire
  /// keeps `status: 'pending'` — a ceremony really is running and the deadline
  /// must still be applied — while the UI needs to say something different from
  /// a plain start. Never a refusal.
  static const String identityResetPhraseTooNewStatus = 'phrase_too_new';

  /// Starts the ceremony. A recovery phrase shortens the wait but never
  /// silences the notifications, and never grants an instant replacement.
  ///
  /// Plan B7: [recoveryPhrase] stays on this device. The wire carries only
  /// `recoveryAuth`, the HKDF-derived proof; the key `recoveryPhrase` is never
  /// emitted by this client.
  void requestIdentityReset({String? recoveryPhrase}) {
    _e2eFlowLog('IDENTITY_RESET_REQUEST', {
      'withPhrase': recoveryPhrase != null,
    });
    _identityResetRequestStatus = null;
    _identityResetAnswerTimeout?.cancel();
    _identityResetAnswerTimeout = Timer(_identityResetAnswerWindow, () {
      _identityResetAnswerTimeout = null;
      if (_identityResetRequestStatus != null) return;
      _identityResetRequestStatus = identityResetNoAnswerStatus;
      _e2eFlowLog('IDENTITY_RESET_NO_ANSWER', {});
      notifyListeners();
    });
    _emit?.call('resetIdentityRequest', <String, dynamic>{
      if (recoveryPhrase != null && recoveryPhrase.isNotEmpty)
        'recoveryAuth': RecoveryPhrase.deriveAuthSecret(recoveryPhrase),
    });
  }

  /// Re-asks the server for this account's protection state.
  ///
  /// Called on every `socketReady`, NOT only when this device is missing its
  /// identity. The ceremony deadline lives in memory only, so without this a
  /// session that restarts (or was closed when the request was made) shows no
  /// countdown and no cancel button — while the push it received says to open
  /// the app and cancel. The cancel affordance is the entire point of the
  /// delay, so it has to survive a restart. Costs one small event per connect,
  /// alongside the four list fetches already made there.
  void refreshOwnAccountStatus() {
    _emit?.call('checkOwnKeyBundle', <String, dynamic>{});
  }

  /// Stops a pending ceremony. Any signed-in session may do this, with no key
  /// required — that is the whole point of the delay.
  void cancelIdentityReset() {
    _e2eFlowLog('IDENTITY_RESET_CANCEL', {});
    _emit?.call('resetIdentityCancel', <String, dynamic>{});
  }

  /// Enrolls or replaces the recovery phrase. The phrase is generated on this
  /// device, shown once, and never stored locally — and since plan B7 never
  /// sent: the server receives `authSecret` (HKDF of the phrase) to verify
  /// against, and a backup sealed under a key it cannot derive.
  void setRecoveryKey(String phrase, {SealedIdentityBackup? backup}) {
    // PR2.4: this is the one moment the phrase exists in the process, so it
    // is the only place a phrase wrap of the contact-backup content key can
    // be minted. But the wrap REPLACES the previous one and is uploaded at
    // once, so it is announced only when the server confirms it stored this
    // phrase ([onRecoveryKeySet]); until then it is held here, in memory only.
    // Held BEFORE the emit: an answer delivered inside it must find it.
    _pendingRecoveryPhraseTimer?.cancel();
    _pendingRecoveryPhrase = phrase;
    _pendingRecoveryPhraseTimer = Timer(
      _pendingRecoveryPhraseWindow,
      _dropPendingRecoveryPhrase,
    );
    _emit?.call('setRecoveryKey', <String, dynamic>{
      'authSecret': RecoveryPhrase.deriveAuthSecret(phrase),
      // (lxxviii) clause 1: the phrase-sealed identity backup, written with
      // the verifier in one transaction. Absent only on legacy callers.
      if (backup != null) 'backup': backup.toWire(),
    });
  }

  /// The phrase waiting for the server's `recoveryKeySet` answer. Null
  /// outside that window.
  String? _pendingRecoveryPhrase;
  Timer? _pendingRecoveryPhraseTimer;

  /// Must exceed the enrolment screen's WHOLE wait (`sealAndStoreBackup`):
  /// the wait for the answer (6 s) plus the read of the server's copy (6 s),
  /// 12 s, plus timer drift. A success in the last instants is shown as saved,
  /// so the phrase must still be here for it. 15 s: the wait plus 3 s of
  /// margin, and only RAM holds the phrase meanwhile.
  static const Duration _pendingRecoveryPhraseWindow = Duration(seconds: 15);

  /// A save PROVEN by reading the server's copy (the exact seal just sent):
  /// flips the flags and hands [phrase] to [onRecoveryPhraseEnrolled] exactly
  /// as [onRecoveryKeySet] does, unless [alreadyMinted] (a `true` answer got
  /// there first). The pending phrase is dropped here, so an answer that
  /// arrives later finds nothing and cannot mint it twice; [phrase] is passed
  /// in because a `false` answer may already have dropped the pending one.
  void recoveryKeyStoredByServerCopy(
    String phrase, {
    required bool alreadyMinted,
  }) {
    _dropPendingRecoveryPhrase();
    _hasIdentityBackup = true;
    _hasRecoveryPhrase = true;
    _recoveryKeyLegacy = false;
    notifyListeners();
    if (!alreadyMinted) onRecoveryPhraseEnrolled?.call(phrase);
  }

  void _dropPendingRecoveryPhrase() {
    _pendingRecoveryPhraseTimer?.cancel();
    _pendingRecoveryPhraseTimer = null;
    _pendingRecoveryPhrase = null;
  }

  /// Fired by [setRecoveryKey] with the phrase that was just enrolled (or
  /// re-generated). Wired by `ConnectionProvider.setProviders`, like
  /// [onPasscodeLockRevoke]. Optional by design: the contact backup's real
  /// door is the password, and a phrase wrap is a second one.
  void Function(String phrase)? onRecoveryPhraseEnrolled;

  /// Handler for `identityResetStatus` — the answer to our own request.
  void onIdentityResetStatus(dynamic data) {
    if (data is! Map) return;
    final status = data['status'];
    if (status is! String) return;
    _identityResetAnswerTimeout?.cancel();
    _identityResetAnswerTimeout = null;
    // Deadline first: the ceremony is real regardless of the phrase verdict.
    if (status == 'pending' || status == 'existing') {
      _applyResetDeadline(data['deadlineAt'], data['shortened'] == true);
    }
    // A too-young phrase still answers `pending`; only the message differs, so
    // the substitution happens here and nothing above it is affected. An older
    // server omits the flag and behaves exactly as before.
    _identityResetRequestStatus =
        status == 'pending' && data['phraseTooNew'] == true
        ? identityResetPhraseTooNewStatus
        : status;
    _e2eFlowLog('IDENTITY_RESET_STATUS', {
      'status': _identityResetRequestStatus,
    });
    notifyListeners();
  }

  /// Handler for `identityResetPending` — broadcast to EVERY session of the
  /// account, including sessions that did not ask for it. That is the alarm.
  void onIdentityResetPending(dynamic data) {
    if (data is! Map) return;
    _applyResetDeadline(data['deadlineAt'], data['shortened'] == true);
    _e2eFlowLog('IDENTITY_RESET_PENDING', {
      'shortened': _identityResetShortened,
    });
    notifyListeners();
  }

  /// Handler for `identityResetCancelled` — room-wide, so every surface clears
  /// together no matter which session tapped cancel.
  void onIdentityResetCancelled(dynamic data) {
    _identityResetDeadline = null;
    _identityResetShortened = false;
    _identityResetCompleted = false;
    _syncIdentityResetRefresh();
    _e2eFlowLog('IDENTITY_RESET_CANCELLED', {});
    notifyListeners();
  }

  /// Handler for `identityResetCancelResult` — this session's own answer.
  void onIdentityResetCancelResult(dynamic data) {
    final cancelled = data is Map && data['cancelled'] == true;
    if (!cancelled) {
      // Nothing pending: the ceremony already reached a terminal state.
      _e2eFlowLog('IDENTITY_RESET_CANCEL_NOOP', {});
    }
  }

  /// Handler for `recoveryKeySet`.
  bool? _recoveryKeySetResult;
  bool? get recoveryKeySetResult => _recoveryKeySetResult;

  /// (lxxviii): whether the server holds a phrase-sealed identity backup for
  /// this account. Null until an `ownKeyBundleStatus` said either way. This
  /// drives the DEVICES-screen nudge only (an enrolled primary needs the
  /// blob); the Chats line and the door offer use [hasRecoveryPhrase].
  bool? get hasIdentityBackup => _hasIdentityBackup;
  bool? _hasIdentityBackup;

  /// (lxxxiii) clause 4: whether ANY recovery phrase is enrolled, blob or
  /// not. A pre-(lxxviii) verifier-only phrase already resets the password,
  /// so its owner must not be asked for "12 words" again. Null until an
  /// `ownKeyBundleStatus` carried the field (absent on an older server).
  bool? get hasRecoveryPhrase => _hasRecoveryPhrase;
  bool? _hasRecoveryPhrase;

  /// Whether the account is LOCKED (enrolled: an `account_authorizations`
  /// row exists), as the server last said in `ownKeyBundleStatus`. Null until
  /// a status carried an EXPLICIT bool: the fail-closed default the identity
  /// guard uses (absent = true) must never read as "locked" here, and never
  /// as "not locked" either. Explicit `false` also proves this install is not
  /// a LINKED device: linking needs the row, and the row is never dropped.
  bool? get accountLocked => _accountLocked;
  bool? _accountLocked;

  /// The account lock was armed from this install just now; the status that
  /// confirms it is still on its way.
  void markAccountLocked() {
    if (_accountLocked == true) return;
    _accountLocked = true;
    _owedEnrolment = null;
    notifyListeners();
  }

  /// Asks the server for the lock state and completes with the next EXPLICIT
  /// answer (`linkingEnabled` as a bool), or null when none came within
  /// [wait]. The cached [accountLocked] can be older than an enrolment whose
  /// answer was lost, so the arming sequence never sends an enrolment on it:
  /// it waits here. A reconnect during the wait is survived, because every
  /// `socketReady` asks again ([refreshOwnAccountStatus]).
  Future<bool?> requestAccountLockStatus(Duration wait) {
    final waiter = Completer<bool?>();
    _lockStatusWaiters.add(waiter);
    final limit = Timer(wait, () {
      if (_lockStatusWaiters.remove(waiter)) waiter.complete(null);
    });
    refreshOwnAccountStatus();
    return waiter.future.whenComplete(limit.cancel);
  }

  final List<Completer<bool?>> _lockStatusWaiters = <Completer<bool?>>[];

  void _answerLockStatusWaiters(bool? locked) {
    if (_lockStatusWaiters.isEmpty) return;
    final waiters = List<Completer<bool?>>.of(_lockStatusWaiters);
    _lockStatusWaiters.clear();
    for (final waiter in waiters) {
      waiter.complete(locked);
    }
  }

  /// Whether the server is known to publish a key bundle for this install:
  /// its own upload was acked in this process, or it loaded its keys from
  /// storage and the server said a bundle exists. The enrolment that arms the
  /// lock is refused (`no_published_identity`) before that.
  bool get ownIdentityPublished =>
      _ownBundleAcked ||
      (_ownBundleExists == true && !_encryptionService.needsKeyUpload);
  bool _ownBundleAcked = false;
  bool? _ownBundleExists;

  /// Whether the identity THIS install holds is the one the account publishes
  /// right now, as far as the server has said on this connection: the server
  /// acked this install's own key-bundle upload (it stores exactly the
  /// uploaded identity, `upsertKeyBundle`) and no `ownIdentityReplaced` came
  /// since. Cleared at every connect, on a refused upload and on that event.
  /// Stricter than [ownIdentityPublished], whose stored-keys branch is also
  /// true on a device another sign-in has replaced. The offer to lock an
  /// existing account requires this: a replaced device must never seal ITS
  /// identity over the account's stored copy.
  bool get ownIdentityConfirmedPublished => _ownIdentityConfirmed;
  bool _ownIdentityConfirmed = false;

  /// Plan B7: the stored recovery key was set by a client that sent the phrase
  /// to the server in plaintext (`phrase_v1`), so it must be replaced. Null
  /// until an `ownKeyBundleStatus` carried the field (absent on an older
  /// server: nothing is asked).
  bool? get recoveryKeyLegacy => _recoveryKeyLegacy;
  bool? _recoveryKeyLegacy;

  void onRecoveryKeySet(dynamic data) {
    final pending = _pendingRecoveryPhrase;
    _dropPendingRecoveryPhrase();
    _recoveryKeySetResult = data is Map && data['success'] == true;
    if (_recoveryKeySetResult == true && pending != null) {
      onRecoveryPhraseEnrolled?.call(pending);
    }
    // A phrase (re)enrolment always carries the freshly sealed blob now, so a
    // success means the server holds a phrase AND a backup — flip both
    // without waiting for the next `ownKeyBundleStatus`.
    if (_recoveryKeySetResult == true) {
      _hasIdentityBackup = true;
      _hasRecoveryPhrase = true;
      // Whatever was stored is replaced by an authSecret verifier.
      _recoveryKeyLegacy = false;
    }
    notifyListeners();
  }

  void clearRecoveryKeySetResult() {
    if (_recoveryKeySetResult == null) return;
    _recoveryKeySetResult = null;
    notifyListeners();
  }

  void _applyResetDeadline(dynamic deadlineAt, bool shortened) {
    if (deadlineAt is! String) return;
    final parsed = DateTime.tryParse(deadlineAt);
    if (parsed == null) return;
    _identityResetDeadline = parsed.toLocal();
    _identityResetShortened = shortened;
    _identityResetCompleted = false;
    _syncIdentityResetRefresh();
  }

  /// Handler for the `ownIdentityReplaced` server event (Phase 0a): ANOTHER
  /// sign-in replaced this account's key bundle. Usually a legitimate new
  /// device/browser sign-in or reinstall — the UI copy must say so — but it is
  /// also exactly what a password-only takeover looks like, so it is durable
  /// and survives restarts until dismissed.
  void onOwnIdentityReplaced(dynamic data) {
    // Amendment (li) clause 1. The value the server hands us here ends up as
    // the persisted DISMISSAL WATERMARK the moment the user taps dismiss, and
    // everything older than that watermark is suppressed forever — so an
    // unvalidated `9999-…` would turn the most natural button on this alarm
    // into a permanent off switch for the §6.0 offline-learn path.
    //
    // On THIS path an untrustworthy value must still raise the alarm: the
    // event is the alarm and the timestamp is only metadata. So fall back to
    // our own clock, exactly as an absent field already did.
    final raw = data is Map && data['occurredAt'] is String
        ? data['occurredAt'] as String
        : null;
    final occurredAt =
        EncryptionService.normalizeServerInstant(raw) ??
        DateTime.now().toUtc().toIso8601String();
    _e2eFlowLog('OWN_IDENTITY_REPLACED_EVENT', {
      'occurredAt': occurredAt,
      'rejectedRaw': raw != null && raw != occurredAt,
    });
    _encryptionService.recordOwnIdentityReplaced(occurredAt);
    // Another sign-in published a different identity: this install's key is
    // no longer the account's ([ownIdentityConfirmedPublished]).
    _ownIdentityConfirmed = false;
    notifyListeners();
  }

  /// Handler for `oneTimePreKeysUploaded` server event.
  void onOneTimePreKeysUploaded(dynamic data) {
    debugPrint('[E2E] One-time pre-keys uploaded to server');
  }

  /// Handler for `preKeyBundleResponse` server event.
  /// Completes the pending pre-key fetch for the given (user, device). A
  /// server that predates per-device bundles echoes no `deviceId` — that
  /// means device 1, so the legacy pairing keeps working.
  void onPreKeyBundleResponse(dynamic data) {
    final map = data as Map<String, dynamic>;
    final userId = map['userId'] as int;
    final deviceId = map['deviceId'] is int ? map['deviceId'] as int : 1;
    final bundle = map['bundle'];
    _e2eFlowLog('PREKEY_RESP', {
      'userId': userId,
      'deviceId': deviceId,
      'hasBundle': bundle != null && bundle is Map<String, dynamic>,
    });
    // TWO independent waiter sets, deliberately. The session fetch and the
    // identity probe of (xlvii) clause 3 must never share a completer: a
    // probe registered in the session map would make a concurrent
    // `ensureSession` join it, return early believing the joined owner builds
    // the session — which the probe never does — and silently drop the
    // force-rebuild flag it removed on its first line.
    _settleBundleWaiter(
      _pendingPreKeyFetches.remove((userId, deviceId)),
      userId,
      deviceId,
      bundle,
    );
    _settleBundleWaiter(
      _pendingIdentityProbes.remove((userId, deviceId)),
      userId,
      deviceId,
      bundle,
    );
  }

  void _settleBundleWaiter(
    Completer<Map<String, dynamic>>? completer,
    int userId,
    int deviceId,
    dynamic bundle,
  ) {
    if (completer == null || completer.isCompleted) return;
    if (bundle == null || bundle is! Map<String, dynamic>) {
      completer.completeError(
        StateError(
          'Recipient has no key bundle (userId=$userId deviceId=$deviceId)',
        ),
      );
      return;
    }
    completer.complete(bundle);
  }

  /// Handler for `ownKeyBundleStatus` server event — the answer to
  /// `checkOwnKeyBundle`. A malformed payload completes as null (UNKNOWN),
  /// never as "no bundle": only an explicit server answer may authorize key
  /// generation.
  ///
  /// (lxxiii) clause 2: the payload additionally carries `linkingEnabled`
  /// (an `account_authorizations` row exists — the registration lock is
  /// armed). ABSENT or malformed reads as TRUE: fail closed to the gating
  /// behaviour, never to a mint an enrolled server would refuse.
  ///
  /// Phase 0b also carries the account-protection state, which is how a
  /// session that was offline at the time still learns about a pending reset
  /// ceremony or a replacement of its identity key.
  void onOwnKeyBundleStatus(dynamic data) {
    final exists = data is Map && data['exists'] is bool
        ? data['exists'] as bool
        : null;
    final linkingEnabled = data is Map && data['linkingEnabled'] is bool
        ? data['linkingEnabled'] as bool
        : true;
    _e2eFlowLog('OWN_BUNDLE_STATUS', {
      'exists': exists,
      'linkingEnabled': linkingEnabled,
    });
    // (lxxviii)/(lxxxiii) clause 4: additive `hasIdentityBackup` and
    // `hasRecoveryPhrase`. Only an EXPLICIT bool is recorded — absent (older
    // server) stays UNKNOWN, and every nudge renders only on an explicit
    // false.
    var changed = false;
    if (data is Map && data['linkingEnabled'] is bool) {
      if (linkingEnabled != _accountLocked) {
        _accountLocked = linkingEnabled;
        changed = true;
      }
    }
    if (data is Map && data['linkingEnabled'] is bool) {
      _answerLockStatusWaiters(linkingEnabled);
    }
    if (exists != null && exists != _ownBundleExists) {
      _ownBundleExists = exists;
      changed = true;
    }
    if (data is Map && data['hasIdentityBackup'] is bool) {
      final hasBackup = data['hasIdentityBackup'] as bool;
      if (hasBackup != _hasIdentityBackup) {
        _hasIdentityBackup = hasBackup;
        changed = true;
      }
    }
    if (data is Map && data['hasRecoveryPhrase'] is bool) {
      final hasPhrase = data['hasRecoveryPhrase'] as bool;
      if (hasPhrase != _hasRecoveryPhrase) {
        _hasRecoveryPhrase = hasPhrase;
        changed = true;
      }
    }
    if (data is Map && data['recoveryKeyLegacy'] is bool) {
      final legacy = data['recoveryKeyLegacy'] as bool;
      if (legacy != _recoveryKeyLegacy) {
        _recoveryKeyLegacy = legacy;
        changed = true;
      }
    }
    if (changed) notifyListeners();
    // (lxxvi) clause 1: persist the CLEARTEXT enrolment hint the LOCK SCREEN
    // reads (`account_enrolled_hint_<uid>` — the erase panel cannot read E2E
    // state; on web the store is wrapped while locked). Only an EXPLICIT
    // server bool is recorded: the fail-closed default above (absent ⇒ true)
    // guards key minting and must not claim enrolment for copy.
    final uid = _currentUserId;
    if (uid != null && data is Map && data['linkingEnabled'] is bool) {
      unawaited(
        AccountEnrolledHint.write(userId: uid, enrolled: linkingEnabled),
      );
    }
    if (data is Map) {
      _hydrateIdentityResetState(data);
      final replacedAt = data['identityReplacedAt'];
      // (lxxx) clause 5: additive. Absent (older server) ⇒ null ⇒ the row is
      // reported exactly as before.
      final replacedTo = data['identityReplacedTo'];
      if (replacedAt is String && replacedAt.isNotEmpty) {
        // Respects the user's dismissal watermark inside the service, and
        // ignores a row that merely ends at our OWN published identity.
        unawaited(
          _encryptionService
              .recordOwnIdentityReplacedFromServer(
                replacedAt,
                replacedTo: replacedTo is String && replacedTo.isNotEmpty
                    ? replacedTo
                    : null,
              )
              .then((_) => notifyListeners()),
        );
      }
    }
    final completer = _pendingOwnBundleCheck;
    if (completer == null || completer.isCompleted) return;
    final reset = data is Map ? data['identityReset'] : null;
    completer.complete(
      exists == null
          ? null
          : ServerIdentityGuard(
              exists: exists,
              linkingEnabled: linkingEnabled,
              resetCompleted: reset is Map && reset['status'] == 'completed',
              hasIdentityBackup: data is Map && data['hasIdentityBackup'] == true,
            ),
    );
  }

  /// Applies the server's view of the ceremony. Absent field (older server)
  /// leaves local state untouched; explicit null means "nothing running".
  ///
  /// Dart returns null for both, so absence is asked of the MAP, not the
  /// lookup: a payload that simply omits the field must never wipe a live
  /// countdown banner.
  void _hydrateIdentityResetState(Map<dynamic, dynamic> data) {
    if (!data.containsKey('identityReset')) return;
    final identityReset = data['identityReset'];
    if (identityReset == null) {
      if (_identityResetDeadline == null && !_identityResetCompleted) return;
      _identityResetDeadline = null;
      _identityResetShortened = false;
      _identityResetCompleted = false;
      _syncIdentityResetRefresh();
      notifyListeners();
      return;
    }
    if (identityReset is! Map) return;
    final status = identityReset['status'];
    if (status == 'pending') {
      // `shortened` comes back too: a session that reconnects INTO a 1 h
      // recovery-key ceremony must not describe it as the 72 h one. Absent on
      // an older server, which reads as the un-shortened default.
      _applyResetDeadline(
        identityReset['deadlineAt'],
        identityReset['shortened'] == true,
      );
      notifyListeners();
      return;
    }
    if (status == 'completed') {
      _identityResetDeadline = null;
      _identityResetCompleted = true;
      // Still re-reading: a completed ceremony is waiting to be SPENT by an
      // upload, and that transition has no event either.
      _syncIdentityResetRefresh();
      notifyListeners();
      _maybeSpendCompletedReset();
    }
  }

  bool _spendingCompletedReset = false;

  /// Issue #207: the server spends a completed ceremony on the first upload
  /// of a DIFFERENT identity, and no gate state makes one on its own — a
  /// keyless install refuses to mint while the lock is armed, a (lxiv)
  /// mismatched one returns before any publish, and a lock-refused one only
  /// re-uploads on its next connect. Without this the user waits out the
  /// delay on the gate and nothing happens. Healthy sessions do nothing: a
  /// same-identity re-upload spends nothing.
  void _maybeSpendCompletedReset() {
    final userId = _currentUserId;
    if (userId == null || _spendingCompletedReset) return;
    if (_e2eInitialized) {
      if (!_identityUploadLocked) return;
      _spendingCompletedReset = true;
      unawaited(
        _encryptionService
            .getKeyBundleForReupload()
            .then((bundle) {
              if (bundle != null) _emit?.call('uploadKeyBundle', bundle);
              _e2eFlowLog('IDENTITY_RESET_SPEND', {'shape': 'locked'});
            })
            .whenComplete(() => _spendingCompletedReset = false),
      );
      return;
    }
    if (!_identityIncomplete && !_deviceMaterialMismatch) return;
    _spendingCompletedReset = true;
    unawaited(
      _spendCompletedResetOnGate(userId).whenComplete(
        () => _spendingCompletedReset = false,
      ),
    );
  }

  Future<void> _spendCompletedResetOnGate(int userId) async {
    _e2eFlowLog('IDENTITY_RESET_SPEND', {
      'shape': _deviceMaterialMismatch ? 'mismatch' : 'keyless',
    });
    if (_deviceMaterialMismatch) {
      if (!await _encryptionService.disposeMismatchedMaterialForReset(
        _ownDeviceId,
        // Issue #208: the disposal wipes the store the contact store reads.
        // It waits on a cross-tab lock first; by then the account may have
        // changed, and the disposal would wipe the NEW account's namespace
        // and retire its queues. Throwing refuses the wipe.
        beforeWipe: () async {
          if (_currentUserId != userId) {
            throw StateError('account changed during the reset disposal');
          }
          await prepareFreshDeviceLife();
        },
      )) {
        return;
      }
      if (_currentUserId != userId) return;
      _deviceMaterialMismatch = false;
    }
    // The guard re-asks the server, which still reports `completed` while
    // the grant is spendable — that answer, not this flag, authorizes the
    // mint inside the service.
    await initializeE2E(userId);
  }

  Completer<ServerIdentityGuard?>? _pendingOwnBundleCheck;

  /// Server check backing the identity guard in
  /// [EncryptionService.initialize]: a [ServerIdentityGuard] pair only on an
  /// explicit server answer; null (UNKNOWN) on no socket, timeout, or any
  /// error. Callers MUST treat null as "do not decide".
  Future<ServerIdentityGuard?> _checkServerIdentity() async {
    final emit = _emit;
    if (emit == null) return null;
    final existing = _pendingOwnBundleCheck;
    if (existing != null) return existing.future;
    final completer = Completer<ServerIdentityGuard?>();
    _pendingOwnBundleCheck = completer;
    // The timeout completes the SHARED completer, not a per-caller wrapper:
    // a per-caller `.timeout()` resolves only the first awaiter and orphans
    // any concurrent one forever (review finding). Completing the completer
    // itself resolves every awaiter to UNKNOWN together.
    final timeout = Timer(const Duration(seconds: 6), () {
      if (!completer.isCompleted) completer.complete(null);
    });
    try {
      _e2eFlowLog('OWN_BUNDLE_CHECK_EMIT', {});
      emit('checkOwnKeyBundle', <String, dynamic>{});
      return await completer.future;
    } catch (_) {
      return null;
    } finally {
      timeout.cancel();
      // A newer check may already own the field — never clobber it.
      if (identical(_pendingOwnBundleCheck, completer)) {
        _pendingOwnBundleCheck = null;
      }
    }
  }

  void onPreKeysLow(dynamic data) =>
      _replenishOneTimePreKeys(reason: 'server_low');

  /// Mints a fresh batch under the CURRENT identity and uploads it.
  ///
  /// Two callers, one invariant — the account must always have servable
  /// one-time pre-keys for the identity it publishes: the server's `preKeysLow`
  /// signal, and the moment a REPLACED identity gets published (whose pool the
  /// upsert's epoch purge just emptied). Safe to call spuriously: the identity
  /// is read fresh, `_generatingMoreKeys` collapses concurrent calls, and the
  /// server refuses a batch tagged with an identity it does not publish.
  void _replenishOneTimePreKeys({required String reason}) {
    if (_generatingMoreKeys) return;
    // (lxiv): a mismatched install must not deposit OTPs into a pool it does
    // not own; the server would refuse them anyway.
    if (_deviceMaterialMismatch) return;
    _generatingMoreKeys = true;
    debugPrint('[E2E] Replenishing one-time pre-keys (reason=$reason)');
    Future<void>(() async {
          final identity = await _encryptionService
              .currentIdentityPublicKeyBase64();
          if (identity == null || identity.isEmpty) {
            const deferred = 'identity_epoch_required';
            debugPrint('[E2E] OTP replenishment deferred: $deferred');
            E2ePersistentDiag.record('OTP_REPLENISH_DEFERRED', {
              'reason': deferred,
            });
            _e2eFlowLog('OTP_REPLENISH_DEFERRED', {'reason': deferred});
            return;
          }
          final keys = await _encryptionService.generateMorePreKeys();
          final registrationId = await _encryptionService
              .currentRegistrationId();
          _emit?.call('uploadOneTimePreKeys', {
            'keys': keys,
            'identityPublicKey': identity,
            'registrationId': ?registrationId,
          });
          debugPrint(
            '[E2E] Uploaded ${keys.length} new one-time pre-keys ($reason)',
          );
          _e2eFlowLog('OTP_REPLENISHED', {
            'count': keys.length,
            'reason': reason,
          });
        })
        .catchError((e) {
          debugPrint('[E2E] Failed to replenish pre-keys: $e');
          E2ePersistentDiag.record('OTP_REPLENISH_FAILED', {
            'reason': e.toString(),
          });
        })
        .whenComplete(() => _generatingMoreKeys = false);
  }

  /// Handler for `sessionRebuildNeeded` server event.
  /// Marks the session for rebuild on the next ensureSession call.
  ///
  /// A BOX-MADE friend's event is ignored ([isBoxOnlyPeer]). The event is a
  /// bare server relay, so anyone who runs the server can forge it, and
  /// honouring it costs this device one handle lookup
  /// ([invalidateDeviceList]) that a non-friend never causes: one forged
  /// event per candidate account would test it against the friend list
  /// (audit 2026-12-14, AccountSide F1). A box-made friend never sends it:
  /// every emit site (`_requestSessionRebuildForPeer`, the identity-reset
  /// ask, the restore sweep `_requestSessionRebuilds`) skips a box-made peer,
  /// which re-keys over the box instead. A friend from before the box still
  /// sends it legitimately (the restore sweep and the Bad MAC ask are its
  /// heal path), so its event is still honoured and the probe stays open for
  /// it — a known gap (docs/METADATA.md).
  void onSessionRebuildNeeded(dynamic data) {
    final fromUserId = (data as Map<String, dynamic>)['fromUserId'] as int;
    if (isBoxOnlyPeer?.call(fromUserId) ?? false) {
      _e2eFlowLog('SESSION_REBUILD_IGNORED', {'fromUserId': fromUserId});
      return;
    }
    // Mark session for rebuild — actual delete happens atomically in ensureSession
    // before the next send, avoiding the race where a hot-path deleteSession
    // wipes a session that encrypt() is about to use.
    // Legacy event — it predates devices, so it names the device-1 session.
    _forceSessionRebuild.add((fromUserId, 1));
    // Peer wedged after a phrase restore, 2026-09-22: a peer whose identity
    // moved to a NEW deviceId leaves us holding BOTH a dead session and the
    // verified list that keeps pointing every send and every accept-gate
    // check at the device it abandoned. Invalidate only: no send refetches,
    // the box refresh ([onDeviceListInvalidated]) looks the list up again.
    invalidateDeviceList(fromUserId);
    _e2eFlowLog('SESSION_REBUILD_RECEIVED', {'fromUserId': fromUserId});
  }

  // ---------- Lifecycle ----------

  /// Called when the socket connects.
  ///
  /// On fresh connect: resets all state.
  /// On reconnect (same user): preserves [_e2eInitialized] to avoid
  /// re-running initialize() which can cause transient mobile storage errors
  /// (`_initializeE2E()` skips when `_e2eInitialized = true`).
  void onConnect(bool isReconnect) {
    // (lxiv) final-review P1: the confirmed own-device id is a PER-SOCKET
    // fact — the new socket's id is unknown until ITS socketReady, and after a
    // §6.2 rebind or §5.1 link reconnect it is guaranteed DIFFERENT. Carrying
    // the old confirmation into the `socketReady` init gate TOFU-stamped
    // the just-cleared material slot with the STALE id, and the fresh id then
    // tripped the mismatch gate — stranding the exact device the ceremony had
    // just recovered. Unconfirmed is the documented-safe state between connect
    // and ready (amendment (xii)): sends behave as device 1 and own-row
    // scoping defers, costing nothing for the ~1 RTT until socketReady.
    _ownDeviceIdConfirmed = false;
    if (!isReconnect) {
      _e2eInitialized = false;
      _decryptedContentCache.clear();
      _forceSessionRebuild.clear();
      _generatingMoreKeys = false;
      _deviceMaterialMismatch = false;
      // (lxvii) clause 2 made this flag authorize disposing an existing
      // identity, so a lock left standing by the previous account must never
      // reach the next one's ceremony.
      _identityUploadLocked = false;
      // The keyless gate belongs to the account that hit it, not the next.
      _identityIncomplete = false;
      _keepKeysPending = false;
      _mintWithoutWords = false;
      _keepKeysBusy = false;
      _encryptionService.releaseRestoreHold();
      _owedEnrolment = null;
      _initEpoch++;
      _currentUserId = null;
      // (lxxx) clause 7: a restore left `failed` under the previous account
      // must not gate the next one. The §6.2 rebind is a reconnect of the
      // SAME user and never reaches this branch.
      _resetRestoreMachine();
      // Fresh connect may be a different account: forget verified lists AND
      // their rollback pins (they are per-account TOFU state).
      _deviceListCache.clear();
      _forgetFriendLookups();
      _cancelPendingFetches();
    }
    // On reconnect: preserve _e2eInitialized and caches
  }

  /// Called when the socket disconnects.
  ///
  /// Clears pending fetches but does NOT clear keys
  /// (CLAUDE.md: "Keys NOT cleared on logout").
  void onDisconnect() {
    _dropPendingRecoveryPhrase();
    _cancelPendingFetches();
    // (lxxiii) clause 3: UNKNOWN is deliberately NOT cleared here. A dropped
    // socket does not answer the question the guard asked; clearing would
    // drop the gate and show a keyless shell for exactly the offline window
    // the gate's "checking" state exists for. The next connect re-runs the
    // init and re-decides — that is the only thing that clears it.
  }

  /// Sets [_e2eInitialized] to true. Called after successful E2E initialization.
  void markE2EInitialized() {
    _e2eInitialized = true;
  }

  /// Full reset — clears all E2E state. Used on logout / account switch.
  /// Does NOT clear persisted keys (use [EncryptionService.clearAllKeys] for that).
  void clearAll() {
    _dropPendingRecoveryPhrase();
    _initEpoch++;
    _e2eInitialized = false;
    _generatingMoreKeys = false;
    _currentUserId = null;
    _decryptedContentCache.clear();
    _forceSessionRebuild.clear();
    // Which device we are belongs to the SESSION, not the install (spec §12
    // amendment (xii)). This provider is a process singleton reused across
    // logins, so a device id confirmed for the previous account must not
    // survive into the next one: a stale "confirmed" N would make an own row
    // of a device-1 account look foreign-origin, and the self-sync branch
    // would hand this device's OWN ciphertext to the ratchet — burning the
    // only plaintext copy on `[Decryption failed]`. Back to unconfirmed.
    _ownDeviceId = 1;
    _ownDeviceIdConfirmed = false;
    _deviceMaterialMismatch = false;
    // Same reason as onConnect: a session-scoped refusal, and since (lxvii)
    // a disposal authorization. It must not outlive the account it was
    // answered for.
    _identityUploadLocked = false;
    _identityIncomplete = false;
    _keepKeysPending = false;
    _mintWithoutWords = false;
    _keepKeysBusy = false;
    _encryptionService.releaseRestoreHold();
    _owedEnrolment = null;
    _identityCheckUnavailable = false;
    // One-time pre-keys still waiting for their bundle's ack belong to the
    // account that minted them. Left standing, the next account's ack would
    // release them on its socket and into its pool on the server.
    _dropStashedOneTimePreKeyUpload('account_change');
    _deviceListCache.clear();
    _forgetFriendLookups();
    // The phrase/backup flags are per ACCOUNT too: left standing, user A's
    // `false` puts the Chats line over user B's list until B's first status
    // corrects it — the same class of stale-singleton defect as the ceremony
    // below. Back to UNKNOWN, which renders nothing.
    _hasIdentityBackup = null;
    _hasRecoveryPhrase = null;
    _recoveryKeyLegacy = null;
    _accountLocked = null;
    // A status asked for the previous account answers nobody.
    _answerLockStatusWaiters(null);
    _ownBundleAcked = false;
    _ownIdentityConfirmed = false;
    _ownBundleExists = null;
    // The §6.2 ceremony belongs to the ACCOUNT, and this provider is a process
    // singleton reused across logins. Left standing, user A's countdown renders
    // over user B's session — with a live cancel button that emits
    // `resetIdentityCancel` on B's socket — until B's first `ownKeyBundleStatus`
    // happens to correct it. A false security countdown attributed to the wrong
    // account is exactly the alarm that teaches users to dismiss alarms.
    //
    // The refresh timer must die with that state or it keeps asking the server
    // about a ceremony on a session that is logged out: `_syncIdentityResetRefresh`
    // stops only when the state below is already cleared, so it is called AFTER.
    _identityResetDeadline = null;
    _identityResetShortened = false;
    _identityResetCompleted = false;
    _identityResetRequestStatus = null;
    _identityResetAnswerTimeout?.cancel();
    _identityResetAnswerTimeout = null;
    // (lxxx) clause 7: same ownership as the ceremony state above.
    _resetRestoreMachine();
    _syncIdentityResetRefresh();
    _cancelPendingFetches();
    notifyListeners();
  }

  /// Mid-session passcode re-lock: give up the ability to decrypt.
  ///
  /// [clearAll] is the logout shape and nulls [_currentUserId]; this one keeps
  /// it, because the same user is expected back in a few seconds and
  /// [restoreAfterPasscodeUnlock] needs to know who to re-initialise for.
  ///
  /// Every cache dropped here holds message plaintext or the ability to
  /// produce it.
  ///
  /// Nothing needs to guard the decrypt paths afterwards: they all gate on
  /// [isE2EReady], and this clears it BEFORE the teardown — so no decrypt can
  /// be attempted against a revoked store, which is what would otherwise risk
  /// persisting a permanent `[Decryption failed]` over a readable row.
  Future<void> revokeForPasscodeLock() async {
    _e2eFlowLog('E2E_REVOKE_LOCK', {'wasInitialized': _e2eInitialized});
    _initEpoch++;
    _e2eInitialized = false;
    _generatingMoreKeys = false;
    _decryptedContentCache.clear();
    _forceSessionRebuild.clear();
    _cancelPendingFetches();
    // The phrase must not outlive the lock, nor wrap the backup after it.
    _dropPendingRecoveryPhrase();
    onPasscodeLockRevoke?.call();
    await _encryptionService.revokeForPasscodeLock();
    notifyListeners();
  }

  /// The contact store (`ConnectionProvider`) holds a second in-RAM copy of
  /// the contact graph and a reference to the very store the re-lock revokes;
  /// it must forget both in the same teardown, and re-open after the unlock
  /// or every later write-through would silently stop. Wired by
  /// `ConnectionProvider.setProviders`, like [sessionRebuildPeers].
  void Function()? onPasscodeLockRevoke;
  Future<void> Function()? onPasscodeLockRestore;

  /// The passcode was accepted and the process did NOT restart (native, or a
  /// web reload the platform refused). Brings E2E back for the same user.
  ///
  /// A no-op for E2E when it was never up this session: the boot path owns
  /// that case and is already waiting on [PasscodeUnlockGate]. The contact
  /// store hook runs REGARDLESS of that guard — it is the mirror of the close
  /// in [revokeForPasscodeLock], and an E2E init that arrived by another
  /// route (a reconnect released by the gate) must not leave the store shut
  /// for the rest of the session.
  Future<void> restoreAfterPasscodeUnlock() async {
    // Null until the first `socketReady` starts E2E: a code typed before that
    // still has to open the store.
    final userId = _currentUserId;
    if (userId != null && !_e2eInitialized) {
      _e2eFlowLog('E2E_RESTORE_UNLOCK', {'userId': userId});
      await initializeE2E(userId);
    }
    await onPasscodeLockRestore?.call();
  }

  /// Identity key fingerprint for display in Privacy & Safety screen.
  Future<String?> getIdentityFingerprint() =>
      _encryptionService.getIdentityFingerprint();

  /// Pinned account-identity fingerprint for out-of-band peer verification.
  Future<String?> getPeerIdentityFingerprint(int peerId) =>
      _encryptionService.getPeerIdentityFingerprint(peerId);

  /// Everything the verify-security-keys dialog must show for [peerId]: the
  /// pinned fingerprint and, when there is a change to confirm, the fingerprint
  /// of the key adoption would pin.
  ///
  /// When a warning is standing but NO local candidate exists, this fetches the
  /// peer's currently served account identity so the ceremony has something to
  /// compare (amendment (xlvii) clause 3). That is the post-§6.2 shape: the
  /// accept gate withholds the peer's row before Signal can record a candidate,
  /// so without the fetch there is literally nothing to acknowledge and the
  /// peer stays unreachable in both directions for good.
  ///
  /// The fetch is deliberately narrow — standing warning AND no candidate — so
  /// merely opening the dialog to read a fingerprint never touches the network
  /// and never spends a one-time pre-key.
  Future<PeerIdentityVerification> loadPeerIdentityVerification(
    int peerId, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final local = await _encryptionService.peerIdentityVerification(peerId);
    if (local.hasOffer) return local;
    if (!peersWithChangedIdentity.contains(peerId)) return local;
    final served = await _fetchServedAccountIdentity(peerId, timeout);
    if (served == null) return local;
    return _encryptionService.peerIdentityVerification(
      peerId,
      servedIdentityBase64: served,
    );
  }

  /// The user compared fingerprints out of band and accepted [peerId]'s current
  /// key. Returns whether the anchor actually advanced.
  ///
  /// [adoptIdentityBase64] MUST be the key the dialog displayed, so the pinned
  /// key is the compared key (amendment (xlvii) clause 2).
  ///
  /// On success the state the stale anchor poisoned is dropped: the cached
  /// device list, and the sessions for every device we currently believe the
  /// peer has. Without that the anchor advances while the send path keeps
  /// failing against a list it already refused and a ratchet keyed to the old
  /// identity — the anchor is necessary for recovery but not sufficient.
  Future<bool> acknowledgePeerIdentity(
    int peerId, {
    String? adoptIdentityBase64,
    bool markVerified = false,
  }) async {
    // Capture the addresses BEFORE anything else: the cached list is the only
    // record of which devices we ever addressed, and device 1 covers the legacy
    // single-device address that predates any list.
    final known = _deviceListCache.cached(peerId);
    final wasHeld = peersWithHeldMessages.contains(peerId);
    final addresses = <int>{1, ...?known?.liveDeviceIds};
    // Record the rebuild intent DURABLY BEFORE the anchor advances (amendment
    // (xlviii) clause 1). The advance and the warning clear are both persisted,
    // so if this write came second a kill in between would leave a peer marked
    // "resolved" with no warning and a session still keyed to the replaced
    // identity. Recording first can only over-record: if the acknowledgement is
    // refused we clear it below, and a crash before that costs one pre-key
    // fetch instead of a message.
    final recordedNow = await _encryptionService.recordSessionRebuilds(
      peerId,
      addresses,
    );
    final advanced = await _encryptionService.acknowledgePeerIdentity(
      peerId,
      adoptIdentityBase64: adoptIdentityBase64,
      markVerified: markVerified,
    );
    if (advanced) {
      invalidateDeviceList(peerId, byPerson: true);
      for (final deviceId in addresses) {
        markSessionRebuild(peerId, deviceId: deviceId);
      }
      _e2eFlowLog('PEER_IDENTITY_ADOPTED', {
        'peerId': peerId,
        'rebuiltAddresses': addresses.toList(),
      });
      if (wasHeld) onHeldFramesReleased?.call(peerId);
      onAnchorMoved?.call(peerId);
    } else {
      // Explicitly refused: nothing advanced, so nothing is poisoned and the
      // speculative intent above names no real damage. Only the addresses THIS
      // call recorded are cleared: an intent an earlier, successful
      // acknowledgement left is still owed (its rebuild may not have run).
      // Only an EXPLICIT refusal clears — an exception leaves it standing,
      // which is the safe side.
      await _encryptionService.clearSessionRebuilds(peerId, recordedNow);
    }
    notifyListeners();
    return advanced;
  }

  /// The account identity key the server currently serves for [peerId], or null
  /// when no live device answers with one.
  ///
  /// UNTRUSTED by construction: the only thing done with it is showing its
  /// fingerprint to a human for out-of-band comparison. §3 gives one identity
  /// key per account, so the first live device that answers speaks for all of
  /// them; the loop exists only to survive a device whose bundle is missing.
  ///
  /// A friend ([listIsByHandle]) is never named by id, and its handle lookup
  /// already carries the key: [_servedIdentityByHandle].
  Future<String?> _fetchServedAccountIdentity(
    int peerId,
    Duration timeout,
  ) async {
    if (listIsByHandle(peerId)) return _servedIdentityByHandle(peerId, timeout);

    final List<int> candidates;
    try {
      candidates = await _servedDeviceIdHints(peerId, timeout);
    } catch (e) {
      _e2eFlowLog('PEER_IDENTITY_HINTS_FAILED', {
        'peerId': peerId,
        'error': '$e',
      });
      return null;
    }
    for (final deviceId in candidates) {
      try {
        final bundle = await _fetchBundleAnswer(peerId, deviceId, timeout);
        final identity = bundle['identityPublicKey'];
        if (identity is String && identity.isNotEmpty) {
          _e2eFlowLog('PEER_IDENTITY_SERVED', {
            'peerId': peerId,
            'deviceId': deviceId,
          });
          return identity;
        }
      } catch (e) {
        _e2eFlowLog('PEER_IDENTITY_SERVE_FAILED', {
          'peerId': peerId,
          'deviceId': deviceId,
          'error': '$e',
        });
      }
    }
    return null;
  }

  /// The identity key a handle lookup of friend [peerId] served (E114m): the one
  /// kept from this process's last lookup while it is younger than
  /// [kBoxRelookupFloor] — the lookup that raised the warning is exactly that
  /// one, and it spent the budget a second one would need — else one lookup
  /// the dialog buys as a person's act (no floor, no cap, E114o). When none may
  /// be made the last identity served stands, however old; null when no
  /// lookup ever served one.
  Future<String?> _servedIdentityByHandle(int peerId, Duration timeout) async {
    final known = _servedIdentity[peerId];
    if (known != null && _clock().difference(known.at) < kBoxRelookupFloor) {
      return known.identity;
    }
    if (_owedRelookup(peerId, byPerson: true)) {
      try {
        await _fetchDeviceListAnswer(peerId, timeout);
      } on Object catch (e) {
        _e2eFlowLog('PEER_IDENTITY_LOOKUP_FAILED', {
          'peerId': peerId,
          'error': '$e',
        });
      }
    }
    return _servedIdentity[peerId]?.identity;
  }

  /// Live device ids the server CLAIMS [peerId] has, lowest first.
  ///
  /// Read from the served `listCanonical` WITHOUT verifying its signature, and
  /// that is sound only because of what it is used for: picking which device to
  /// ask for a bundle. A lying server can only make us fetch a key a human then
  /// refuses. Nothing here is cached, adopted, or allowed near the send path —
  /// [getVerifiedDeviceList] remains the only source of addresses that may be
  /// trusted, and it still fails closed.
  ///
  /// Falls back to device 1, which is the right guess for the two shapes that
  /// produce no list: a non-enrolled account, and an install predating (xlv).
  Future<List<int>> _servedDeviceIdHints(int peerId, Duration timeout) async {
    final answer = await _fetchDeviceListAnswer(peerId, timeout);
    final canonical = answer?['listCanonical'];
    if (canonical is! String || canonical.isEmpty) return const [1];
    try {
      final list = parseCanonicalDeviceList(base64Decode(canonical));
      final live = [
        for (final device in list.devices)
          if (device.revokedAtMs == null) device.deviceId,
      ]..sort();
      return live.isEmpty ? const [1] : live;
    } on FormatException {
      return const [1];
    }
  }

  /// One raw `fetchPreKeyBundle` round trip, JOINING any fetch already in
  /// flight for the same address.
  ///
  /// Separate from [ensureSession]'s own fetch on purpose: that one returns
  /// early when it joins an in-flight fetch, because the joined caller builds
  /// the session. This one needs the bundle itself. Joining rather than
  /// replacing matters — the completer map is keyed by address, so registering a
  /// second completer would strand the first until its timeout. Never for a
  /// box-only peer ([isBoxOnlyPeer]): a fetch would name the pair.
  Future<Map<String, dynamic>> _fetchBundleAnswer(
    int userId,
    int deviceId,
    Duration timeout,
  ) {
    if (isBoxOnlyPeer?.call(userId) ?? false) {
      return Future.error(StateError('box peer $userId: no bundle fetch'));
    }
    final addressKey = (userId, deviceId);
    final existing = _pendingIdentityProbes[addressKey];
    if (existing != null) return existing.future;
    final completer = Completer<Map<String, dynamic>>();
    _pendingIdentityProbes[addressKey] = completer;
    // deviceId is omitted for 1 (the server default), matching ensureSession so
    // an older server that predates the field keeps answering.
    _emit?.call('fetchPreKeyBundle', {
      'userId': userId,
      if (deviceId != 1) 'deviceId': deviceId,
    });
    _expireShared(
      completer,
      timeout,
      drop: () {
        if (identical(_pendingIdentityProbes[addressKey], completer)) {
          _pendingIdentityProbes.remove(addressKey);
        }
      },
      error: () => TimeoutException(
        'Pre-key bundle fetch timed out for user $userId device $deviceId',
      ),
    );
    return completer.future;
  }

  /// User dismissed the own-identity-replaced notice.
  Future<void> dismissOwnIdentityReplaced() async {
    await _encryptionService.dismissOwnIdentityReplaced();
    notifyListeners();
  }

  /// Clear all E2E encryption keys. Call on account deletion only.
  ///
  /// The provider's own state resets even when the wipe throws: the service
  /// forgets the account regardless, so a provider still reporting
  /// [isE2EReady] would work for an account nobody holds.
  Future<void> clearEncryptionKeys({int? userId}) async {
    _e2eFlowLog('CACHE_CLEAR', {'scope': 'allE2EKeys'});
    final account = userId ?? _encryptionService.activeUserId;
    try {
      await _encryptionService.clearAllKeys(accountId: userId);
    } finally {
      _e2eInitialized = false;
      _pendingPreKeyFetches.clear();
      _sessionBuilds.clear();
      _pendingIdentityProbes.clear();
      if (account != null) await _forgetAccountFiles(account);
    }
  }

  /// What account deletion removes beyond the `e2e_<uid>_` namespace (audit
  /// 2026-12-14): [account]'s voice-note cache, its attachment copies with
  /// their delete secrets, its owed contact-backup upload time, and the
  /// durable diagnostic log, which names peers and messages. Best effort;
  /// never throws.
  Future<void> _forgetAccountFiles(int account) async {
    try {
      await AudioCacheStore.clearUser(account);
    } on Object catch (e) {
      _e2eFlowLog('ACCOUNT_AUDIO_CLEAR_FAILED', {
        'error': e.runtimeType.toString(),
      });
    }
    try {
      await BoxMediaStore.device().deleteAccount(account);
    } on Object catch (e) {
      _e2eFlowLog('ACCOUNT_MEDIA_CLEAR_FAILED', {
        'error': e.runtimeType.toString(),
      });
    }
    try {
      await ContactBackupService.forgetAccount(account);
    } on Object catch (e) {
      _e2eFlowLog('ACCOUNT_BACKUP_DUE_CLEAR_FAILED', {
        'error': e.runtimeType.toString(),
      });
    }
    await E2ePersistentDiag.clear();
  }

  @override
  void dispose() {
    _answerLockStatusWaiters(null);
    _identityVerdictTimer?.cancel();
    // Only if still ours: a later provider may already have taken the seam.
    if (_revoker.onRevoke == revokeForPasscodeLock) {
      _revoker
        ..onRevoke = null
        ..onRestore = null;
    }
    _cancelPendingFetches();
    _identityResetAnswerTimeout?.cancel();
    _identityResetAnswerTimeout = null;
    _identityResetRefreshTimer?.cancel();
    _identityResetRefreshTimer = null;
    super.dispose();
  }

  // ---------- Private Helpers ----------

  /// Fails [completer] after [timeout] with [error], first running [drop] so
  /// the next caller sends a fresh request. Failing the SHARED completer —
  /// never a per-caller `.timeout()` — fails every awaiter together: the
  /// caller that sent the request AND each one that joined it. A per-caller
  /// timeout released only the sender, so a joiner of a request whose answer
  /// never came (lost with a socket `connect()` replaced) waited forever, and
  /// every box send behind it sat "sending" with no error (0.2.66; same
  /// finding as [_checkServerIdentity]).
  void _expireShared<T>(
    Completer<T> completer,
    Duration timeout, {
    required void Function() drop,
    required Object Function() error,
  }) {
    final timer = Timer(timeout, () {
      if (completer.isCompleted) return;
      drop();
      completer.completeError(error());
    });
    completer.future.whenComplete(timer.cancel).ignore();
  }

  void _cancelPendingFetches() {
    for (final completer in _pendingPreKeyFetches.values) {
      if (!completer.isCompleted) {
        completer.completeError('Disconnected');
      }
    }
    _pendingPreKeyFetches.clear();
    for (final completer in _pendingIdentityProbes.values) {
      if (!completer.isCompleted) {
        completer.completeError('Disconnected');
      }
    }
    _pendingIdentityProbes.clear();
    for (final completer in _pendingDeviceListFetches.values) {
      if (!completer.isCompleted) {
        completer.completeError('Disconnected');
      }
    }
    _pendingDeviceListFetches.clear();
  }
}

/// How a tap on a calm hold ended ([EncryptionProvider.confirmCalmKey]).
enum CalmConfirm {
  /// The served bundle proved the frame's key; it is pinned, held frames drain.
  confirmed,

  /// The served key differs, its signature fails, or the device is absent:
  /// nothing is accepted and the hold becomes the visible one.
  refused,

  /// Nothing could be checked (offline, timeout, lookup spent): try again.
  transient,
}

/// What [EncryptionProvider.adoptCarriedDeviceList] did with a list a
/// peer's device carried inside E2E (metadata-privacy slice (e)).
enum CarriedListOutcome {
  /// Verified under the server's DAK and cached; nothing asked the server.
  adopted,

  /// At or below the version held; nothing done.
  stale,

  /// Not signed under the server's DAK: this process's one server lookup
  /// for the account ran instead, and the cache holds its answer.
  refetched,

  /// Not adopted, and no lookup: malformed, `not enrolled`, a failed chain,
  /// or the lookup was already spent.
  refused,
}

/// Where the (lxxviii) clause-3 phrase restore stands.
enum IdentityRestoreStage {
  idle,
  fetching,
  unsealing,
  adopting,
  uploading,
  rebinding,
  listing,
  done,
  failed,
}

/// Why a phrase restore failed (while [EncryptionProvider.restoreStage] is
/// `failed`). `wrongPhrase` is ONLY the local GCM open failure — it spends no
/// server attempt; `refused` is the server's `restore_refused`.
enum IdentityRestoreFailure { wrongPhrase, noBackup, refused, failed }

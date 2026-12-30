import 'dart:async';
import 'dart:convert';
import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';
import 'contacts/contact_store.dart' show ContactStore;
import 'encryption/content_kv.dart';
import 'encryption/prekey_identity.dart';
import 'encryption/sealed_web_content_kv.dart';
import 'encryption/sealed_web_envelope.dart';
import 'encryption/content_kv_opener_stub.dart'
    if (dart.library.io) 'encryption/content_kv_opener_io.dart';

import '../utils/e2e_diag_log.dart';
import '../utils/e2e_persistent_diag.dart';
import '../utils/message_ids.dart';
import 'plaintext_record_codec.dart';
import 'encryption/signal_stores.dart';
import 'device_link/identity_backup.dart';
import 'passcode_wrap_hook.dart';
import 'encryption/session_cross_context_lock.dart';

/// Thrown by [EncryptionService.initialize] when identity material is present
/// but incomplete.
///
/// Initialization fails CLOSED here on purpose: regenerating would mint a new
/// identity and make every peer's history permanently undecryptable, while
/// refusing leaves the surviving bytes on disk where they may still be
/// recoverable. Because that also means E2E never comes up, this is a distinct
/// type — callers must surface it and offer the §5.1 link (or the §6.2 reset)
/// as the way back in, NOT treat it as a transient init failure. There is no
/// consented "start fresh" (amendment (lxxi)): a device that lost its keys
/// re-enters the account through the primary, never by minting on its own.
class E2eIdentityIncompleteException implements Exception {
  const E2eIdentityIncompleteException();

  @override
  String toString() =>
      'E2eIdentityIncompleteException: identity material is incomplete; '
      'refusing to regenerate without explicit consent';
}

/// Thrown when a missing local identity cannot be checked against the server.
///
/// This is intentionally distinct from [E2eIdentityIncompleteException]:
/// UNKNOWN is transient and must retry on the next connection, while an
/// incomplete identity needs the user's explicit destructive consent.
class E2eIdentityCheckUnavailableException implements Exception {
  const E2eIdentityCheckUnavailableException();

  @override
  String toString() =>
      'E2eIdentityCheckUnavailableException: unable to verify whether '
      'the missing identity is a fresh install';
}

/// Lock by default (0.2.114, item 10): the install holds no identity, the
/// account is NOT locked, and the server holds a copy of its keys sealed
/// under the 12 words. Nothing was minted and nothing uploaded: the person
/// decides first, on the keep-keys screen, between typing the words (the
/// stored identity is adopted) and continuing without them (the mint this
/// refusal held back). Nothing is persisted, so a restart asks again.
class E2eKeepKeysPendingException implements Exception {
  const E2eKeepKeysPendingException();

  @override
  String toString() =>
      'E2eKeepKeysPendingException: a sealed copy of the keys exists; '
      'waiting for the person to type the words or continue without';
}

/// The server's answer to the (lxxi)/(lxxiii) identity guard: whether the
/// account already published a key bundle for this login's device, and
/// whether the registration lock is armed (an `account_authorizations` row
/// exists). `linkingEnabled` defaults to true because an ABSENT field (older
/// server) must fail closed to the gating behaviour, never to a mint the
/// server would refuse.
///
/// `hasIdentityBackup`: the server holds a phrase-sealed copy of the keys.
/// Absent (older server) reads as false: the mint of (lxxiii) clause 2 runs
/// as before.
/// `resetCompleted` (issue #207): the account holds a COMPLETED, unspent §6.2
/// ceremony — the server reports `completed` only while the grant is still
/// spendable. That grant is exactly the authorization the lock waits for, and
/// it is spent by an upload of a DIFFERENT identity, which a keyless install
/// can only make by minting one.
class ServerIdentityGuard {
  const ServerIdentityGuard({
    required this.exists,
    this.linkingEnabled = true,
    this.resetCompleted = false,
    this.hasIdentityBackup = false,
  });

  final bool exists;
  final bool linkingEnabled;
  final bool resetCompleted;
  final bool hasIdentityBackup;
}

/// Thrown when a served pre-key bundle carries an identity key that is NOT the
/// account's (spec §3, enforced per §12 amendment (xxxix)).
///
/// Every device of an account shares one identity key. A bundle that disagrees
/// with the key we already trust for that account did not come from the
/// account: either the server is compromised and is offering its own key for a
/// device the signed list legitimately names, or the account's key changed
/// without the device-list chain reflecting it. Both are machine-in-the-middle
/// until proven otherwise, so the session is refused rather than built.
///
/// Distinct from the same-address rotation warning: THAT is a key changing
/// where one was already known and is surfaced as an alarm the user can read.
/// This is a key that is wrong on arrival, on an address that has none.
class AccountIdentityMismatch implements Exception {
  const AccountIdentityMismatch({required this.userId, required this.deviceId});

  final int userId;
  final int deviceId;

  @override
  String toString() =>
      'AccountIdentityMismatch: the bundle served for userId=$userId '
      'deviceId=$deviceId carries an identity key that is not the account\'s';
}

/// The anchor was about to move (an unverified friend's new key, accepted at
/// the person's tap) but the stamp-before-move could not be written: the
/// contact store is closed or its write failed. TRANSIENT by design (invariant
/// item 12): nothing moved, no refusal is recorded and no red hold is raised;
/// the calm line shows failed and is tappable again.
class AccountIdentityStampFailed implements Exception {
  const AccountIdentityStampFailed({required this.peerId});

  final int peerId;

  @override
  String toString() =>
      'AccountIdentityStampFailed: the stamp for peer $peerId could not be '
      'written, so its anchor did not move';
}

/// A message's wire identity (metadata-privacy PR2.1): the sender's wire id
/// (`E2eEnvelope.msgId`) is unique only per SENDER — the server enforces
/// `UNIQUE(senderId, sendToken)` and nothing more — so it never identifies a
/// message without the account that sent it. `senderId` must come from an
/// authenticated source: the peer whose Signal session decrypted the message,
/// or our own account for our own sends. Never a bare server field.
typedef WireKey = ({int senderId, String wireId});

/// This device's box seen marks (decision 73, E73a): per chat, the send
/// time (ms) of the newest box message shown here; `base` for a chat never
/// shown here. See [EncryptionService.boxSeenMarks].
typedef BoxSeenMarks = ({int base, Map<int, int> chats});

class EncryptionService {
  EncryptionService({
    int decryptedContentCacheLimit = 2000,
    SessionCrossContextLockRunner? sessionCrossContextLock,
    CrossContextLockHolder? linkLockHolder,
    CrossContextTryLockRunner? linkLockIfAvailable,
  }) : _decryptedContentCacheLimit = decryptedContentCacheLimit,
       _sessionCrossContextLock =
           sessionCrossContextLock ?? runSessionCrossContextLocked,
       _holdLink = linkLockHolder ?? holdCrossContextLock,
       _runLinkLockIfAvailable =
           linkLockIfAvailable ?? runCrossContextLockIfAvailable;

  /// Batch size for replenishment (preKeysLow). Server threshold is 10.
  static const int _preKeyBatchSize = 100;

  /// Smaller initial batch for fresh install — faster startup, preKeysLow replenishes when low.
  static const int _initialPreKeyBatchSize = 20;
  static const int _deviceId = 1;

  /// DualStorage: platform-branched Signal-key storage (see
  /// encryption/signal_stores.dart). On web, keys live ONLY in
  /// SharedPreferences/localStorage — historically because keys vanished across
  /// tab closes. NOTE: the old claim that flutter_secure_storage on web is
  /// "IndexedDB+WebCrypto" is FALSE (1.2.1 is localStorage, master key
  /// included) — full note in signal_stores.dart. On mobile, ONLY
  /// flutter_secure_storage (Keychain/Keystore).
  DualStorage _storage = DualStorage(
    FlutterSecureStorage(webOptions: const WebOptions(dbName: 'FireplaceE2E')),
  );

  /// Test-only seam mirroring [debugSetContentKv]: pin the Signal key-value
  /// backend (e.g. a throwing fake proving the residue/prekey enumeration
  /// hardenings — B2b design review R1/R3). Call BEFORE [initialize]; the
  /// stores built there capture the reference.
  @visibleForTesting
  void debugSetDualStorage(DualStorage storage) {
    _storage = storage;
  }

  late SecureIdentityKeyStore _identityStore;
  late SecurePreKeyStore _preKeyStore;
  late SecureSignedPreKeyStore _signedPreKeyStore;
  late SecureSessionStore _sessionStore;

  /// Test-only: the identity store [revokeForPasscodeLock] must empty. Every
  /// public reader is gated on `_initialized`, which the revoke also drops, so
  /// the in-RAM key pair is otherwise unobservable.
  @visibleForTesting
  SecureIdentityKeyStore get debugIdentityStore => _identityStore;

  /// The session store handed to SessionCipher/SessionBuilder. Same object as
  /// [_sessionStore] in production; race probes wrap it via
  /// [debugWrapSessionStore] to gate storeSession deterministically.
  late SessionStore _cipherSessionStore;

  bool _initialized = false;
  bool get isInitialized => _initialized;

  int? _userId;

  /// The account every storage key on this instance is namespaced under, or
  /// null before [initialize]. Exposed so a long-running pass can confirm the
  /// account did not change underneath it before destroying anything.
  int? get activeUserId => _userId;

  /// True when a pass that started for [forUser] is running while another
  /// account (or none) is current. Local message ids restart at the same base
  /// for every account, so a destructive call must refuse rather than act on
  /// the new account's rows. A null [forUser] is an unpinned caller.
  bool _staleAccount(int? forUser) => forUser != null && forUser != _userId;

  /// The plaintext-record store behind every cache/purge/retention path here.
  /// [ContentKv] mirrors the SharedPreferences surface exactly; see its doc
  /// for what each backend guarantees. Kept behind the historical
  /// `_sharedPrefs` name so the call sites below read unchanged.
  ///
  /// The opener is platform-selected (encrypted store on both phones, legacy
  /// prefs everywhere else incl. tests) and memoized AS A FUTURE: two
  /// concurrent first touches must not race two backends into existence.
  ContentKv? _prefs;
  Future<ContentKv>? _prefsOpening;

  ///
  /// A REJECTED opening is NOT memoized. On web a locked passcode vault makes
  /// the opener rethrow instead of falling back (`frontend/docs/e2e-invariants.md`
  /// — falling back there would write the plaintext cache while the app is
  /// still locked), and caching that rejected future made the failure last the
  /// whole PROCESS: every later read rethrew locked even after the user
  /// unlocked, so nothing recovered without a relaunch. The race guarantee is
  /// unchanged — concurrent first touches still share ONE opening; only a
  /// failed one is dropped so the next touch can retry.
  Future<ContentKv> get _sharedPrefs async {
    final cached = _prefs;
    if (cached != null) return cached;
    final opening = _prefsOpening ??= (_kvOpener ?? openPlatformContentKv)();
    try {
      final opened = await opening;
      // A revoke (passcode lock) that ran while this opened dropped
      // `_prefsOpening`; the store it revoked must not become the cache.
      if (identical(_prefsOpening, opening)) _prefs = opened;
      return opened;
    } catch (_) {
      if (_prefsOpening == opening) _prefsOpening = null;
      rethrow;
    }
  }

  /// The same store, for `ContactStore` (`services/contacts/`). One opener per
  /// process: a second `openPlatformContentKv()` call from the contact layer
  /// would bypass the rejected-open retry above and the test seams below, and
  /// on Android could race a second SQLCipher handle onto the same file.
  Future<ContentKv> get contentKv => _sharedPrefs;

  Future<void> _reloadPrefsForCrossContext(ContentKv prefs) => prefs.reload();

  /// Test-only seam: pin the content-store backend (e.g. a SealedWebContentKv
  /// over mocked prefs). Production selection stays with the platform opener.
  @visibleForTesting
  void debugSetContentKv(ContentKv kv) {
    _prefs = kv;
    _prefsOpening = Future.value(kv);
  }

  /// Test-only seam for the OPENER, not the opened store.
  ///
  /// [debugSetContentKv] above pins a store and therefore cannot exercise the
  /// open path at all. This one exists so the "a locked open must not poison
  /// the process" behaviour above has a test: a fake that throws first and
  /// succeeds second.
  @visibleForTesting
  void debugSetContentKvOpener(Future<ContentKv> Function()? opener) {
    _kvOpener = opener;
    _prefs = null;
    _prefsOpening = null;
  }

  Future<ContentKv> Function()? _kvOpener;

  /// Ground truth for a record read, or null when [ContentKv.getString] is
  /// already authoritative on this backend.
  ///
  /// WHY IT EXISTS — do not "simplify" the readers below back onto the cache.
  /// The prefs backend's `reload()` refills its in-memory cache from a snapshot
  /// taken across an await, so a write landing in that window survives in the
  /// store but is DROPPED from the cache. For a plaintext record that miss is
  /// not "no plaintext": the caller re-decrypts a ciphertext whose Signal
  /// ratchet key was consumed at first decrypt, hits DuplicateMessage, and the
  /// row becomes a permanent "[Decryption failed]" while its only readable copy
  /// is still on disk. That shipped as the 2026-07-29 incident. The
  /// read-modify-write in [saveDecryptedContent] reads the same null and can
  /// then write a narrower record — including the "[Decryption failed]" label —
  /// OVER real plaintext, which is unrecoverable loss.
  ///
  /// A lock in this class could not close it: the Signal session stores reload
  /// the SAME underlying singleton throughout decrypt, concurrently with these
  /// writes.
  ///
  /// Which backends answer, and what it costs, is [ContentKv]'s business —
  /// asking it here is what keeps this class free of backend detail. The prefs
  /// backend answers only on web (where `reload()` already paid for the same
  /// enumeration); the native encrypted store answers null because its view
  /// cannot be clobbered.
  Future<Map<String, Object>?> _authoritativeSnapshot() async =>
      (await _sharedPrefs).authoritativeSnapshot();

  /// The raw record at [key]. A null [snapshot] means the backend's own read is
  /// ground truth. A null RESULT means the record is GENUINELY absent.
  String? _rawRecord(
    Map<String, Object>? snapshot,
    ContentKv prefs,
    String key,
  ) {
    if (snapshot == null) return prefs.getString(key);
    final value = snapshot[key];
    return value is String ? value : null;
  }

  /// Record keys under [prefix], from whichever view is authoritative.
  Iterable<String> _recordKeys(
    Map<String, Object>? snapshot,
    ContentKv prefs,
    String prefix,
  ) => (snapshot?.keys ?? prefs.getKeys()).where((k) => k.startsWith(prefix));

  final int _decryptedContentCacheLimit;
  final SessionCrossContextLockRunner _sessionCrossContextLock;

  /// Per-session dedupe for the non-authoritative `PLAINTEXT_SCAN_SKIPPED`
  /// durable: a fallback-to-prefs session sweeping over sealed envelopes
  /// would otherwise record it once per sweep and evict real evidence from
  /// the cap-80 durable log. See `_messageIdsMatching`.
  bool _scanSkippedDiagRecorded = false;

  /// Test-only seam: wrap the session store used by SessionCipher /
  /// SessionBuilder (e.g. to hold a storeSession mid-flight and force a
  /// lost-update interleave). Diagnostics keep reading the real
  /// [_sessionStore].
  @visibleForTesting
  void debugWrapSessionStore(SessionStore Function(SessionStore inner) wrap) {
    _cipherSessionStore = wrap(_cipherSessionStore);
  }

  /// True if keys were just generated and need to be uploaded to the server.
  bool needsKeyUpload = false;

  /// This process minted a new account identity ([_discardResidueAndMint]);
  /// the contact store and queues are kept. Consumed once by the box
  /// (`takeIdentityMinted`): our queues are handed to every friend again.
  bool identityMinted = false;

  /// Public key data to upload to the server (set after key generation).
  Map<String, dynamic>? _keysForUpload;

  /// True only between a §5.1 [adoptProvisionedIdentity] and its ceremony's
  /// settlement — the sole state in which [discardProvisionedIdentity] may
  /// destroy key material (T3 review invariant lock).
  bool _provisionalIdentityAdopted = false;

  /// The Web Lock a running §5.1 ceremony holds (see [_linkLockName]); null
  /// when this process has none. Released where
  /// [_provisionalIdentityAdopted] clears.
  void Function()? _releaseLinkHold;
  final CrossContextLockHolder _holdLink;
  final CrossContextTryLockRunner _runLinkLockIfAvailable;

  /// One name per account, shared by every tab of the origin: the tab that
  /// wrote the unsettled marker holds it until it settles or discards.
  String _linkLockName(int userId) => 'fireplace-e2e-link-$userId';

  void _releaseLinkLock() {
    final release = _releaseLinkHold;
    _releaseLinkHold = null;
    release?.call();
  }

  /// Peers whose identity key changed under us, surfaced so the UI can warn
  /// instead of silently trusting the new key.
  ///
  /// PERSISTED (`e2e_<uid>_peer_identity_changed_v1`) and cleared ONLY by
  /// [acknowledgePeerIdentity], i.e. by the user saying "I verified this".
  /// It used to be session-only, so the single warning this product has for a
  /// possible machine-in-the-middle vanished on the next PWA reopen — a user
  /// who was not looking at that chat never learned it happened. Best-effort by
  /// design: a failed read means the warning does not survive a restart (the
  /// pre-2026-08-05 behaviour), never that a change is invented.
  final Set<int> _peersWithChangedIdentity = <int>{};
  Set<int> get peersWithChangedIdentity =>
      Set.unmodifiable(_peersWithChangedIdentity);

  /// Peers whose session build was REFUSED by the (xxxix)/(lv) account-anchor
  /// gate this run. In-memory ONLY: a standing refusal re-fires on the next
  /// build attempt, and the fail-closed state it names is already durable
  /// (the anchor and the warning set). While it holds a peer, the red pill
  /// renders REGARDLESS of the (lxxix) demotion setting — a refusal is the
  /// one shape with no message flow and therefore no other visible door.
  /// Cleared by a successful [acknowledgePeerIdentity].
  final Set<int> _peersRefusedIdentity = <int>{};
  Set<int> get peersRefusedIdentity => Set.unmodifiable(_peersRefusedIdentity);

  /// Peers with a friend's frame HELD unread because it carried an identity
  /// other than the pinned one (plan B3, decision 143; `holdForeignFrame`).
  /// In memory: the held frames wait in the box journal, whose next read
  /// re-judges them and puts the peer back. Cleared when the anchor advances.
  final Set<int> _peersHeldForIdentity = <int>{};
  Set<int> get peersHeldForIdentity => Set.unmodifiable(_peersHeldForIdentity);

  static const int _identityChangedCap = 200;

  String _identityChangedKey(int userId) =>
      'e2e_${userId}_peer_identity_changed_v1';

  /// Called when a peer's identity key changes. Set by the provider.
  void Function(int peerId)? onPeerIdentityChanged;

  /// Amendment (lxxix): whether the user opted back into manual key-change
  /// confirmation. Injected from `SettingsProvider` via the provider wiring;
  /// the default matches the spec default (warnings DEMOTED).
  bool Function() keyChangeWarnings = () => false;

  /// One-shot muted timeline notes (amendment (lxxix)): peerId → ISO-8601
  /// instant of the auto-acknowledged identity change. Persisted per user
  /// (`e2e_<uid>_peer_key_change_notes_v1`) so the muted line survives a
  /// reload (falsification F12). Insertion-ordered and capped by recency,
  /// same eviction style as [_peersWithChangedIdentity].
  final Map<int, String> _peerKeyChangeNotes = <int, String>{};
  Map<int, String> get peerKeyChangeNotes =>
      Map.unmodifiable(_peerKeyChangeNotes);

  String _keyChangeNotesKey(int userId) =>
      'e2e_${userId}_peer_key_change_notes_v1';

  /// Owner decision 152 (2026-11-26): the PERMANENT record of every key change
  /// this device accepted by itself (warnings OFF, friend not verified):
  /// peerId → ascending instants in ms. The chat draws one system line per
  /// instant, in place, for as long as the history lives. Persisted per user
  /// (`e2e_<uid>_peer_key_change_log_v1`, never sent anywhere) and removed by
  /// every path that removes the chat's messages ([forgetKeyChangeLog]) and by
  /// the `e2e_<uid>_` namespace wipes. Separate from the one-shot notes above,
  /// which stay ephemeral for the claim-only paths.
  final Map<int, List<int>> _keyChangeLog = <int, List<int>>{};
  /// Per PEER, never across peers: a flood from one friend cannot evict
  /// another friend's note. Keeps the first [_keyChangeLogHead] and the
  /// newest rest of [_keyChangeLogPerPeer].
  static const int _keyChangeLogPerPeer = 50;
  static const int _keyChangeLogHead = 5;

  /// The instants (ms, ascending) of [peerId]'s accepted key changes.
  List<int> keyChangeLogOf(int peerId) =>
      List.unmodifiable(_keyChangeLog[peerId] ?? const <int>[]);

  String _keyChangeLogKey(int userId) => 'e2e_${userId}_peer_key_change_log_v1';

  /// Friends the user marked verified: peerId → the identity (base64) that was
  /// verified, persisted at `e2e_<uid>_peer_verified_v1`. KEY-BOUND: a friend
  /// counts as verified only while the pinned anchor still equals that key
  /// ([isPeerVerified]), so the flag clears itself when the anchor moves by any
  /// route that does not re-bind it. Existing friends start unverified.
  final Map<int, String> _peerVerified = <int, String>{};

  String _peerVerifiedKey(int userId) => 'e2e_${userId}_peer_verified_v1';

  /// An unverified friend's new key was accepted by this device on its own
  /// (`_autoAcceptUnverified`); `deviceId` is the address whose session the
  /// artifact just built. Set by the provider, which drops the cached list and
  /// marks the friend's OTHER addresses for a rebuild.
  void Function(int peerId, int deviceId)? onPeerAutoAccepted;

  /// The addresses (device ids) this device knows for a friend, so an
  /// auto-accept can record the rebuild intent of the OTHER ones before the
  /// anchor moves. Set by the provider.
  Set<int> Function(int peerId)? knownAddressesOf;

  /// Stamp-before-move: awaited by [acknowledgePeerIdentity] and
  /// [replaceStaleAccountAnchor] right BEFORE a friend's anchor moves, with
  /// the anchor it is leaving (base64). The contact store tags that friend's
  /// untagged addresses with it (an address learned before the tag existed
  /// was learned under the anchor pinned then). False, or a throw, refuses
  /// the move: it would leave an address that reads as learned under the NEW
  /// identity. Set by the provider.
  Future<bool> Function(int peerId, String oldAnchorBase64)?
  onBeforeAnchorMoves;

  /// A friend's anchor was pinned for the FIRST time (never a move), with the
  /// identity pinned (base64): the addresses learned before it are tagged
  /// with it. Not awaited. Set by the provider.
  void Function(int peerId, String identityBase64)? onAccountAnchorPinned;

  /// Test seam: runs after the note and intents are written, right before
  /// the anchor swap.
  @visibleForTesting
  Future<void> Function()? debugBeforeAutoAcceptSwap;

  /// Test seam: runs after the accept decision read the anchor, before the
  /// slot is read or anything is written.
  @visibleForTesting
  Future<void> Function()? debugAfterAutoAcceptDecision;

  void _appendKeyChange(int peerId, int atMs) {
    final log = _keyChangeLog.putIfAbsent(peerId, () => <int>[])..add(atMs);
    if (log.length > _keyChangeLogPerPeer) {
      log.removeRange(
        _keyChangeLogHead,
        log.length - (_keyChangeLogPerPeer - _keyChangeLogHead),
      );
    }
  }

  /// Whether [peerId] is verified: the user compared fingerprints and the
  /// pinned anchor is still that very key.
  Future<bool> isPeerVerified(int peerId) async {
    final userId = _userId;
    if (_peerVerifiedUnreadable && userId != null) {
      await _loadPeerVerified(userId); // try again: the record may read now
    }
    if (_peerVerifiedUnreadable) {
      return await peerTofuIdentityBase64(peerId) != null;
    }
    final bound = _peerVerified[peerId];
    if (bound == null) return false;
    return bound == await peerTofuIdentityBase64(peerId);
  }

  /// Marks [peerId] verified, bound to [expectedIdentityBase64] — the key the
  /// user was SHOWN and compared. Refused (false) unless the pinned anchor is
  /// exactly that key now: an auto-accept while the dialog was open must not
  /// turn the server's new key into a verified one.
  Future<bool> markPeerVerified(
    int peerId, {
    required String expectedIdentityBase64,
  }) async {
    await _refreshPeerVerified();
    if (_peerVerifiedUnreadable) return false;
    final anchor = await peerTofuIdentityBase64(peerId);
    if (anchor == null || anchor != expectedIdentityBase64) return false;
    _peerVerified[peerId] = anchor;
    await _persistPeerVerified();
    onPeerIdentityChanged?.call(peerId);
    return true;
  }

  Future<void> _persistPeerVerified() async {
    final userId = _userId;
    if (userId == null) return;
    // Never replace an unreadable record: it would hold one friend's mark and
    // un-verify everyone else once it reads again.
    if (_peerVerifiedUnreadable) return;
    try {
      final prefs = await _sharedPrefs;
      // Union with what a sibling tab wrote (ours wins): verification is only
      // ever added, never removed.
      try {
        await _reloadPrefsForCrossContext(prefs);
        final raw = prefs.getString(_peerVerifiedKey(userId));
        final stored = raw == null ? null : jsonDecode(raw);
        if (stored is Map) {
          for (final MapEntry(:key, :value) in stored.entries) {
            final peerId = int.tryParse('$key');
            if (peerId != null && value is String) {
              _peerVerified.putIfAbsent(peerId, () => value);
            }
          }
        }
      } on Object catch (_) {}
      await prefs.setString(
        _peerVerifiedKey(userId),
        jsonEncode({
          for (final e in _peerVerified.entries) e.key.toString(): e.value,
        }),
      );
    } on Object catch (_) {}
  }

  /// True while the verified record could not be read (or parsed): nobody can
  /// say who is verified, so every pinned friend counts as verified (hold)
  /// until a read succeeds — the safe answer, never "everyone unverified".
  bool _peerVerifiedUnreadable = false;

  Future<void> _loadPeerVerified(int userId, {bool union = false}) async {
    try {
      final prefs = await _sharedPrefs;
      final raw = prefs.getString(_peerVerifiedKey(userId));
      final fresh = <int, String>{};
      if (raw != null) {
        final decoded = jsonDecode(raw);
        if (decoded is! Map) throw const FormatException('not a map');
        for (final MapEntry(:key, :value) in decoded.entries) {
          final peerId = int.tryParse('$key');
          if (peerId != null && value is String) fresh[peerId] = value;
        }
      }
      if (!union) _peerVerified.clear();
      for (final e in fresh.entries) {
        _peerVerified.putIfAbsent(e.key, () => e.value);
      }
      _peerVerifiedUnreadable = false;
    } on Object catch (_) {
      _peerVerifiedUnreadable = true;
    }
  }

  /// Reads the verified record through (a sibling tab may have written it).
  Future<void> _refreshPeerVerified() async {
    final userId = _userId;
    if (userId == null) return;
    try {
      await _reloadPrefsForCrossContext(await _sharedPrefs);
    } on Object catch (_) {}
    await _loadPeerVerified(userId, union: true);
  }

  /// Unions the stored note log into memory (by peer and instant) so this
  /// tab's next write cannot erase a note a sibling tab wrote. Memory only
  /// ever GAINS entries here; removals stay with their own paths.
  Future<void> _mergeStoredKeyChangeLog(ContentKv prefs, int userId) async {
    try {
      await _reloadPrefsForCrossContext(prefs);
      final raw = prefs.getString(_keyChangeLogKey(userId));
      if (raw == null) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      for (final entry in decoded) {
        if (entry case {'peerId': final int peerId, 'atMs': final int atMs}) {
          final log = _keyChangeLog[peerId] ??= <int>[];
          if (!log.contains(atMs)) log.add(atMs);
        }
      }
      for (final log in _keyChangeLog.values) {
        log.sort();
        if (log.length > _keyChangeLogPerPeer) {
          log.removeRange(
            _keyChangeLogHead,
            log.length - (_keyChangeLogPerPeer - _keyChangeLogHead),
          );
        }
      }
    } on Object catch (_) {}
  }

  Future<void> _persistKeyChangeLog({bool merge = false}) async {
    final userId = _userId;
    if (userId == null) return;
    try {
      final prefs = await _sharedPrefs;
      if (merge) await _mergeStoredKeyChangeLog(prefs, userId);
      final all = [
        for (final e in _keyChangeLog.entries)
          for (final at in e.value) (peerId: e.key, atMs: at),
      ]..sort((a, b) => a.atMs.compareTo(b.atMs));
      if (all.isEmpty) {
        await prefs.remove(_keyChangeLogKey(userId));
        return;
      }
      final kept = all;
      await prefs.setString(
        _keyChangeLogKey(userId),
        jsonEncode([
          for (final r in kept) {'peerId': r.peerId, 'atMs': r.atMs},
        ]),
      );
    } on Object catch (_) {}
  }

  Future<void> _loadKeyChangeLog(int userId) async {
    try {
      final prefs = await _sharedPrefs;
      final raw = prefs.getString(_keyChangeLogKey(userId));
      if (raw == null) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      for (final entry in decoded) {
        if (entry case {'peerId': final int peerId, 'atMs': final int atMs}) {
          final log = _keyChangeLog[peerId] ??= <int>[];
          if (!log.contains(atMs)) log.add(atMs);
        }
      }
      for (final list in _keyChangeLog.values) {
        list.sort();
      }
    } on Object catch (_) {}
  }

  /// Removes [peerId]'s accepted-key-change lines — or everyone's when null —
  /// from RAM and disk. Called wherever the chat's local messages go.
  Future<void> forgetKeyChangeLog({int? peerId}) async {
    if (peerId == null) {
      if (_keyChangeLog.isEmpty) return;
      _keyChangeLog.clear();
    } else if (_keyChangeLog.remove(peerId) == null) {
      return;
    }
    await _persistKeyChangeLog();
    onPeerIdentityChanged?.call(peerId ?? 0);
  }

  /// The (lxxix) demotion, shared by both detection paths (server event and
  /// local libsignal). With warnings OFF it records the muted one-shot note;
  /// whether it also acknowledges depends on who staged the candidate.
  ///
  /// [localCandidateBase64] is the key the local libsignal detection staged
  /// in THIS very call (the store's `onIdentityChanged` callback). Only that
  /// path may auto-acknowledge, and only for exactly that key, through the
  /// SAME compare-and-swap the manual ceremony uses
  /// ([acknowledgePeerIdentity]'s `adoptIdentityBase64`): the anchor advances
  /// only to a key this device recorded, and if the slot moved meanwhile the
  /// CAS refuses and the pill stands. The server-event path passes none: the
  /// pending slot may then hold a key staged by a refused session build
  /// ((lv)), a held foreign frame (decision 143, held mark in RAM only) or
  /// the compare screen ((xlvii) clause 3), each waiting for a human, and a
  /// server-reported change is an event the server alone chooses to send. It
  /// writes the note and nothing else. With warnings ON this is a no-op and
  /// today's manual-confirmation surface is unchanged.
  Future<void> _demoteKeyChangeIfMuted(
    int peerId, {
    String? localCandidateBase64,
  }) async {
    if (keyChangeWarnings()) return;
    // B3 (decision 143): a frame was held under this identity, whatever the
    // setting says. The staged candidate is the one nobody has seen yet.
    if (_peersHeldForIdentity.contains(peerId)) return;
    // Option C: a verified friend (N3: or an unreadable record) never takes
    // the lxxix local auto-acknowledge.
    if (await isPeerVerified(peerId)) return;
    // Re-insert so a repeat change moves the note to the newest end.
    _peerKeyChangeNotes.remove(peerId);
    _peerKeyChangeNotes[peerId] = DateTime.now().toUtc().toIso8601String();
    await _persistKeyChangeNotes();
    // With no local candidate — the plain server-event shape — nothing
    // advances and nothing is pinned, so the peer STAYS in
    // `_peersWithChangedIdentity`.
    //
    // That case no longer hides: since 2026-09-13 `chat_detail_screen` renders
    // the actionable pill for any peer still in that set, because a
    // non-advanced anchor makes `buildSession` fail closed and blocks every
    // send to them. The muted note below is written either way, but the screen
    // only shows it when the pill is absent — i.e. only for a change that
    // actually WAS absorbed. Do not re-gate the pill on the warnings setting:
    // that setting picks how an absorbed change is announced, not whether a
    // chat that cannot send says so.
    if (localCandidateBase64 != null) {
      await acknowledgePeerIdentity(
        peerId,
        adoptIdentityBase64: localCandidateBase64,
      );
    }
    onPeerIdentityChanged?.call(peerId);
  }

  /// The local libsignal detection's entry to [_demoteKeyChangeIfMuted]:
  /// reads the candidate the store staged for this detection and passes that
  /// exact key on. A failed or empty read passes none, so the demotion writes
  /// its note and acknowledges nothing (the pill stands).
  Future<void> _demoteLocalDetection(int peerId) async {
    String? staged;
    try {
      final pending = await _identityStore.pendingAccountIdentity(
        peerId.toString(),
      );
      if (pending != null) staged = base64Encode(pending.serialize());
    } catch (_) {}
    await _demoteKeyChangeIfMuted(peerId, localCandidateBase64: staged);
  }

  /// Decision 152 (option C): the ONE trust point. [peerId]'s new key
  /// [offeredIdentityBase64], proven by the bundle whose `buildSession` just
  /// failed the anchor (its signed pre-key already verified under the offered
  /// key by the caller), is accepted for an UNVERIFIED friend with key-change
  /// warnings OFF. A frame never reaches here: a foreign-key PreKey frame is
  /// held calmly until the user taps (`MessagingProvider.confirmCalmHold`),
  /// which fetches a bundle and builds through this path.
  ///
  /// Never on a claim alone: server events and device-list failures carry no
  /// key and never reach here (0.2.107, `encryption_muted_ack_candidate_test`).
  /// Returns false, leaving the refusal and pill, when warnings are ON, the
  /// friend is verified (N3: or its record is unreadable), no anchor is pinned
  /// (first contact stays trusting-on-first-use), or the pending slot already
  /// holds a DIFFERENT key (evidence for a human). The offered key already
  /// pinned returns true (nothing to accept). The note is written BEFORE the
  /// swap, stamped [noteAtMs] (default now), and the swap is a compare-and-swap
  /// on the anchor this decision read, so a refused swap takes back only its
  /// own note. The friend stays unverified.
  Future<bool> _autoAcceptUnverified(
    int peerId,
    String offeredIdentityBase64, {
    required int deviceId,
    int? noteAtMs,
  }) async {
    if (!_initialized) return false;
    try {
      final name = peerId.toString();
      // Another tab may have verified this friend since this one loaded: the
      // decision is rare, so read the record through BEFORE reading the anchor
      // the swap is compared against (the awaits open no window).
      if (!keyChangeWarnings()) await _refreshPeerVerified();
      final pinned = await _identityStore.getAccountIdentity(name);
      // The offered key IS the anchor (the caller's expectation was stale: a
      // concurrent accept moved it): nothing to accept, no bar, no note — and
      // whatever the setting or the verified flag says.
      if (pinned != null &&
          base64Encode(pinned.serialize()) == offeredIdentityBase64) {
        return true;
      }
      if (keyChangeWarnings() || pinned == null) return false;
      if (await isPeerVerified(peerId)) return false;
      // The stamp-before-move comes first: with the contact store closed it
      // cannot be written, and that is a transient failure (the calm line
      // shows failed and is tappable again), never the refusal below that
      // raises a red hold.
      if (!await _stampBeforeAnchorMoves(peerId)) {
        E2ePersistentDiag.record('PEER_IDENTITY_ADOPT_REFUSED', {
          'peerId': peerId,
          'reason': 'stamp_failed',
        });
        throw AccountIdentityStampFailed(peerId: peerId);
      }
      await debugAfterAutoAcceptDecision?.call();
      final pending = await _identityStore.pendingAccountIdentity(name);
      if (pending == null) {
        await _identityStore.stagePendingAccountIdentity(
          name,
          IdentityKey.fromBytes(base64Decode(offeredIdentityBase64), 0),
        );
      } else if (base64Encode(pending.serialize()) != offeredIdentityBase64) {
        return false;
      }
      // acknowledgePeerIdentity answers only for a peer with a standing
      // warning; join the set in RAM for the call.
      final wasWarned = !_peersWithChangedIdentity.add(peerId);
      // Everything that must outlive a kill is written BEFORE the anchor
      // moves (the (xlviii) clause 1 order): the permanent note and the
      // rebuild intents for the friend's OTHER addresses. A refused swap
      // takes both back.
      final noteAt = noteAtMs ?? DateTime.now().toUtc().millisecondsSinceEpoch;
      _appendKeyChange(peerId, noteAt);
      await _persistKeyChangeLog(merge: true);
      final others = <int>{1, ...?knownAddressesOf?.call(peerId)}
        ..remove(deviceId);
      final intents = await recordSessionRebuilds(peerId, others);
      await debugBeforeAutoAcceptSwap?.call();
      final advanced = await acknowledgePeerIdentity(
        peerId,
        adoptIdentityBase64: offeredIdentityBase64,
        // The swap fails if the anchor moved since the decision read it.
        expectedAnchorBase64: base64Encode(pinned.serialize()),
      );
      if (!advanced) {
        if (!wasWarned) _peersWithChangedIdentity.remove(peerId);
        _keyChangeLog[peerId]?.remove(noteAt);
        if (_keyChangeLog[peerId]?.isEmpty ?? false) {
          _keyChangeLog.remove(peerId);
        }
        await _persistKeyChangeLog();
        await clearSessionRebuilds(peerId, intents);
        return false;
      }
      E2ePersistentDiag.record('PEER_IDENTITY_AUTO_ACCEPTED', {
        'peerId': peerId,
        'deviceId': deviceId,
      });
      onPeerAutoAccepted?.call(peerId, deviceId);
      onPeerIdentityChanged?.call(peerId);
      return true;
    } on AccountIdentityStampFailed {
      rethrow;
    } on Object catch (e) {
      debugPrint('[EncryptionService] auto-accept failed: $e');
      return false;
    }
  }

  /// Friends whose new-key PreKey frame is held CALMLY (option C): no red
  /// bar, no staged candidate, no persisted warning. RAM only — the journal's
  /// re-offer recreates it after a restart.
  final Set<int> _peersCalmHeld = <int>{};
  Set<int> get peersCalmHeld => Set.unmodifiable(_peersCalmHeld);

  /// Whether a foreign-key frame of [peerId] may be held CALMLY: warnings OFF,
  /// the friend not verified (N3 counts an unreadable record as verified), and
  /// a device list HELD (the persisted one, so the tap's own
  /// invalidation cannot flip this) that says NOT enrolled. Anything else is
  /// today's visible hold.
  Future<bool> calmHoldEligible(int peerId) async {
    if (!_initialized || keyChangeWarnings()) return false;
    // A standing visible warning (a held frame already turned red, a refusal,
    // a server claim) keeps every later frame visible too.
    if (_peersWithChangedIdentity.contains(peerId)) return false;
    if (await isPeerVerified(peerId)) return false;
    // No anchor check: a foreign frame is only judged against a pinned
    // anchor (a missing one reads as `noAnchor`, first contact).
    return _peerDeviceLists.containsKey(peerId) &&
        _peerDeviceLists[peerId] == null;
  }

  /// Starts (or keeps) the calm hold of [peerId]: frames wait in the journal.
  void holdCalm(int peerId) {
    final held = _peersHeldForIdentity.add(peerId);
    final calm = _peersCalmHeld.add(peerId);
    if (held || calm) onPeerIdentityChanged?.call(peerId);
  }

  /// Ends the calm hold (the key was confirmed and the frames drain, or it
  /// turned into the visible hold).
  void releaseCalm(int peerId) {
    if (_peersCalmHeld.remove(peerId)) {
      _peersHeldForIdentity.remove(peerId);
      onPeerIdentityChanged?.call(peerId);
    }
  }

  /// Whether [bundle] is a served bundle that PROVES [identityBase64]: it
  /// carries exactly that identity and its signed pre-key verifies under it.
  /// The one thing that may move the anchor of an unverified friend.
  bool bundleProvesIdentity(
    Map<String, dynamic> bundle,
    String identityBase64,
  ) {
    try {
      if (bundle['identityPublicKey'] != identityBase64) return false;
      return _signedPreKeyVerifies(
        bundle,
        IdentityKey.fromBytes(base64Decode(identityBase64), 0),
      );
    } on Object {
      return false;
    }
  }

  /// Whether [bundle]'s signed pre-key is signed by [identity]: the one proof
  /// a served bundle carries that its key belongs to a holder of the private
  /// half. Checked BEFORE the anchor may move.
  bool _signedPreKeyVerifies(
    Map<String, dynamic> bundle,
    IdentityKey identity,
  ) {
    try {
      final signed = Curve.decodePoint(
        base64Decode(bundle['signedPreKeyPublic'] as String),
        0,
      );
      return Curve.verifySignature(
        identity.publicKey,
        signed.serialize(),
        base64Decode(bundle['signedPreKeySignature'] as String),
      );
    } on Object {
      return false;
    }
  }

  Future<void> _persistKeyChangeNotes() async {
    final userId = _userId;
    if (userId == null) return;
    try {
      final prefs = await _sharedPrefs;
      final entries = _peerKeyChangeNotes.entries.toList();
      final kept = entries.length > _identityChangedCap
          ? entries.sublist(entries.length - _identityChangedCap)
          : entries;
      await prefs.setString(
        _keyChangeNotesKey(userId),
        jsonEncode([
          for (final e in kept) {'peerId': e.key, 'occurredAt': e.value},
        ]),
      );
    } catch (_) {}
  }

  Future<void> _loadKeyChangeNotes(int userId) async {
    try {
      final prefs = await _sharedPrefs;
      final raw = prefs.getString(_keyChangeNotesKey(userId));
      if (raw == null) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      for (final entry in decoded) {
        if (entry is! Map) continue;
        final peerId = entry['peerId'];
        final occurredAt = entry['occurredAt'];
        // The writer is `toIso8601String()`; anything else is corrupt storage
        // and is dropped HERE, so the screen's "is anything newer?" question
        // never meets a value it cannot order ((lxxxiv)).
        if (peerId is! int || occurredAt is! String) continue;
        if (DateTime.tryParse(occurredAt) == null) continue;
        _peerKeyChangeNotes[peerId] = occurredAt;
      }
    } catch (_) {}
  }

  /// (lxxxiv): the timeline moved past [peerId]'s muted note recorded at
  /// [occurredAt]. Forget it durably, so a later open of that chat does not
  /// re-render the line while history is still loading (an empty timeline
  /// cannot out-date it). Compare-and-remove: the screen decides in `build`
  /// and calls after the frame, and `_demoteKeyChangeIfMuted` can write a
  /// FRESH instant in between — that note was never superseded and must
  /// survive. Same discipline as the identity-anchor CAS above.
  Future<void> dismissPeerKeyChangeNote(
    int peerId, {
    required String occurredAt,
  }) async {
    if (_peerKeyChangeNotes[peerId] != occurredAt) return;
    _peerKeyChangeNotes.remove(peerId);
    await _persistKeyChangeNotes();
    onPeerIdentityChanged?.call(peerId);
  }

  /// The user compared [peerId]'s fingerprint out of band and accepted it.
  /// Returns whether the account anchor actually advanced.
  ///
  /// It is also the ONLY thing that advances the I7 account anchor
  /// (amendment (xlvi)). A peer who completes a §6.2 reset presents a new
  /// account identity, and their re-enrolled device list cannot verify until
  /// this device accepts it — but accepting it silently would let one injected
  /// ciphertext move the anchor and lock the peer out instead. Tying the two
  /// together means the anchor never moves without an alarm the user saw.
  ///
  /// [adoptIdentityBase64] is the key the UI actually DISPLAYED for comparison.
  /// When present it wins outright over any stored candidate (amendment
  /// (xlvii) clause 2): promoting a candidate the user was never shown is how
  /// the ceremony came to verify one number and adopt another. When absent this
  /// falls back to promoting the stored candidate, which is what a locally
  /// detected change leaves behind.
  ///
  /// **The warning is cleared ONLY if the anchor advanced** (amendment (xlvii)
  /// clause 1). It used to be dropped first and unconditionally, so a peer with
  /// no candidate — every peer who completed §6.2, because the accept gate
  /// withholds their row before Signal can record one — lost the single
  /// persisted notice of a real event and got nothing repaired in exchange.
  Future<bool> acknowledgePeerIdentity(
    int peerId, {
    String? adoptIdentityBase64,
    bool markVerified = false,
    String? expectedAnchorBase64,
  }) async {
    if (!_peersWithChangedIdentity.contains(peerId)) return false;
    final name = peerId.toString();
    if (!await _stampBeforeAnchorMoves(peerId)) {
      E2ePersistentDiag.record('PEER_IDENTITY_ADOPT_REFUSED', {
        'peerId': peerId,
        'reason': 'stamp_failed',
      });
      return false;
    }
    final supplied = adoptIdentityBase64;
    final bool advanced;
    final String source;
    if (supplied != null && supplied.isNotEmpty) {
      // ONLY a key this device already recorded may be pinned, and ONLY if it
      // is STILL the recorded one. The candidate slot is read once to display a
      // fingerprint and again to promote, and it has several unconditional
      // writers, so a plain "check then promote" would let the candidate move
      // in between — the user compares A out of band and pins B, which is the
      // clause 2 defect wearing a different hat. The compare-and-swap makes it
      // atomic: the promotion takes the displayed bytes or refuses.
      final promoted = await _identityStore.promotePendingAccountIdentity(
        name,
        expectedIdentityBase64: supplied,
        expectedAnchorBase64: expectedAnchorBase64,
      );
      if (promoted) {
        advanced = true;
        source = 'displayed_candidate';
      } else {
        // The CAS refused, and it refuses for two materially different reasons
        // that MUST NOT be conflated (amendment (xlix)): either nothing is
        // staged, or something DIFFERENT is staged. Read the slot before
        // considering a re-affirmation, because [adoptAccountIdentity] drops
        // the candidate and the caller below consumes the warning — so taking
        // the re-affirmation first would destroy the only record of a key that
        // arrived under the open dialog AND the sole door back to this
        // ceremony. A malicious server reaches exactly that state by serving
        // the HONEST key (so the out-of-band comparison succeeds) and
        // injecting a ciphertext of its own while the user reads the number
        // aloud; the user's CORRECT confirmation would otherwise be the
        // instrument that erases the evidence.
        final pending = await _identityStore.pendingAccountIdentity(name);
        final pendingBase64 = pending == null
            ? null
            : base64Encode(pending.serialize());
        if (pendingBase64 != null && pendingBase64 != supplied) {
          E2ePersistentDiag.record('PEER_IDENTITY_ADOPT_REFUSED', {
            'peerId': peerId,
            'reason': 'candidate_changed_since_display',
          });
          return false;
        }
        // Nothing staged (or the slot already holds exactly what was
        // confirmed): the one remaining value a human may legitimately
        // confirm is the key already pinned — a re-affirmation that advances
        // nothing but resolves the warning.
        final pinned = await _identityStore.getAccountIdentity(name);
        if (pinned != null && base64Encode(pinned.serialize()) == supplied) {
          // (lviii) The slot was read BEFORE this write, so a candidate can
          // still arrive during it. The store reports whether its guard held;
          // if it did not, the warning MUST stand — the evidence survives, and
          // without the warning the door back to this ceremony does not.
          final guardHeld = await _identityStore.adoptAccountIdentity(
            name,
            pinned,
            expectedPendingBase64: pendingBase64,
          );
          if (!guardHeld) {
            E2ePersistentDiag.record('PEER_IDENTITY_ADOPT_REFUSED', {
              'peerId': peerId,
              'reason': 'candidate_changed_since_display',
            });
            return false;
          }
          advanced = true;
          source = 'reaffirmed_pin';
        } else {
          // An unrecorded key: what the user compared is not what would be
          // pinned, so nothing is pinned and the warning stands. The caller
          // must re-display before asking again.
          E2ePersistentDiag.record('PEER_IDENTITY_ADOPT_REFUSED', {
            'peerId': peerId,
            'reason': 'unrecorded_key',
          });
          return false;
        }
      }
    } else {
      advanced = await _identityStore.promotePendingAccountIdentity(name);
      source = 'pending_candidate';
    }
    E2ePersistentDiag.record('PEER_IDENTITY_ACKNOWLEDGED', {
      'peerId': peerId,
      'anchorAdvanced': advanced,
      'source': source,
    });
    if (!advanced) return false;
    // Bind the flag to the adopted key BEFORE the warning clears and any held
    // frame drains, so the friend is never unverified in between.
    if (markVerified) {
      final key = (supplied != null && supplied.isNotEmpty)
          ? supplied
          : await peerTofuIdentityBase64(peerId);
      if (key != null) {
        _peerVerified[peerId] = key;
        await _persistPeerVerified();
      }
    }
    _peersWithChangedIdentity.remove(peerId);
    _peersRefusedIdentity.remove(peerId);
    _peersHeldForIdentity.remove(peerId);
    _peersCalmHeld.remove(peerId);
    await _persistIdentityChanged();
    onPeerIdentityChanged?.call(peerId);
    return true;
  }

  /// A friend's PreKey frame [ciphertext] carries an identity other than the
  /// one pinned for [peerId] and was NOT decrypted (plan B3, decision 143).
  /// Stages that identity as the pending candidate (only when the slot is
  /// empty, like [_recordAccountIdentityRefusal]: the slot is the evidence a
  /// human compares, and varying frames must not move it), puts the peer in
  /// the warning set so the existing pill and compare screen show, and marks
  /// it held so [_demoteKeyChangeIfMuted] never auto-acknowledges it.
  /// Idempotent: every re-offer of a held frame lands here. Logs peer only.
  Future<void> holdForeignFrame(int peerId, String ciphertext) async {
    _peersCalmHeld.remove(peerId); // the visible hold supersedes a calm one
    final identity = preKeyIdentityOf(ciphertext);
    if (identity != null) {
      try {
        final name = peerId.toString();
        if (await _identityStore.pendingAccountIdentity(name) == null) {
          await _identityStore.stagePendingAccountIdentity(
            name,
            IdentityKey.fromBytes(base64Decode(identity), 0),
          );
        }
      } on Object catch (e) {
        debugPrint('[EncryptionService] stage held identity failed: $e');
      }
    }
    final newlyHeld = _peersHeldForIdentity.add(peerId);
    final newlyChanged = _peersWithChangedIdentity.add(peerId);
    if (newlyChanged) {
      E2ePersistentDiag.record('PEER_IDENTITY_CHANGED', {
        'peerId': peerId,
        'source': 'held_foreign_frame',
      });
      await _persistIdentityChanged();
    }
    if (newlyHeld || newlyChanged) onPeerIdentityChanged?.call(peerId);
  }

  /// A peer's device list failed the I7 chain against the anchor this device
  /// holds ([EncryptionProvider]'s list adoption): the peer's identity changed
  /// or its list was rolled back. Feeds the SAME state and persistence as the
  /// local libsignal detection — one warning surface, cleared only by
  /// [acknowledgePeerIdentity]. Usually a legitimate new device/browser
  /// sign-in on the peer's side, so callers must not word it as an attack.
  Future<void> recordPeerIdentityChangedFromServer(
    int peerId, {
    String source = 'server_event',
  }) async {
    // (xlviii) clause 2. A peer this device holds NO account
    // anchor for has no identity to have CHANGED — there is nothing to compare
    // in the ceremony and nothing to repair — so recording one is pure noise
    // that competes for the capped persisted set. ~200 forged ids were enough
    // to evict a genuine warning across a restart, and since (xlvii) that
    // warning is the SOLE door to recovery: the flood deleted the repair path
    // for a peer the server had itself broken.
    if (!await _hasPinnedAccountIdentity(peerId)) {
      E2ePersistentDiag.record('PEER_IDENTITY_CHANGED_IGNORED', {
        'peerId': peerId,
        'reason': 'no_local_anchor',
      });
      return;
    }
    final fresh = _peersWithChangedIdentity.add(peerId);
    // (lxxxiv): with warnings OFF the muted demotion below writes its note
    // but acknowledges nothing on this path, so the anchor does not advance
    // and the peer STAYS in this set. Returning here on a repeat would drop
    // every later server-reported change for that peer — the "new device or
    // browser" line would fire once per peer, ever. With warnings ON the
    // standing pill already says it, and the repeat is the duplicate it
    // always was.
    if (!fresh && keyChangeWarnings()) return;
    E2ePersistentDiag.record('PEER_IDENTITY_CHANGED', {
      'peerId': peerId,
      'source': source,
      if (!fresh) 'repeat': true,
    });
    if (fresh) {
      onPeerIdentityChanged?.call(peerId);
      await _persistIdentityChanged();
    }
    await _demoteKeyChangeIfMuted(peerId);
  }

  /// A session build was REFUSED because the served identity did not match the
  /// account's anchor ((xxxix)/(lv)). Stages the offered key as the pending
  /// candidate and raises the identity surface, so the refusal is visible and
  /// the out-of-band ceremony can repair it.
  ///
  /// Deliberately NOT routed through [recordPeerIdentityChangedFromServer]:
  /// that method's (xlviii) clause 2 guard drops any peer whose
  /// `getAccountIdentity` is null, which is precisely the shape this path hits
  /// when the anchor was resolved from a per-device row instead. Reusing it
  /// would discard the alarm on the exact path (lv) exists to light up. The
  /// guard filters ids a SERVER asserted with no local anchor; here an anchor
  /// is what produced the refusal, so its condition is already known true.
  ///
  /// Staging grants no trust: the pending slot is read only by the fingerprint
  /// display and by an explicit human confirmation.
  Future<void> _recordAccountIdentityRefusal(
    int peerId,
    IdentityKey offered,
  ) async {
    try {
      // (lxiii) Only when the slot is EMPTY, matching (xlvii) clause 3's guard
      // and for its stated reason: the slot is the evidence a human will
      // compare. Staging unconditionally overwrote a candidate recorded from a
      // REAL inbound ciphertext with a key the server just served — the
      // "candidate moves under the open dialog" shape (xlix) clause 2 and
      // (lviii) preserve, reached from the writer side. It also handed a
      // hostile server a durable ceremony DoS: vary the served key on every
      // fetch and every confirmation loses its compare-and-swap, so the warning
      // never clears and the only door out of the (lvi) refusal stays shut.
      final name = peerId.toString();
      final existing = await _identityStore.pendingAccountIdentity(name);
      if (existing == null) {
        await _identityStore.stagePendingAccountIdentity(name, offered);
      }
    } catch (e) {
      // A failed staging must not swallow the refusal or the alarm: the banner
      // is worth more than the candidate, and (xlvii) clause 3's ceremony
      // re-stages a served key when it finds a standing warning with no offer.
      debugPrint('[EncryptionService] stage pending identity failed: $e');
    }
    // (lxxix) CORRECTION: this path is NOT demoted. Auto-adopting a key the
    // anchor just refused would convert a live MITM refusal into silent trust
    // — exactly what the gate exists to prevent. Instead the refusal always
    // raises the PILL surface (in-memory; a refusal re-fires on the next
    // build attempt), so the muted default still has a visible door: the
    // ceremony, whose successful acknowledgement clears this set.
    if (_peersRefusedIdentity.add(peerId)) {
      onPeerIdentityChanged?.call(peerId);
    }
    if (!_peersWithChangedIdentity.add(peerId)) return;
    E2ePersistentDiag.record('PEER_IDENTITY_CHANGED', {
      'peerId': peerId,
      'source': 'account_identity_mismatch',
    });
    onPeerIdentityChanged?.call(peerId);
    await _persistIdentityChanged();
  }

  /// Whether this device holds a pinned ACCOUNT identity for [peerId].
  ///
  /// Uncertainty answers YES on purpose: losing a genuine identity warning is
  /// far worse than recording a spurious one, so an unready store or a storage
  /// error must not become a silent filter on safety notices.
  Future<bool> _hasPinnedAccountIdentity(int peerId) async {
    if (!_initialized) return true;
    try {
      final pinned = await _identityStore.getAccountIdentity(peerId.toString());
      return pinned != null;
    } catch (_) {
      return true;
    }
  }

  // ---------- Own-identity-replaced alarm (Phase 0a, spec §6.0) ----------

  /// ISO-8601 instant of the last server-reported replacement of THIS
  /// account's key bundle by ANOTHER session (`ownIdentityReplaced` WS event
  /// or `identity_changed` push). Null when none pending. Persisted per user
  /// until explicitly dismissed — the alarm must survive a restart.
  String? _ownIdentityReplacedAt;
  String? get ownIdentityReplacedAt => _ownIdentityReplacedAt;

  /// Fired when the own-identity-replaced state changes. Set by the provider.
  void Function()? onOwnIdentityReplaced;

  String _ownIdentityReplacedKey(int userId) =>
      'e2e_${userId}_own_identity_replaced_v1';

  /// Watermark of the newest replacement the user already dismissed.
  ///
  /// Needed because the server now reports the last replacement at connect
  /// time (so a session that was offline when it happened still learns about
  /// it). Without this, every reconnect would resurrect an alarm the user
  /// already acknowledged; with it, only a replacement NEWER than the
  /// dismissed one can raise the banner again.
  String? _ownIdentityReplacedSeenAt;

  String _ownIdentityReplacedSeenKey(int userId) =>
      'e2e_${userId}_own_identity_replaced_seen_v1';

  /// One-shot: THIS device published a new identity and the server has not yet
  /// reported it back. Amendment (li) clause 2 — replaces a device-clock
  /// watermark, because that clock was compared against SERVER stamps and a
  /// fast clock silently suppressed every genuine replacement for the skew.
  bool _ownPublishUnacknowledged = false;

  String _ownPublishUnackKey(int userId) =>
      'e2e_${userId}_own_publish_unacked_v1';

  /// Server instant at which the key THIS install holds became the account's
  /// identity (amendment (lxxxvi)): the newest audit row that ENDED at our own
  /// key. A row the server stamped earlier was sealed to whatever identity the
  /// account published then, so if this install cannot read it now, it never
  /// will — `MessagingProvider.messages` folds such rows into the (lxxxi)
  /// divider. Null until such a row is reported: an account whose identity
  /// never changed has none, and nothing to hide.
  DateTime? _ownIdentitySince;
  DateTime? get ownIdentitySince => _ownIdentitySince;

  String _ownIdentitySinceKey(int userId) =>
      'e2e_${userId}_own_identity_since_v1';

  /// How far ahead of us a server instant may legitimately sit. Generous on
  /// purpose: this bounds ABSURDITY (a `9999-…` suppressor), not clock skew.
  static const Duration _maxServerInstantSkew = Duration(days: 1);

  /// Amendment (li) clause 1. Parses a server-supplied instant and returns the
  /// CANONICAL UTC form, or null when the value cannot be trusted to order.
  ///
  /// Every downstream comparison of these values is a STRING compare, which is
  /// sound only for a canonical representation — so canonicalising here is what
  /// makes that soundness structural instead of an assumption in a comment.
  static String? normalizeServerInstant(String? raw) {
    if (raw == null) return null;
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return null;
    final utc = parsed.toUtc();
    if (utc.isAfter(DateTime.now().toUtc().add(_maxServerInstantSkew))) {
      return null;
    }
    return utc.toIso8601String();
  }

  /// The newest replacement reported BEFORE any account was bound to this
  /// service (A3-SVC-A-2): the socket connects while the app is passcode
  /// locked, but `initialize` runs only after the unlock. The load of the
  /// persisted state would overwrite the in-memory alarm, so the report waits
  /// here and [_loadOwnIdentityReplaced] applies it under the dismissal rules.
  String? _ownReplacedWhileLocked;

  /// True once `initialize` has loaded the dismissal state and the keys (or
  /// ended without them). Until then a server-origin report is held in
  /// [_ownReplacedFromServerHeld]: with no user bound, or in the window after
  /// the user is bound and before the persisted state is read, it would be
  /// judged against a null watermark, an unarmed one-shot flag and no key.
  bool _ownAlarmLoaded = false;

  /// The newest server-origin report held while [_ownAlarmLoaded] is false.
  ({String occurredAt, String? replacedTo})? _ownReplacedFromServerHeld;

  Future<void> _releaseHeldOwnReplaced() async {
    _ownAlarmLoaded = true;
    final held = _ownReplacedFromServerHeld;
    _ownReplacedFromServerHeld = null;
    if (held == null) return;
    await recordOwnIdentityReplacedFromServer(
      held.occurredAt,
      replacedTo: held.replacedTo,
    );
  }

  Future<void> recordOwnIdentityReplaced(String occurredAt) async {
    _ownIdentityReplacedAt = occurredAt;
    if (_userId == null) {
      final held = _ownReplacedWhileLocked;
      if (held == null || occurredAt.compareTo(held) > 0) {
        _ownReplacedWhileLocked = occurredAt;
      }
    }
    E2ePersistentDiag.record('OWN_IDENTITY_REPLACED', {
      'occurredAt': occurredAt,
    });
    // UI first, persistence after: the alarm must reach the user even when
    // the write fails (same rule as the peer warning above).
    onOwnIdentityReplaced?.call();
    final userId = _userId;
    if (userId == null) return;
    try {
      final prefs = await _sharedPrefs;
      await prefs.setString(_ownIdentityReplacedKey(userId), occurredAt);
    } catch (_) {}
  }

  /// Connect-time hydration from the server's durable audit row (Phase 0b).
  ///
  /// Ignores anything the user already dismissed, and anything not newer than
  /// what is already showing, so reconnect churn cannot re-raise a handled
  /// alarm. The comparison is a string compare, which is sound because every
  /// value that reaches here has been through [normalizeServerInstant] — the
  /// assumption a comment used to assert, now enforced ((li) clause 1).
  ///
  /// [replacedTo] is the audit row's NEW identity key ((lxxx) clause 5). When
  /// it equals the key THIS device publishes, the row describes a change that
  /// ended at the identity we already hold — nothing is pending, so it is not
  /// reported. A row ending at any OTHER key still alarms, which is what keeps
  /// this exactly as strong as before: republishing this identity needs its
  /// private half, and a §6.1 rotation or §6.2 ceremony by anyone else lands
  /// on a different key. Deliberately NOT decided by the one-shot
  /// [markOwnIdentityPublished] flag: an account with no audit row sends no
  /// instant, the early return below fires before the flag is consumed, and a
  /// flag left armed in prefs would eat the next genuine replacement. That is
  /// also why the own-key branch SPENDS an armed flag ((lxxxvii)): the report
  /// it was armed for is this one, recognised by content instead.
  Future<void> recordOwnIdentityReplacedFromServer(
    String occurredAt, {
    String? replacedTo,
  }) async {
    // Defence in depth: the provider normalizes, and so do we. An unorderable
    // instant is IGNORED on this path — hydration exists only to order a past
    // event against the watermark, and a server that withholds the field
    // entirely already achieves this, so ignoring grants it nothing new.
    final normalized = normalizeServerInstant(occurredAt);
    if (normalized == null) return;

    // The dismissal watermark, the one-shot own-publish flag and our own key
    // are judged below, and none of them is loaded before `initialize` ends
    // (A3-SVC-A-2): hold the report and replay it then, whole.
    if (!_ownAlarmLoaded) {
      final held = _ownReplacedFromServerHeld;
      if (held == null || normalized.compareTo(held.occurredAt) >= 0) {
        _ownReplacedFromServerHeld = (
          occurredAt: normalized,
          replacedTo: replacedTo,
        );
      }
      return;
    }

    if (replacedTo != null && replacedTo.isNotEmpty) {
      // Unknown own key (not initialized yet) falls THROUGH to reporting:
      // silence must never be the fail-open answer for an alarm.
      final own = await _ownPublishedIdentityBase64();
      if (own != null && own == replacedTo) {
        E2ePersistentDiag.record('OWN_IDENTITY_REPLACED_IS_SELF', {});
        // (lxxxvi): the row that ended at our key is also the edge of what
        // this install can ever decrypt.
        await _advanceOwnIdentitySince(normalized);
        // (lxxxvii): if our own publish armed the (li) one-shot, this report is
        // the one it was armed for. Left armed, it would swallow the next
        // FOREIGN replacement — the one an offline device learns only here.
        if (_ownPublishUnacknowledged) {
          await _clearOwnPublishUnacknowledged();
        }
        // (lxxxi) clause 2: the SAME row may already be showing — it was
        // reported by the connect that preceded the restore, when this
        // install held no identity to compare against. It just proved to be
        // ours, so retract it. Only an alarm for THIS instant: the server
        // reports the latest row, and an alarm for an earlier instant was
        // raised by a different row that is still somebody else's.
        if (_ownIdentityReplacedAt == normalized) {
          await dismissOwnIdentityReplaced();
        }
        return;
      }
    }

    // Amendment (li) clause 2: the report of OUR OWN republish, consumed once.
    if (_ownPublishUnacknowledged) {
      await _clearOwnPublishUnacknowledged();
      return;
    }
    final seen = _ownIdentityReplacedSeenAt;
    if (seen != null && normalized.compareTo(seen) <= 0) return;
    final current = _ownIdentityReplacedAt;
    if (current != null && normalized.compareTo(current) <= 0) return;
    await recordOwnIdentityReplaced(normalized);
  }

  /// This device's published identity public key, base64, or null when the
  /// keys are not loaded (or unreadable). Only ever used to recognise our OWN
  /// key in an audit row ((lxxx) clause 5), so a null answer is safe: the
  /// caller then reports the row rather than suppressing it.
  Future<String?> _ownPublishedIdentityBase64() async {
    if (!_initialized) return null;
    try {
      final keyPair = await _identityStore.getIdentityKeyPair();
      return base64Encode(keyPair.getPublicKey().serialize());
    } catch (_) {
      return null;
    }
  }

  /// Records that THIS device published a new identity, so the connect-time
  /// hydration does not report that replacement back as a warning.
  ///
  /// Without it a user who just completed a reset ceremony and re-published
  /// their keys is told, on their very next connect, that "another sign-in"
  /// replaced them — an alarm about the recovery they just performed, on a
  /// fresh install that has no dismissal watermark to suppress it.
  ///
  /// A ONE-SHOT flag, not a time window ((li) clause 2). The old form wrote a
  /// DEVICE-clock watermark ten minutes ahead and compared it against
  /// SERVER-stamped instants, so a fast device clock silently suppressed every
  /// genuine replacement for the whole skew. The blind spot is now exactly one
  /// report instead of ten minutes of them, and it involves no clock at all —
  /// and an unauthorized replacement still cannot reach it, because the §6.1
  /// registration lock refuses one that is neither signed nor spending a
  /// ceremony.
  Future<void> markOwnIdentityPublished() async {
    _ownPublishUnacknowledged = true;
    final userId = _userId;
    if (userId == null) return;
    try {
      final prefs = await _sharedPrefs;
      await prefs.setInt(_ownPublishUnackKey(userId), 1);
    } catch (_) {}
  }

  Future<void> _clearOwnPublishUnacknowledged() async {
    _ownPublishUnacknowledged = false;
    final userId = _userId;
    if (userId == null) return;
    try {
      final prefs = await _sharedPrefs;
      await prefs.remove(_ownPublishUnackKey(userId));
    } catch (_) {}
  }

  Future<void> dismissOwnIdentityReplaced() async {
    final dismissed = _ownIdentityReplacedAt;
    if (dismissed == null) return;
    _ownIdentityReplacedAt = null;
    _ownIdentityReplacedSeenAt = dismissed;
    E2ePersistentDiag.record('OWN_IDENTITY_REPLACED_DISMISSED', {});
    onOwnIdentityReplaced?.call();
    final userId = _userId;
    if (userId == null) return;
    try {
      final prefs = await _sharedPrefs;
      await prefs.remove(_ownIdentityReplacedKey(userId));
      await prefs.setString(_ownIdentityReplacedSeenKey(userId), dismissed);
    } catch (_) {}
  }

  Future<void> _loadOwnIdentityReplaced(int userId) async {
    // Reset first: a failed read must not leave the previous account's
    // boundary hiding this account's rows.
    _ownIdentitySince = null;
    try {
      final prefs = await _sharedPrefs;
      _ownIdentityReplacedAt = prefs.getString(_ownIdentityReplacedKey(userId));
      _ownIdentityReplacedSeenAt = prefs.getString(
        _ownIdentityReplacedSeenKey(userId),
      );
      // (li) clause 2: the flag must survive a restart, because a fresh
      // install right after a recovery is exactly when the false alarm fired.
      _ownPublishUnacknowledged =
          (prefs.getInt(_ownPublishUnackKey(userId)) ?? 0) == 1;
      final since = prefs.getString(_ownIdentitySinceKey(userId));
      _ownIdentitySince = since == null ? null : DateTime.tryParse(since);
    } catch (_) {}
    // A3-SVC-A-2: a replacement reported while locked, now under the
    // dismissal watermark and the newer-than-showing rule.
    final held = _ownReplacedWhileLocked;
    _ownReplacedWhileLocked = null;
    if (held == null) return;
    final seen = _ownIdentityReplacedSeenAt;
    final current = _ownIdentityReplacedAt;
    if ((seen != null && held.compareTo(seen) <= 0) ||
        (current != null && held.compareTo(current) <= 0)) {
      return;
    }
    await recordOwnIdentityReplaced(held);
  }

  /// Moves [ownIdentitySince] forward only: the server reports its LATEST
  /// audit row, so an own-key row newer than the recorded one means this key
  /// became the identity again, later (a foreign replacement in between).
  Future<void> _advanceOwnIdentitySince(String normalized) async {
    final at = DateTime.parse(normalized);
    final current = _ownIdentitySince;
    if (current != null && !at.isAfter(current)) return;
    _ownIdentitySince = at;
    final userId = _userId;
    if (userId == null) return;
    try {
      final prefs = await _sharedPrefs;
      await prefs.setString(_ownIdentitySinceKey(userId), normalized);
    } on Object catch (_) {}
  }

  /// Retracts a showing alarm for the one instant this install PROVED is its
  /// own: [ownIdentitySince] is set only by a row that ended at the key this
  /// install holds. The connect-time status can arrive before the keys load,
  /// and an unknown own key must report, so that very row became a persisted
  /// red alarm that every cold start re-raised and no later report retracted
  /// (every one of them also beat the keys). Called once the keys ARE loaded.
  /// An alarm for any other instant is a different row and stays.
  Future<void> _retractOwnRowAlarm() async {
    final since = _ownIdentitySince;
    final showing = _ownIdentityReplacedAt;
    if (since == null || showing == null) return;
    final at = DateTime.tryParse(showing);
    if (at == null || !at.isAtSameMomentAs(since)) return;
    E2ePersistentDiag.record('OWN_IDENTITY_REPLACED_IS_SELF', {
      'source': 'keys_loaded',
    });
    await dismissOwnIdentityReplaced();
  }

  Future<void> _persistIdentityChanged() async {
    final userId = _userId;
    if (userId == null) return;
    try {
      final prefs = await _sharedPrefs;
      // Bounded degradation (an old warning drops off) beats an unbounded key
      // competing with the Signal session records for quota — but the eviction
      // MUST be by recency, not by id (xlviii clause 2). This used to sort the
      // ids and keep the tail, i.e. the 200 numerically HIGHEST, which drops
      // the LOWEST id: merely the oldest account, and therefore the likeliest
      // to be a real long-standing contact. `_peersWithChangedIdentity` is a
      // LinkedHashSet, so iteration order IS insertion order and the tail is
      // the most recently warned.
      final ordered = _peersWithChangedIdentity.toList();
      final kept = ordered.length > _identityChangedCap
          ? ordered.sublist(ordered.length - _identityChangedCap)
          : ordered;
      await prefs.setString(_identityChangedKey(userId), jsonEncode(kept));
    } catch (_) {}
  }

  Future<void> _loadIdentityChanged(int userId) async {
    try {
      final prefs = await _sharedPrefs;
      await _reloadPrefsForCrossContext(prefs);
      final raw = prefs.getString(_identityChangedKey(userId));
      if (raw == null) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      _peersWithChangedIdentity.addAll(decoded.whereType<int>());
    } catch (_) {}
  }

  // ---------- Persisted session-rebuild intent (amendment (xlviii) clause 1) --

  /// Addresses whose Signal session must be rebuilt before the next send,
  /// as `peerId:deviceId`.
  ///
  /// Persisted because the reason it gets set is persisted. A confirmed
  /// (xlvii) recovery advances the account anchor AND clears the identity
  /// warning — both durable — while the intent to rebuild the sessions that
  /// the old key poisoned used to live only in provider memory. Killing the
  /// app in between therefore left a peer whose anchor said "resolved", whose
  /// warning was gone, and whose session was still keyed to the identity the
  /// user had just replaced: the next send silently encrypted to a key the
  /// peer no longer holds, destroying a message that had one copy.
  ///
  /// Insertion-ordered and capped like the warning set: bounded degradation
  /// beats an unbounded key competing with the session records for quota.
  final Set<String> _pendingSessionRebuilds = <String>{};

  static const int _sessionRebuildCap = 200;

  String _sessionRebuildKey(int userId) => 'e2e_${userId}_session_rebuild_v1';

  static String _rebuildEntry(int peerId, int deviceId) => '$peerId:$deviceId';

  /// Every persisted rebuild intent, as `(peerId, deviceId)` pairs.
  Set<(int, int)> get pendingSessionRebuilds {
    final out = <(int, int)>{};
    for (final entry in _pendingSessionRebuilds) {
      final parts = entry.split(':');
      if (parts.length != 2) continue;
      final peerId = int.tryParse(parts[0]);
      final deviceId = int.tryParse(parts[1]);
      if (peerId == null || deviceId == null) continue;
      out.add((peerId, deviceId));
    }
    return out;
  }

  /// Durably record that [addresses] of [peerId] need a session rebuild.
  ///
  /// Called BEFORE the anchor advances, on purpose (clause 1): a kill between
  /// the two MUST leave a redundant rebuild rather than a cleared warning over
  /// a poisoned session. A redundant rebuild costs one pre-key fetch and one
  /// one-time pre-key; the other ordering costs a message.
  ///
  /// Returns the addresses this call ADDED. An address that already carried an
  /// intent from an earlier acknowledgement is not returned, so a refusal of
  /// the later one cannot take the earlier one's intent with it
  /// ([clearSessionRebuilds]).
  Future<Set<int>> recordSessionRebuilds(
    int peerId,
    Iterable<int> addresses,
  ) async {
    final added = <int>{};
    for (final deviceId in addresses) {
      if (_pendingSessionRebuilds.add(_rebuildEntry(peerId, deviceId))) {
        added.add(deviceId);
      }
    }
    if (added.isEmpty) return added;
    await _persistSessionRebuilds();
    return added;
  }

  /// Drop the persisted intent for one address, once a rebuild really happened.
  Future<void> clearSessionRebuild(int peerId, int deviceId) async {
    if (!_pendingSessionRebuilds.remove(_rebuildEntry(peerId, deviceId))) {
      return;
    }
    await _persistSessionRebuilds();
  }

  /// Drop the intents of [peerId] that [recordSessionRebuilds] just added —
  /// the acknowledgement was refused, so nothing advanced for them. Intents
  /// left by an EARLIER acknowledgement that went through stay: their rebuild
  /// may not have run, and the session is still keyed to the replaced identity.
  Future<void> clearSessionRebuilds(int peerId, Iterable<int> addresses) async {
    var removed = false;
    for (final deviceId in addresses) {
      if (_pendingSessionRebuilds.remove(_rebuildEntry(peerId, deviceId))) {
        removed = true;
      }
    }
    if (!removed) return;
    await _persistSessionRebuilds();
  }

  Future<void> _persistSessionRebuilds() async {
    final userId = _userId;
    if (userId == null) return;
    try {
      final prefs = await _sharedPrefs;
      final ordered = _pendingSessionRebuilds.toList();
      final kept = ordered.length > _sessionRebuildCap
          ? ordered.sublist(ordered.length - _sessionRebuildCap)
          : ordered;
      await prefs.setString(_sessionRebuildKey(userId), jsonEncode(kept));
    } catch (_) {}
  }

  Future<void> _loadSessionRebuilds(int userId) async {
    try {
      final prefs = await _sharedPrefs;
      final raw = prefs.getString(_sessionRebuildKey(userId));
      if (raw == null) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      _pendingSessionRebuilds.addAll(decoded.whereType<String>());
    } catch (_) {}
  }

  // ---------- Persisted device-list rollback pins (xlviii clause 3) ----------

  /// Highest device-list version ever verified per PEER userId.
  ///
  /// The floor the (xix) rollback refusal reads. Persisted because a process
  /// restart is a stronger cache invalidation than the one the pin was already
  /// designed to survive: while it lived only in memory, every app launch let a
  /// server re-serve an older validly-signed list — including one that
  /// re-admits a device the peer had revoked.
  final Map<int, int> _deviceListPins = {};

  /// Pins recorded by this and previous processes, for seeding the cache.
  Map<int, int> get deviceListPins => Map.unmodifiable(_deviceListPins);

  String _deviceListPinsKey(int userId) => 'e2e_${userId}_devicelist_pins_v1';

  /// Durably record that [peerId]'s list verified at [version]. Monotonic: a
  /// lower version never lowers the floor.
  ///
  /// The WRITE deliberately does not throw ((lvii)). This serialises the ENTIRE
  /// map on every advance, so a transient failure is repaired by the next
  /// successful advance; and [DeviceListCache.onPinAdvanced] is a `void`
  /// callback reached from inside verification, where throwing would turn a
  /// storage hiccup into a failed verification. It records a diagnostic instead,
  /// because the failure used to be entirely invisible.
  Future<void> recordDeviceListPin(int peerId, int version) async {
    final held = _deviceListPins[peerId];
    if (held != null && version <= held) return;
    _deviceListPins[peerId] = version;
    final userId = _userId;
    if (userId == null) return;
    try {
      final prefs = await _sharedPrefs;
      await prefs.setString(
        _deviceListPinsKey(userId),
        jsonEncode(_deviceListPins.map((k, v) => MapEntry(k.toString(), v))),
      );
    } catch (e) {
      E2ePersistentDiag.record('DEVICELIST_PIN_WRITE_FAILED', {
        'peerId': peerId,
        'version': version,
        'error': e.toString(),
      });
    }
  }

  /// Restore the rollback floors recorded by previous processes.
  ///
  /// FAILS CLOSED ((lvii)): a storage or decode error PROPAGATES out of
  /// [initialize]. This used to swallow everything, which made a read failure
  /// indistinguishable from "never pinned" — and an empty floor is not neutral.
  /// [DeviceListCache.adopt] refuses a `not enrolled` answer only when a pin
  /// exists, and compares against the pin otherwise, so a silently empty floor
  /// lets a server re-serve an older validly-signed list — including one that
  /// re-admits a revoked device. That is the window (xix) refuses.
  ///
  /// This is the rule the identity load twenty lines below already states: a
  /// storage error must never be read as an absence. A loud, retryable init
  /// failure beats a permanent, undetectable downgrade.
  ///
  /// A missing key is a GENUINE absence and stays silent: a device that never
  /// pinned anything has no floor to lose.
  Future<void> _loadDeviceListPins(int userId) async {
    final prefs = await _sharedPrefs;
    final raw = prefs.getString(_deviceListPinsKey(userId));
    if (raw == null) return;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (e) {
      E2ePersistentDiag.record('DEVICELIST_PIN_LOAD_FAILED', {
        'userId': userId,
        'error': e.toString(),
      });
      rethrow;
    }
    if (decoded is! Map) {
      E2ePersistentDiag.record('DEVICELIST_PIN_LOAD_FAILED', {
        'userId': userId,
        'error': 'stored pins are not a map',
      });
      throw StateError('device-list pins for $userId are malformed');
    }
    decoded.forEach((key, value) {
      final peerId = int.tryParse(key.toString());
      if (peerId == null || value is! int) {
        // One unusable entry is one lost floor, not a lost store, so it must be
        // visible without denying every other peer its pin.
        E2ePersistentDiag.record('DEVICELIST_PIN_ENTRY_SKIPPED', {
          'userId': userId,
          'key': key.toString(),
        });
        return;
      }
      final held = _deviceListPins[peerId];
      if (held == null || value > held) _deviceListPins[peerId] = value;
    });
  }

  // ---------- Kept peer device lists (metadata-privacy slice (e), E50c) ------
  //
  // Decision 51: a box device no longer asks the server for its friends'
  // lists on every connect. The last verified authorization record of each
  // peer is kept here (null = verified NOT enrolled) and re-verified into the
  // cache at start, beside `r` — the last connect this device was box-ready
  // (past the 30-d box TTL an announcement may have expired unread, so the
  // server is asked once) — and `a`, the own list this device last announced
  // to every friend (E50d). Machinery: no backup carries it. Unreadable, it
  // reads as empty, which only costs server lookups.

  final Map<int, Map<String, dynamic>?> _peerDeviceLists = {};
  int? _boxListsReadyAtMs;
  ({int version, List<int> live})? _announcedOwnList;

  String _peerDeviceListsKey(int userId) => 'e2e_${userId}_boxlists_v1';

  /// The kept authorization record per peer (null: not enrolled).
  Map<int, Map<String, dynamic>?> get peerDeviceLists =>
      Map.unmodifiable(_peerDeviceLists);

  /// When this device was last box-ready on a connect, local-clock ms.
  int? get boxListsReadyAtMs => _boxListsReadyAtMs;

  /// The own list this device last announced to every friend (E50d).
  ({int version, List<int> live})? get announcedOwnList => _announcedOwnList;

  /// Keeps [peerId]'s verified [authorization] (null: not enrolled). A
  /// no-change refresh (same version under the same DAK) writes nothing:
  /// every write serialises the whole row.
  Future<void> recordPeerDeviceList(
    int peerId,
    Map<String, dynamic>? authorization,
  ) async {
    final held = _peerDeviceLists[peerId];
    if (_peerDeviceLists.containsKey(peerId) &&
        held?['listVersion'] == authorization?['listVersion'] &&
        held?['dakPub'] == authorization?['dakPub']) {
      return;
    }
    _peerDeviceLists[peerId] = authorization;
    await _writePeerDeviceLists();
  }

  Future<void> markBoxListsReady(int atMs) {
    _boxListsReadyAtMs = atMs;
    return _writePeerDeviceLists();
  }

  Future<void> recordAnnouncedOwnList(int version, List<int> live) {
    _announcedOwnList = (version: version, live: [...live]..sort());
    return _writePeerDeviceLists();
  }

  Future<void> _writePeerDeviceLists() async {
    final userId = _userId;
    if (userId == null) return;
    final announced = _announcedOwnList;
    try {
      final prefs = await _sharedPrefs;
      await prefs.setString(
        _peerDeviceListsKey(userId),
        jsonEncode({
          'u': {
            for (final MapEntry(:key, :value) in _peerDeviceLists.entries)
              '$key': value,
          },
          'r': ?_boxListsReadyAtMs,
          if (announced != null)
            'a': {'v': announced.version, 'live': announced.live},
        }),
      );
    } on Object catch (e) {
      E2ePersistentDiag.record('BOX_LISTS_WRITE_FAILED', {
        'error': e.runtimeType.toString(),
      });
    }
  }

  Future<void> _loadPeerDeviceLists(int userId) async {
    try {
      final prefs = await _sharedPrefs;
      final raw = prefs.getString(_peerDeviceListsKey(userId));
      if (raw == null) return;
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      if (decoded['u'] case final Map<String, dynamic> users) {
        for (final MapEntry(:key, :value) in users.entries) {
          final peerId = int.tryParse(key);
          if (peerId == null) continue;
          if (value == null) {
            _peerDeviceLists[peerId] = null;
          } else if (value is Map<String, dynamic>) {
            _peerDeviceLists[peerId] = value;
          }
        }
      }
      if (decoded['r'] case final int readyAt) _boxListsReadyAtMs = readyAt;
      if (decoded['a'] case {
        'v': final int version,
        'live': final List<dynamic> live,
      }) {
        _announcedOwnList = (
          version: version,
          live: [...live.whereType<int>()],
        );
      }
    } on Object catch (e) {
      E2ePersistentDiag.record('BOX_LISTS_LOAD_FAILED', {
        'error': e.runtimeType.toString(),
      });
    }
  }

  /// Construct the four Signal stores for prefix [p].
  ///
  /// Single place on purpose: the identity store carries the
  /// peer-identity-change callback, and a second construction site that forgot
  /// it would silently disable the MITM/re-key warning.
  void _buildStores(String p) {
    _identityStore = SecureIdentityKeyStore(
      _storage,
      p,
      onIdentityChanged: (address) {
        final peerId = int.tryParse(address.getName());
        if (peerId == null) return;
        if (!_peersWithChangedIdentity.add(peerId)) return;
        E2ePersistentDiag.record('PEER_IDENTITY_CHANGED', {'peerId': peerId});
        // Fire the UI first, persist after: the warning must reach the user
        // even if the write fails, and this callback is not awaited by the
        // Signal path (it runs inside isTrustedIdentity).
        onPeerIdentityChanged?.call(peerId);
        _persistIdentityChanged();
        // (lxxix): not awaited — this callback runs inside isTrustedIdentity
        // on the Signal path, same reasoning as the persist above. The store
        // wrote the candidate just before firing, so the slot holds the key
        // THIS detection staged; it is read there and handed on as the one
        // key the muted demotion may acknowledge.
        _demoteLocalDetection(peerId).ignore();
      },
    )..onAccountPinned = (name, identityBase64) {
      final peerId = int.tryParse(name);
      if (peerId != null) onAccountAnchorPinned?.call(peerId, identityBase64);
    };
    _preKeyStore = SecurePreKeyStore(_storage, p);
    _signedPreKeyStore = SecureSignedPreKeyStore(_storage, p);
    _sessionStore = SecureSessionStore(_storage, p);
    _cipherSessionStore = _sessionStore;
  }

  /// Whether [initialize] was called since the app was opened. From then on it
  /// alone says whose keys and messages this service works with.
  bool _started = false;

  /// The opening that runs ([openRecords]), and whose it is.
  ({int userId, Future<bool> done})? _opening;

  /// Lets [userId]'s stored messages be read before the server has answered
  /// (an app opened without a network, #456). No key is made or sent.
  ///
  /// Only until the first [initialize]: up to then no key of an account is in
  /// memory and nothing writes one, so the account and the stores may be set.
  /// Only on an install that holds this account's whole identity, and no
  /// adopted one that is still unsettled. Phones only: a locked web store hands
  /// out its sealed rows as they are.
  Future<bool> openRecords(int userId) {
    if (kIsWeb || _started) return Future.value(false);
    final running = _opening;
    if (running != null) {
      return running.userId == userId ? running.done : Future.value(false);
    }
    final done = _openRecords(userId).whenComplete(() => _opening = null);
    _opening = (userId: userId, done: done);
    return done;
  }

  Future<bool> _openRecords(int userId) async {
    // Whoever was opened before answers no more, whether or not this one may
    // open: another account, or this one with its keys erased since.
    _userId = null;
    try {
      if (await _storage.read(key: _linkUnsettledKey(userId)) != null) {
        return false;
      }
      if (!await _holdsWholeIdentity(userId)) return false;
      await _bindAccount(userId);
      return _userId == userId;
    } on Object catch (e) {
      // Half bound is not bound: [initialize] starts from nothing.
      _userId = null;
      E2ePersistentDiag.record('RECORDS_NOT_OPENED', {
        'error': e.runtimeType.toString(),
      });
      return false;
    }
  }

  /// As [SecureIdentityKeyStore.loadFromStorage] says `loaded`, without
  /// loading: neither an absent identity nor a damaged record. A damaged key
  /// in the old two-part form is found only by the start, which refuses it.
  Future<bool> _holdsWholeIdentity(int userId) async {
    final p = 'e2e_${userId}_';
    final record = await _storage.read(key: '${p}identity_record_v1');
    if (record != null) {
      return _identityRecordPublicKey(record) != null &&
          (jsonDecode(record) as Map<String, dynamic>)['registrationId'] is int;
    }
    final id = await _storage.read(key: '${p}registration_id');
    return await _storage.read(key: '${p}identity_key_pair') != null &&
        int.tryParse(id ?? '') != null;
  }

  /// [userId] is signed in now: an account held from before is let go, if it
  /// is another one. Its stores stay as they are until the next [initialize]:
  /// what is still being written for it goes there.
  void dropOtherAccount(int userId) {
    if (_userId == null || _userId == userId) return;
    _forgetAccountRam();
    _ownIdentityReplacedAt = null;
    _userId = null;
    _initialized = false;
  }

  /// Initialize the encryption service for the given user. Loads keys from
  /// secure storage or generates new ones if this is a fresh install.
  ///
  /// Server reports of an own-identity replacement are held until this ends,
  /// however it ends: a throw leaves no keys, and an unknown own key reports
  /// (silence must never be the fail-open answer for an alarm).
  Future<void> initialize(
    int userId, {
    Future<ServerIdentityGuard?> Function()? checkServerIdentity,
    bool mintWithoutWords = false,
  }) async {
    _started = true;
    _ownAlarmLoaded = false;
    try {
      if (_opening case final opening?) await opening.done;
      await _initialize(
        userId,
        checkServerIdentity: checkServerIdentity,
        mintWithoutWords: mintWithoutWords,
      );
      await _loadAnchorMirror();
    } finally {
      await _releaseHeldOwnReplaced();
    }
  }

  Future<void> _initialize(
    int userId, {
    Future<ServerIdentityGuard?> Function()? checkServerIdentity,
    bool mintWithoutWords = false,
  }) async {
    await _bindAccount(userId);
    final p = 'e2e_${userId}_'; // per-user storage key prefix

    // A3-SVC-B-1: a §5.1 adopt that never settled (the process died inside
    // it, or before the ceremony's server commit) left the account's
    // identity here without this install ever becoming a linked device. Only
    // THIS process's own running ceremony may hold such material; anything
    // else goes before the load below can take it for the install's own.
    // The marker names the adopted identity (its public key): a marker that
    // matches nothing stored (a failed rollback's leftover, with a restore or
    // mint installed since) only goes itself, it never takes a later identity.
    if (!_provisionalIdentityAdopted &&
        await _storage.read(key: _linkUnsettledKey(userId)) != null) {
      // Another tab may be running the ceremony right now (between its adopt
      // and the server's `provisioningCompleted`); its adopted keys sit in
      // this shared storage. Only a marker whose ceremony lock is free is an
      // abandoned one. The marker is read again under the lock: the ceremony
      // may have settled between the read above and the lock being taken.
      final ran = await _runLinkLockIfAvailable(_linkLockName(userId), () async {
        final marker = await _storage.read(key: _linkUnsettledKey(userId));
        if (marker == null) return;
        final stored = _identityRecordPublicKey(
          await _storage.read(key: '${p}identity_record_v1'),
        );
        if (stored != null && stored == marker) {
          await _deleteAdoptedMaterial(userId);
          E2ePersistentDiag.record('LINK_UNSETTLED_ADOPT_DISCARDED', {
            'userId': userId,
          });
        } else {
          await _storage.delete(key: _linkUnsettledKey(userId));
          E2ePersistentDiag.record('LINK_UNSETTLED_MARKER_STALE', {
            'userId': userId,
          });
        }
      });
      if (!ran) {
        E2ePersistentDiag.record('LINK_UNSETTLED_HELD_ELSEWHERE', {
          'userId': userId,
        });
        // The adopted keys are another tab's unsettled ceremony: loading
        // them would make this tab that identity. E2E stays down; the next
        // connect retries.
        throw const E2eIdentityCheckUnavailableException();
      }
    }
    // A THROWING read propagates: a storage error must never be read as "no
    // keys". Only a definitive outcome reaches the server-backed guard.
    final load = await _identityStore.loadFromStorage();
    if (load == IdentityLoadResult.loaded) {
      debugPrint('[EncryptionService] Loaded existing keys from storage');
      // A non-null _keysForUpload means THIS process minted key material
      // that may not have reached the server yet — above all the §5.1
      // adopt path, whose init previously failed (keyless) so the
      // provider re-enters here after the ceremony. Dropping the flag
      // would strand the minted signed-prekey/OTPs unpublished until a
      // preKeysLow bounce.
      needsKeyUpload = _keysForUpload != null;
      _initialized = true;
      // Before the retract: a report about our own row is judged against the
      // loaded key and never raised, so there is nothing to flash and retract.
      await _releaseHeldOwnReplaced();
      await _retractOwnRowAlarm();
      return;
    }

    // No usable identity: a damaged record, an identity gone while sessions
    // or prekeys survive, or a truly empty store. None of these is evidence
    // of a fresh install on its own — the same shapes come from a storage
    // wipe and from a second-device login — so the server decides (lxxi).
    // It answers for this login's device, which resolves to the live
    // primary, so "no bundle" means the account never published an identity.
    final residue =
        load == IdentityLoadResult.partial || await _hasPriorInstallResidue(p);
    ServerIdentityGuard? guard;
    try {
      guard = await checkServerIdentity?.call();
    } catch (_) {
      // A failed check is UNKNOWN, never evidence of a fresh install.
    }

    if (guard == null) {
      E2ePersistentDiag.record('IDENTITY_GUARD_UNKNOWN', {'userId': userId});
      throw const E2eIdentityCheckUnavailableException();
    }
    if (guard.exists && guard.linkingEnabled) {
      if (guard.resetCompleted) {
        // Issue #207: the lock is armed, but the account's own §6.2 ceremony
        // has run its delay and authorizes ONE replacement — minted here,
        // spent by the upload that follows.
        await _mintForCompletedReset(p, userId);
        return;
      }
      E2ePersistentDiag.record(
        residue ? 'IDENTITY_INCOMPLETE' : 'IDENTITY_GUARD_SERVER_BUNDLE_EXISTS',
        {'userId': userId},
      );
      debugPrint(
        '[EncryptionService] Identity incomplete — refusing to regenerate',
      );
      throw const E2eIdentityIncompleteException();
    }

    if (guard.exists) {
      // Item 10: a copy of the keys sealed under the 12 words exists, so the
      // person is asked BEFORE anything is minted. [mintWithoutWords] is
      // their "continue without the words": the mint below, unchanged.
      if (guard.hasIdentityBackup && !mintWithoutWords) {
        E2ePersistentDiag.record('IDENTITY_GUARD_WORDS_OFFERED', {
          'userId': userId,
        });
        throw const E2eKeepKeysPendingException();
      }
      // (lxxiii) clause 2: the account has a bundle but never enrolled a DAK,
      // so the server accepts an 'unlocked' replacement — mint instead of
      // gating. The residue (if any) is discarded PROVEN first; the previous
      // identity's peers get the §6.0 "identity changed" alarm on upload.
      E2ePersistentDiag.record('IDENTITY_GUARD_UNLOCKED_REMINT', {
        'userId': userId,
      });
    }
    await _discardResidueAndMint(
      p,
      userId,
      residue: residue,
      reason: guard.exists
          ? 'server-bundle-unlocked-remint'
          : residue
          ? 'absent-residue-discarded-server-says-none'
          : 'absent-no-residue-server-says-none',
    );
  }

  /// Whose keys and messages this service works with from here on.
  Future<void> _bindAccount(int userId) async {
    // (lxxxiv) rider: this service is a process singleton reused across
    // logins, and the loaders below ADD to these collections. Left standing,
    // account A's peer notes and pills render in B's chats, A's rebuild
    // intents (A's sessions) drive B's sends, and A's device-list pins get
    // re-persisted under B's key (B's floor must come from B's own storage;
    // the loader below restores it). Cleared only when the account
    // CHANGES — a same-user re-run (passcode re-lock → unlock) must keep the
    // unpersisted refusals.
    if (_userId != userId) {
      _forgetAccountRam();
      // Key material this process minted belongs to the account that minted
      // it: uploaded under another it would publish the wrong identity.
      _keysForUpload = null;
      needsKeyUpload = false;
      // Ids buffered for the previous account would be flushed under this one.
      // Dropping them only restores the old behaviour for A (attempt decrypt).
      _pendingLedgerIds.clear();
      // The record-count estimate is one account's count; B re-seeds by scan.
      _cachedContentEstimate = null;
    }
    _userId = userId;
    _buildStores('e2e_${userId}_');
    // Restore warnings the user has not acknowledged yet, before any session
    // work can add to the set.
    await _loadIdentityChanged(userId);
    await _loadKeyChangeNotes(userId);
    await _loadKeyChangeLog(userId);
    await _loadPeerVerified(userId);
    await _loadOwnIdentityReplaced(userId);
    // Rebuild intents outlive the process that recorded them (clause 1): a
    // recovery confirmed just before the app died must still repair its
    // sessions on the next launch.
    await _loadSessionRebuilds(userId);
    // Rollback floors from previous launches (clause 3), before any device list
    // can be adopted against an empty floor.
    await _loadDeviceListPins(userId);
    await _loadPeerDeviceLists(userId);
  }

  /// Issue #207: the mint a completed §6.2 ceremony authorizes on a keyless
  /// install of an enrolled account. Serialized across tabs: every gated tab
  /// of one web install learns of the completion within the same minute, and
  /// two concurrent mints into one store leave it holding identity Y while
  /// the upload that spent the grant published X — a re-locked account. The
  /// store is re-read under the lock, so the tab that comes second loads the
  /// first tab's identity instead of minting over it.
  Future<void> _mintForCompletedReset(String p, int userId) {
    return _sessionCrossContextLock('fireplace-e2e-reset-mint-$userId', () async {
      _buildStores(p);
      final load = await _identityStore.loadFromStorage();
      if (load == IdentityLoadResult.loaded) {
        needsKeyUpload = _keysForUpload != null;
        _initialized = true;
        return;
      }
      await _discardResidueAndMint(
        p,
        userId,
        residue:
            load == IdentityLoadResult.partial ||
            await _hasPriorInstallResidue(p),
        reason: 'identity-reset-completed',
      );
    });
  }

  /// Issue #207, the (lxiv) half: a completed §6.2 ceremony is this install's
  /// authorization to drop material stamped for another device id — the
  /// account is about to replace the identity it holds anyway — so the next
  /// init finds a keyless store and [_mintForCompletedReset] can spend the
  /// grant. Issue #208: the install becomes a NEW device, so EVERYTHING of
  /// the device it was goes, sealed history and box queues included
  /// ([_wipeAccountNamespace]); the reset already tells the user "stara
  /// historia przepada". [beforeWipe] runs first, under the lock and only
  /// when the wipe will happen: the caller closes the contact store there.
  ///
  /// Under the mint's lock, and re-checked there: a sibling tab that already
  /// minted has re-homed the stamp, so its fresh identity is left alone.
  /// Returns false when the wipe could not be PROVEN or [beforeWipe] failed:
  /// the stamp survives, the install stays on the gate, and nothing may be
  /// minted over it.
  Future<bool> disposeMismatchedMaterialForReset(
    int sessionDeviceId, {
    Future<void> Function()? beforeWipe,
  }) {
    final userId = _userId;
    if (userId == null) return Future.value(false);
    final p = 'e2e_${userId}_';
    return _sessionCrossContextLock('fireplace-e2e-reset-mint-$userId', () async {
      if (await confirmMaterialDeviceId(sessionDeviceId)) return true;
      var proven = false;
      Object? failure;
      try {
        await beforeWipe?.call();
        proven = await _wipeAccountNamespace(userId);
      } on Object catch (e) {
        failure = e;
      }
      if (!proven) {
        E2ePersistentDiag.record('RESET_STALE_DISPOSAL_DEFERRED', {
          'userId': userId,
          'error': ?failure?.runtimeType.toString(),
        });
        return false;
      }
      E2ePersistentDiag.record('RESET_STALE_MATERIAL_DISPOSED', {
        'userId': userId,
      });
      _buildStores(p);
      _initialized = false;
      return true;
    });
  }

  Future<void> _discardResidueAndMint(
    String p,
    int userId, {
    required bool residue,
    required String reason,
  }) async {
    if (residue) {
      // Signal material without a published identity is leftover from an
      // install whose upload never landed. No peer holds a session against
      // it, so it protects nothing — and leaving it would strand the new
      // identity against ratchets no peer can follow. Which is why the
      // discard must be PROVEN, not attempted: if enumeration fails, nothing
      // may be minted over rows we could not see. Defer to the next boot,
      // exactly as an UNKNOWN server answer does (§5.11 R1).
      if (!await _wipeSignalMaterial(p)) {
        E2ePersistentDiag.record('IDENTITY_RESIDUE_DISCARD_DEFERRED', {
          'userId': userId,
        });
        throw const E2eIdentityCheckUnavailableException();
      }
      E2ePersistentDiag.record('IDENTITY_RESIDUE_DISCARDED', {
        'userId': userId,
      });
      _buildStores(p);
      // Warnings about peers and rebuild intents were recorded against the
      // discarded material; both name nothing now.
      _peersWithChangedIdentity.clear();
      await _persistIdentityChanged();
      _pendingSessionRebuilds.clear();
      await _persistSessionRebuilds();
    }
    // DURABLE on purpose: this is the one branch that mints a new Signal
    // identity, and until 2026-09-04 it left only a debugPrint, so a
    // misclassification could be inferred in the field solely from the
    // peer identity-change cascade it caused hours later. Every guard
    // above records its refusal; the action itself has to record too.
    E2ePersistentDiag.record('IDENTITY_MINTED', {
      'userId': userId,
      'reason': reason,
    });
    debugPrint('[EncryptionService] Generating new keys (fresh install)');
    // A leftover unsettled marker (a failed rollback) must not outlive into
    // the identity minted here (S1); a failed delete aborts the mint.
    await _storage.delete(key: _linkUnsettledKey(userId));
    await _generateKeys();
    needsKeyUpload = true;
    identityMinted = true;
    _initialized = true;
  }

  /// True when storage still holds Signal material from a previous install of
  /// this account — sessions, prekeys, or the prekey counter. Identity absent
  /// while these survive is partial loss, not a fresh install: whether the
  /// residue protects anything is the server's call (lxxi), never inferred.
  ///
  /// Only consulted after [SecureIdentityKeyStore.loadFromStorage] returned
  /// `absent`. A throwing `readAll` is INCONCLUSIVE — and inconclusive now
  /// reads as RESIDUE-PRESENT (fail closed; B2b design review R1). The old
  /// `catch → false` bias was written for a plaintext world where `readAll`
  /// practically never threw and biasing true would brick fresh installs;
  /// with the web sig store sealed, an enumeration transient coinciding with
  /// lost identity rows would have this guard wave `_generateKeys()` through
  /// — a NEW identity minted over surviving sealed sessions, the permanent
  /// silent loss this method exists to block. Cost of the new bias: a genuine
  /// fresh install under a storage transient sees the incomplete-identity
  /// surface once and retries next boot — recoverable, unlike regeneration.
  Future<bool> _hasPriorInstallResidue(String prefix) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final all = await _storage.readAll();
        for (final key in all.keys) {
          if (!key.startsWith(prefix)) continue;
          final suffix = key.substring(prefix.length);
          if (suffix.startsWith('session_') ||
              suffix.startsWith('pre_key_') ||
              suffix.startsWith('signed_pre_key_') ||
              suffix == 'next_pre_key_id') {
            return true;
          }
        }
        return false;
      } catch (_) {
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    }
    E2ePersistentDiag.record('IDENTITY_RESIDUE_UNKNOWN', {'prefix': prefix});
    return true;
  }

  /// Deletes every Signal-material key under [p] — identity, sessions,
  /// pre-keys, signed pre-keys, the per-device `trusted_identity_` rows —
  /// leaving the content store and non-Signal records untouched. The
  /// per-account anchors (`account_identity_`, `pending_account_identity_`)
  /// are KEPT on purpose (ENC-09): the account is the same, and an anchor is
  /// only ever compared against a freshly fetched key, so keeping it means a
  /// friend whose key changed meanwhile is still announced instead of being
  /// trusted on first use again. Used where the install stays the device
  /// it is: the (lxxi) never-published residue discard and a keyless
  /// restore's residue wipe ([adoptRestoredIdentity]); a NEW device life
  /// wipes everything instead ([_wipeAccountNamespace]).
  ///
  /// Returns whether the wipe is PROVEN complete: the store was listed AND
  /// every Signal-material row under [p] was deleted. `false` means at least
  /// one row may still exist, and the caller MUST NOT mint over a row it
  /// could not see or could not remove.
  Future<bool> _wipeSignalMaterial(String p) async {
    await _drainSessionOps();
    final Map<String, String> all;
    try {
      all = await _storage.readAll();
    } catch (_) {
      return false;
    }
    var deletedAll = true;
    for (final key in all.keys.toList()) {
      if (!key.startsWith(p)) continue;
      final suffix = key.substring(p.length);
      final isSignalMaterial =
          suffix.startsWith('session_') ||
          suffix.startsWith('pre_key_') ||
          suffix.startsWith('signed_pre_key_') ||
          suffix.startsWith('trusted_identity_') ||
          suffix.startsWith('identity_') ||
          suffix == 'registration_id' ||
          suffix == 'next_pre_key_id';
      if (isSignalMaterial) {
        try {
          await _storage.delete(key: key);
        } catch (_) {
          // Keep going — every row that CAN go should — but report it.
          deletedAll = false;
        }
      }
    }
    return deletedAll;
  }

  /// Lets every session mutation already in flight finish before a
  /// wipe lists the store. One that stored after the listing would resurrect
  /// a record of the life being wiped, and the wipe would still report PROVEN.
  /// Waits only on work queued BEFORE this call; the tails never fail
  /// ([_runSessionSerialized] swallows errors into them).
  Future<void> _drainSessionOps() =>
      Future.wait(_sessionTails.values.toList());

  /// Issue #208: deletes EVERY row of [userId]'s `e2e_<uid>_` namespace this
  /// service holds — Signal material, the material stamp, the content store
  /// (box queues, sibling book, request queue, journal, sealed history) — so
  /// the install keeps nothing of the device it used to be. Kept: the local
  /// message-id counter ([ContactStore.localIdCounterKey]; decision 14:
  /// never lowered, so no id of the new life names a cache entry of the
  /// old one), the queues the old life still owes a box delete
  /// ([ContactStore.owedQueueDeletesKey]: the new life's box deletes them),
  /// and what lives outside the namespace (session tokens, the
  /// contact-backup key). The box catch-up mark is the caller's
  /// (`ConnectionProvider._startFreshDeviceLife`).
  ///
  /// Returns whether the wipe is PROVEN complete: both stores listed and
  /// every delete confirmed (`ContentKv.remove` answers false for a refused
  /// commit). The material stamp goes LAST and only after a proven wipe, so
  /// a wipe that stops part-way still reads as a previous life on the next
  /// start instead of passing for a healthy device.
  Future<bool> _wipeAccountNamespace(int userId) async {
    await _drainSessionOps();
    final p = 'e2e_${userId}_';
    final stampKey = _materialDeviceKey(userId);
    final kept = {
      ContactStore.localIdCounterKey(userId),
      ContactStore.owedQueueDeletesKey(userId),
    };
    var proven = true;
    final Map<String, String> secure;
    try {
      secure = await _storage.readAll();
    } on Object catch (_) {
      return false;
    }
    for (final key in secure.keys.toList()) {
      if (!key.startsWith(p) || key == stampKey) continue;
      try {
        await _storage.delete(key: key);
      } on Object catch (_) {
        proven = false;
      }
    }
    try {
      final kv = await _sharedPrefs;
      await _reloadPrefsForCrossContext(kv);
      final doomed = kv.getKeys().where(
        (k) => k.startsWith(p) && !kept.contains(k),
      );
      for (final key in doomed.toList()) {
        if (!await kv.remove(key)) proven = false;
      }
    } on Object catch (_) {
      proven = false;
    }
    if (proven && secure.containsKey(stampKey)) {
      try {
        await _storage.delete(key: stampKey);
      } on Object catch (_) {
        proven = false;
      }
    }
    _storage.clearPrefsCache();
    _forgetAccountRam();
    return proven;
  }

  /// The per-account collections the loaders in [initialize] ADD to.
  void _forgetAccountRam() {
    _peersWithChangedIdentity.clear();
    _peerKeyChangeNotes.clear();
    _keyChangeLog.clear();
    _peerVerified.clear();
    _peerVerifiedUnreadable = false;
    _peersRefusedIdentity.clear();
    _peersHeldForIdentity.clear();
    _peersCalmHeld.clear();
    _pendingSessionRebuilds.clear();
    _deviceListPins.clear();
    _peerDeviceLists.clear();
    _boxListsReadyAtMs = null;
    _announcedOwnList = null;
  }

  /// §5.1 provisioning adopt (Phase 2 T3, spec §12 item (ii)): install the
  /// account identity the primary transported in the ceremony blob, on a
  /// device that has NO identity of its own.
  ///
  /// Discipline (frontend/CLAUDE.md §5): the identity record is ONE atomic
  /// write of the ADOPTED pair plus a locally-minted registrationId — never
  /// regenerated, and storage is untouched until every input has parsed.
  /// Signed pre-key and one-time pre-keys are minted into the local stores
  /// but NOT uploaded — the upload rides the existing OTP-gate path after
  /// the session rebinds to the assigned deviceId (amendment (b)).
  ///
  /// Amendment (lxv): [disposeStaleMaterial] authorizes wiping an EXISTING
  /// identity before adopting. Passed ONLY by the ceremony when this install
  /// is in the (lxiv) device-material-mismatch state — material stamped for a
  /// device the account has revoked. The SAS confirmation plus authenticated
  /// blob is the user's consent.
  ///
  /// Issue #208 (owner, 2026-11-03: a re-linked device starts fresh): the
  /// adopt makes this install a NEW device of the account, so nothing of any
  /// device it was before may follow it — not its box queues (their backlog
  /// is sealed to sessions the link ends, so it would surface as unreadable
  /// rows), not its sibling book (a stale "sibling acked our self-queue" kept
  /// it from ever handing the primary its new address, and the primary then
  /// refused every send), and not its history. The WHOLE `e2e_<uid>_`
  /// namespace goes; contacts come back from the contact backup like on any
  /// fresh install. [beforeWipe] runs once every input has parsed and right
  /// before the wipe — never for a blob that is refused — and the caller
  /// closes the contact store there (`EncryptionProvider.prepareFreshDeviceLife`).
  Future<void> adoptProvisionedIdentity({
    required int userId,
    required String ikPubBase64,
    required String ikPrivBase64,
    required String dakPubBase64,
    bool disposeStaleMaterial = false,
    Future<void> Function()? beforeWipe,
  }) async {
    // Invariant lock (T3 review NOTE): adopting over a device that already
    // holds ANY identity would silently orphan every session keyed to it —
    // the UI gates this flow on EncryptionProvider.needsDeviceLink, but the
    // service must refuse on its own too. Both record shapes checked (atomic
    // + legacy).
    // Amendment (lxv) carves out exactly ONE exception: a ceremony-authorized
    // disposal of (lxiv)-mismatched stale material.
    final existingPrefix = 'e2e_${userId}_';
    final holdsIdentity =
        await _storage.read(key: '${existingPrefix}identity_record_v1') !=
            null ||
        await _storage.read(key: '${existingPrefix}identity_key_pair') != null;
    if (holdsIdentity && !disposeStaleMaterial) {
      throw StateError(
        'adoptProvisionedIdentity: device already holds an identity',
      );
    }
    // Parse EVERYTHING first: a malformed blob must fail before any write —
    // including the (lxv) wipe, or a bad blob would strand the install
    // keyless without the adopt that justified the disposal.
    final identityKeyPair = IdentityKeyPair(
      IdentityKey.fromBytes(base64Decode(ikPubBase64), 0),
      Curve.decodePrivatePoint(
        // Library caveat: curve calls mutate handed buffers — fresh copy.
        Uint8List.fromList(base64Decode(ikPrivBase64)),
      ),
    );
    base64Decode(dakPubBase64); // validity gate only

    // The wipe must be PROVEN before the first store write — installing the
    // received identity over foreign prekeys and a stale prekey counter is
    // the stranded-ratchet shape (lxxi)'s rider exists to prevent, and a
    // surviving box queue or sibling book is issue #208. A NEVER-PUBLISHED
    // residue needs no separate consent ((lxxiii) clause 4): no peer holds a
    // ratchet against unpublished material, and the SAS plus the
    // authenticated blob already authorized installing over this store.
    // Unproven → the ceremony fails (the controller's catch aborts
    // 'adopt_failed') and the gate stays.
    if (holdsIdentity) {
      // (lxv): every input parsed; the stale material may now go.
      E2ePersistentDiag.record('LINK_STALE_MATERIAL_DISPOSED', {
        'userId': userId,
      });
    }
    await beforeWipe?.call();
    if (!await _wipeAccountNamespace(userId)) {
      E2ePersistentDiag.record('LINK_RESIDUE_DISPOSAL_DEFERRED', {
        'userId': userId,
      });
      throw StateError(
        'adoptProvisionedIdentity: residue disposal not proven',
      );
    }

    _userId = userId;
    final p = 'e2e_${userId}_';
    _buildStores(p);

    // A3-SVC-B-1: the install must end this call exactly as keyless as it
    // started or fully adopted. The unsettled marker goes in FIRST (a death
    // anywhere below is then undone by the next start), and a throw below
    // deletes what was written before it propagates.
    _provisionalIdentityAdopted = true;
    try {
      // Held from before the marker exists until this ceremony settles or
      // discards, so another tab's [initialize] can tell a live ceremony from
      // an abandoned one (R11Svc S2).
      _releaseLinkHold ??= await _holdLink(_linkLockName(userId));
      await _storage.write(
        key: _linkUnsettledKey(userId),
        value: base64Encode(identityKeyPair.getPublicKey().serialize()),
      );

      final registrationId = generateRegistrationId(false);
      await _identityStore.initialize(identityKeyPair, registrationId);
      // (lxiv): adopted material is re-homed by this ceremony. The proven
      // wipe already took the stamp; this covers a TOFU confirm that
      // re-stamped the old session's id between the wipe and here — the
      // post-rebind connect re-stamps the assigned id.
      try {
        await _storage.delete(key: _materialDeviceKey(userId));
      } on Object catch (_) {}

      final signedPreKey = generateSignedPreKey(identityKeyPair, 0);
      await _signedPreKeyStore.storeSignedPreKey(signedPreKey.id, signedPreKey);
      final preKeys = generatePreKeys(0, _initialPreKeyBatchSize);
      await Future.wait(
        preKeys.map((pk) => _preKeyStore.storePreKey(pk.id, pk)),
      );
      await _storage.write(
        key: '${p}next_pre_key_id',
        value: _initialPreKeyBatchSize.toString(),
      );

      // The account's device-authority public key, for verifying own signed
      // lists along the I7 chain (a linked device never holds the private
      // half, invariant I2).
      await _storage.write(key: '${p}dak_pub_v1', value: dakPubBase64);

      _keysForUpload = {
        'keyBundle': {
          'registrationId': registrationId,
          'identityPublicKey': base64Encode(
            identityKeyPair.getPublicKey().serialize(),
          ),
          'signedPreKeyId': signedPreKey.id,
          'signedPreKeyPublic': base64Encode(
            signedPreKey.getKeyPair().publicKey.serialize(),
          ),
          'signedPreKeySignature': base64Encode(signedPreKey.signature),
        },
        'oneTimePreKeys': preKeys.map(_preKeyToUploadFormat).toList(),
      };
      await _storage.write(key: '${p}setup_complete', value: 'true');
    } on Object {
      await _rollbackAdopt(userId);
      rethrow;
    }

    needsKeyUpload = true;
    _initialized = true;
    E2ePersistentDiag.record('LINK_IDENTITY_ADOPTED', {'userId': userId});
  }

  /// A3-SVC-B-1: undo a failed [adoptProvisionedIdentity]. A rollback that
  /// itself fails leaves the unsettled marker behind (it is deleted last),
  /// and the next [initialize] finishes the job.
  Future<void> _rollbackAdopt(int userId) async {
    try {
      await _deleteAdoptedMaterial(userId);
      E2ePersistentDiag.record('LINK_ADOPT_ROLLED_BACK', {'userId': userId});
    } on Object catch (e) {
      E2ePersistentDiag.record('LINK_ADOPT_ROLLBACK_FAILED', {
        'userId': userId,
        'error': e.runtimeType.toString(),
      });
    }
    _identityStore.forgetInMemoryIdentity();
    _keysForUpload = null;
    needsKeyUpload = false;
    _provisionalIdentityAdopted = false;
    _releaseLinkLock();
    _initialized = false;
  }

  /// Deletes EXACTLY what [adoptProvisionedIdentity] writes, the unsettled
  /// marker last. Throws on a storage failure: the caller decides.
  Future<void> _deleteAdoptedMaterial(int userId) async {
    final p = 'e2e_${userId}_';
    final all = await _storage.readAll();
    for (final key in all.keys.toList()) {
      if (!key.startsWith(p)) continue;
      final suffix = key.substring(p.length);
      final wroteByAdopt =
          suffix == 'identity_record_v1' ||
          suffix == 'identity_key_pair' ||
          suffix == 'registration_id' ||
          suffix == 'next_pre_key_id' ||
          suffix == 'setup_complete' ||
          suffix == 'dak_pub_v1' ||
          suffix.startsWith('signed_pre_key_') ||
          suffix.startsWith('pre_key_');
      if (wroteByAdopt) {
        await _storage.delete(key: key);
      }
    }
    await _storage.delete(key: _linkUnsettledKey(userId));
  }

  /// A3-SVC-B-1: the §5.1 ceremony's server commit landed, so the adopted
  /// identity is this install's own — drop the unsettled marker. From here
  /// [discardProvisionedIdentity] is illegal and the next start loads the
  /// keys. A failed delete throws and leaves the marker: the next start then
  /// treats the link as never finished.
  Future<void> settleProvisionedIdentity(int userId) async {
    if (!_provisionalIdentityAdopted) return;
    await _storage.delete(key: _linkUnsettledKey(userId));
    _provisionalIdentityAdopted = false;
    _releaseLinkLock();
    E2ePersistentDiag.record('LINK_IDENTITY_SETTLED', {'userId': userId});
  }

  /// Abort hygiene of a failed §5.1 ceremony (I1, falsification 18): delete
  /// EXACTLY what [adoptProvisionedIdentity] wrote, so N ends as unkeyed as
  /// it started. Only runs on a device whose ceremony this process started —
  /// the adopt path is reachable only while the device holds no identity.
  Future<void> discardProvisionedIdentity(int userId) async {
    // Invariant lock (T3 review NOTE): this delete is legal ONLY against an
    // identity this process adopted in a still-unsettled ceremony. Any other
    // caller would be destroying a real account's keys.
    if (!_provisionalIdentityAdopted) {
      throw StateError(
        'discardProvisionedIdentity: no provisional identity to discard',
      );
    }
    try {
      await _deleteAdoptedMaterial(userId);
    } finally {
      // A failed delete leaves the marker for the next start to finish; the
      // lock must not outlive this ceremony either way.
      _releaseLinkLock();
    }
    _keysForUpload = null;
    needsKeyUpload = false;
    _provisionalIdentityAdopted = false;
    _initialized = false;
    E2ePersistentDiag.record('LINK_IDENTITY_DISCARDED', {'userId': userId});
  }

  /// The full identity pair, for the §5.1 primary side building the
  /// ceremony blob. READ ONLY — the ceremony must never mint identity
  /// material of its own.
  Future<IdentityKeyPair> identityKeyPairForLinking() async {
    if (!_initialized) {
      throw StateError('encryption service not initialized');
    }
    return _identityStore.getIdentityKeyPair();
  }

  /// The phrase-sealed backup's plaintext (amendment (lxxviii)): the
  /// `identity_record_v1` string verbatim plus the `dak_record_v1_<uid>`
  /// string verbatim (null when this account never enrolled a DAK). Records
  /// ride as the exact strings the stores persist, so a restore reinstalls
  /// rather than re-derives.
  Future<IdentityBackupPayload> exportIdentityForBackup() async {
    final uid = _userId;
    if (uid == null || !_initialized) {
      throw StateError('encryption service not initialized');
    }
    final identity = await _storage.read(key: 'e2e_${uid}_identity_record_v1');
    if (identity == null) {
      throw StateError('no identity record to back up');
    }
    final dak = await _storage.read(key: 'dak_record_v1_$uid');
    return IdentityBackupPayload(userId: uid, identity: identity, dak: dak);
  }

  /// Whether an opened backup holds the identity THIS install holds. A
  /// stored copy can be older than the keys in use: an account that saved
  /// its words and later signed in on a new install got new keys, and the
  /// copy still holds the old ones. NULL when either side cannot be read
  /// (this install's own key included): that is "unknown", and the caller must
  /// not claim the copy holds OLDER keys.
  Future<bool?> backupHoldsOwnIdentity(IdentityBackupPayload backup) async {
    final stored = _identityRecordPublicKey(backup.identity);
    final own = await _ownPublishedIdentityBase64();
    if (stored == null || own == null) return null;
    return stored == own;
  }

  /// The identity public key an opened backup holds, base64, or null when its
  /// record cannot be read. Item 10 compares it with the key the server
  /// publishes for the account BEFORE anything is adopted or uploaded.
  String? backupIdentityPublicKey(IdentityBackupPayload backup) =>
      _identityRecordPublicKey(backup.identity);

  /// Item 10: undoes [adoptRestoredIdentity] when the upload that had to
  /// follow it was refused or never answered. The install is keyless again,
  /// so the keep-keys screen offers the same two choices and "continue
  /// without" mints exactly as it would have. A DAK record the copy carried
  /// is left: on an account that is not locked it authorizes nothing, and
  /// the sealed copy still holds it. Throws when the wipe is not PROVEN.
  Future<void> discardRestoredIdentity(int userId) async {
    final p = 'e2e_${userId}_';
    // Forgotten even when the wipe cannot be proven: nothing of the adopt may
    // be uploaded or flushed from this process again.
    _keysForUpload = null;
    needsKeyUpload = false;
    _initialized = false;
    try {
      if (!await _wipeSignalMaterial(p)) {
        throw StateError('discardRestoredIdentity: wipe not proven');
      }
      await _storage.delete(key: '${p}setup_complete');
      await _storage.delete(key: _linkUnsettledKey(userId));
    } finally {
      // A wipe that is not proven leaves the marker for the next start to
      // finish; the lock must not outlive this run either way.
      releaseRestoreHold();
    }
    _buildStores(p);
    E2ePersistentDiag.record('RESTORE_IDENTITY_DISCARDED', {'userId': userId});
  }

  /// P2-2: the keep-keys adopt is UNSETTLED until the server's `restored:true`
  /// answer. Writes the A3-SVC-B-1 marker (the adopted public key) so that the
  /// next [initialize] discards the identity instead of loading it. Throws
  /// when no identity record can be read: the caller undoes the adopt.
  ///
  /// The link lock is held from BEFORE the marker exists until
  /// [settleRestoredIdentity], [discardRestoredIdentity] or
  /// [releaseRestoreHold], as [adoptProvisionedIdentity] does: it is the only
  /// thing that tells another tab's [initialize] a live adopt from an
  /// abandoned one, in storage both tabs share.
  Future<void> markRestoreUnsettled(int userId) async {
    _releaseLinkHold ??= await _holdLink(_linkLockName(userId));
    try {
      // Read under the lock: another tab's undo may have wiped the adopt
      // while this one waited for it.
      final pub = _identityRecordPublicKey(
        await _storage.read(key: 'e2e_${userId}_identity_record_v1'),
      );
      if (pub == null) {
        throw StateError('markRestoreUnsettled: no identity record');
      }
      await _storage.write(key: _linkUnsettledKey(userId), value: pub);
    } on Object {
      releaseRestoreHold();
      rethrow;
    }
  }

  /// P2-2: the server acknowledged the restore; the adopted identity is the
  /// install's own. A failed delete throws and leaves the marker.
  Future<void> settleRestoredIdentity(int userId) async {
    try {
      await _storage.delete(key: _linkUnsettledKey(userId));
    } finally {
      releaseRestoreHold();
    }
  }

  /// Frees the link lock a keep-keys adopt holds, on the exits that pass
  /// neither [settleRestoredIdentity] nor [discardRestoredIdentity] (an
  /// exception inside the run, a logout under it). Never a running §5.1
  /// ceremony's hold: that one ends with its own settle or discard.
  void releaseRestoreHold() {
    if (!_provisionalIdentityAdopted) _releaseLinkLock();
  }

  /// Item 10: the restore upload was acknowledged, so the keys
  /// [adoptRestoredIdentity] minted for upload (its signed pre-key and one-time
  /// pre-keys) are on the server and must not be sent a second time.
  void markKeysPublished() {
    _keysForUpload = null;
    needsKeyUpload = false;
  }

  /// The public half stored in an `identity_record_v1` blob, base64, or null
  /// when the record is absent or unreadable. Only used to recognise a
  /// re-adopt of the SAME identity, so null is the safe answer: the caller
  /// then treats the held identity as different and refuses.
  String? _identityRecordPublicKey(String? record) {
    if (record == null) return null;
    try {
      final decoded = jsonDecode(record) as Map<String, dynamic>;
      final pair = IdentityKeyPair.fromSerialized(
        Uint8List.fromList(base64Decode(decoded['pair'] as String)),
      );
      return base64Encode(pair.getPublicKey().serialize());
    } catch (_) {
      return null;
    }
  }

  /// §6.2-recovery restore adopt (amendment (lxxviii) clause 3): reinstall
  /// the account identity + DAK from the phrase-sealed backup on a device
  /// that lost its keys.
  ///
  /// Same residue discipline as [adoptProvisionedIdentity] ((lxxiii) clause
  /// 3): everything parses BEFORE any write, residue (a held identity — only
  /// with [disposeStaleMaterial], or a re-adopt of the identity already held —
  /// or surviving prekeys/sessions) is wiped and PROVEN wiped before the first
  /// store write. The identity record and the registrationId are the BACKED-UP
  /// ones — the identity is preserved, never re-minted — while the signed
  /// prekey and one-time prekeys are fresh (their private halves died with the
  /// wipe; peers re-key).
  ///
  /// Issue #208 (owner, 2026-11-03: "fresh start too"): with
  /// [freshDeviceLife] the install is a previous device life of the account
  /// (stamped for a revoked device id), so the restore makes it a new device
  /// the same way a link does — the WHOLE `e2e_<uid>_` namespace goes
  /// ([_wipeAccountNamespace]), after [beforeWipe] closed the contact store.
  /// Any other install keeps its history: only Signal residue goes, and a
  /// DIFFERENT held identity only with [disposeStaleMaterial] (owner,
  /// 2026-11-04: a lock refusal alone keeps history).
  Future<void> adoptRestoredIdentity({
    required int userId,
    required IdentityBackupPayload payload,
    bool disposeStaleMaterial = false,
    bool freshDeviceLife = false,
    Future<void> Function()? beforeWipe,
  }) async {
    if (payload.userId != userId) {
      throw StateError(
        'adoptRestoredIdentity: backup belongs to another '
        'account (${payload.userId} != $userId)',
      );
    }
    final existingPrefix = 'e2e_${userId}_';
    final heldRecord = await _storage.read(
      key: '${existingPrefix}identity_record_v1',
    );
    final holdsIdentity =
        heldRecord != null ||
        await _storage.read(key: '${existingPrefix}identity_key_pair') != null;
    // Parse EVERYTHING first: a damaged backup must fail before any write —
    // and before the held-identity decision below, which needs the pair.
    final IdentityKeyPair identityKeyPair;
    final int registrationId;
    try {
      final record = jsonDecode(payload.identity) as Map<String, dynamic>;
      identityKeyPair = IdentityKeyPair.fromSerialized(
        // Library caveat: curve calls mutate handed buffers — fresh copy.
        Uint8List.fromList(base64Decode(record['pair'] as String)),
      );
      registrationId = record['registrationId'] as int;
    } catch (_) {
      throw IdentityBackupCorrupt('identity_record');
    }
    if (holdsIdentity && !disposeStaleMaterial && !freshDeviceLife) {
      // A RETRY of this same restore is not a second identity: the (lxxviii)
      // machine adopts, then still has to fetch a nonce, upload and re-sign
      // the roster, and any of those can die on a flaky connection. Refusing
      // here would strand the install — it holds the identity but never
      // published its fresh prekeys — with no way to run the sequence again.
      // So a re-adopt of the IDENTICAL identity is idempotent, while a
      // DIFFERENT held identity is still refused: disposing that one needs
      // the (lxv)/(lxvii) authorization the caller passes explicitly.
      final heldPub = _identityRecordPublicKey(heldRecord);
      final backupPub = base64Encode(
        identityKeyPair.getPublicKey().serialize(),
      );
      if (heldPub == null || heldPub != backupPub) {
        throw StateError(
          'adoptRestoredIdentity: device already holds an identity',
        );
      }
    }
    String? dakPubBase64;
    final dakRecord = payload.dak;
    if (dakRecord != null) {
      try {
        final decoded = jsonDecode(dakRecord) as Map<String, dynamic>;
        if (decoded['userId'] != userId) throw StateError('dak user');
        dakPubBase64 = decoded['dakPub'] as String;
        base64Decode(dakPubBase64);
        base64Decode(decoded['dakPriv'] as String);
      } catch (_) {
        throw IdentityBackupCorrupt('dak_record');
      }
    }

    Never deferred() {
      E2ePersistentDiag.record('RESTORE_RESIDUE_DISPOSAL_DEFERRED', {
        'userId': userId,
      });
      throw StateError('adoptRestoredIdentity: residue disposal not proven');
    }

    if (holdsIdentity && (disposeStaleMaterial || freshDeviceLife)) {
      E2ePersistentDiag.record('RESTORE_STALE_MATERIAL_DISPOSED', {
        'userId': userId,
      });
    }
    if (freshDeviceLife) {
      await beforeWipe?.call();
      if (!await _wipeAccountNamespace(userId)) deferred();
    } else if (holdsIdentity ||
        await _hasPriorInstallResidue(existingPrefix)) {
      if (!await _wipeSignalMaterial(existingPrefix)) deferred();
    }

    // A leftover unsettled marker (a failed rollback) must not outlive into
    // the identity restored here (S1); a failed delete aborts the restore.
    await _storage.delete(key: _linkUnsettledKey(userId));

    _userId = userId;
    final p = 'e2e_${userId}_';
    _buildStores(p);

    await _identityStore.initialize(identityKeyPair, registrationId);
    // On an ENROLLED account's restore the teardown re-homes this install onto
    // a freshly allocated device id and the post-rebind connect re-stamps it;
    // a not-enrolled restore keeps its id, and the stamp is simply re-written.
    try {
      await _storage.delete(key: _materialDeviceKey(userId));
    } catch (_) {}

    if (dakRecord != null) {
      // Restored DAK, ARMED like DakStore.persistArmed: the list re-sign
      // after the rebind depends on this record surviving a round trip.
      final dakKey = 'dak_record_v1_$userId';
      await _storage.write(key: dakKey, value: dakRecord);
      if (await _storage.read(key: dakKey) != dakRecord) {
        throw StateError(
          'adoptRestoredIdentity: dak record failed read-back verification',
        );
      }
      await _storage.write(key: '${p}dak_pub_v1', value: dakPubBase64!);
    }

    final signedPreKey = generateSignedPreKey(identityKeyPair, 0);
    await _signedPreKeyStore.storeSignedPreKey(signedPreKey.id, signedPreKey);
    final preKeys = generatePreKeys(0, _initialPreKeyBatchSize);
    await Future.wait(preKeys.map((pk) => _preKeyStore.storePreKey(pk.id, pk)));
    await _storage.write(
      key: '${p}next_pre_key_id',
      value: _initialPreKeyBatchSize.toString(),
    );

    _keysForUpload = {
      'keyBundle': {
        'registrationId': registrationId,
        'identityPublicKey': base64Encode(
          identityKeyPair.getPublicKey().serialize(),
        ),
        'signedPreKeyId': signedPreKey.id,
        'signedPreKeyPublic': base64Encode(
          signedPreKey.getKeyPair().publicKey.serialize(),
        ),
        'signedPreKeySignature': base64Encode(signedPreKey.signature),
      },
      'oneTimePreKeys': preKeys.map(_preKeyToUploadFormat).toList(),
    };
    await _storage.write(key: '${p}setup_complete', value: 'true');

    needsKeyUpload = true;
    _initialized = true;
    E2ePersistentDiag.record('RESTORE_IDENTITY_ADOPTED', {'userId': userId});
    // (lxxvi) clause 3: raw keys just landed — wrap them NOW on a device
    // whose passcode wrapping is on, not at the next unlock.
    await PasscodeWrapHook.run();
  }

  /// The (lxxviii) clause-2 restore proof: XEdDSA by the CURRENT identity
  /// key over `identityPublicKey ‖ userId ‖ nonce` — byte-identical to the
  /// §6.1 `identitySignature` layout, with the "new" key being the unchanged
  /// one. Only the holder of `ikPriv` (restored from the backup) can produce
  /// it.
  Future<String> signRestoreProof(String nonceBase64) async {
    final uid = _userId;
    if (uid == null || !_initialized) {
      throw StateError('encryption service not initialized');
    }
    final pair = await _identityStore.getIdentityKeyPair();
    final message = Uint8List.fromList([
      ...pair.getPublicKey().serialize(),
      ...utf8.encode(uid.toString()),
      ...base64Decode(nonceBase64),
    ]);
    // Curve.calculateSignature mutates its input — already a fresh buffer.
    return base64Encode(
      Curve.calculateSignature(pair.getPrivateKey(), message),
    );
  }

  /// Get the public key data to upload to the server.
  Map<String, dynamic>? getKeysForUpload() => _keysForUpload;

  /// Generate identity key pair, signed pre-key, and one-time pre-keys.
  Future<void> _generateKeys() async {
    final uid = _userId; // always non-null when called from initialize()
    if (uid == null) return;
    final identityKeyPair = generateIdentityKeyPair();
    final registrationId = generateRegistrationId(false);

    await _identityStore.initialize(identityKeyPair, registrationId);

    // (lxiv): freshly minted material has no home yet — drop any stamp from a
    // previous life so the next server-confirmed device id re-stamps.
    try {
      await _storage.delete(key: _materialDeviceKey(uid));
    } catch (_) {}

    // Generate signed pre-key (id = 0)
    final signedPreKey = generateSignedPreKey(identityKeyPair, 0);
    await _signedPreKeyStore.storeSignedPreKey(signedPreKey.id, signedPreKey);

    // Generate one-time pre-keys (smaller batch for fast startup; preKeysLow replenishes)
    final preKeys = generatePreKeys(0, _initialPreKeyBatchSize);
    await Future.wait(preKeys.map((pk) => _preKeyStore.storePreKey(pk.id, pk)));

    // Save next pre-key id
    await _storage.write(
      key: 'e2e_${uid}_next_pre_key_id',
      value: _initialPreKeyBatchSize.toString(),
    );

    // Prepare public data for server upload
    _keysForUpload = {
      'keyBundle': {
        'registrationId': registrationId,
        'identityPublicKey': base64Encode(
          identityKeyPair.getPublicKey().serialize(),
        ),
        'signedPreKeyId': signedPreKey.id,
        'signedPreKeyPublic': base64Encode(
          signedPreKey.getKeyPair().publicKey.serialize(),
        ),
        'signedPreKeySignature': base64Encode(signedPreKey.signature),
      },
      'oneTimePreKeys': preKeys.map(_preKeyToUploadFormat).toList(),
    };

    await _storage.write(key: 'e2e_${uid}_setup_complete', value: 'true');
  }

  /// Check if we have an active session with the given user's [deviceId]
  /// (default 1 — the pre-multi-device address every legacy caller means).
  Future<bool> hasSession(int userId, {int deviceId = _deviceId}) async {
    final address = SignalProtocolAddress(userId.toString(), deviceId);
    return _sessionStore.containsSession(address);
  }

  /// Issue #208: whether a session with [userId]'s device [deviceId] exists
  /// AND that device has answered it — a message from it decrypted on this
  /// session. A session this device opened and nobody answered yet (the box
  /// connect's prebuild from a served bundle, say) still puts the PreKey
  /// header on every message (libsignal's pending pre-key), and a friend
  /// reads such a message on its own queue only when it asked for it.
  Future<bool> hasAnsweredSession(int userId, {required int deviceId}) async {
    final address = SignalProtocolAddress(userId.toString(), deviceId);
    if (!await _sessionStore.containsSession(address)) return false;
    final record = await _sessionStore.loadSession(address);
    return !record.sessionState.hasUnacknowledgedPreKeyMessage();
  }

  /// Delete the session with the given user. Forces a fresh X3DH exchange
  /// on the next outgoing message (type-3 PreKeySignalMessage), which allows
  /// the remote peer to re-establish their session too.
  ///
  /// Serialized per peer (see [_sessionTails]) so a delete never lands in the
  /// middle of an in-flight encrypt/decrypt load→store window.
  Future<void> deleteSession(int userId, {int deviceId = _deviceId}) {
    return _runSessionSerialized(userId, deviceId, () async {
      final address = SignalProtocolAddress(userId.toString(), deviceId);
      await _sessionStore.deleteSession(address);
      debugPrint(
        '[EncryptionService] Session deleted for userId=$userId '
        'deviceId=$deviceId (broken session reset)',
      );
    });
  }

  /// Build a session with the given user from their pre-key bundle.
  ///
  /// [preKeyBundle] must contain: registrationId, identityPublicKey,
  /// signedPreKeyId, signedPreKeyPublic, signedPreKeySignature.
  /// Optional: oneTimePreKeyId, oneTimePreKeyPublic (null when no unused OTPs).
  ///
  /// Serialized per peer (see [_sessionTails]): processPreKeyBundle archives
  /// the current ratchet state and stores a new record — racing it against an
  /// in-flight encrypt/decrypt store loses one side's advance.
  /// [expectedIdentityBase64] is the account's already-trusted identity key,
  /// or null when this account has never been contacted on ANY device. When
  /// present it MUST equal the bundle's key or the build is refused — see
  /// [_buildSessionSerialized].
  Future<void> buildSession(
    int userId,
    Map<String, dynamic> preKeyBundle, {
    int deviceId = _deviceId,
    required String? expectedIdentityBase64,
    int? acceptNoteAtMs,
  }) {
    return _runSessionSerialized(
      userId,
      deviceId,
      () => _buildSessionSerialized(
        userId,
        deviceId,
        preKeyBundle,
        expectedIdentityBase64,
        acceptNoteAtMs,
      ),
    );
  }

  Future<void> _buildSessionSerialized(
    int userId,
    int deviceId,
    Map<String, dynamic> preKeyBundle,
    String? expectedIdentityBase64,
    int? acceptNoteAtMs,
  ) async {
    final address = SignalProtocolAddress(userId.toString(), deviceId);
    final builder = SessionBuilder(
      _cipherSessionStore,
      _preKeyStore,
      _signedPreKeyStore,
      _identityStore,
      address,
    );

    ECPublicKey? oneTimePreKey;
    if (preKeyBundle['oneTimePreKeyPublic'] != null) {
      oneTimePreKey = Curve.decodePoint(
        base64Decode(preKeyBundle['oneTimePreKeyPublic'] as String),
        0,
      );
    }

    final identityKey = IdentityKey.fromBytes(
      base64Decode(preKeyBundle['identityPublicKey'] as String),
      0,
    );

    // §3 SAYS EVERY DEVICE OF AN ACCOUNT SHARES ONE IDENTITY KEY. ENFORCE IT
    // (spec §12 amendment (xxxix)).
    //
    // Without this the store's TOFU is keyed per (peer, deviceId), so a peer's
    // newly linked device is a FRESH address: `existing == null`, no change to
    // detect, trusted in silence. The DAK-signed device list stops a server
    // inventing a device, but nothing stopped it serving a bundle carrying its
    // OWN identity key for a device the list legitimately names — a silent
    // MITM slot on every link, and precisely the capability §2 says a server
    // alone does not have.
    //
    // FAIL CLOSED. The alternative — build the session and warn — was
    // considered and rejected: a dismissible banner over a live MITM is worse
    // than a refusal, because the message is already encrypted to the attacker
    // by the time the user reads it. Refusing costs a peer device we cannot
    // verify; accepting costs the plaintext.
    //
    // A null anchor is genuine first contact with the ACCOUNT (not merely with
    // this device), which is irreducibly TOFU and stays trusting. The caller
    // resolves the anchor across the account's known devices, never from a
    // fixed device slot.
    final expected = expectedIdentityBase64;
    // Parse the WHOLE bundle before anything may be accepted: a malformed
    // field then fails here, with the anchor untouched. After the accept only
    // libsignal-internal failures remain; they leave the proven key pinned and
    // the next `ensureSession` builds against it (decision 152, option C).
    final bundle = PreKeyBundle(
      preKeyBundle['registrationId'] as int,
      deviceId,
      preKeyBundle['oneTimePreKeyId'] as int? ?? 0,
      oneTimePreKey,
      preKeyBundle['signedPreKeyId'] as int,
      Curve.decodePoint(
        base64Decode(preKeyBundle['signedPreKeyPublic'] as String),
        0,
      ),
      Uint8List.fromList(
        base64Decode(preKeyBundle['signedPreKeySignature'] as String),
      ),
      identityKey,
    );
    if (expected != null) {
      final offered = base64Encode(identityKey.serialize());
      if (offered != expected) {
        // Owner decision 152: an unverified friend's new key, in the bundle
        // this very build holds, is accepted when warnings are OFF — only
        // when the bundle proves it: its signed pre-key must verify under
        // the offered identity, or the existing refusal stands.
        final accepted =
            _signedPreKeyVerifies(preKeyBundle, identityKey) &&
            await _autoAcceptUnverified(
              userId,
              offered,
              deviceId: deviceId,
              noteAtMs: acceptNoteAtMs,
            );
        if (!accepted) {
          debugPrint(
            '[EncryptionService] REFUSED session userId=$userId '
            'deviceId=$deviceId reason=account_identity_mismatch',
          );
          // (lv) Refusing is right; refusing SILENTLY is what made this a
          // permanent outage. Stage the offered key and raise the identity
          // surface BEFORE throwing, so the banner exists and the out-of-band
          // comparison — the only door out — has a candidate to promote.
          await _recordAccountIdentityRefusal(userId, identityKey);
          throw AccountIdentityMismatch(userId: userId, deviceId: deviceId);
        }
      }
    }

    // DO NOT pre-save the bundle's identity here. This code did that until
    // 2026-08-05, and it silently disabled the MITM warning on the ONE path
    // that matters:
    //   saveIdentity(bundle key) → processPreKeyBundle → isTrustedIdentity
    //   → getIdentity() returns the key we just wrote → _sameIdentity → true
    //   → early return → onIdentityChanged NEVER fires.
    // So a server serving its own (self-signed, therefore signature-valid)
    // bundle was accepted with no banner and no diagnostic — against this
    // store's own stated contract (signal_stores.dart: "a CHANGE is no longer
    // silent"). The pre-save was redundant twice over: our isTrustedIdentity is
    // TOFU and never throws UntrustedIdentityException (the exception the old
    // comment feared), and processPreKeyBundle itself persists the identity on
    // success (session_builder.dart: saveIdentity before storeSession).
    // Leave the store able to see the OLD key and decide.

    await builder.processPreKeyBundle(bundle);
    debugPrint(
      '[EncryptionService] Session built with userId=$userId deviceId=$deviceId',
    );
  }

  /// Tail of the in-flight session-mutation chain per (peer, device) address.
  /// Signal's Double Ratchet is stateful: EVERY operation that does
  /// load→mutate→store on an address's SessionRecord — encrypt, decrypt,
  /// buildSession, deleteSession — must run through [_runSessionSerialized].
  /// Two such operations interleaving at store await points lose one side's
  /// advance (lost update):
  ///  - encrypt vs encrypt: both load the same state and emit DUPLICATE
  ///    chain counters (the 2026-07-07 note-burst bug, 0.0.90);
  ///  - encrypt vs decrypt: a decrypt store landing after a concurrent
  ///    encrypt store rolls the SENDER chain back, so the next encrypt
  ///    reuses a counter the receiver already consumed →
  ///    DuplicateMessageException → permanent "[Decryption failed]" on a
  ///    brand-new message (the post-0.0.90 field reports). Reproduced
  ///    deterministically in encryption_encrypt_decrypt_race_probe_test.dart.
  ///
  /// Keyed by the COMPOSITE (peerId, deviceId), never peerId alone: two
  /// devices of one peer hold INDEPENDENT ratchets, and a shared tail would
  /// let a device-2 store clobber a device-1 store (T4, spec §5.4 — own
  /// devices are just another peer address to the ratchet layer).
  ///
  /// NOT a reentrant mutex: guarded methods must stay leaf-level and never
  /// await another guarded method for the same address, or they chain behind
  /// themselves and hang. Cross-operation sequencing (ensureSession →
  /// buildSession then encrypt) belongs at the provider layer as separate
  /// sequential acquisitions.
  final Map<(int, int), Future<void>> _sessionTails = {};

  /// Cross-context (Web Lock) name for one (peer, device) SessionRecord.
  ///
  /// Device 1 keeps the EXACT legacy name: during a rollout window an old
  /// PWA tab still locks `fireplace-e2e-session-<uid>-<peer>` for its
  /// device-1 mutations, and a renamed lock would let the two builds
  /// interleave on the same persisted record. Devices ≥ 2 get their own
  /// suffix so two devices of one peer never serialize against each other
  /// across tabs either.
  String _sessionLockName(int peerId, int deviceId) {
    final userId = _userId;
    // An account that was only opened ([openRecords]) is not started.
    if (userId == null || !(_started || _initialized)) {
      throw StateError('EncryptionService is not initialized');
    }
    return deviceId == _deviceId
        ? 'fireplace-e2e-session-$userId-$peerId'
        : 'fireplace-e2e-session-$userId-$peerId-d$deviceId';
  }

  /// Queue [action] behind every in-flight mutation in this app engine, then
  /// take the origin-wide Web Lock for the same account/peer/device. The
  /// browser lock is load-bearing: separate PWA tabs have separate Dart heaps
  /// and therefore separate [_sessionTails], but they mutate the same
  /// persisted SessionRecord.
  Future<T> _runSessionSerialized<T>(
    int peerId,
    int deviceId,
    Future<T> Function() action,
  ) {
    final key = (peerId, deviceId);
    final tail = _sessionTails[key] ?? Future<void>.value();
    final result = tail.then(
      (_) =>
          _sessionCrossContextLock(_sessionLockName(peerId, deviceId), action),
    );
    _sessionTails[key] = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  /// In-flight encrypt count per (recipient, device) — the overlap probe. If
  /// this is ever >0 at enqueue, two sends WERE concurrent even if they did
  /// not feel "rapid" (a note send overlapping a resync decrypt, a
  /// typing-driven op, another message). Logged durably so the field report
  /// can confirm or rule out concurrency as the cause of a peer decrypt
  /// failure.
  final Map<(int, int), int> _encryptInFlight = {};

  /// Encrypt a plaintext string for the given recipient [deviceId] (default 1).
  /// Returns "{type}:{base64_body}" format.
  ///
  /// Serialized per (peer, device) with decrypt/buildSession/deleteSession
  /// (see [_sessionTails]): concurrent callers queue in call order.
  Future<String> encrypt(
    int recipientUserId,
    String plaintext, {
    int deviceId = _deviceId,
    bool Function(String? remoteIdentity)? admit,
  }) {
    final key = (recipientUserId, deviceId);
    final inFlight = _encryptInFlight[key] ?? 0;
    if (inFlight > 0) {
      E2ePersistentDiag.record('ENCRYPT_OVERLAP', {
        'recipientId': recipientUserId,
        'deviceId': deviceId,
        'inFlight': inFlight,
      });
    }
    _encryptInFlight[key] = inFlight + 1;

    final result = _runSessionSerialized(
      recipientUserId,
      deviceId,
      () async {
        // The session's remote identity is compared with the permit's in the
        // SAME serialized step that seals (a whisper of an old install can
        // bring an old session state back): a mismatch seals nothing.
        if (admit != null &&
            !admit(await _remoteIdentityOf(recipientUserId, deviceId))) {
          throw StateError('session_identity_mismatch');
        }
        return _encryptSerialized(recipientUserId, deviceId, plaintext);
      },
    );
    // Error-swallowed continuation as the decrement hook, so a failed encrypt
    // never leaks an unhandled async error (the owning caller still sees it
    // via `result`).
    result.then<void>((_) {}, onError: (_) {}).whenComplete(() {
      final n = (_encryptInFlight[key] ?? 1) - 1;
      if (n <= 0) {
        _encryptInFlight.remove(key);
      } else {
        _encryptInFlight[key] = n;
      }
    });
    return result;
  }

  Future<String> _encryptSerialized(
    int recipientUserId,
    int deviceId,
    String plaintext,
  ) async {
    final address = SignalProtocolAddress(recipientUserId.toString(), deviceId);
    final cipher = SessionCipher(
      _cipherSessionStore,
      _preKeyStore,
      _signedPreKeyStore,
      _identityStore,
      address,
    );

    final ciphertext = await cipher.encrypt(
      Uint8List.fromList(utf8.encode(plaintext)),
    );

    return '${ciphertext.getType()}:${base64Encode(ciphertext.serialize())}';
  }

  /// Decrypt a ciphertext string from the given sender.
  /// Input format: "{type}:{base64_body}".
  ///
  /// Serialized per peer with encrypt/buildSession/deleteSession (see
  /// [_sessionTails]). The provider's per-sender decrypt chain orders the
  /// higher-level cache/persist side effects; THIS lock is the ratchet-record
  /// guard — without it a decrypt store can land over a concurrent encrypt
  /// store and roll the sender chain back.
  Future<String> decrypt(
    int senderUserId,
    String ciphertextStr, {
    int? messageId,
    int deviceId = _deviceId,
    void Function(String? remoteIdentity)? onIdentity,
  }) {
    return _runSessionSerialized(senderUserId, deviceId, () async {
      // Handed back from the same step the decrypt ran in.
      Future<String> done(String plaintext) async {
        onIdentity?.call(await _remoteIdentityOf(senderUserId, deviceId));
        return plaintext;
      }

      if (messageId != null) {
        final replay = await _loadRawDecryptedContent(messageId, ciphertextStr);
        if (replay != null) {
          E2eDiagLog.add('DECRYPT_RAW_REPLAY', {
            'msgId': messageId,
            'senderId': senderUserId,
          });
          return done(replay);
        }
      }

      final plaintext = await _decryptSerialized(
        senderUserId,
        deviceId,
        ciphertextStr,
      );
      if (messageId != null) {
        await _saveRawDecryptedContent(messageId, ciphertextStr, plaintext);
      }
      return done(plaintext);
    });
  }

  Future<String> _decryptSerialized(
    int senderUserId,
    int deviceId,
    String ciphertextStr,
  ) async {
    final address = SignalProtocolAddress(senderUserId.toString(), deviceId);
    final cipher = SessionCipher(
      _cipherSessionStore,
      _preKeyStore,
      _signedPreKeyStore,
      _identityStore,
      address,
    );

    final colonIdx = ciphertextStr.indexOf(':');
    final type = int.parse(ciphertextStr.substring(0, colonIdx));
    final body = base64Decode(ciphertextStr.substring(colonIdx + 1));

    Uint8List plaintext;
    if (type == CiphertextMessage.prekeyType) {
      plaintext = await cipher.decrypt(PreKeySignalMessage(body));
    } else {
      plaintext = await cipher.decryptFromSignal(
        SignalMessage.fromSerialized(body),
      );
    }

    return utf8.decode(plaintext);
  }

  /// Generate more one-time pre-keys and return them for server upload.
  ///
  /// Serialized origin-wide. The whole body is a read-modify-write of
  /// `next_pre_key_id`, and same-origin PWA engines share that counter: two
  /// engines both handling `preKeysLow` could both read `next=20`, both mint
  /// ids 20..119 with DIFFERENT private halves, and both upload. The last
  /// local write wins, so the server ends up serving a public prekey whose
  /// private half this device overwrote — and the peer who draws it gets a
  /// bad-MAC session that no retry can fix.
  ///
  /// Its own lock name, never the per-peer session lock: this touches no
  /// SessionRecord, and reusing the session name would serialize prekey
  /// generation against unrelated conversations. Same shape as the existing
  /// raw-replay lock. Leaf-level, like every other guarded body — it must not
  /// call into a session-locked method.
  Future<List<Map<String, dynamic>>> generateMorePreKeys() {
    final uid = _userId;
    if (uid == null) return Future.value(const <Map<String, dynamic>>[]);
    return _sessionCrossContextLock(
      'fireplace-e2e-prekeys-$uid',
      () => _generateMorePreKeysLocked(uid),
    );
  }

  Future<List<Map<String, dynamic>>> _generateMorePreKeysLocked(int uid) async {
    final nextIdStr = await _storage.read(key: 'e2e_${uid}_next_pre_key_id');
    final storedNext = int.tryParse(nextIdStr ?? '');
    // If the counter was lost but pre-keys survive, derive the next id from the
    // highest stored key so we never reuse an id — reusing one overwrites a live
    // pre-key's private half while its public half is already on the server.
    int nextId;
    if (storedNext != null) {
      nextId = storedNext;
    } else {
      final highest = await _highestStoredPreKeyId();
      if (highest == null) {
        // Enumeration was INCONCLUSIVE (B2b design review R3): defaulting to
        // the fresh-install floor here is exactly the id-reuse hazard this
        // fallback exists to prevent. Skip replenishment this session; the
        // server threshold re-triggers it next time.
        E2ePersistentDiag.record('PREKEY_MINT_SKIPPED', {'userId': uid});
        return const [];
      }
      nextId = highest + 1;
    }

    final preKeys = generatePreKeys(nextId, _preKeyBatchSize);
    // Parallel writes (chunked to avoid overwhelming secure storage)
    const chunkSize = 25;
    for (var i = 0; i < preKeys.length; i += chunkSize) {
      final chunk = preKeys.skip(i).take(chunkSize).toList();
      await Future.wait(chunk.map((pk) => _preKeyStore.storePreKey(pk.id, pk)));
    }

    await _storage.write(
      key: 'e2e_${uid}_next_pre_key_id',
      value: (nextId + _preKeyBatchSize).toString(),
    );

    debugPrint(
      '[EncryptionService] Generated ${preKeys.length} more pre-keys (nextId=${nextId + _preKeyBatchSize})',
    );

    return preKeys.map(_preKeyToUploadFormat).toList();
  }

  /// Highest stored one-time pre-key id for the current user:
  /// [_initialPreKeyBatchSize] - 1 when a SUCCESSFUL enumeration finds none,
  /// or **null when the enumeration itself failed** — the caller must abort
  /// the mint, never substitute the fresh-install floor (B2b design review
  /// R3: that substitution reuses ids whose public halves the server already
  /// serves). Used only when the persisted next-id counter is missing.
  Future<int?> _highestStoredPreKeyId() async {
    final uid = _userId;
    if (uid == null) return null;
    final prefix = 'e2e_${uid}_pre_key_';
    var maxId = -1;
    try {
      final all = await _storage.readAll();
      for (final key in all.keys) {
        if (!key.startsWith(prefix)) continue;
        final id = int.tryParse(key.substring(prefix.length));
        if (id != null && id > maxId) maxId = id;
      }
    } catch (_) {
      return null;
    }
    return maxId < 0 ? _initialPreKeyBatchSize - 1 : maxId;
  }

  /// Get the identity key fingerprint (for display in Privacy & Safety).
  Future<String?> getIdentityFingerprint() async {
    if (!_initialized) return null;
    final keyPair = await _identityStore.getIdentityKeyPair();
    return _formatIdentityFingerprint(keyPair.getPublicKey());
  }

  /// Get the pinned trusted fingerprint for [peerId]'s ACCOUNT, if one exists.
  ///
  /// This is deliberately a read of the trusted identity store rather than a
  /// server-supplied bundle: the user must compare the key this device actually
  /// accepted after the warning, not a fresh network value.
  ///
  /// ACCOUNT-scoped, not `(peer, device 1)` (amendment (xlvii) clause 2, the
  /// same category error (xlvi) fixed everywhere else). The old address was
  /// wrong twice: [SignalIdentityStore.promotePendingAccountIdentity] only ever
  /// writes the account row, so the two diverged permanently after any
  /// acknowledged change, and a post-§6.2 peer has NO device 1 at all — ids are
  /// never reused — so the one out-of-band MITM check read an empty slot
  /// precisely for the accounts that had most recently survived a takeover.
  /// The legacy device-1 backfill inside [getAccountIdentity] keeps every
  /// single-device peer showing exactly what it showed before.
  Future<String?> getPeerIdentityFingerprint(int peerId) async {
    if (!_initialized) return null;
    try {
      final identity = await _identityStore.getAccountIdentity(
        peerId.toString(),
      );
      return identity == null ? null : _formatIdentityFingerprint(identity);
    } catch (_) {
      // Verification UI is advisory. Storage damage or an unavailable key must
      // leave it visibly unavailable, never turn the warning into an exception.
      return null;
    }
  }

  /// Both sides of the verify-security-keys ceremony for [peerId]: the key this
  /// device currently trusts, and the key an acknowledgement would pin.
  ///
  /// [servedIdentityBase64] is a freshly served account identity, used ONLY
  /// when no local candidate exists — the (xlvii) clause 3 shape, where the
  /// peer completed §6.2 and the accept gate refused their row before Signal
  /// could record anything to acknowledge. A stored candidate always wins over
  /// it, because a candidate came from a real inbound ciphertext.
  Future<PeerIdentityVerification> peerIdentityVerification(
    int peerId, {
    String? servedIdentityBase64,
  }) async {
    if (!_initialized) return const PeerIdentityVerification();
    try {
      final name = peerId.toString();
      final pinned = await _identityStore.getAccountIdentity(name);
      var offered = await _identityStore.pendingAccountIdentity(name);
      var offeredWasServed = false;
      if (offered == null &&
          servedIdentityBase64 != null &&
          servedIdentityBase64.isNotEmpty) {
        offered = IdentityKey.fromBytes(base64Decode(servedIdentityBase64), 0);
        offeredWasServed = true;
      }
      // An offer identical to the pin is not a CHANGE to confirm — but it must
      // still be offered, because clause 1 only clears a warning when the
      // anchor advances. Nulling it here left a standing alarm with no control
      // at all: an alarm the user cannot act on, which is the exact dead end
      // this amendment exists to remove. Re-affirming the key the user just
      // compared is a legitimate resolution, so the offer stays and only its
      // PRESENTATION changes.
      final offerMatchesPin =
          offered != null &&
          pinned != null &&
          base64Encode(offered.serialize()) == base64Encode(pinned.serialize());
      // RECORD a served offer as the pending candidate, so that every adoption
      // promotes a key this device wrote down (see [acknowledgePeerIdentity]).
      // This cannot clobber a genuine candidate: `offered` is taken from the
      // served key only when there was no candidate to begin with. Recording
      // grants no trust — the pending slot is read only by the display and by
      // the human-gated promotion.
      if (offeredWasServed && offered != null && !offerMatchesPin) {
        await _identityStore.stagePendingAccountIdentity(name, offered);
      }
      return PeerIdentityVerification(
        pinnedFingerprint: pinned == null
            ? null
            : _formatIdentityFingerprint(pinned),
        // Suppressed when it equals the pin: showing the same number twice
        // under "new" and "previous" labels reads as a mismatch.
        offeredFingerprint: offered == null || offerMatchesPin
            ? null
            : _formatIdentityFingerprint(offered),
        offeredIdentityBase64: offered == null
            ? null
            : base64Encode(offered.serialize()),
        offeredWasServed: offeredWasServed && offered != null,
        offerMatchesPin: offerMatchesPin,
        verified: await isPeerVerified(peerId) && !_peerVerifiedUnreadable,
        verifiedUnknown: _peerVerifiedUnreadable,
        pinnedIdentityBase64: pinned == null
            ? null
            : base64Encode(pinned.serialize()),
      );
    } catch (_) {
      return const PeerIdentityVerification();
    }
  }

  /// The TOFU-pinned identity public key of [peerId]'s ACCOUNT (base64 of the
  /// serialized key), or null when none is stored or the read fails.
  ///
  /// This is what the T4 device-list cache verifies a peer's DAK enrollment
  /// against (I7 chain: their TOFU'd IK → E → DAK → list) — deliberately the
  /// STORED key, never a fresh network value, because the chain must anchor on
  /// the key this device actually accepted.
  ///
  /// ACCOUNT-scoped, not `(peer, device 1)` (spec §12 amendment (xlvi)). §3
  /// gives one identity key per account, so the device was never the right
  /// unit; the bug only surfaced once §6.2 started producing accounts with no
  /// device 1, whose freshly re-enrolled list then anchored on a revoked
  /// device's key — or on nothing — and could never verify.
  Future<String?> peerTofuIdentityBase64(int peerId) async {
    if (!_initialized) return null;
    try {
      final identity = await _identityStore.getAccountIdentity(
        peerId.toString(),
      );
      return identity == null ? null : base64Encode(identity.serialize());
    } catch (_) {
      // Fail closed at the caller: a null here means "cannot verify", and
      // the device-list cache refuses to trust anything without the anchor.
      return null;
    }
  }

  /// Pins [peerId]'s ACCOUNT anchor to [identityKeyBase64] when none is
  /// held (metadata-privacy slice (f): a first contact's served identity,
  /// E15b/E15e). True when the anchor now equals it; false when another key
  /// is pinned — that is a key change, a human's call (xlvi), never moved
  /// here. Throws before initialization or on an unreadable key.
  Future<bool> stageAccountAnchor(int peerId, String identityKeyBase64) {
    if (!_initialized) {
      throw StateError(
        'account anchor staged for $peerId before initialization',
      );
    }
    return _identityStore.stageAccountIdentity(
      peerId.toString(),
      IdentityKey.fromBytes(base64Decode(identityKeyBase64), 0),
    );
  }

  /// Moves [peerId]'s ACCOUNT anchor to [identityKeyBase64] without a human
  /// acknowledgement — ONLY for an account that is no longer a contact at all
  /// and is being met again over the box (owner decision 112, 10-21): a
  /// friend who reminted after the friendship ended left a stale pin that
  /// refused every new request for good. The caller has verified the served
  /// list under the new key. A stale candidate and warning for the account
  /// go with the old key, since they describe a friendship that no longer
  /// exists.
  Future<void> replaceStaleAccountAnchor(
    int peerId,
    String identityKeyBase64,
  ) async {
    if (!_initialized) {
      throw StateError(
        'account anchor replaced for $peerId before initialization',
      );
    }
    final name = peerId.toString();
    if (!await _stampBeforeAnchorMoves(peerId)) {
      throw StateError('account anchor of $peerId not stamped before a move');
    }
    final pending = await _identityStore.pendingAccountIdentity(name);
    await _identityStore.adoptAccountIdentity(
      name,
      IdentityKey.fromBytes(base64Decode(identityKeyBase64), 0),
      expectedPendingBase64: pending == null
          ? null
          : base64Encode(pending.serialize()),
    );
    E2ePersistentDiag.record('ACCOUNT_ANCHOR_REPLACED', {'peerId': peerId});
    _peersHeldForIdentity.remove(peerId);
    _peersCalmHeld.remove(peerId);
    if (_peersWithChangedIdentity.remove(peerId) |
        _peersRefusedIdentity.remove(peerId)) {
      await _persistIdentityChanged();
      onPeerIdentityChanged?.call(peerId);
    }
  }

  /// The account anchor for the (xxxix)/(lvi) SESSION GATE, where a failed read
  /// MUST NOT look like an absence ((lxii)).
  ///
  /// Deliberately a second contract rather than a flag on
  /// [peerTofuIdentityBase64], because the two callers need OPPOSITE polarities
  /// and a shared method cannot have both:
  ///  * The device-list chain wants null on failure — `DeviceListCache.adopt`
  ///    turns that into `no_tofu_identity` and refuses, so null is already
  ///    fail-closed there.
  ///  * This gate treats null as "genuine first contact with the ACCOUNT, which
  ///    is irreducibly TOFU" and stays TRUSTING, so null on failure is
  ///    fail-OPEN: one transient storage error would silently restore the
  ///    vacuous gate for that send and let a served substitute key through.
  ///
  /// So: a genuine absence still returns null; a read error THROWS, out of
  /// `ensureSession`, where (lix) restores the rebuild intent and the send fails
  /// visibly. Same polarity (lvii) just ruled for the persisted rollback pin,
  /// and the same answer `_hasPinnedAccountIdentity` already gives for the
  /// analogous question ("uncertainty answers YES on purpose").
  Future<String?> peerAccountAnchorForGate(int peerId) async {
    if (!_initialized) {
      throw StateError(
        'account anchor requested for $peerId before initialization',
      );
    }
    final identity = await _identityStore.getAccountIdentity(peerId.toString());
    return identity == null ? null : base64Encode(identity.serialize());
  }

  /// The identity key already trusted for [peerId] at [deviceId], or null if
  /// that address has never been contacted.
  ///
  /// Unlike [peerTofuIdentityBase64] this takes the device explicitly, because
  /// device 1 is NOT a safe default: ids are never reused and a post-§6.2
  /// account has no device 1 at all, so a fixed slot is empty exactly for the
  /// accounts that most recently survived a takeover.
  Future<String?> peerIdentityAt(int peerId, int deviceId) async {
    if (!_initialized) return null;
    try {
      final identity = await _identityStore.getIdentity(
        SignalProtocolAddress(peerId.toString(), deviceId),
      );
      return identity == null ? null : base64Encode(identity.serialize());
    } catch (_) {
      return null;
    }
  }

  /// Test-only: pin [identityBase64] as [peerId]'s TOFU identity, exactly as
  /// a first inbound bundle would. Lets device-list cache tests anchor the
  /// I7 chain without running a full X3DH session build.
  @visibleForTesting
  Future<void> debugSavePeerIdentity(int peerId, String identityBase64) async {
    await _identityStore.saveIdentity(
      SignalProtocolAddress(peerId.toString(), _deviceId),
      IdentityKey.fromBytes(base64Decode(identityBase64), 0),
    );
  }

  /// Formats every displayed Signal identity consistently: lowercase hex,
  /// grouped in fours so a human can compare it over another channel.
  String _formatIdentityFingerprint(IdentityKey identity) {
    final hex = identity
        .serialize()
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    final groups = <String>[];
    for (var i = 0; i < hex.length; i += 4) {
      final end = (i + 4 > hex.length) ? hex.length : i + 4;
      groups.add(hex.substring(i, end));
    }
    return groups.join(' ');
  }

  /// Current identity public key (base64) — the epoch tag sent with one-time
  /// pre-key uploads so the server binds each OTP to this identity and never
  /// serves a stale key from a superseded epoch. Null before init.
  Future<String?> currentIdentityPublicKeyBase64() async {
    if (!_initialized) return null;
    try {
      final keyPair = await _identityStore.getIdentityKeyPair();
      return base64Encode(keyPair.getPublicKey().serialize());
    } catch (_) {
      return null;
    }
  }

  /// Whether [ciphertextStr] may come from one of this account's own devices
  /// ([ciphertextMatchesIdentity] against the account identity). False before
  /// init — nothing can be judged, so nothing is read.
  Future<bool> carriesOwnIdentity(String ciphertextStr) async {
    final own = await currentIdentityPublicKeyBase64();
    return own != null && ciphertextMatchesIdentity(ciphertextStr, own);
  }

  /// Whether decrypting [ciphertextStr] from [userId]'s [deviceId] would
  /// replace the session this device holds with it ([preKeyWouldReplace],
  /// decision 37): a PreKey message from a sibling, or from a friend's
  /// device on the box (item 5, E20c), is refused on that answer unless this
  /// device asked for the re-key or just started that session. Read under
  /// the per-address lock, so an in-flight build or decrypt lands first.
  /// False before init, and when the record cannot be read now: the decrypt
  /// that follows cannot read it either, and its failure policy decides.
  Future<bool> preKeyWouldReplaceSession(
    int userId,
    int deviceId,
    String ciphertextStr,
  ) async {
    if (!_initialized) return false;
    return _runSessionSerialized(userId, deviceId, () async {
      try {
        final record = await _cipherSessionStore.loadSession(
          SignalProtocolAddress(userId.toString(), deviceId),
        );
        return preKeyWouldReplace(record, ciphertextStr);
      } on Object {
        return false;
      }
    });
  }

  /// Whether [ciphertextStr] from [userId]'s [deviceId] is a PreKey message
  /// from a device that minted a new identity since this device's session
  /// with it was built ([preKeyFromNewIdentity], decision 88: a friend's
  /// device that lost its storage). Asked BEFORE the decrypt, which would
  /// move the session and erase the evidence. Read under the per-address
  /// lock, like [preKeyWouldReplaceSession]; false before init and when the
  /// record cannot be read now.
  Future<bool> preKeyFromNewIdentitySession(
    int userId,
    int deviceId,
    String ciphertextStr,
  ) async {
    if (!_initialized) return false;
    return _runSessionSerialized(userId, deviceId, () async {
      try {
        final record = await _cipherSessionStore.loadSession(
          SignalProtocolAddress(userId.toString(), deviceId),
        );
        return preKeyFromNewIdentity(record, ciphertextStr);
      } on Object {
        return false;
      }
    });
  }

  /// Loads every friend's pinned anchor into the synchronous mirror (E2E
  /// init). A failed read leaves the mirror without it (a caller then sees no
  /// anchor, which nothing in the box layer treats as a pin).
  Future<void> _loadAnchorMirror() async {
    if (!_initialized) return;
    try {
      await _identityStore.loadAccountAnchors();
    } on Object catch (e) {
      E2ePersistentDiag.record('ANCHOR_MIRROR_LOAD_FAILED', {
        'error': e.runtimeType.toString(),
      });
    }
  }

  /// [peerId]'s pinned account identity (base64), answered WITHOUT an await
  /// from the Signal store's trusted memo; null before init, and when none is
  /// pinned. Loaded for every friend at init; the movers set it before their
  /// storage write.
  String? accountAnchorSync(int peerId) =>
      _initialized ? _identityStore.accountAnchorSync(peerId.toString()) : null;

  /// The identity (base64) the session with [peerId]'s [deviceId] holds for
  /// the remote end, read under the per-address lock so it is not read
  /// between a decrypt's load and store. For a whisper this is the identity
  /// the message was authenticated under. Null before init, with no session,
  /// and when the record cannot be read now.
  Future<String?> sessionRemoteIdentity(
    int peerId, {
    int deviceId = _deviceId,
  }) async {
    if (!_initialized) return null;
    return _runSessionSerialized(
      peerId,
      deviceId,
      () => _remoteIdentityOf(peerId, deviceId),
    );
  }

  /// The remote identity of the session record; call it only inside
  /// [_runSessionSerialized].
  Future<String?> _remoteIdentityOf(int peerId, int deviceId) async {
    try {
      final record = await _cipherSessionStore.loadSession(
        SignalProtocolAddress(peerId.toString(), deviceId),
      );
      if (record.isFresh()) return null;
      final key = record.sessionState.getRemoteIdentityKey();
      return key == null ? null : base64Encode(key.serialize());
    } on Object {
      return null;
    }
  }

  /// Awaits [onBeforeAnchorMoves] with the anchor [peerId] is about to leave
  /// (the stored one, not the memo). True when there is nothing to stamp (no
  /// hook, or no anchor yet: a first pin is not a move) or the stamp landed.
  Future<bool> _stampBeforeAnchorMoves(int peerId) async {
    final hook = onBeforeAnchorMoves;
    if (hook == null) return true;
    try {
      final old = await _identityStore.getAccountIdentity(peerId.toString());
      if (old == null) return true;
      return await hook(peerId, base64Encode(old.serialize()));
    } on Object {
      return false;
    }
  }

  /// Who can have sealed friend [userId]'s frame [ciphertextStr] into our
  /// public request queue ([friendFrameIdentity] against the account anchor
  /// pinned for [userId]; item 5, E20c). Checked BEFORE Signal sees it: a
  /// PreKey decrypt under a stranger's key would replace the real session.
  Future<FriendFrameIdentity> friendFrameIdentityOf(
    int userId,
    String ciphertextStr,
  ) async => friendFrameIdentity(
    ciphertextStr,
    await peerTofuIdentityBase64(userId),
  );

  /// Current locally minted registrationId — the (lxiv) install proof sent
  /// with one-time pre-key uploads so the server can tell this install from a
  /// foreign one sharing the account identity. Null before init.
  Future<int?> currentRegistrationId() async {
    if (!_initialized) return null;
    try {
      return await _identityStore.getLocalRegistrationId();
    } catch (_) {
      return null;
    }
  }

  String _materialDeviceKey(int userId) => 'e2e_${userId}_material_device_v1';

  /// A3-SVC-B-1: present from the first write of an adopt until its ceremony
  /// settles; a start that finds it without a running ceremony discards the
  /// adopted material.
  String _linkUnsettledKey(int userId) => 'e2e_${userId}_link_unsettled_v1';

  /// Issue #208: the device id [userId]'s material on this install is
  /// stamped for, read WITHOUT the TOFU write of [confirmMaterialDeviceId] —
  /// null when nothing is stamped or storage cannot be read (never evidence
  /// of a previous life). Works before [initialize] has run for [userId].
  Future<int?> materialDeviceStamp(int userId) async {
    try {
      return await _readMaterialStamp(userId);
    } on Object catch (_) {
      return null;
    }
  }

  /// Issue #208: whether this install holds no identity for [userId] — a
  /// brand-new install, or one that lost its keys — read before
  /// [initialize]. False when storage cannot be read (never evidence).
  Future<bool> holdsNoIdentity(int userId) async {
    try {
      final p = 'e2e_${userId}_';
      return await _storage.read(key: '${p}identity_record_v1') == null &&
          await _storage.read(key: '${p}identity_key_pair') == null;
    } on Object catch (_) {
      return false;
    }
  }

  /// The stamped device id, or null when none is stored. Throws on a
  /// storage failure: each caller decides what an unreadable stamp means.
  Future<int?> _readMaterialStamp(int userId) async {
    final raw = await _storage.read(key: _materialDeviceKey(userId));
    return raw == null ? null : int.tryParse(raw);
  }

  /// (lxiv) clause 2 — which device id this install's Signal material was
  /// provisioned for. TOFU: absent → stamp [deviceId] and answer true; present
  /// → answer whether the stamp agrees. Every mint/adopt/rebind path CLEARS
  /// the stamp (an authorized re-homing of the material), so a contradiction
  /// can only mean material that survived a session-identity change it was
  /// never re-homed for — the revoked-device-signs-back-in shape, whose bundle
  /// re-upload would clobber the primary's published keys.
  Future<bool> confirmMaterialDeviceId(int deviceId) async {
    final userId = _userId;
    if (userId == null) return true;
    try {
      final stamped = await _readMaterialStamp(userId);
      if (stamped == null) {
        await _storage.write(
          key: _materialDeviceKey(userId),
          value: deviceId.toString(),
        );
        return true;
      }
      return stamped == deviceId;
    } on Object catch (_) {
      // A storage failure is not evidence of a foreign install; fail open so
      // a flaky read cannot take a healthy device out of E2E duty. The server
      // guard ((lxiv) clause 1) still refuses a genuinely foreign write.
      return true;
    }
  }

  /// Clears the (lxiv) material-device stamp — called by every authorized
  /// re-homing of this install's material (the §6.2 rebind adoption; the mint
  /// paths clear inline). The next server-confirmed device id re-stamps.
  Future<void> clearMaterialDeviceStamp() async {
    final userId = _userId;
    if (userId == null) return;
    try {
      await _storage.delete(key: _materialDeviceKey(userId));
    } catch (_) {}
  }

  static Map<String, dynamic> _preKeyToUploadFormat(PreKeyRecord pk) => {
    'keyId': pk.id,
    'publicKey': base64Encode(pk.getKeyPair().publicKey.serialize()),
  };

  /// Build the public key bundle from stored keys for re-upload on reconnect.
  /// Returns null if keys are not loaded yet.
  Future<Map<String, dynamic>?> getKeyBundleForReupload() async {
    if (!_initialized) return null;
    try {
      final keyPair = await _identityStore.getIdentityKeyPair();
      final registrationId = await _identityStore.getLocalRegistrationId();
      final signedPreKey = await _signedPreKeyStore.loadSignedPreKey(0);
      return {
        'registrationId': registrationId,
        'identityPublicKey': base64Encode(keyPair.getPublicKey().serialize()),
        'signedPreKeyId': signedPreKey.id,
        'signedPreKeyPublic': base64Encode(
          signedPreKey.getKeyPair().publicKey.serialize(),
        ),
        'signedPreKeySignature': base64Encode(signedPreKey.signature),
      };
    } catch (e) {
      debugPrint('[EncryptionService] getKeyBundleForReupload failed: $e');
      return null;
    }
  }

  /// A Signal decrypt consumes a one-shot ratchet key before the provider can
  /// parse and persist the envelope. Keep a bounded raw replay under the
  /// message id while still holding the cross-context session lock. Exact
  /// ciphertext matching makes retention safe across edits and closes both the
  /// multi-engine duplicate and post-decrypt app-termination windows.
  Future<void> _saveRawDecryptedContent(
    int messageId,
    String ciphertext,
    String plaintext,
  ) async {
    final userId = _userId;
    if (userId == null) return;
    try {
      await _sessionCrossContextLock(
        'fireplace-e2e-raw-replay-$userId',
        () async {
          final prefs = await _sharedPrefs;
          await _reloadPrefsForCrossContext(prefs);
          final key = _rawDecryptedContentKey(userId, messageId);
          final payload = jsonEncode({
            'ciphertext': ciphertext,
            'plaintext': plaintext,
          });
          var ok = await prefs.setString(key, payload);
          if (!ok) ok = await prefs.setString(key, payload);
          if (!ok) {
            E2ePersistentDiag.record('DECRYPT_RAW_PERSIST_FAILED', {
              'msgId': messageId,
            });
            return;
          }
          await _pruneRawDecryptedContent(prefs, userId);
        },
      );
    } catch (_) {
      E2ePersistentDiag.record('DECRYPT_RAW_PERSIST_FAILED', {
        'msgId': messageId,
      });
    }
  }

  Future<String?> _loadRawDecryptedContent(
    int messageId,
    String ciphertext,
  ) async {
    final userId = _userId;
    if (userId == null) return null;
    try {
      final prefs = await _sharedPrefs;
      await _reloadPrefsForCrossContext(prefs);
      final raw = prefs.getString(_rawDecryptedContentKey(userId, messageId));
      if (raw == null) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map || decoded['ciphertext'] != ciphertext) return null;
      return decoded['plaintext'] as String?;
    } catch (_) {
      return null;
    }
  }

  /// Reserved envelope keys stamped onto every persisted plaintext record.
  ///
  /// Stored in the CLEAR beside the payload, deliberately. Every sweep that
  /// has to SELECT records — purge one conversation, drop expired plaintext,
  /// age out old history — must do so without decrypting up to 2000 records,
  /// and with no conversation index there is nothing else to match on. What
  /// they reveal to someone already holding the device (which conversation,
  /// roughly when) is far less than the message text, which is the part that
  /// gets protected at rest.
  /// Spelled once, in [PlaintextRecordCodec]. These aliases exist so the sweeps
  /// below stay readable; a second literal copy here is exactly how the codec
  /// and the scans would drift apart and silently orphan records.
  static const String _metaConversationId =
      PlaintextRecordCodec.conversationIdKey;
  static const String _metaSavedAt = PlaintextRecordCodec.savedAtKey;
  static const String _metaCreatedAt = PlaintextRecordCodec.createdAtKey;
  static const String _metaExpiresAt = PlaintextRecordCodec.expiresAtKey;
  static const String _metaDisappearAfter =
      PlaintextRecordCodec.disappearAfterKey;
  static const String _metaWireId = PlaintextRecordCodec.wireIdKey;
  static const String _metaWireSender = PlaintextRecordCodec.wireSenderKey;

  /// Content values that are UI PLACEHOLDERS, never real message text.
  ///
  /// Mirrors the labels in `messaging_provider.dart` (and the placeholder set
  /// `MessageModel` filters on). Kept here because the guard in
  /// [saveDecryptedContent] is the last line of defence against a placeholder
  /// write destroying the only readable copy of a message, and that guard must
  /// not depend on the provider layer. `encryption_service_reload_race_test`
  /// pins these against `MessageModel` so the two cannot drift.
  @visibleForTesting
  static const Set<String> placeholderContents = <String>{
    '[encrypted]',
    '[Decryption failed]',
    '[Encryption not initialized]',
    '[Message no longer stored on this device]',
    // A row that predates this device's link (spec §12 amendment (viii)). It
    // must never overwrite real plaintext: a device that DID decrypt this
    // message keeps its copy even if a later payload arrives marked.
    '[Sent before this device was linked]',
  };

  /// Persist decrypted message content to survive app restart.
  ///
  /// Uses the content store (SQLCipher on Android, sealed localStorage on web)
  /// instead of flutter_secure_storage (IndexedDB) because localStorage writes
  /// are synchronous in JS — they survive browser tab close, unlike in-flight
  /// IndexedDB transactions which are aborted.
  ///
  /// The `_`-prefixed envelope fields are what let later sweeps FIND this
  /// record. Without them a message is purgeable only while its row happens to
  /// be loaded: a chat holds only the rows it has loaded while the store holds
  /// up to 2000 across sessions, so "clear chat history" on a freshly launched
  /// app would purge the visible rows and strand the rest — no expiry, no
  /// conversation index, nothing left to name them by, ever.
  ///
  /// [createdAt] and [disappearAfterSeconds] are still stamped for UI expiry
  /// display and forward compatibility, but they no longer feed the sweep:
  /// a read-mode disappearing message is stored with `expiresAt: null` at
  /// DECRYPT time and receives its real deadline later — when the message is
  /// first shown. Until a REAL stamp lands the record is
  /// NOT locally destroyable (see [_recordExpiryDeadlineMs]): the old
  /// never-read fallback destroyed five still-served records on 2026-08-02
  /// when the stamp event was lost. Unstamped residue is the retention bound's job.
  Future<void> saveDecryptedContent(
    int id,
    Map<String, dynamic> data, {
    int? conversationId,
    DateTime? createdAt,
    DateTime? expiresAt,
    int? disappearAfterSeconds,
    WireKey? wire,
  }) {
    // The guards below read the held record and the write lands one
    // or more awaits later (the Android store commits to its view only after
    // the seal + put), so two saves of one id used to each guard against a
    // record the other had not yet written. One chain per id, in call order;
    // a failure never poisons it ([_saveDecryptedContent] swallows its own).
    final userId = _userId;
    if (userId == null) return Future<void>.value();
    final chainKey = _decryptedContentKey(userId, id);
    final tail = _decryptedSaveTails[chainKey] ?? Future<void>.value();
    final run = tail.then(
      (_) => _saveDecryptedContent(
        userId,
        id,
        data,
        conversationId: conversationId,
        createdAt: createdAt,
        expiresAt: expiresAt,
        disappearAfterSeconds: disappearAfterSeconds,
        wire: wire,
      ),
    );
    _decryptedSaveTails[chainKey] = run;
    return run.whenComplete(() {
      if (identical(_decryptedSaveTails[chainKey], run)) {
        unawaited(_decryptedSaveTails.remove(chainKey));
      }
    });
  }

  /// In-flight [saveDecryptedContent] tail per record key (this engine only;
  /// another web tab is a separate heap and is not covered here).
  final Map<String, Future<void>> _decryptedSaveTails = {};

  Future<void> _saveDecryptedContent(
    int userId,
    int id,
    Map<String, dynamic> data, {
    int? conversationId,
    DateTime? createdAt,
    DateTime? expiresAt,
    int? disappearAfterSeconds,
    WireKey? wire,
  }) async {
    // Queued behind another save, this can run after a sign-out and sign-in:
    // the account it was called for is gone, so it writes nothing.
    if (_userId != userId) return;
    try {
      final prefs = await _sharedPrefs;
      final key = _decryptedContentKey(userId, id);
      Map<String, dynamic>? existing;
      // Authoritative: a cache miss here would let the narrower writes below
      // (above all the "[Decryption failed]" label) replace real plaintext.
      final existingRaw = _rawRecord(
        await _authoritativeSnapshot(),
        prefs,
        key,
      );
      if (existingRaw != null) {
        try {
          existing = jsonDecode(existingRaw) as Map<String, dynamic>;
        } catch (_) {}
      }

      // Never downgrade a keyed media entry to a keyless one. E2E media keys
      // (mediaKey/mediaIv) are persisted at first successful decrypt and are the
      // ONLY way to replay the message — re-decryption is impossible once the
      // Double Ratchet consumed the message key. A later keyless write (e.g. a
      // transient re-decrypt that throws DuplicateMessage and tries to store
      // "[Decryption failed]") must not destroy them.
      if (data['mediaKey'] == null && existing?['mediaKey'] != null) return;

      // Never let a PLACEHOLDER replace real plaintext. The failure path
      // persists "[Decryption failed]" so a terminal failure is not retried
      // forever, and it writes `content` alone. This record is the only copy —
      // the server's ciphertext can never be decrypted again once the ratchet
      // consumed its key — and hydration skips a record holding that label, so
      // the row is permanently unreadable afterwards. That turned ONE bad
      // decrypt (a transient failure, or a false cache miss on the read above)
      // into silent, irreversible loss of a message still sitting on disk.
      // Keeping the old plaintext costs at most a stale row; the alternative is
      // unrecoverable.
      final incomingContent = data['content'];
      final heldContent = existing?['content'];
      if (incomingContent is String &&
          placeholderContents.contains(incomingContent) &&
          heldContent is String &&
          heldContent.isNotEmpty &&
          !placeholderContents.contains(heldContent)) {
        return;
      }

      // Carry forward envelope metadata a later, narrower write does not supply
      // — the "[Decryption failed]" path writes `content` alone. Dropping
      // `_cid` here would make the record invisible to every conversation
      // purge from then on, which is the failure this metadata exists to stop.
      // `_savedAt` is preserved rather than refreshed so it means "age of the
      // record", not "last touched", and it is stamped from the LOCAL clock
      // because nothing destroys on it: the retention sweep compares it against
      // a CONFIRMED server clock and holds when there is none.
      final record = <String, dynamic>{
        ...data,
        // First write wins, like the wire stamp: an edit or a tick update
        // re-persists the row without them.
        for (final key in const [
          PlaintextRecordCodec.writtenHereKey,
          PlaintextRecordCodec.sealedForKey,
        ])
          if (existing?[key] != null) key: existing![key],
        if (conversationId != null)
          _metaConversationId: conversationId
        else if (existing?[_metaConversationId] != null)
          _metaConversationId: existing![_metaConversationId],
        _metaSavedAt:
            existing?[_metaSavedAt] ??
            DateTime.now().toUtc().millisecondsSinceEpoch,
        if (createdAt != null)
          _metaCreatedAt: createdAt.toUtc().millisecondsSinceEpoch
        else if (existing?[_metaCreatedAt] != null)
          _metaCreatedAt: existing![_metaCreatedAt],
        if (disappearAfterSeconds != null)
          _metaDisappearAfter: disappearAfterSeconds
        else if (existing?[_metaDisappearAfter] != null)
          _metaDisappearAfter: existing![_metaDisappearAfter],
        if (expiresAt != null)
          _metaExpiresAt: expiresAt.toUtc().millisecondsSinceEpoch
        else if (existing?[_metaExpiresAt] != null)
          _metaExpiresAt: existing![_metaExpiresAt],
        // The message's wire identity (PR2.1), written as ONE stamp: FIRST
        // WRITE WINS, unlike the stamps above. A row's wire identity never
        // legitimately changes, while a later write is exactly where a peer
        // could try to move it (an edit is a fresh envelope the peer
        // controls). An edit re-persists WITHOUT one, so carrying it forward
        // also keeps the record in the wire-claims view. Carried as a pair, so a
        // later write can never supply the sender of a `_wid` stamped without
        // one.
        if (existing?[_metaWireId] != null) ...{
          _metaWireId: existing![_metaWireId],
          _metaWireSender: ?existing[_metaWireSender],
        } else if (wire != null) ...{
          _metaWireId: wire.wireId,
          _metaWireSender: wire.senderId,
        },
      };
      final payload = jsonEncode(record);
      // A dropped write is how a decrypted message later re-decrypts, throws
      // DuplicateMessage (ratchet key consumed), and becomes a permanent
      // [Decryption failed] (the 2026-07-11 bob210 report — storage was
      // granted-persistent yet the plaintext was gone). setString returns
      // whether the backend commit succeeded (false on quota/exception); a
      // read-back would be vacuous because getString serves the plugin's
      // in-memory cache and matches even when the localStorage write dropped.
      // Retry once on failure, then surface a hard loss instead of swallowing it.
      var ok = false;
      try {
        ok = await prefs.setString(key, payload);
        if (!ok) ok = await prefs.setString(key, payload);
      } catch (_) {
        ok = false; // some backends throw (quota/exception) instead of false
      }
      if (!ok) {
        // Surface the hard loss even when the backend threw — otherwise the
        // outer catch swallows it and the message silently becomes a future
        // DuplicateMessage → permanent [Decryption failed].
        E2ePersistentDiag.record('DECRYPT_PERSIST_FAILED', {'msgId': id});
        return; // don't prune on a failed write
      }
      // Ledger AFTER the confirmed commit, never before: recording an id whose
      // plaintext did not land would refuse the one decrypt that still works.
      _noteDecrypted(id, data);
      final stamped = record[_metaWireId];
      final stampedBy = record[_metaWireSender];
      if (stamped is String && stampedBy is int) {
        final wire = (senderId: stampedBy, wireId: stamped);
        final claims = _wireClaims;
        if (claims != null && claims.userId == userId) {
          (claims.claims[wire] ??= <int>{}).add(id);
        }
        // The running scan's read may predate this write.
        final scan = _wireScan;
        if (scan != null && scan.userId == userId) {
          (scan.saved[wire] ??= <int>{}).add(id);
        }
      }
      await _pruneDecryptedContentCache(prefs, userId);
    } catch (_) {}
  }

  /// Retrieve persisted decrypted message content, or null if not found.
  /// On mobile, falls back to flutter_secure_storage for entries written by
  /// older versions ([_legacyDecryptedContentFallback]).
  Future<Map<String, dynamic>?> getDecryptedContent(int id) async {
    final userId = _userId;
    if (userId == null) return null;
    final key = _decryptedContentKey(userId, id);
    try {
      // Read the BACKING STORE, not the per-engine cache: a reload racing a
      // concurrent write drops the record from that cache while it survives
      // here, and a false miss re-decrypts a consumed ratchet key into a
      // permanent "[Decryption failed]".
      final prefs = await _sharedPrefs;
      final raw = _rawRecord(await _authoritativeSnapshot(), prefs, key);
      if (raw != null) return jsonDecode(raw) as Map<String, dynamic>;
      final oldRaw = await _legacyDecryptedContentFallback(key);
      if (oldRaw != null) return jsonDecode(oldRaw) as Map<String, dynamic>;
      return null;
    } catch (_) {
      return null;
    }
  }

  /// Tri-state existence probe for a stored record.
  ///
  /// `true` = on disk, `false` = DEFINITELY absent, `null` = could not
  /// determine. [getDecryptedContent] cannot answer this: it returns null for
  /// an unbound user, for any caught exception, AND for a real miss, so a
  /// transient storage failure is indistinguishable from loss. Anything that
  /// acts destructively on "the record is gone" must use this instead, and
  /// must treat `null` as "don't touch it".
  Future<bool?> recordExists(int id) async {
    final userId = _userId;
    if (userId == null) return null;
    final key = _decryptedContentKey(userId, id);
    try {
      final prefs = await _sharedPrefs;
      // Presence is decided on the RAW bytes, before any decode: a corrupt
      // record still means the plaintext was here, and reporting it absent
      // would retire a row whose bytes are sitting on disk.
      if (_rawRecord(await _authoritativeSnapshot(), prefs, key) != null) {
        return true;
      }
      if (await _legacyDecryptedContentFallback(key) != null) return true;
      return false;
    } catch (_) {
      return null;
    }
  }

  /// Legacy plaintext-cache fallback for entries written by older app versions.
  ///
  /// MOBILE ONLY, and provably so: [saveDecryptedContent] has only ever written
  /// through the raw [SharedPreferences] namespace, while [DualStorage.read]
  /// routes web reads to the `sig_`-prefixed async store. A
  /// `e2e_<uid>_decrypted_<id>` key therefore cannot exist there, so on web
  /// this lookup could only ever return null — at the cost of a full
  /// localStorage key enumeration per call (SharedPreferencesAsyncWeb filters
  /// its allowList only AFTER materialising every key). Rows with no persisted
  /// plaintext — terminal failures above all — miss on EVERY chat entry, so
  /// that was a recurring cost for a guaranteed null.
  Future<String?> _legacyDecryptedContentFallback(String key) async {
    if (kIsWeb) return null;
    return _storage.read(key: key);
  }

  /// Batched sibling of [getDecryptedContent]: resolves many message ids while
  /// paying the cross-engine coherence reload exactly ONCE.
  ///
  /// WHY THIS IS SAFE — read before "simplifying" it. The plaintext cache is
  /// itself a cross-engine coherence surface, NOT just a UI convenience: if
  /// another PWA engine persisted plaintext for a row and this engine's prefs
  /// snapshot is stale, we miss the cache, live-decrypt a ciphertext whose
  /// ratchet key the other engine already consumed, and land on
  /// DuplicateMessage -> "[Decryption failed]". That is exactly why
  /// [getDecryptedContent] reloads, and why deleting the reload is NOT the
  /// optimisation to make. Batching keeps the guarantee because:
  ///   * one reload at the head of the pass makes everything another engine
  ///     wrote BEFORE the pass visible to every row in it; and
  ///   * anything another engine writes DURING the pass is still caught by the
  ///     raw replay cache, which keeps its own reload
  ///     ([_loadRawDecryptedContent]) and is written before the peer-session
  ///     lock is released — bounded by [_rawDecryptedContentCacheLimit] (40)
  ///     records, i.e. the other engine would have to decrypt >40 messages
  ///     inside our pass to slip past both layers.
  /// A MISS IS NOT AN ANSWER. This reads the SharedPreferences namespace only,
  /// so callers must treat an absent id as "unknown" and fall through to
  /// [getDecryptedContent] (which also serves the mobile legacy store).
  /// Reading a miss as "no plaintext" would strand a row on "[encrypted]".
  /// Keeping the legacy store out of the batch is deliberate: on mobile that
  /// is a Keychain/Keystore hit per id, and a whole-pass prefetch would pay it
  /// for every row instead of only the rows that actually need it.
  Future<Map<int, Map<String, dynamic>>> getDecryptedContentMany(
    Iterable<int> ids,
  ) async {
    final userId = _userId;
    final result = <int, Map<String, dynamic>>{};
    if (userId == null) return result;
    final wanted = ids.toSet();
    if (wanted.isEmpty) return result;
    try {
      // ONE authoritative snapshot for the whole pass. This is the read the
      // history read depends on (`allLocalMessageRecords`): a record missing
      // here reads as "never decrypted", and re-decrypting an
      // already-decrypted message means DuplicateMessage and a permanent
      // "[Decryption failed]".
      final prefs = await _sharedPrefs;
      final snapshot = await _authoritativeSnapshot();
      for (final id in wanted) {
        final raw = _rawRecord(
          snapshot,
          prefs,
          _decryptedContentKey(userId, id),
        );
        if (raw == null) continue;
        try {
          result[id] = jsonDecode(raw) as Map<String, dynamic>;
        } catch (_) {
          // Corrupt record: leave the id absent so the caller falls through to
          // the authoritative single read.
        }
      }
    } catch (_) {
      return result;
    }
    return result;
  }

  /// Destroy EVERY persisted plaintext record for the signed-in account:
  /// message plaintext, the raw replay cache, the pending-send records
  /// holding outgoing plaintext, and box messages that did not go out
  /// (decision 104).
  ///
  /// IRREVERSIBLE, and far wider than [removeDecryptedContent] — this is the
  /// primitive behind the user-facing "delete all local history" action, so it
  /// destroys the only copy of every message this device still holds. Signal
  /// identity, sessions and pre-keys are NOT touched: wiping those would brick
  /// the account rather than clear it.
  ///
  /// Legacy pending-send records go too. An older build wrote them, and they
  /// hold outgoing plaintext, so a wipe that leaves the user's own messages
  /// readable is not a wipe.
  Future<LocalHistoryWipeResult> clearDecryptedContentCache() async {
    final userId = _userId;
    if (userId == null) {
      return const LocalHistoryWipeResult(removed: 0, failedKeys: <String>{});
    }
    var removed = 0;
    final failed = <String>{};

    // Ids whose plaintext this wipe destroyed, so they can be marked retired
    // below. Collected as we go, because after the sweep the keys are gone and
    // nothing else names them.
    final wiped = <int>{};

    // Gate every removal on its commit result. `remove` returns false when the
    // backend refuses the write, and a wipe that reports success while the
    // plaintext is still on disk is the precise defect this action exists to
    // end. A whole-prefix failure is recorded as `<prefix>*` — the keys are
    // unknown because the enumeration itself threw.
    Future<void> sweepPrefs(String prefix, {bool collectIds = false}) async {
      try {
        final prefs = await _sharedPrefs;
        await _reloadPrefsForCrossContext(prefs);
        final keys = prefs
            .getKeys()
            .where((key) => key.startsWith(prefix))
            .toList();
        for (final key in keys) {
          var ok = await prefs.remove(key);
          if (!ok) ok = await prefs.remove(key);
          if (ok) {
            removed++;
            if (collectIds) {
              final id = int.tryParse(key.substring(prefix.length));
              if (id != null) wiped.add(id);
            }
          } else {
            failed.add(key);
          }
        }
      } catch (_) {
        failed.add('$prefix*');
      }
    }

    final prefix = _decryptedContentPrefix(userId);
    await sweepPrefs(prefix, collectIds: true);
    await sweepPrefs(_rawDecryptedContentPrefix(userId), collectIds: true);
    await sweepPrefs(_pendingSendPrefix(userId));
    await sweepPrefs(_boxUnsentPrefix(userId));
    // Parked box actions: an edit parked for a message that never arrived
    // holds the edited words. Queued with the park's own writes, so a park in
    // flight cannot write the row back after the sweep.
    await _parkedWrite(userId, () => sweepPrefs(_parkedBoxActionKey(userId)));
    // Owed arrival confirmations name messages this wipe destroys.
    await _boxOwedWrite(userId, () => sweepPrefs(_boxOwedKey(userId)));
    // The permanent accepted-key-change lines are part of the chat history.
    await forgetKeyChangeLog();

    // Retire what we destroyed, BEFORE reporting success.
    //
    // Without this the rows the user just wiped stay in the decrypt path:
    // a copy that is delivered again finds no record, the re-decrypt hits
    // a ratchet key consumed at first decrypt, and it renders a
    // permanent "[Decryption failed]" — for any wiped message that comes
    // back, and indistinguishable from the 2026-07-29 incident. Retention and
    // LRU eviction already do this for exactly the same reason; a
    // user-initiated wipe is the one destroyer that did not, so it turned a
    // deliberate action into what looks like catastrophic corruption.
    //
    // Bounded by `_retiredCap` (5000) against a record store capped at 2000, so
    // a full wipe fits with room to spare.
    if (wiped.isNotEmpty) {
      await markRetired(wiped);
      // Ledger hygiene: these ids are deliberately gone. The retired set
      // already renders them, but a surviving ledger entry would re-read as
      // UNEXPECTED loss if the retired write ever regressed. One lock, one write.
      await forgetDecryptedMany(wiped);
    }

    // Legacy store, swept on EVERY platform — deliberately not gated on
    // `!kIsWeb` the way the per-id path is. That gate rests on web never having
    // READ a `_decryptedContentKey` from this store, which proves the app
    // cannot surface such residue; it does not prove no build ever wrote it.
    // Residue the app cannot read is still plaintext on disk, and destroying
    // it is this action's entire promise. One enumeration on a one-shot,
    // user-initiated wipe is worth closing the unknown.
    try {
      final all = await _storage.readAll();
      for (final key in all.keys.where((key) => key.startsWith(prefix))) {
        try {
          await _storage.delete(key: key);
          removed++;
        } catch (_) {
          failed.add(key);
        }
      }
    } catch (_) {
      failed.add('${prefix}legacy*');
    }

    // A clean wipe leaves zero records. A dirty one leaves an unknown number,
    // so drop the estimate and let the next write re-seed it from a real scan
    // rather than carrying a figure that would evict live messages early.
    _cachedContentEstimate = failed.isEmpty ? 0 : null;
    if (failed.isNotEmpty) {
      E2ePersistentDiag.record('LOCAL_HISTORY_WIPE_INCOMPLETE', {
        'removed': removed,
        'failed': failed.length,
      });
    }
    return LocalHistoryWipeResult(removed: removed, failedKeys: failed);
  }

  /// Permanently destroy the persisted plaintext for [ids].
  ///
  /// IRREVERSIBLE BY DESIGN — read this before calling it. The persisted
  /// record is the ONLY copy of the message: the server holds ciphertext whose
  /// Double Ratchet message key was consumed at first decrypt, so a purged
  /// message can never be recovered. Not from the server, not by re-decrypting
  /// — that lands on DuplicateMessage and a permanent "[Decryption failed]"
  /// (see [saveDecryptedContent]). Call this only when the message is provably
  /// gone for good: a delete-for-everyone, or an expiry gated on a
  /// server-confirmed clock. NEVER on the local clock alone — a device running
  /// fast would destroy messages that have not expired yet.
  ///
  /// Removes per id: the plaintext record, the raw replay record, and on
  /// mobile the legacy secure-store copy. Returns a [PlaintextPurgeResult] —
  /// callers MUST check [PlaintextPurgeResult.isComplete] before telling a
  /// user their messages are gone. A refused commit leaves plaintext on disk,
  /// and claiming a destruction that did not happen is the exact bug this
  /// whole change exists to remove.
  ///
  /// NOT a secure erase on its own, and deliberately does not pretend to be.
  /// localStorage is backed by LevelDB, whose write-ahead log keeps the old
  /// value until a compaction we do not control; overwriting a value before
  /// removing it only appends another record, so it is not attempted here.
  /// Unrecoverability comes from rotating the at-rest content key after a
  /// purge — residue is then ciphertext under a key that no longer exists.
  Future<PlaintextPurgeResult> removeDecryptedContent(
    Iterable<int> ids, {
    int? forUser,
  }) async {
    final userId = _userId;
    final wanted = ids.toSet();
    if (wanted.isEmpty) return const PlaintextPurgeResult.empty();
    if (userId == null || _staleAccount(forUser)) {
      return PlaintextPurgeResult(removed: 0, failedIds: wanted);
    }

    // A3-SVC-C-2: a save of one of these ids that is already queued or in
    // flight rewrites the WHOLE record when it finds none, so it must land
    // before the removal, never after it (a message the friend deleted for
    // everyone came back). The chain swallows its own failures.
    await Future.wait([
      for (final id in wanted)
        ?_decryptedSaveTails[_decryptedContentKey(userId, id)],
    ]);

    var removed = 0;
    final failed = <int>{};
    final done = <int>{};
    try {
      final prefs = await _sharedPrefs;
      await _reloadPrefsForCrossContext(prefs);
      for (final id in wanted) {
        // `remove` returns false when the backend refuses the commit (quota,
        // or the dropped-write case documented in [saveDecryptedContent]);
        // removing an absent key returns true. So presence decides whether it
        // COUNTS as a removal, and the commit decides whether it SUCCEEDED —
        // conflating the two is how an operation reports success having done
        // nothing. Retry once, mirroring the write path.
        final key = _decryptedContentKey(userId, id);
        final present = prefs.containsKey(key);
        var ok = await prefs.remove(key);
        if (!ok) ok = await prefs.remove(key);
        if (!ok) {
          failed.add(id);
          continue;
        }
        if (present) removed++;
        if (!await prefs.remove(_rawDecryptedContentKey(userId, id))) {
          failed.add(id);
          continue;
        }
        done.add(id);
      }
    } catch (_) {
      // A throw says nothing about the ids not yet visited — their plaintext is
      // still on disk. Ids already confirmed committed stay counted.
      failed.addAll(wanted.difference(done));
    }

    // Legacy secure store, mobile only — web never wrote a
    // `_decryptedContentKey` there ([_legacyDecryptedContentFallback]), so the
    // scan is skipped rather than paying a full key enumeration for an empty
    // set. Deletion is unconditional: probing first would cost a Keychain read
    // per id purely to avoid a no-op delete.
    if (!kIsWeb) {
      for (final id in wanted) {
        try {
          await _storage.delete(key: _decryptedContentKey(userId, id));
        } catch (_) {
          failed.add(id);
        }
      }
    }

    // Keep the LRU estimate honest. Left high, it evicts early — which on this
    // cache means destroying the only copy of a live message.
    final estimate = _cachedContentEstimate;
    if (estimate != null && removed > 0) {
      _cachedContentEstimate = estimate > removed ? estimate - removed : 0;
    }
    if (failed.isNotEmpty) {
      E2ePersistentDiag.record('PLAINTEXT_PURGE_INCOMPLETE', {
        'requested': wanted.length,
        'removed': removed,
        'failed': failed.length,
      });
    }
    return PlaintextPurgeResult(removed: removed, failedIds: failed);
  }

  // ── Scan-based purges ────────────────────────────────────────────────────

  /// How long a plaintext record survives after it was first stored.
  ///
  /// This is a RETENTION POLICY, not a cache size: the record is the only copy
  /// of the message, so past this window it is gone from the device for good.
  static const Duration retentionWindow = Duration(days: 30);

  String _retentionEpochKey(int userId) => 'e2e_${userId}_retention_epoch_v1';

  /// Ids of every persisted plaintext record belonging to [conversationIds].
  ///
  /// Scans the whole prefix instead of working from loaded rows, because the
  /// store outlives memory: a chat holds only the rows it has loaded while up
  /// to 2000 records persist across sessions. Purging only what is loaded
  /// would strand the
  /// rest permanently — cleared and unfriended messages have no expiry, so no
  /// later sweep would ever revisit them.
  ///
  /// Returns ids rather than destroying them so the caller routes destruction
  /// through the durable purge backlog; a purge that bypassed it would have no
  /// retry when the store refuses a write.
  ///
  /// Records written before `_cid` existed carry no conversation and cannot be
  /// matched here; they age out via [destroyableMessageIds] instead.
  Future<Set<int>> messageIdsForConversations(
    Iterable<int> conversationIds,
  ) async {
    final targets = conversationIds.toSet();
    if (targets.isEmpty) return <int>{};
    return _messageIdsMatching(
      (id, record) => targets.contains(record[_metaConversationId]),
      // The user asked for this history to be gone: missing an id that is on
      // disk would leave it readable.
      authoritative: true,
    );
  }

  /// Ids whose plaintext is past its expiry deadline, split from those past
  /// [retentionWindow] — the two have different consequences downstream.
  ///
  /// [serverNow] MUST come from a CONFIRMED server clock. Callers do not call
  /// this at all when they have none: both rules destroy the only copy of a
  /// message, and a device whose clock is wrong by years would otherwise wipe
  /// its entire store on first launch. [expiryGrace] covers the server's own
  /// per-minute cleanup lag.
  ///
  /// `retired` is returned separately because retention is the ONE rule that
  /// destroys plaintext of a message nobody asked to remove (no expiry, no
  /// delete): age alone decides — see [markRetired].
  Future<({Set<int> expired, Set<int> retired})> destroyableMessageIds({
    required DateTime serverNow,
    required Duration expiryGrace,
  }) async {
    final userId = _userId;
    if (userId == null) return (expired: <int>{}, retired: <int>{});

    final nowMs = serverNow.toUtc().millisecondsSinceEpoch;
    final graceMs = expiryGrace.inMilliseconds;
    final retentionMs = retentionWindow.inMilliseconds;
    final epochMs = await _retentionEpoch(userId, nowMs);

    final expired = <int>{};
    final retired = <int>{};
    await _messageIdsMatching((id, record) {
      final deadline = _recordExpiryDeadlineMs(record);
      if (deadline != null && nowMs > deadline + graceMs) {
        expired.add(id);
        return false;
      }

      // Retention. A record with no stamp predates this build, so it ages from
      // the epoch: existing history fades over the coming window instead of
      // evaporating the moment the user upgrades.
      final savedAtRaw = record[_metaSavedAt];
      final savedAt = savedAtRaw is int ? savedAtRaw : epochMs;
      // A stamp in the FUTURE means the clock was wrong when it was written.
      // Treat that record as brand new rather than ancient.
      if (savedAt > nowMs) return false;
      if (nowMs - savedAt > retentionMs) {
        retired.add(id);
      }
      return false;
    }, authoritative: false);
    return (expired: expired, retired: retired);
  }

  /// Every message id whose plaintext this device has persisted.
  ///
  /// The union of both id-keyed stores: a record left in only one of them is
  /// still readable, so both must be visible to whoever decides what dies.
  ///
  /// Unlike [messageIdsForConversations] and [destroyableMessageIds] this
  /// reads no metadata at all, so records written before the `_cid` /
  /// `_savedAt` stamps existed are visible too. Diagnostics only
  /// ([EncryptionProvider.diagStorageSets]).
  Future<Set<int>> storedMessageIds() async {
    final userId = _userId;
    if (userId == null) return <int>{};
    final prefixes = [
      _decryptedContentPrefix(userId),
      _rawDecryptedContentPrefix(userId),
    ];
    try {
      // DELIBERATELY the per-engine cache, not [_authoritativeSnapshot]: a
      // diagnostic count must not pay for the full authoritative enumeration.
      final prefs = await _sharedPrefs;
      await _reloadPrefsForCrossContext(prefs);
      final ids = <int>{};
      for (final key in prefs.getKeys()) {
        for (final prefix in prefixes) {
          if (!key.startsWith(prefix)) continue;
          final id = int.tryParse(key.substring(prefix.length));
          if (id != null) ids.add(id);
          break;
        }
      }
      return ids;
    } catch (_) {
      return <int>{};
    }
  }

  /// Whether a record OTHER than [id] already holds [wire] — the box path's
  /// dedup (metadata-privacy PR3.1 slice (b)): the same message may already
  /// be here, delivered over the old path or journaled twice. Any claim
  /// counts, ambiguous ones too: this asks "is it here", not "which row is
  /// it" ([wireHolder]). Null when the stores could not be enumerated.
  ///
  /// Served from a per-account cache: the first call scans every record (on
  /// web that unseals them), and [saveDecryptedContent] adds each new stamp.
  /// A deleted record's claim is kept, which can only drop a later copy of
  /// a message the user already deleted.
  Future<bool?> wireHeldByOther(WireKey wire, int id) async {
    final claims = await _cachedWireClaims();
    if (claims == null) return null;
    return claims[wire]?.any((other) => other != id) ?? false;
  }

  /// The ONE record holding [wire] — what a box reply's quote resolves to
  /// (metadata-privacy item 3, E18a) — from [wireHeldByOther]'s cache. Null
  /// when none or more than one does (a guess would
  /// show the wrong message as the quote) or the stores could not be
  /// enumerated. A deleted record's claim is kept, so the caller reads the
  /// record before trusting the id.
  Future<int?> wireHolder(WireKey wire) async {
    final ids = (await _cachedWireClaims())?[wire];
    return ids != null && ids.length == 1 ? ids.single : null;
  }

  /// The cache when it is built; else the ONE scan in flight, which every
  /// caller shares — a second scan finishing later would put back a view
  /// older than the stamps the first one's cache has gained since.
  Future<Map<WireKey, Set<int>>?> _cachedWireClaims() {
    final userId = _userId;
    if (userId == null) return Future.value();
    final cache = _wireClaims;
    if (cache != null && cache.userId == userId) {
      return Future.value(cache.claims);
    }
    final running = _wireScan;
    if (running != null && running.userId == userId) return running.claims;
    final scan = _wireScan = _WireClaimsScan(userId);
    return scan.claims = _installWireClaims(scan);
  }

  Future<Map<WireKey, Set<int>>?> _installWireClaims(
    _WireClaimsScan scan,
  ) async {
    final scanned = await _scanWireClaims();
    // A scan dropped by [forgetWireClaims] may predate the rows that call
    // was for: answer with it, never keep it.
    final kept = identical(_wireScan, scan);
    if (kept) _wireScan = null;
    if (scanned == null || _userId != scan.userId) return null;
    for (final MapEntry(key: wire, value: ids) in scan.saved.entries) {
      (scanned[wire] ??= <int>{}).addAll(ids);
    }
    if (kept) _wireClaims = (userId: scan.userId, claims: scanned);
    return scanned;
  }

  ({int userId, Map<WireKey, Set<int>> claims})? _wireClaims;
  _WireClaimsScan? _wireScan;

  /// Drops the wire-id cache behind [wireHeldByOther]/[wireHolder], and the
  /// scan building it: records were written past [saveDecryptedContent] (a
  /// history-file import), so the next lookup rescans the store.
  void forgetWireClaims() {
    _wireClaims = null;
    _wireScan = null;
  }

  /// Every box message stored for [conversationId] — LOCAL ids (decision
  /// 14), which no server history page will ever name — as id → record.
  ///
  /// Runs on every chat open, so it reads only the local-range records: the
  /// cost follows the box messages held, not the whole store. The key view
  /// is the cached one; a miss only defers a row to the next open.
  Future<Map<int, Map<String, dynamic>>> localMessageRecords(
    int conversationId,
  ) async => (await allLocalMessageRecords())
    ..removeWhere(
      (_, record) => record[_metaConversationId] != conversationId,
    );

  /// [localMessageRecords] of every chat at once, each record keeping its
  /// chat id under [PlaintextRecordCodec.conversationIdKey]: the chat
  /// list's last box message per chat, read once per connect.
  Future<Map<int, Map<String, dynamic>>> allLocalMessageRecords() async {
    final userId = _userId;
    if (userId == null) return {};
    final prefix = _decryptedContentPrefix(userId);
    final Set<int> ids;
    try {
      final prefs = await _sharedPrefs;
      ids = {
        for (final key in _recordKeys(null, prefs, prefix))
          if (int.tryParse(key.substring(prefix.length)) case final id?
              when id >= kFirstLocalMessageId)
            id,
      };
    } on Object catch (_) {
      return {};
    }
    if (ids.isEmpty) return {};
    return getDecryptedContentMany(ids);
  }

  /// Every `(sender, wire id)` stamp → the record ids holding it: the
  /// `_wid`/`_wsid` stamp of each `_decrypted_` record, keyed back to the id
  /// its key names. Both record stores, as [getDecryptedContent] reads them:
  /// the content store, then — mobile only — the legacy secure store for keys
  /// the content store does not hold, so a stale legacy copy never outvotes
  /// the live one. Keyed by SENDER as well as wire id: a peer sees the wire
  /// ids of our own sends in plaintext and can stamp one on a message of its
  /// own; scoped, that claim sits under the peer's name and can never shadow
  /// ours. A `_wid` stamped without its sender claims nothing, and a record
  /// that cannot be decoded claims nothing. Null means the stores could not
  /// be enumerated.
  Future<Map<WireKey, Set<int>>?> _scanWireClaims() async {
    final userId = _userId;
    if (userId == null) return null;
    final prefix = _decryptedContentPrefix(userId);
    final claims = <WireKey, Set<int>>{};
    void claim(String key, String? raw) {
      final id = int.tryParse(key.substring(prefix.length));
      if (id == null || raw == null) return;
      try {
        if (jsonDecode(raw) case {
          _metaWireId: final String wireId,
          _metaWireSender: final int senderId,
        }) {
          (claims[(senderId: senderId, wireId: wireId)] ??= <int>{}).add(id);
        }
      } on FormatException catch (_) {}
    }

    try {
      final prefs = await _sharedPrefs;
      final snapshot = await _authoritativeSnapshot();
      if (snapshot == null) await _reloadPrefsForCrossContext(prefs);
      final storeKeys = _recordKeys(snapshot, prefs, prefix).toSet();
      for (final key in storeKeys) {
        claim(key, _rawRecord(snapshot, prefs, key));
      }
      if (!kIsWeb) {
        final legacy = await _storage.readAll();
        for (final MapEntry(:key, :value) in legacy.entries) {
          if (key.startsWith(prefix) && !storeKeys.contains(key)) {
            claim(key, value);
          }
        }
      }
      // Any store failure — Keystore, SQLCipher, a web reload — means the
      // stores were not enumerated, which must not read as an empty index.
    } on Object catch (_) {
      return null;
    }
    return claims;
  }

  // ── Box delete tombstones (metadata-privacy item 4, E19c/E19g) ───────────
  //
  // A box message deleted for everyone may still reach this device later —
  // a copy delivered after the delete, from a device offline for up to the
  // box TTL. Its wire id is no longer held by any record, so the reader
  // would store and show it again. `(sender, wire id) -> ms` of every delete
  // this device applied, pruned past the box TTL and bounded like the
  // retired set. No backup carries it: it is machinery, not history.
  //
  // Two kinds share the row (honest ticks, 0.2.113): a POSITIVE stamp is a
  // delete-for-everyone (every stamp 0.2.112 wrote), a NEGATIVE one (`-ms`)
  // a peer's message this device alone destroyed — deleted for me, a
  // cleared chat, an ended friendship, its timer, the 30-day rule. NOT
  // written by "delete all local messages" nor by the record cap (a wipe
  // leaves no list of who wrote to us; the cap path stays cheap). A late
  // copy of either kind is dropped; only the second still owes its sender
  // the arrival confirmation ([BoxTombstone]); only the first is honoured
  // by a history import and a sibling's catch-up ([boxTombstoneSnapshot]).

  static const int _boxTombstoneCap = 5000;
  static const Duration _boxTombstoneLife = Duration(days: 30);

  String _boxTombstoneKey(int userId) => 'e2e_${userId}_boxdel_v1';

  static String _tombstoneOf(WireKey wire) => '${wire.senderId}:${wire.wireId}';

  /// How [wire] was destroyed on this device within the box TTL; null when
  /// it was not, or when it cannot tell (no account, unreadable row): the
  /// wire-id dedup still stands behind it for this app instance.
  Future<BoxTombstone?> boxTombstoneOf(WireKey wire) async {
    final userId = _userId;
    if (userId == null) return null;
    try {
      final prefs = await _sharedPrefs;
      final at = _readBoxTombstones(prefs, userId)[_tombstoneOf(wire)];
      if (at == null) return null;
      return at < 0 ? BoxTombstone.local : BoxTombstone.everyone;
    } on Object catch (_) {
      return null;
    }
  }

  /// Whether [wire] is tombstoned, of either kind ([boxTombstoneOf]).
  Future<bool> boxTombstoned(WireKey wire) async =>
      await boxTombstoneOf(wire) != null;

  /// The delete-for-everyone tombstones for many wires at the cost of ONE
  /// read of the row (a history-file import and a sibling's catch-up check
  /// every record), as a membership test. Only the POSITIVE stamps count:
  /// what the person alone destroyed here (deleted for me, a cleared chat,
  /// "delete all local messages") is theirs to bring back by a file, as on
  /// 0.2.112; such a stamp only drops a late box copy ([boxTombstoned]).
  /// Never tombstoned when it cannot tell.
  Future<bool Function(WireKey wire)> boxTombstoneSnapshot() async {
    final userId = _userId;
    if (userId == null) return (_) => false;
    try {
      final held = _readBoxTombstones(await _sharedPrefs, userId);
      return (wire) => (held[_tombstoneOf(wire)] ?? 0) > 0;
    } on Object catch (_) {
      return (_) => false;
    }
  }

  /// Records a delete-for-everyone of [wire]. Locked for the same reason the
  /// retired set is: one key, every same-origin PWA engine. What was parked
  /// for it (an edit holds words of the deleted message) goes with it.
  Future<void> addBoxTombstone(WireKey wire) async {
    final userId = _userId;
    if (userId == null) return;
    await _writeBoxTombstones(userId, [wire], local: false);
    await _dropParkedFor(userId, wire);
  }

  /// The messages whose records [ids] name are about to be destroyed HERE
  /// alone (deleted for me, a cleared chat, an ended friendship, a timer,
  /// the 30-day rule): every PEER box message among them is
  /// tombstoned as a local one, so a later copy of its wire id is dropped
  /// and still confirmed. One read of the claims and ONE write of the row
  /// however many ids (a whole chat cleared). A wire already deleted for
  /// everyone stays so. Call BEFORE the records go: the claim of a record
  /// removed before the first scan is not in the cache.
  Future<void> tombstoneDestroyed(Iterable<int> ids, {int? forUser}) async {
    final userId = _userId;
    if (userId == null || _staleAccount(forUser)) return;
    final wires = await _peerBoxWiresOf(userId, ids);
    if (wires.isEmpty || _userId != userId) return;
    await _writeBoxTombstones(userId, wires, local: true);
  }

  Future<void> _writeBoxTombstones(
    int userId,
    List<WireKey> wires, {
    required bool local,
  }) async {
    final now = clock.now().millisecondsSinceEpoch;
    final oldest = now - _boxTombstoneLife.inMilliseconds;
    await _sessionCrossContextLock('fireplace-e2e-boxdel-$userId', () async {
      try {
        final prefs = await _sharedPrefs;
        await _reloadPrefsForCrossContext(prefs);
        final kept = _readBoxTombstones(prefs, userId)
          ..removeWhere((_, at) => at.abs() < oldest);
        for (final wire in wires) {
          final key = _tombstoneOf(wire);
          // Deleted for everyone stays so: a local delete never weakens it.
          if (local && (kept[key] ?? 0) > 0) continue;
          kept[key] = local ? -now : now;
        }
        // Over the cap the local ones go first (a cleared chat must not
        // push out a delete-for-everyone), then the oldest.
        final newest = kept.entries.toList()
          ..sort((a, b) {
            if (a.value.isNegative != b.value.isNegative) {
              return a.value.isNegative ? 1 : -1;
            }
            return b.value.abs().compareTo(a.value.abs());
          });
        final written = await prefs.setString(
          _boxTombstoneKey(userId),
          jsonEncode({
            for (final e in newest.take(_boxTombstoneCap)) e.key: e.value,
          }),
        );
        // Both backends answer `false` to a refused write instead of
        // throwing; a lost tombstone lets a late copy show again.
        if (!written) {
          E2ePersistentDiag.record('BOX_TOMBSTONE_WRITE_FAILED', {
            'error': 'refused',
          });
        }
      } on Object catch (e) {
        E2ePersistentDiag.record('BOX_TOMBSTONE_WRITE_FAILED', {
          'error': e.runtimeType.toString(),
        });
      }
    });
  }

  /// The `(sender, wire id)` of every PEER box message among [ids], from
  /// the wire-id cache (which keeps a destroyed record's claim): what a
  /// local destruction of [ids] must tombstone. None when it cannot tell.
  Future<List<WireKey>> _peerBoxWiresOf(int userId, Iterable<int> ids) async {
    final local = {
      for (final id in ids)
        if (id >= kFirstLocalMessageId) id,
    };
    if (local.isEmpty) return const [];
    final claims = await _cachedWireClaims();
    if (claims == null) return const [];
    return [
      for (final MapEntry(key: wire, value: holders) in claims.entries)
        if (wire.senderId != userId && holders.any(local.contains)) wire,
    ];
  }

  Map<String, int> _readBoxTombstones(ContentKv prefs, int userId) {
    final raw = prefs.getString(_boxTombstoneKey(userId));
    if (raw == null) return {};
    // An unsealable web row is served as its raw `fps1:` envelope: empty,
    // so the next tombstone replaces it instead of failing on it forever.
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return {};
    }
    if (decoded is! Map<String, dynamic>) return {};
    return {
      for (final MapEntry(:key, :value) in decoded.entries)
        if (value is int) key: value,
    };
  }

  // ── Box seen marks (decision 73, E73a) ───────────────────────────────────
  //
  // No server counts a box message, so its unread badge is this device's
  // own, and it must survive a restart. Per chat: the send time (ms) of the
  // newest box message this device has SHOWN in it (the chat on screen, app
  // in the foreground). A peer box message sent later is unread. A chat with
  // no mark reads as seen up to `b`, when this device first kept marks for
  // the account: a first launch of this version, or of a restored install,
  // counts nothing it already held (an imported history file included).
  // `{"b": ms, "c": {"<chat>": ms}}`, device-local, carried by no backup.

  static const int _boxSeenCap = 5000;

  String _boxSeenKey(int userId) => 'e2e_${userId}_boxseen_v1';

  /// Every chat's seen mark, and the mark of a chat never shown here.
  /// The first read on this install for the account fixes that `base` at
  /// now. Null without an account, or when the row cannot be written.
  Future<BoxSeenMarks?> boxSeenMarks() async {
    final userId = _userId;
    if (userId == null) return null;
    BoxSeenMarks? marks;
    await _boxSeenWrite(userId, () async {
      final prefs = await _sharedPrefs;
      await _reloadPrefsForCrossContext(prefs);
      final held = _readBoxSeen(prefs, userId);
      final base = held.base;
      if (base != null) {
        marks = (base: base, chats: held.chats);
        return;
      }
      final fixed = (
        base: DateTime.now().millisecondsSinceEpoch,
        chats: held.chats,
      );
      await _writeBoxSeen(prefs, userId, fixed);
      marks = fixed;
    });
    return marks;
  }

  /// [conversationId] was shown here with its newest box message sent at
  /// [upTo]. A mark only moves forward: another tab may have shown it later.
  Future<void> markBoxChatSeen(int conversationId, DateTime upTo) async {
    final userId = _userId;
    if (userId == null) return;
    final at = upTo.millisecondsSinceEpoch;
    await _boxSeenWrite(userId, () async {
      final prefs = await _sharedPrefs;
      await _reloadPrefsForCrossContext(prefs);
      final held = _readBoxSeen(prefs, userId);
      final had = held.chats[conversationId];
      if (had != null && had >= at) return;
      await _writeBoxSeen(prefs, userId, (
        base: held.base ?? DateTime.now().millisecondsSinceEpoch,
        chats: {...held.chats, conversationId: at},
      ));
    });
  }

  /// The marks' writes, one after another, as [_parkedWrite]. A failure is
  /// recorded, never thrown: a lost mark costs a badge, never a message.
  Future<void> _boxSeenTail = Future<void>.value();

  Future<void> _boxSeenWrite(int userId, Future<void> Function() write) {
    final run = _boxSeenTail.then(
      (_) =>
          _sessionCrossContextLock('fireplace-e2e-boxseen-$userId', () async {
            try {
              await write();
            } on Object catch (e) {
              E2ePersistentDiag.record('BOX_SEEN_WRITE_FAILED', {
                'error': e.runtimeType.toString(),
              });
            }
          }),
    );
    _boxSeenTail = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  ({int? base, Map<int, int> chats}) _readBoxSeen(ContentKv prefs, int userId) {
    final raw = prefs.getString(_boxSeenKey(userId));
    if (raw == null) return (base: null, chats: const {});
    // As [_readBoxTombstones]: an unsealable row is empty, and replaceable.
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return (base: null, chats: const {});
    }
    if (decoded is! Map<String, dynamic>) return (base: null, chats: const {});
    final base = decoded['b'];
    final chats = decoded['c'];
    return (
      base: base is int ? base : null,
      chats: {
        if (chats is Map<String, dynamic>)
          for (final MapEntry(:key, :value) in chats.entries)
            if (int.tryParse(key) case final id? when value is int) id: value,
      },
    );
  }

  Future<void> _writeBoxSeen(
    ContentKv prefs,
    int userId,
    BoxSeenMarks marks,
  ) async {
    final newest = marks.chats.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final written = await prefs.setString(
      _boxSeenKey(userId),
      jsonEncode({
        'b': marks.base,
        'c': {for (final e in newest.take(_boxSeenCap)) '${e.key}': e.value},
      }),
    );
    // Refused writes answer `false`; the caller's tail records the failure.
    if (!written) throw StateError('box seen write refused');
  }

  // ── Arrival confirmations still owed (0.2.113, honest ticks R2) ─────────
  //
  // A peer's box message this device stored (or was handed again) owes its
  // sender one `rcpt d`. The debt outlives the app: it is sent after a
  // delay, and a frame no device of the peer took must be tried again.
  // `{"<peer>": {"<wire id>": since ms}}`, pruned past the box TTL and
  // bounded like the tombstones (newest kept). Beside them, under its own
  // cross-context lock AND an in-process queue, sealed on web (it names
  // peers), carried by no backup: machinery.

  static const int _boxOwedCap = 5000;

  String _boxOwedKey(int userId) => 'e2e_${userId}_boxowed_v1';

  /// What [userId] still owes: per peer, wire id -> since (ms), within the
  /// box TTL. Read after every write queued so far. Empty for another
  /// account than the one this service holds, or an unreadable row.
  Future<Map<int, Map<String, int>>> boxOwedDelivered(int userId) async {
    await _boxOwedTail;
    if (_userId != userId) return {};
    try {
      return _readBoxOwed(await _sharedPrefs, userId);
    } on Object catch (_) {
      return {};
    }
  }

  /// Entries owed but not yet written, per account: a received message
  /// does not rewrite the whole record (up to [_boxOwedCap] entries, sealed
  /// on web) by itself. The first one queues ONE write; whatever is added
  /// before that write runs (a drain stores many messages) goes with it.
  final Map<int, Map<int, Map<String, int>>> _boxOwedPending = {};
  final Map<int, Future<void>> _boxOwedBatch = {};

  /// [userId] owes [peer] a `rcpt d` for [wireId], since now. Readers
  /// ([boxOwedDelivered]) and later writes wait for the batch it joins.
  Future<void> oweBoxDelivered(int userId, int peer, String wireId) {
    ((_boxOwedPending[userId] ??= {})[peer] ??= {})[wireId] = clock
        .now()
        .millisecondsSinceEpoch;
    return _boxOwedBatch[userId] ??= _boxOwedWrite(userId, () async {
      unawaited(_boxOwedBatch.remove(userId));
      final batch = _boxOwedPending.remove(userId);
      if (batch == null || _userId != userId) return;
      final prefs = await _sharedPrefs;
      await _reloadPrefsForCrossContext(prefs);
      final owed = _readBoxOwed(prefs, userId);
      for (final MapEntry(key: peer, value: wires) in batch.entries) {
        (owed[peer] ??= {}).addAll(wires);
      }
      await _writeBoxOwed(prefs, userId, owed);
    });
  }

  /// A device of [peer] took the `rcpt` naming [wireIds]: owed no more.
  Future<void> dropBoxOwedDelivered(
    int userId,
    int peer,
    Iterable<String> wireIds,
  ) => _boxOwedWrite(userId, () async {
    if (_userId != userId) return;
    final prefs = await _sharedPrefs;
    await _reloadPrefsForCrossContext(prefs);
    final owed = _readBoxOwed(prefs, userId);
    final ofPeer = owed[peer];
    if (ofPeer == null) return;
    final before = ofPeer.length;
    wireIds.forEach(ofPeer.remove);
    if (ofPeer.length == before) return;
    await _writeBoxOwed(prefs, userId, owed);
  });

  /// [peer] is no longer a friend: what is owed to them goes, or a later
  /// friendship (perhaps under a new identity) would be sent it.
  Future<void> dropBoxOwedOfPeer(int userId, int peer) =>
      _boxOwedWrite(userId, () async {
        if (_userId != userId) return;
        final prefs = await _sharedPrefs;
        await _reloadPrefsForCrossContext(prefs);
        final owed = _readBoxOwed(prefs, userId);
        if (owed.remove(peer) == null) return;
        await _writeBoxOwed(prefs, userId, owed);
      });

  /// The record's writes, one after another, as [_parkedWrite]. A failure
  /// is recorded, never thrown: a lost entry costs a tick, never a message.
  Future<void> _boxOwedTail = Future<void>.value();

  Future<void> _boxOwedWrite(int userId, Future<void> Function() write) {
    final run = _boxOwedTail.then(
      (_) =>
          _sessionCrossContextLock('fireplace-e2e-boxowed-$userId', () async {
            try {
              await write();
            } on Object catch (e) {
              E2ePersistentDiag.record('BOX_OWED_WRITE_FAILED', {
                'error': e.runtimeType.toString(),
              });
            }
          }),
    );
    _boxOwedTail = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  Map<int, Map<String, int>> _readBoxOwed(ContentKv prefs, int userId) {
    final raw = prefs.getString(_boxOwedKey(userId));
    if (raw == null) return {};
    // As [_readBoxTombstones]: an unsealable row is empty, and replaceable.
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return {};
    }
    if (decoded is! Map<String, dynamic>) return {};
    final oldest =
        clock.now().millisecondsSinceEpoch - _boxTombstoneLife.inMilliseconds;
    final owed = <int, Map<String, int>>{};
    for (final MapEntry(:key, :value) in decoded.entries) {
      final peer = int.tryParse(key);
      if (peer == null || value is! Map<String, dynamic>) continue;
      final live = {
        for (final MapEntry(key: wire, value: since) in value.entries)
          if (since is int && since >= oldest) wire: since,
      };
      if (live.isNotEmpty) owed[peer] = live;
    }
    return owed;
  }

  Future<void> _writeBoxOwed(
    ContentKv prefs,
    int userId,
    Map<int, Map<String, int>> owed,
  ) async {
    final newest = [
      for (final MapEntry(key: peer, value: wires) in owed.entries)
        for (final MapEntry(key: wire, value: since) in wires.entries)
          (peer, wire, since),
    ]..sort((a, b) => b.$3.compareTo(a.$3));
    final kept = <String, Map<String, int>>{};
    for (final (peer, wire, since) in newest.take(_boxOwedCap)) {
      (kept['$peer'] ??= {})[wire] = since;
    }
    final key = _boxOwedKey(userId);
    final written = kept.isEmpty
        ? !prefs.containsKey(key) || await prefs.remove(key)
        : await prefs.setString(key, jsonEncode(kept));
    // Refused writes answer `false`; the caller's tail records the failure.
    if (!written) throw StateError('box owed write refused');
  }

  // ── Box actions parked until their target lands (item 4, E19k) ──────────
  //
  // A reaction, pin or edit of a box message often rides a different queue
  // than its target: our sibling's copy of our reaction on the self-queue,
  // the peer's message on the contact queue. Read first, it names nothing
  // held yet, so it waits here until the target is stored in that chat.
  // `{"<chat>|<s>:<w>": [action + "r": received ms]}`, pruned past the box
  // TTL and bounded like the tombstones (newest kept). Beside them, under
  // the cross-context lock AND an in-process queue ([_parkedWrite]), and
  // like them carried by no backup: machinery.

  static const int _parkedBoxActionCap = 5000;

  String _parkedBoxActionKey(int userId) => 'e2e_${userId}_boxact_v1';

  static String _parkedOf(int conversationId, WireKey wire) =>
      '$conversationId|${_tombstoneOf(wire)}';

  static const String _parkedReceivedKey = 'r';

  /// Parks [action] (a JSON-safe map) for [wire] in [conversationId],
  /// received at [receivedAt] — the box TTL counts from there.
  Future<void> parkBoxAction(
    int conversationId,
    WireKey wire,
    Map<String, Object?> action, {
    required DateTime receivedAt,
  }) async {
    final userId = _userId;
    if (userId == null) return;
    await _parkedWrite(userId, () async {
      try {
        final prefs = await _sharedPrefs;
        await _reloadPrefsForCrossContext(prefs);
        final parked = _readParkedBoxActions(prefs, userId);
        (parked[_parkedOf(conversationId, wire)] ??= []).add({
          ...action,
          _parkedReceivedKey: receivedAt.millisecondsSinceEpoch,
        });
        final all = [
          for (final MapEntry(:key, :value) in parked.entries)
            for (final a in value) (key, a),
        ]..sort((a, b) => _parkedAt(b.$2).compareTo(_parkedAt(a.$2)));
        final kept = <String, List<Map<String, dynamic>>>{};
        for (final (key, a) in all.take(_parkedBoxActionCap)) {
          (kept[key] ??= []).add(a);
        }
        if (!await prefs.setString(
          _parkedBoxActionKey(userId),
          jsonEncode(kept),
        )) {
          throw StateError('parked write refused');
        }
      } on Object catch (e) {
        E2ePersistentDiag.record('BOX_PARKED_WRITE_FAILED', {
          'error': e.runtimeType.toString(),
        });
      }
    });
  }

  /// The actions parked for [wire] in [conversationId] and still within
  /// the box TTL; empty when none or unreadable.
  Future<List<Map<String, dynamic>>> parkedBoxActions(
    int conversationId,
    WireKey wire,
  ) async {
    final userId = _userId;
    if (userId == null) return const [];
    try {
      final prefs = await _sharedPrefs;
      return _readParkedBoxActions(
            prefs,
            userId,
          )[_parkedOf(conversationId, wire)] ??
          const [];
    } on Object catch (_) {
      return const [];
    }
  }

  /// Drops what is parked for [wire] in [conversationId]: it was applied.
  Future<void> dropParkedBoxActions(int conversationId, WireKey wire) async {
    final userId = _userId;
    if (userId == null) return;
    await _parkedWrite(userId, () async {
      try {
        final prefs = await _sharedPrefs;
        await _reloadPrefsForCrossContext(prefs);
        final parked = _readParkedBoxActions(prefs, userId);
        if (parked.remove(_parkedOf(conversationId, wire)) == null) return;
        if (!await prefs.setString(
          _parkedBoxActionKey(userId),
          jsonEncode(parked),
        )) {
          throw StateError('parked write refused');
        }
      } on Object catch (e) {
        E2ePersistentDiag.record('BOX_PARKED_WRITE_FAILED', {
          'error': e.runtimeType.toString(),
        });
      }
    });
  }

  /// Drops what is parked for [wire] in EVERY chat: its message was deleted
  /// for everyone, so nothing is left to apply to, and an edit parked here
  /// still holds the words of that message.
  Future<void> _dropParkedFor(int userId, WireKey wire) =>
      _parkedWrite(userId, () async {
        try {
          final prefs = await _sharedPrefs;
          await _reloadPrefsForCrossContext(prefs);
          final parked = _readParkedBoxActions(prefs, userId);
          final suffix = '|${_tombstoneOf(wire)}';
          final before = parked.length;
          parked.removeWhere((key, _) => key.endsWith(suffix));
          if (parked.length == before) return;
          if (!await prefs.setString(
            _parkedBoxActionKey(userId),
            jsonEncode(parked),
          )) {
            throw StateError('parked write refused');
          }
        } on Object catch (e) {
          E2ePersistentDiag.record('BOX_PARKED_WRITE_FAILED', {
            'error': e.runtimeType.toString(),
          });
        }
      });

  /// The park's writes, one after another: the cross-context lock passes
  /// through off web, and the native store shows a write only once it
  /// committed, so two overlapping read-modify-writes lost one (the peer's
  /// and the self-queue's reads run side by side).
  Future<void> _parkedTail = Future<void>.value();

  Future<void> _parkedWrite(int userId, Future<void> Function() write) {
    final run = _parkedTail.then(
      (_) => _sessionCrossContextLock('fireplace-e2e-boxact-$userId', write),
    );
    _parkedTail = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  static int _parkedAt(Map<String, dynamic> action) =>
      action[_parkedReceivedKey] as int;

  /// Every parked action within the box TTL, by chat and target.
  Map<String, List<Map<String, dynamic>>> _readParkedBoxActions(
    ContentKv prefs,
    int userId,
  ) {
    final raw = prefs.getString(_parkedBoxActionKey(userId));
    if (raw == null) return {};
    // As [_readBoxTombstones]: an unsealable row is empty, and replaceable.
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return {};
    }
    if (decoded is! Map<String, dynamic>) return {};
    final oldest =
        DateTime.now().millisecondsSinceEpoch -
        _boxTombstoneLife.inMilliseconds;
    final parked = <String, List<Map<String, dynamic>>>{};
    for (final MapEntry(:key, :value) in decoded.entries) {
      if (value is! List) continue;
      final live = [
        for (final a in value)
          if (a is Map<String, dynamic> &&
              a[_parkedReceivedKey] is int &&
              _parkedAt(a) >= oldest)
            a,
      ];
      if (live.isNotEmpty) parked[key] = live;
    }
    return parked;
  }

  // ── Box messages that did not go out (decision 104) ─────────────────────
  //
  // A box send that failed or never got an answer keeps the message here so
  // it is still shown red with "Ponów" after leaving the chat or a restart;
  // nothing resends it until the user taps. ONE key per tempId
  // (`e2e_<uid>_boxunsent_v1_<tempId>`): it holds message words, so it is a
  // sealed family on web AND native (a removal is shredded), and it is NOT
  // a stored message — no reader of `_decrypted_` records (catch-up, the
  // history file, the unread seed) can see it. Each entry carries its chat
  // (`c`) and when its row was made (`at`, ms); one with a timer (`ttl`, s)
  // dies at `at + ttl` (E18), anything older than 30 days is pruned, and at
  // most [boxUnsentCap] are kept (newest). Writes go one after another
  // under the cross-context lock and an in-process queue, like the parked
  // actions. Swept by [clearBoxUnsent] at sign-out, by [clearAllKeys] and by
  // [clearDecryptedContentCache]; carried by no backup.

  @visibleForTesting
  static const int boxUnsentCap = 200;

  static const Duration _boxUnsentLife = Duration(days: 30);

  static String _boxUnsentPrefix(int userId) => 'e2e_${userId}_boxunsent_v1_';

  /// Keeps [entry] (JSON-safe, with int `c` and `at`) for [tempId] of
  /// [userId] — the account that made the send, never "whoever is signed
  /// in now": a send still running at sign-out must not land in the next
  /// account's family.
  Future<void> saveBoxUnsent(
    int userId,
    String tempId,
    Map<String, Object?> entry,
  ) async {
    await _boxUnsentWrite(userId, () async {
      try {
        final prefs = await _sharedPrefs;
        await _reloadPrefsForCrossContext(prefs);
        await prefs.setString(
          '${_boxUnsentPrefix(userId)}$tempId',
          jsonEncode(entry),
        );
        final read = _readBoxUnsent(prefs, userId);
        // A waiting entry is never counted by the cap (nor pruned by age):
        // it is a message the person was told will go out.
        final kept = read.live.entries
            .where((e) => !boxUnsentWaits(e.value))
            .toList()
          ..sort(
            (a, b) => _boxUnsentAt(b.value).compareTo(_boxUnsentAt(a.value)),
          );
        for (final key in [
          ...read.dead,
          for (final e in kept.skip(boxUnsentCap))
            '${_boxUnsentPrefix(userId)}${e.key}',
        ]) {
          await prefs.remove(key);
        }
      } on Object catch (e) {
        E2ePersistentDiag.record('BOX_UNSENT_WRITE_FAILED', {
          'error': e.runtimeType.toString(),
        });
      }
    });
  }

  /// [userId]'s entries for [conversationId], by tempId. Entries past their
  /// timer or 30 days old (any chat) are destroyed on the way.
  Future<Map<String, Map<String, dynamic>>> boxUnsent(
    int userId,
    int conversationId,
  ) async {
    var live = const <String, Map<String, dynamic>>{};
    await _boxUnsentWrite(userId, () async {
      try {
        final prefs = await _sharedPrefs;
        await _reloadPrefsForCrossContext(prefs);
        final read = _readBoxUnsent(prefs, userId);
        live = read.live;
        for (final key in read.dead) {
          await prefs.remove(key);
        }
      } on Object catch (_) {
        live = const {};
      }
    });
    return {
      for (final MapEntry(:key, :value) in live.entries)
        if (value['c'] == conversationId) key: value,
    };
  }

  /// The key marking an entry as WAITING to be sent (the friend write gate
  /// refused it): `q: 1`. Its place among the waiting ones is `qa` (ms) when
  /// it joined the end later than it was written (a Retry while the gate was
  /// closed), else its `at`.
  static const String boxUnsentWaitingKey = 'q';
  static const String boxUnsentQueuedAtKey = 'qa';

  /// Whether [entry] waits to be sent ([boxUnsentWaitingKey]).
  static bool boxUnsentWaits(Map<String, dynamic> entry) =>
      entry[boxUnsentWaitingKey] == 1;

  /// Every WAITING entry of [userId], any chat, by tempId. Entries past
  /// their own timer are destroyed on the way.
  Future<Map<String, Map<String, dynamic>>> boxUnsentWaiting(int userId) async {
    var live = const <String, Map<String, dynamic>>{};
    await _boxUnsentWrite(userId, () async {
      try {
        final prefs = await _sharedPrefs;
        await _reloadPrefsForCrossContext(prefs);
        final read = _readBoxUnsent(prefs, userId);
        live = read.live;
        for (final key in read.dead) {
          await prefs.remove(key);
        }
      } on Object catch (_) {
        live = const {};
      }
    });
    return {
      for (final MapEntry(:key, :value) in live.entries)
        if (boxUnsentWaits(value)) key: value,
    };
  }

  /// Marks [userId]'s entry for [tempId] as waiting (at [queuedAt] among the
  /// waiting ones when given) or as an ordinary one that did not go out.
  /// Nothing when the entry is gone: it was sent or deleted meanwhile.
  Future<void> setBoxUnsentWaiting(
    int userId,
    String tempId, {
    required bool waiting,
    int? queuedAt,
  }) async {
    await _boxUnsentWrite(userId, () async {
      try {
        final prefs = await _sharedPrefs;
        await _reloadPrefsForCrossContext(prefs);
        final key = '${_boxUnsentPrefix(userId)}$tempId';
        final raw = prefs.getString(key);
        if (raw == null) return;
        final decoded = jsonDecode(raw);
        if (decoded is! Map<String, dynamic>) return;
        // A waiting entry keeps its place (`qa`) unless it is given a new one.
        if (!waiting || queuedAt != null) {
          decoded.remove(boxUnsentQueuedAtKey);
        }
        if (waiting) {
          decoded[boxUnsentWaitingKey] = 1;
          if (queuedAt != null) decoded[boxUnsentQueuedAtKey] = queuedAt;
        } else {
          decoded.remove(boxUnsentWaitingKey);
        }
        await prefs.setString(key, jsonEncode(decoded));
      } on Object catch (e) {
        E2ePersistentDiag.record('BOX_UNSENT_WRITE_FAILED', {
          'error': e.runtimeType.toString(),
        });
      }
    });
  }

  /// Drops what [userId] keeps for [tempId]: it went out, or the user
  /// deleted it.
  Future<void> dropBoxUnsent(int userId, String tempId) async {
    await _boxUnsentWrite(userId, () async {
      try {
        final prefs = await _sharedPrefs;
        await prefs.remove('${_boxUnsentPrefix(userId)}$tempId');
      } on Object catch (e) {
        E2ePersistentDiag.record('BOX_UNSENT_WRITE_FAILED', {
          'error': e.runtimeType.toString(),
        });
      }
    });
  }

  /// Destroys every entry of [userId] (sign-out): a message nobody sent
  /// must not wait for the next account on this device.
  Future<void> clearBoxUnsent(int userId) => _boxUnsentWrite(userId, () async {
    try {
      final prefs = await _sharedPrefs;
      await _reloadPrefsForCrossContext(prefs);
      final prefix = _boxUnsentPrefix(userId);
      for (final key in prefs.getKeys().toList()) {
        if (key.startsWith(prefix)) await prefs.remove(key);
      }
    } on Object catch (e) {
      E2ePersistentDiag.record('BOX_UNSENT_WRITE_FAILED', {
        'error': e.runtimeType.toString(),
      });
    }
  });

  Future<void> _boxUnsentTail = Future<void>.value();

  Future<void> _boxUnsentWrite(int userId, Future<void> Function() write) {
    final run = _boxUnsentTail.then(
      (_) => _sessionCrossContextLock('fireplace-e2e-boxunsent-$userId', write),
    );
    _boxUnsentTail = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  static int _boxUnsentAt(Map<String, dynamic> entry) => entry['at'] as int;

  /// Every entry of [userId] by tempId: `live` — with a chat and a time,
  /// within 30 days and its own timer — and the keys of the `dead` ones. A
  /// row that cannot be read (a sealed value whose key is unavailable now)
  /// is neither: the key may come back.
  ({Map<String, Map<String, dynamic>> live, List<String> dead}) _readBoxUnsent(
    ContentKv prefs,
    int userId,
  ) {
    final prefix = _boxUnsentPrefix(userId);
    final now = DateTime.now().millisecondsSinceEpoch;
    final oldest = now - _boxUnsentLife.inMilliseconds;
    final live = <String, Map<String, dynamic>>{};
    final dead = <String>[];
    for (final key in prefs.getKeys()) {
      if (!key.startsWith(prefix)) continue;
      final raw = prefs.getString(key);
      if (raw == null) continue;
      final Object? decoded;
      try {
        decoded = jsonDecode(raw);
      } on FormatException {
        continue;
      }
      if (decoded case {'c': int _, 'at': final int at}) {
        final fields = decoded as Map<String, dynamic>;
        final ttl = fields['ttl'];
        // A waiting entry outlives the 30 days; its own timer still ends it.
        final aged = at < oldest && !boxUnsentWaits(fields);
        if (aged || (ttl is int && at + ttl * 1000 <= now)) {
          dead.add(key);
        } else {
          live[key.substring(prefix.length)] = decoded;
        }
      }
    }
    return (live: live, dead: dead);
  }

  // ── Retired ids ──────────────────────────────────────────────────────────
  //
  // Ids whose plaintext this device destroyed while the server may STILL serve
  // the row. Retention is the only rule with that property: expiry and delete
  // both follow the server removing the row, but a message retired at 30 days
  // keeps coming back as an '[encrypted]' row forever. Without this set the
  // client would miss the cache, live-decrypt, hit DuplicateMessage (the
  // ratchet key was consumed at first decrypt) and render the permanent
  // '[Decryption failed]' label — indistinguishable from real data loss, and
  // enough of them to drown the persistent diag in false alarms.
  //
  // Checked BEFORE any decrypt attempt so a retired row shows a deliberate
  // state instead of an error.

  static const int _retiredCap = 5000;

  String _retiredKey(int userId) => 'e2e_${userId}_retired_v1';

  Future<Set<int>> retiredMessageIds() async {
    final userId = _userId;
    if (userId == null) return <int>{};
    try {
      final prefs = await _sharedPrefs;
      await _reloadPrefsForCrossContext(prefs);
      return _readRetired(prefs, userId);
    } catch (_) {
      return <int>{};
    }
  }

  /// Record that [ids] were retired by retention. Locked for the same reason
  /// the purge backlog is: one key, every same-origin PWA engine.
  Future<void> markRetired(Iterable<int> ids, {int? forUser}) async {
    final userId = _userId;
    if (userId == null || _staleAccount(forUser)) return;
    final incoming = ids.toSet();
    if (incoming.isEmpty) return;
    await _sessionCrossContextLock('fireplace-e2e-retired-$userId', () async {
      try {
        final prefs = await _sharedPrefs;
        await _reloadPrefsForCrossContext(prefs);
        final merged = <int>{..._readRetired(prefs, userId), ...incoming};
        // Bounded, keeping the HIGHEST ids: message ids ascend with age, so
        // the ones dropped are the oldest and least likely to be scrolled back
        // to. A dropped id degrades that row to '[Decryption failed]' instead
        // of the deliberate label — bounded degradation beats an unbounded key
        // competing with the Signal session records for quota.
        final sorted = merged.toList()..sort();
        final kept = sorted.length > _retiredCap
            ? sorted.sublist(sorted.length - _retiredCap)
            : sorted;
        await prefs.setString(_retiredKey(userId), jsonEncode(kept));
      } catch (_) {}
    });
  }

  Set<int> _readRetired(ContentKv prefs, int userId) {
    try {
      final raw = prefs.getString(_retiredKey(userId));
      if (raw == null) return <int>{};
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <int>{};
      return decoded.whereType<int>().toSet();
    } catch (_) {
      return <int>{};
    }
  }

  // ---------------------------------------------------------------------------
  // Decrypt ledger — "ids whose plaintext I have successfully persisted at
  // least once".
  //
  // It no longer gates decryption (batch 2, ENC-12 / EC-17). Its readers are
  // `ContactStore._nextLocalId`, which must never hand out a local id that was
  // used before, and the hacker-mode diagnostics panel (`diagStorageSets`).
  // [markRetired] answers "I destroyed this deliberately"; the ledger answers
  // "did this id ever hold a record".
  //
  // Fail-safe in each direction that matters:
  //  * recorded ONLY after a CONFIRMED commit of real plaintext, so a failed
  //    write can never mark a message "already decrypted";
  //  * a load failure, a miss, or an evicted entry only means an id can look
  //    unused, which the retired set and the record scan still cover;
  //  * deliberate destruction drops the entries through
  //    [forgetDecryptedMany].
  //
  // Cap tracks the record store, it is not an independent guess: the store
  // holds `_decryptedContentCacheLimit` (2000) and anything evicted past that
  // already went through [markRetired], so the ledger only covers ids whose
  // records
  // still exist and might yet be lost. A little headroom over that is enough.
  static const int _ledgerCap = 3000;

  /// Deliberately OUTSIDE `_decryptedContentPrefix`, matching the `retired_v1`
  /// convention. A key inside that namespace is swept by every record scan:
  /// the LRU prune sorts by `int.tryParse(suffix) ?? 0`,
  /// so the ledger would sort as id 0 and be the FIRST thing evicted once the
  /// store passes its cap — deleting itself on exactly the heavy accounts it
  /// exists to protect — and a full local wipe would take it too.
  String _ledgerKey(int userId) => 'e2e_${userId}_ledger_v1';

  /// Buffered so a 50-row history pass costs ONE read-modify-write of the id
  /// list instead of fifty. Per-row storage work on web is what turned the
  /// plaintext reload into 65-77 ms for a single page; do not make this eager.
  final Set<int> _pendingLedgerIds = <int>{};

  /// Flush when a pass is large enough that losing the buffer would matter,
  /// so a long history pass cannot sit on an unbounded unpersisted set.
  static const int _ledgerFlushThreshold = 32;

  void _noteDecrypted(int id, Map<String, dynamic> data) {
    // The terminal-failure label goes through this same persist path. Recording
    // it would tell a later pass "already decrypted" about a row that never
    // was, and permanently refuse the real decrypt.
    final content = data['content'];
    if (content is String && placeholderContents.contains(content)) return;
    _pendingLedgerIds.add(id);
    if (_pendingLedgerIds.length >= _ledgerFlushThreshold) {
      flushDecryptedLedger().ignore();
    }
  }

  /// Persist buffered ledger ids. Called at decrypt-pass boundaries and safe to
  /// call at any time. A failed commit leaves the ids buffered for the next
  /// attempt rather than dropping them on the floor.
  Future<void> flushDecryptedLedger() async {
    final userId = _userId;
    if (userId == null || _pendingLedgerIds.isEmpty) return;
    final batch = Set<int>.from(_pendingLedgerIds);
    await _sessionCrossContextLock('fireplace-e2e-ledger-$userId', () async {
      try {
        final prefs = await _sharedPrefs;
        await _reloadPrefsForCrossContext(prefs);
        final merged = <int>{..._readLedger(prefs, userId), ...batch};
        // Highest ids kept, same reasoning as markRetired: ids ascend with age,
        // so a dropped entry is the oldest and its row is the least likely to
        // still be served. Dropping one only restores the old behaviour.
        final sorted = merged.toList()..sort();
        final kept = sorted.length > _ledgerCap
            ? sorted.sublist(sorted.length - _ledgerCap)
            : sorted;
        if (await prefs.setString(_ledgerKey(userId), jsonEncode(kept))) {
          _pendingLedgerIds.removeAll(batch);
        }
      } catch (_) {}
    });
  }

  /// One-time backfill for accounts that predate the ledger.
  ///
  /// Without it the ledger only ever covers messages decrypted AFTER it ships,
  /// so every conversation a user already has stays exactly as fragile as
  /// before — which is most of the value, missing. Every id that has a stored
  /// plaintext record is BY DEFINITION an id whose plaintext was persisted, so
  /// the existing store already IS the ledger's history; it just was not
  /// written down.
  ///
  /// Seeds ONLY from `_decryptedContentPrefix`, never [storedMessageIds].
  /// That helper unions the raw `_decrypt_raw_v1_` cache too, and [recordExists]
  /// cannot see that prefix — so an id living only there would seed as
  /// "decrypted before", probe as definitely-absent, and be permanently
  /// retired, even though `_loadRawDecryptedContent` could still serve it. The
  /// seed must stay a SUBSET of what [recordExists] can confirm.
  ///
  /// Reads the per-engine cache, which can under-enumerate. Safe direction: a
  /// missing entry restores the OLD behaviour (attempt the decrypt), it never
  /// invents a false "unavailable".
  Future<void> backfillLedgerFromStore() async {
    final userId = _userId;
    if (userId == null) return;
    try {
      final prefs = await _sharedPrefs;
      await _reloadPrefsForCrossContext(prefs);
      // Presence of the key is the "already seeded" marker, so this enumerates
      // once per account rather than on every launch.
      if (prefs.getString(_ledgerKey(userId)) != null) return;
      final prefix = _decryptedContentPrefix(userId);
      final seed = <int>[];
      // Enumerate the SAME source [recordExists] trusts. `getKeys()` serves the
      // plugin's in-memory cache, which still lists a key whose commit was
      // refused (quota) — seeding one of those would hand the gate an id it can
      // only ever probe as definitely-absent, and it would be retired
      // permanently. Fall back to the cache only where no authoritative read
      // exists, which is also where writes cannot be silently dropped.
      final snapshot = await _authoritativeSnapshot();
      final keys = snapshot?.keys ?? prefs.getKeys();
      for (final key in keys) {
        if (!key.startsWith(prefix)) continue;
        final id = int.tryParse(key.substring(prefix.length));
        if (id != null) seed.add(id);
      }
      seed.sort();
      final kept = seed.length > _ledgerCap
          ? seed.sublist(seed.length - _ledgerCap)
          : seed;
      // An EMPTY seed writes no marker, so the backfill is retried next launch.
      //
      // This runs exactly once per account, and it is the only run that ever
      // matters. If the authoritative snapshot came back empty or partial on
      // that single attempt — a transient storage hiccup — writing the marker
      // anyway would persist an empty ledger and disable the feature for that
      // account permanently, with no retry, no diagnostic, and no way to
      // notice: the brick this exists to prevent would stay armed while the
      // docs claim it is covered. An empty store costs a trivial re-scan
      // instead, and the first real decrypt writes the key anyway (which then
      // serves as the marker).
      if (kept.isEmpty) return;
      await prefs.setString(_ledgerKey(userId), jsonEncode(kept));
    } catch (_) {}
  }

  Future<Set<int>> decryptedLedgerIds() async {
    final userId = _userId;
    if (userId == null) return <int>{};
    try {
      final prefs = await _sharedPrefs;
      await _reloadPrefsForCrossContext(prefs);
      return <int>{..._readLedger(prefs, userId), ..._pendingLedgerIds};
    } catch (_) {
      return <int>{..._pendingLedgerIds};
    }
  }

  /// Drop every id in [ids] from the ledger, one lock and one write.
  ///
  /// For DELIBERATE destruction (expiry sweep, delete purges, the full wipe):
  /// a purged record whose ledger entry survives reads as UNEXPECTED loss in
  /// the diagnostics panel — an ordered deletion looking like a lost record
  /// (the 2026-08-02
  /// dump carried exactly this ambiguity). Reads authoritatively (getString
  /// serves the clobberable cache, the exact 2026-07-29 mechanism) and writes
  /// UNCONDITIONALLY: a write skipped on a short read is precisely when the
  /// entry survives.
  Future<void> forgetDecryptedMany(Iterable<int> ids, {int? forUser}) async {
    final userId = _userId;
    final drop = ids.toSet();
    if (userId == null || drop.isEmpty || _staleAccount(forUser)) return;
    await _sessionCrossContextLock('fireplace-e2e-ledger-$userId', () async {
      try {
        final prefs = await _sharedPrefs;
        await _reloadPrefsForCrossContext(prefs);
        // Inside the lock: a pre-lock removal races a flush that snapshotted
        // its batch earlier and writes the ids straight back in.
        _pendingLedgerIds.removeAll(drop);
        final current = await _readLedgerAuthoritative(prefs, userId);
        current.removeAll(drop);
        final sorted = current.toList()..sort();
        await prefs.setString(_ledgerKey(userId), jsonEncode(sorted));
      } catch (_) {}
    });
  }

  /// Ledger read that does not trust the per-engine cache. Used wherever a
  /// short read would cause destruction rather than merely lose protection.
  Future<Set<int>> _readLedgerAuthoritative(ContentKv prefs, int userId) async {
    try {
      final raw = _rawRecord(
        await _authoritativeSnapshot(),
        prefs,
        _ledgerKey(userId),
      );
      if (raw == null) return <int>{};
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <int>{};
      return decoded.whereType<int>().toSet();
    } catch (_) {
      return <int>{};
    }
  }

  /// True when the raw replay cache still holds plaintext for [id].
  ///
  /// [decrypt] consults that cache BEFORE the ratchet and returns its plaintext
  /// with zero ratchet work, so a row it covers is fully readable even when the
  /// `_decrypted_` record is gone. Anything about to act destructively on "the
  /// plaintext is lost" must ask this too, or it destroys readable data.
  /// `null` = could not determine.
  Future<bool?> rawReplayExists(int id) async {
    final userId = _userId;
    if (userId == null) return null;
    try {
      final prefs = await _sharedPrefs;
      final raw = _rawRecord(
        await _authoritativeSnapshot(),
        prefs,
        _rawDecryptedContentKey(userId, id),
      );
      return raw != null;
    } catch (_) {
      return null;
    }
  }

  Set<int> _readLedger(ContentKv prefs, int userId) {
    try {
      final raw = prefs.getString(_ledgerKey(userId));
      if (raw == null) return <int>{};
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <int>{};
      return decoded.whereType<int>().toSet();
    } catch (_) {
      return <int>{};
    }
  }

  /// Deadline that may AUTHORIZE DESTRUCTION for this record — nothing else.
  ///
  /// Only a REAL server-assigned stamp (`_metaExpiresAt`, written at save from
  /// the row) qualifies. The never-read
  /// fallback (`createdAt + kNeverReadRetentionSeconds`) is deliberately NOT
  /// computed here anymore: a record exists only because this device decrypted
  /// the message, which on this client happens in the active conversation —
  /// i.e. the message WAS read and the server's real deadline is
  /// `readAt + disappearAfterSeconds`, up to a full unread-window LATER than
  /// the fallback. The stamp travels on a single unacked socket event and can
  /// be lost (race with the persist, missed socket window), and on 2026-08-02
  /// the fallback destroyed five records the server was still serving —
  /// `LEDGER_RECORD_LOST` ×5 (the ledger's first real catch, back when it
  /// gated decryption; that gate is gone). An unstamped
  /// record now simply does not expire locally; the 30-day retention bound
  /// cleans the residue.
  /// Over-retention is recoverable, over-destruction is not.
  int? _recordExpiryDeadlineMs(Map<String, dynamic> record) {
    final expiresAt = record[_metaExpiresAt];
    if (expiresAt is int) return expiresAt;
    return null;
  }

  /// First moment this account ran a build that stamps `_savedAt`, in ms.
  ///
  /// One key rather than back-stamping every legacy record: a bulk rewrite of
  /// up to 2000 entries, each the only copy of a message, is exactly the
  /// operation that must not half-fail (see the dropped-write case in
  /// [saveDecryptedContent]). Same ageing behaviour, none of the exposure.
  Future<int> _retentionEpoch(int userId, int nowMs) async {
    try {
      final prefs = await _sharedPrefs;
      final key = _retentionEpochKey(userId);
      final existing = prefs.getInt(key);
      if (existing != null) return existing;
      await prefs.setInt(key, nowMs);
      return nowMs;
    } catch (_) {
      return nowMs;
    }
  }

  /// Message ids whose persisted record satisfies [test].
  ///
  /// [test] receives the id alongside the record so a caller can bucket ids by
  /// rule in one pass instead of scanning the store once per rule.
  ///
  /// [authoritative] picks WHICH VIEW is scanned, and the two callers want
  /// opposite directions — do not collapse them:
  ///  * true for a user-requested deletion ([messageIdsForConversations]). The
  ///    user asked for this plaintext to be gone, so missing an id that is on
  ///    disk leaves readable history behind. Under-enumerating is the failure.
  ///  * false for automatic destruction ([destroyableMessageIds]). Nobody asked
  ///    for it, the record is the only copy, and a reload-clobbered cache
  ///    under-enumerates, which SUPPRESSES destruction. Over-retention is
  ///    recoverable, over-destruction is not.
  Future<Set<int>> _messageIdsMatching(
    bool Function(int id, Map<String, dynamic> record) test, {
    required bool authoritative,
  }) async {
    final userId = _userId;
    if (userId == null) return <int>{};
    final prefix = _decryptedContentPrefix(userId);

    final Map<String, Object>? snapshot;
    final ContentKv prefs;
    final List<String> keys;
    try {
      prefs = await _sharedPrefs;
      snapshot = authoritative ? await _authoritativeSnapshot() : null;
      if (snapshot == null) await _reloadPrefsForCrossContext(prefs);
      keys = _recordKeys(snapshot, prefs, prefix).toList();
    } catch (_) {
      return <int>{};
    }

    final matched = <int>{};
    var skipped = 0;
    for (final key in keys) {
      final id = int.tryParse(key.substring(prefix.length));
      if (id == null) continue;
      // Same view the keys came from. Reading content off the cache while
      // enumerating from the store would drop a key that is on disk, and the
      // authoritative caller is the one that must not miss.
      final raw = _rawRecord(snapshot, prefs, key);
      if (raw == null) continue;

      Map<String, dynamic>? record;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) record = decoded;
      } catch (_) {
        // Unreadable record. A decode failure says nothing about what it
        // holds, so nothing is ever destroyed on that basis.
      }
      if (record == null && authoritative) {
        // Erasure completeness (design doc §3.1): a sealed-store envelope is
        // undecodable in a session that cannot unseal it (prefs fallback,
        // rollback, unsealable row, proven key loss), but its conversation id
        // is cleartext in the framing precisely so a USER-REQUESTED deletion
        // still selects it — destroying a row the user asked to destroy is
        // correct even when it cannot be read. Authoritative scans only: a
        // synthetic record has no `_savedAt`, and letting it default to the
        // retention epoch would re-arm epoch-based destruction of rows a
        // fallback session merely cannot read.
        final envelope = SealedWebEnvelope.tryParse(raw);
        if (envelope != null) {
          record = <String, dynamic>{
            if (envelope.cid != null) _metaConversationId: envelope.cid,
          };
        }
      }
      if (record == null) {
        skipped++;
        continue;
      }

      // Deliberately OUTSIDE any catch. A predicate that throws is a bug, and
      // swallowing it here would turn every sweep into a silent no-op that
      // looks exactly like "nothing to purge" — the one failure this feature
      // cannot afford to have quietly.
      if (test(id, record)) matched.add(id);
    }

    if (skipped > 0) {
      final payload = {'scanned': keys.length, 'skipped': skipped};
      // Durable-channel hygiene (design doc §3.5): on an authoritative scan a
      // skip means a user-requested erasure met a value even the envelope
      // parser could not classify — evidence, always durable. On automatic
      // scans a fallback session sweeping over sealed envelopes would emit
      // this once per sweep, and the cap-80 durable log must not let routine
      // noise evict destruction evidence: first occurrence durable, repeats
      // to the ring.
      if (authoritative || !_scanSkippedDiagRecorded) {
        if (!authoritative) _scanSkippedDiagRecorded = true;
        E2ePersistentDiag.record('PLAINTEXT_SCAN_SKIPPED', payload);
      } else {
        E2eDiagLog.add('PLAINTEXT_SCAN_SKIPPED', payload);
      }
    }
    return matched;
  }

  /// Destroy the pending-send record for [ciphertext], if any.
  ///
  /// The sender's own outgoing plaintext is keyed by ciphertext, not by message
  /// id, so an id-only purge leaves it on disk until its TTL expires. The
  /// deleted row carries the ciphertext, so the caller can close that gap.
  ///
  /// Returns whether the record is confirmed gone. Idempotent — removing an
  /// absent key succeeds. A false here means the OUTGOING plaintext is still
  /// readable, so it must reach the caller's result rather than being
  /// swallowed; that is the whole reason this is not `Future<void>`.
  Future<bool> removePendingSendRecord(
    String ciphertext, {
    int? forUser,
  }) async {
    final userId = _userId;
    if (userId == null || _staleAccount(forUser)) return false;
    try {
      final prefs = await _sharedPrefs;
      final key = _pendingSendRecordKey(userId, ciphertext);
      var ok = await prefs.remove(key);
      if (!ok) ok = await prefs.remove(key);
      return ok;
    } catch (_) {
      return false;
    }
  }

  // ── Durable purge backlog ────────────────────────────────────────────────
  //
  // A delete purge is fire-and-forget from a synchronous socket handler: the
  // tab can close or the PWA reload mid-write, and a refused commit is
  // reported but not retried. Nothing would ever revisit that residue — the
  // message is gone from `_messages`, gone from the server, and invisible to
  // the expiry sweep, because a plain deleted message has no `expiresAt`. So
  // the obligation is written down BEFORE the purge runs and cleared only on a
  // confirmed-complete result, which makes purging at-least-once across
  // crashes instead of best-effort within one frame.

  static const int _purgeBacklogCap = 2000;

  String _purgeBacklogKey(int userId) => 'e2e_${userId}_purge_pending_v1';

  String _purgeBacklogLockName(int userId) =>
      'fireplace-e2e-purge-backlog-$userId';

  /// Record that [ids] and [ciphertexts] are owed a purge.
  ///
  /// Read-modify-write on ONE key shared by every same-origin PWA engine, so
  /// it runs under the cross-context lock for the same reason the pre-key
  /// counter does: without it, tab B holding a pre-write snapshot can call
  /// [resolvePurged] and write back a set missing tab A's entry. The
  /// obligation would vanish with both operations reporting success, and the
  /// residue this backlog exists to catch would never be revisited.
  /// Returns whether the obligation is durably recorded. A false answer means
  /// the purge is about to run with NO retry behind it — a refused write (the
  /// realistic localStorage case is quota exhaustion) cannot be remembered, so
  /// the most this can do is stop being silent about it. The caller
  /// distinguishes "purge failed and will be retried" from "purge failed and is
  /// now lost", which are very different things for a feature whose whole
  /// promise is that plaintext eventually dies.
  Future<bool> enqueuePurge(
    Iterable<int> ids,
    Iterable<String> ciphertexts, {
    int? forUser,
  }) async {
    final userId = _userId;
    if (userId == null || _staleAccount(forUser)) return false;
    final newIds = ids.toSet();
    final newCiphertexts = ciphertexts.toSet();
    if (newIds.isEmpty && newCiphertexts.isEmpty) return true;
    var recorded = false;
    await _sessionCrossContextLock(_purgeBacklogLockName(userId), () async {
      try {
        final prefs = await _sharedPrefs;
        await _reloadPrefsForCrossContext(prefs);
        final backlog = _readPurgeBacklog(prefs, userId);
        // Insertion-ordered, so trimming from the front drops the entries that
        // have already been retried longest. Bounded because a persistently
        // failing store must not grow this to the localStorage quota and take
        // the Signal session records down with it.
        final mergedIds = <int>{...backlog.ids, ...newIds};
        final mergedCiphertexts = <String>{
          ...backlog.ciphertexts,
          ...newCiphertexts,
        };
        final keptIds = mergedIds.length > _purgeBacklogCap
            ? mergedIds.skip(mergedIds.length - _purgeBacklogCap).toSet()
            : mergedIds;
        final keptCiphertexts = mergedCiphertexts.length > _purgeBacklogCap
            ? mergedCiphertexts
                  .skip(mergedCiphertexts.length - _purgeBacklogCap)
                  .toSet()
            : mergedCiphertexts;
        if (keptIds.length != mergedIds.length ||
            keptCiphertexts.length != mergedCiphertexts.length) {
          E2ePersistentDiag.record('PURGE_BACKLOG_OVERFLOW', {
            'ids': mergedIds.length,
            'ciphertexts': mergedCiphertexts.length,
          });
        }
        recorded = await prefs.setString(
          _purgeBacklogKey(userId),
          jsonEncode({
            'ids': keptIds.toList(),
            'cts': keptCiphertexts.toList(),
          }),
        );
      } catch (_) {
        recorded = false;
      }
      if (!recorded) {
        E2ePersistentDiag.record('PURGE_BACKLOG_WRITE_FAILED', {
          'ids': newIds.length,
          'ciphertexts': newCiphertexts.length,
        });
      }
    });
    return recorded;
  }

  /// Everything still owed a purge. Drained at startup and after `socketReady`.
  Future<({Set<int> ids, Set<String> ciphertexts})> purgeBacklog({
    int? forUser,
  }) async {
    final userId = _userId;
    if (userId == null || _staleAccount(forUser)) {
      return (ids: <int>{}, ciphertexts: <String>{});
    }
    try {
      final prefs = await _sharedPrefs;
      await _reloadPrefsForCrossContext(prefs);
      return _readPurgeBacklog(prefs, userId);
    } catch (_) {
      return (ids: <int>{}, ciphertexts: <String>{});
    }
  }

  String _purgeAmnestyKey(int userId) => 'e2e_${userId}_purge_amnesty_v1';

  /// One-time upgrade amnesty: drop backlog obligations that only the OLD
  /// expiry rule could have created.
  ///
  /// Builds ≤ 0.1.3 let the never-read fallback condemn UNSTAMPED records, and
  /// `enqueuePurge` writes the obligation durably BEFORE the purge runs. An
  /// obligation whose disk removal was then refused survives the upgrade, and
  /// `drainPurgeBacklog` replays it with no re-validation — destroying a
  /// still-served record the fixed sweep now refuses to touch (review finding,
  /// 2026-08-03). Amnesty is exactly the ambiguous class: an id whose record
  /// STILL EXISTS and carries NO real stamp. A legitimate delete-flow
  /// obligation caught by this filter degrades to over-retention only: the
  /// 30-day retention bound covers it. Ciphertext obligations are
  /// untouched — the expiry sweep never enqueued any. Runs once per account.
  Future<void> amnestyUnstampedPurgeObligations() async {
    final userId = _userId;
    if (userId == null) return;
    await _sessionCrossContextLock(_purgeBacklogLockName(userId), () async {
      try {
        final prefs = await _sharedPrefs;
        await _reloadPrefsForCrossContext(prefs);
        if (prefs.getString(_purgeAmnestyKey(userId)) != null) return;
        final backlog = _readPurgeBacklog(prefs, userId);
        final kept = <int>{};
        final snapshot = await _authoritativeSnapshot();
        for (final id in backlog.ids) {
          final raw = _rawRecord(
            snapshot,
            prefs,
            _decryptedContentKey(userId, id),
          );
          if (raw == null) {
            // Record already gone: replay is a harmless no-op that cleans
            // the backlog. Keep it.
            kept.add(id);
            continue;
          }
          try {
            final decoded = jsonDecode(raw);
            final stamped =
                decoded is Map<String, dynamic> &&
                decoded[_metaExpiresAt] is int;
            // A REAL stamp means the new sweep would (re-)condemn it anyway.
            if (stamped) kept.add(id);
          } catch (_) {
            // Unreadable record: refuse destruction, drop the obligation.
          }
        }
        final dropped = backlog.ids.length - kept.length;
        if (dropped > 0) {
          await prefs.setString(
            _purgeBacklogKey(userId),
            jsonEncode({
              'ids': kept.toList(),
              'cts': backlog.ciphertexts.toList(),
            }),
          );
          E2ePersistentDiag.record('PURGE_AMNESTY', {'dropped': dropped});
        }
        // Marker AFTER the rewrite: an interrupted amnesty retries next run.
        await prefs.setString(
          _purgeAmnestyKey(userId),
          DateTime.now().toUtc().toIso8601String(),
        );
      } catch (_) {}
    });
  }

  /// Drop [ids] and [ciphertexts] from the backlog after a CONFIRMED-complete
  /// purge. Never call this on a partial result: a surviving entry is the only
  /// thing that will bring the failure back for another attempt.
  Future<void> resolvePurged(
    Iterable<int> ids,
    Iterable<String> ciphertexts, {
    int? forUser,
  }) async {
    final userId = _userId;
    if (userId == null || _staleAccount(forUser)) return;
    await _sessionCrossContextLock(_purgeBacklogLockName(userId), () async {
      try {
        final prefs = await _sharedPrefs;
        await _reloadPrefsForCrossContext(prefs);
        final backlog = _readPurgeBacklog(prefs, userId);
        final remainingIds = backlog.ids.difference(ids.toSet());
        final remainingCiphertexts = backlog.ciphertexts.difference(
          ciphertexts.toSet(),
        );
        if (remainingIds.isEmpty && remainingCiphertexts.isEmpty) {
          await prefs.remove(_purgeBacklogKey(userId));
          return;
        }
        await prefs.setString(
          _purgeBacklogKey(userId),
          jsonEncode({
            'ids': remainingIds.toList(),
            'cts': remainingCiphertexts.toList(),
          }),
        );
      } catch (_) {}
    });
  }

  ({Set<int> ids, Set<String> ciphertexts}) _readPurgeBacklog(
    ContentKv prefs,
    int userId,
  ) {
    try {
      final raw = prefs.getString(_purgeBacklogKey(userId));
      if (raw == null) return (ids: <int>{}, ciphertexts: <String>{});
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return (ids: <int>{}, ciphertexts: <String>{});
      return (
        ids: (decoded['ids'] as List?)?.whereType<int>().toSet() ?? <int>{},
        ciphertexts:
            (decoded['cts'] as List?)?.whereType<String>().toSet() ??
            <String>{},
      );
    } catch (_) {
      return (ids: <int>{}, ciphertexts: <String>{});
    }
  }

  // ── Legacy pending-send records (lost `messageSent` ack) ─────────────────
  //
  // An old-path send used to record its emitted ciphertext + plaintext here
  // (`e2e_<uid>_pendsend_v1_<ct|token>`, one key per record) so a lost ack
  // could be reconciled. Nothing writes or reads them any more; records an
  // older build left hold outgoing plaintext, so they are TTL-pruned
  // ([prunePendingSendRecords]) and wiped by clearAllKeys,
  // clearDecryptedContentCache and a ciphertext purge obligation.

  static const Duration _pendingSendTtl = Duration(hours: 72);

  String _pendingSendPrefix(int userId) => 'e2e_${userId}_pendsend_v1_';

  String _pendingSendRecordKey(int userId, String ciphertext) =>
      '${_pendingSendPrefix(userId)}$ciphertext';

  /// Remove every legacy pending-send record older than the 72 h TTL (or with
  /// no readable stamp). Concurrent sweeps may double-remove a key — harmless
  /// (remove is idempotent). Silent on failure; the next drain retries.
  Future<void> prunePendingSendRecords() async {
    final userId = _userId;
    if (userId == null) return;
    try {
      final prefs = await _sharedPrefs;
      final prefix = _pendingSendPrefix(userId);
      final cutoff =
          DateTime.now().millisecondsSinceEpoch -
          _pendingSendTtl.inMilliseconds;
      for (final key
          in prefs.getKeys().where((k) => k.startsWith(prefix)).toList()) {
        int? at;
        try {
          final entry = jsonDecode(prefs.getString(key) ?? '');
          final v = entry is Map ? entry['at'] : null;
          if (v is int) at = v;
        } catch (_) {}
        if (at == null || at < cutoff) await prefs.remove(key);
      }
    } catch (_) {}
  }

  /// Clear all E2E encryption keys for this user from storage.
  /// Uses selective deletion (not deleteAll) to avoid wiping non-E2E data.
  ///
  /// Every stage runs even when an earlier one fails: a Signal store that
  /// cannot be listed or one key that refuses to delete must not leave the
  /// stored messages and the in-RAM account state behind. A failure is
  /// recorded as `KEY_WIPE_INCOMPLETE` (stage names, counts and error type
  /// names only). A Signal-store failure is rethrown after the reset, as
  /// before; a content-store failure never was thrown and still is not.
  ///
  /// Deliberately does NOT clear the per-account in-RAM collections (peer
  /// warnings, key-change notes, refusals, rebuild intents, device-list pins):
  /// `initialize` drops them when the account CHANGES ((lxxxiv) rider) —
  /// nulling `_userId` here is what makes the next login take that branch.
  /// A new per-account collection belongs on that list, not here.
  ///
  /// [accountId] names the account to wipe when this service holds none (a
  /// device that was closed while its account was deleted never initialized);
  /// without it the wipe would be a silent no-op there.
  Future<void> clearAllKeys({int? accountId}) async {
    final userId = accountId ?? _userId;
    Object? signalError;
    StackTrace? signalStack;
    if (userId != null) {
      final prefix = 'e2e_${userId}_';
      var signalLeft = 0;
      // False once the Signal keys could not even be listed: then nothing was
      // counted, and "0 left" would be a claim the wipe cannot back.
      var signalListed = true;
      try {
        // DualStorage.readAll() merges both storages
        final all = await _storage.readAll();
        final keysToDelete = all.keys
            .where((k) => k.startsWith(prefix))
            .toList();
        for (final key in keysToDelete) {
          try {
            await _storage.delete(key: key);
          } on Object catch (e, st) {
            signalLeft++;
            if (signalError == null) (signalError, signalStack) = (e, st);
          }
        }
      } on Object catch (e, st) {
        signalListed = false;
        if (signalError == null) (signalError, signalStack) = (e, st);
      }
      // SharedPreferences: clear decrypted content cache entries
      var contentLeft = 0;
      Object? contentError;
      try {
        final prefs = await _sharedPrefs;
        await _reloadPrefsForCrossContext(prefs);
        final spKeysToDelete = prefs
            .getKeys()
            .where((k) => k.startsWith(prefix))
            .toList();
        for (final key in spKeysToDelete) {
          try {
            if (!await prefs.remove(key)) contentLeft++;
          } on Object catch (e) {
            contentLeft++;
            contentError ??= e;
          }
        }
      } on Object catch (e) {
        contentError ??= e;
      }
      if (signalError != null || contentError != null || contentLeft > 0) {
        E2ePersistentDiag.record('KEY_WIPE_INCOMPLETE', {
          if (signalError != null)
            'signal': {
              'error': signalError.runtimeType.toString(),
              if (signalListed) 'left': signalLeft,
            },
          if (contentError != null || contentLeft > 0)
            'content': {
              'error': contentError?.runtimeType.toString() ?? 'refused',
              'left': contentLeft,
            },
        });
      }
    }
    _initialized = false;
    needsKeyUpload = false;
    _keysForUpload = null;
    _userId = null;
    _ownReplacedWhileLocked = null;
    _ownReplacedFromServerHeld = null;
    _ownAlarmLoaded = false;
    _prefs = null;
    _prefsOpening = null;
    _storage.clearPrefsCache();
    debugPrint('[EncryptionService] All encryption keys cleared');
    final rethrown = signalError;
    if (rethrown != null) Error.throwWithStackTrace(rethrown, signalStack!);
  }

  /// Mid-session passcode re-lock: drop every piece of key material and
  /// plaintext this instance holds in RAM, WITHOUT touching storage.
  ///
  /// This is what makes a re-lock a real revocation rather than a UI barrier.
  /// [clearAllKeys] is the destructive sibling (logout/account deletion) and
  /// deliberately shares only the cache-dropping tail with this method.
  ///
  /// What it drops, and why each one matters:
  ///
  ///  * the open content store's keys AND its decrypted view — that view holds
  ///    the plaintext of every sealed row read this session;
  ///  * the web Signal store's keys, and both store memos, so the next open is
  ///    re-decided from scratch (locked ⇒ it refuses, rather than degrading to
  ///    a plaintext backend);
  ///  * the in-RAM Signal identity;
  ///  * `_initialized`, so `initialize` rebuilds the stores on the next
  ///    unlock instead of taking the reconnect shortcut.
  ///
  /// Called only where wrapping is on (web), because with wrapping off the
  /// same keys are readable again the moment the store re-opens, so a teardown
  /// would cost an E2E re-init and buy nothing.
  Future<void> revokeForPasscodeLock() async {
    final prefs = _prefs;
    if (prefs is SealedWebContentKv) prefs.revoke();
    _prefs = null;
    _prefsOpening = null;
    await revokePlatformContentKv();
    await _storage.revokeWebSession();
    if (_initialized) _identityStore.forgetInMemoryIdentity();
    _initialized = false;
    _keysForUpload = null;
    needsKeyUpload = false;
    // Deliberately NOT cleared: `_peersWithChangedIdentity` (an unacknowledged
    // identity warning must survive) and `_pendingLedgerIds` (dropping the
    // buffer would lose the record that a plaintext was persisted). Both hold
    // ids only — no key material, no message content.
    E2eDiagLog.add('E2E_REVOKE_FOR_LOCK', const {});
  }

  String _decryptedContentPrefix(int userId) => 'e2e_${userId}_decrypted_';

  String _decryptedContentKey(int userId, int messageId) =>
      '${_decryptedContentPrefix(userId)}$messageId';

  String _rawDecryptedContentPrefix(int userId) =>
      'e2e_${userId}_decrypt_raw_v1_';
  static const int _rawDecryptedContentCacheLimit = 40;

  String _rawDecryptedContentKey(int userId, int messageId) =>
      '${_rawDecryptedContentPrefix(userId)}$messageId';

  /// Drops [messageId]'s raw replay row. The box reader calls it once a box
  /// message's plaintext record is PROVEN stored: from then on the record, not
  /// the replay row, answers for it (and the journal never offers it again).
  Future<void> removeRawReplay(int messageId) async {
    final userId = _userId;
    if (userId == null) return;
    try {
      final prefs = await _sharedPrefs;
      await prefs.remove(_rawDecryptedContentKey(userId, messageId));
    } on Object catch (_) {}
  }

  /// Keeps the 40 HIGHEST ids of each range, server and local, counted
  /// apart: a local (box) id is always higher than any server id, so ranking
  /// them together would push every server row out once 40 box messages
  /// landed. A box row normally goes as soon as its record is stored
  /// ([removeRawReplay]); the local cap is the backstop for one that did not.
  Future<void> _pruneRawDecryptedContent(ContentKv prefs, int userId) async {
    final prefix = _rawDecryptedContentPrefix(userId);
    final server = <int, String>{};
    final local = <int, String>{};
    for (final key in prefs.getKeys()) {
      if (!key.startsWith(prefix)) continue;
      final id = int.tryParse(key.substring(prefix.length));
      if (id == null) continue;
      (isLocalMessageId(id) ? local : server)[id] = key;
    }
    for (final range in [server, local]) {
      if (range.length <= _rawDecryptedContentCacheLimit) continue;
      final ids = range.keys.toList()..sort();
      for (final id in ids.take(ids.length - _rawDecryptedContentCacheLimit)) {
        await prefs.remove(range[id]!);
      }
    }
  }

  /// Live estimate of how many plaintext records this account has cached.
  ///
  /// Seeded by ONE key scan per service instance, then incremented per write.
  /// Deliberately not a "sweep every N writes" counter: that resets on every
  /// app start, so a user who opens one chat per launch would never reach the
  /// threshold and the cache would grow without bound. On web that ends at the
  /// localStorage quota — and the first casualty is not this cache, it is
  /// `WebSignalKvStore.write` failing to persist session and identity records.
  /// A size estimate keeps the bound across restarts.
  ///
  /// Over-counting (an overwrite counted as a new record) only makes a sweep
  /// happen slightly early; every sweep resets the estimate to the true count.
  int? _cachedContentEstimate;

  Future<void> _pruneDecryptedContentCache(ContentKv prefs, int userId) async {
    // NO reload here: `_saveDecryptedContent` does not reload either (it
    // reads through `_authoritativeSnapshot` and awaits `setString` before
    // this call), so the cache may be stale. That only under-counts the
    // records, which is the safe side (see `_cachedContentKeys`).
    if (_decryptedContentCacheLimit <= 0) {
      await clearDecryptedContentCache();
      return;
    }

    final prefix = _decryptedContentPrefix(userId);
    // One scan per instance to establish the baseline. It must cover the SAME
    // key set the sweep below evicts from — on mobile that includes the legacy
    // secure store, and counting only prefs would let the real total sit over
    // the cap while the estimate says otherwise.
    var estimate =
        _cachedContentEstimate ??
        (await _cachedContentKeys(prefs, prefix)).length;
    _cachedContentEstimate = ++estimate;
    if (estimate <= _decryptedContentCacheLimit) return;

    // Over the cap: pay for the real scan, evict, and re-anchor the estimate.
    final keys = (await _cachedContentKeys(prefs, prefix)).toList();
    if (keys.length <= _decryptedContentCacheLimit) {
      _cachedContentEstimate = keys.length;
      return;
    }

    // Lowest id first ("ids ascend with age"). Owed before release N+1: a box
    // message's LOCAL id is higher than every server id, so once box records
    // alone pass the cap this order evicts arriving server records first; the
    // fix is a save-time order that does NOT unseal every record per save
    // (at the cap this sweep runs on every write).
    keys.sort((a, b) {
      final aId = int.tryParse(a.substring(prefix.length)) ?? 0;
      final bId = int.tryParse(b.substring(prefix.length)) ?? 0;
      return aId.compareTo(bId);
    });

    final overflow = keys.length - _decryptedContentCacheLimit;
    final evicted = <int>{};
    var stillPresent = 0;
    for (final key in keys.take(overflow)) {
      // Gate on the commit, like every other purge path here: a discarded
      // result lets the estimate be re-anchored as though the eviction landed.
      var ok = await prefs.remove(key);
      if (!ok) ok = await prefs.remove(key);
      try {
        await _storage.delete(key: key);
      } catch (_) {}
      if (ok) {
        // Both stores are filtered by the same prefix in _cachedContentKeys, so
        // this parse is valid for either; a non-numeric suffix yields null and
        // is skipped rather than polluting the capped, id-sorted retired set.
        final id = int.tryParse(key.substring(prefix.length));
        if (id != null) evicted.add(id);
      } else {
        stillPresent++;
      }
    }

    // Eviction has the SAME property retention does, and fires far more often:
    // the server row is still alive and `hiddenByUserIds` does not filter it,
    // so it re-serves as '[encrypted]', the re-decrypt hits DuplicateMessage
    // (that ratchet key was consumed long ago) and the row bricks to a
    // persisted '[Decryption failed]'. Recording the ids keeps those rows out
    // of the decrypt path so they render a deliberate state instead of what
    // looks exactly like data loss — the LRU cap has been quietly destroying
    // history for any account past the limit, and the eviction was silent.
    if (evicted.isNotEmpty) await markRetired(evicted);

    _cachedContentEstimate = keys.length - evicted.length;
    if (stillPresent > 0) {
      E2ePersistentDiag.record('PLAINTEXT_EVICTION_INCOMPLETE', {
        'attempted': overflow,
        'failed': stillPresent,
      });
    }
  }

  /// Every key holding a persisted plaintext record for [prefix], across both
  /// stores. The seeding count and the eviction sweep MUST use the same set,
  /// or the estimate can sit under the cap while the real total is over it.
  Future<Set<String>> _cachedContentKeys(ContentKv prefs, String prefix) async {
    return <String>{
      // DELIBERATELY the per-engine cache, not [_storeSnapshot]. Eviction here
      // destroys the only copy of a message and calls [markRetired], which is
      // permanent. A reload-clobbered cache UNDER-counts, which suppresses
      // eviction — the safe direction. Making this authoritative would let an
      // account sitting at the cap evict a batch of its oldest history on the
      // first launch after the change. Retention pressure is a separate problem
      // from record visibility; do not "fix" it here.
      ...prefs.getKeys().where((key) => key.startsWith(prefix)),
      // Legacy store, mobile only. On web DualStorage reads the `sig_`-prefixed
      // async namespace, which never held a `_decryptedContentKey`, so this
      // matched nothing while decoding EVERY value in localStorage
      // (SharedPreferencesAsyncWeb.getPreferences has no prefix filter) — on
      // every single saveDecryptedContent. Measured ~2.5 ms per persisted
      // message at the 2000-record cap, all of it for an empty set.
      if (!kIsWeb)
        ...(await _storage.readAll()).keys.where(
          (key) => key.startsWith(prefix),
        ),
    };
  }
}

/// How a box message's wire id was destroyed on this device
/// ([EncryptionService.boxTombstoneOf]). A later copy is dropped for both.
enum BoxTombstone {
  /// Deleted for everyone: the copy owes its sender nothing.
  everyone,

  /// Destroyed by this device alone (deleted for me, a cleared chat, its
  /// timer, retention, the record cap): it did arrive here, so its sender is
  /// still owed the arrival confirmation.
  local,
}

/// Outcome of [EncryptionService.removeDecryptedContent].
///
/// Purging plaintext is irreversible, so a caller has to be able to tell
/// "nothing was there" apart from "the store refused the write". Only
/// [isComplete] licenses telling a user their messages are gone.
class PlaintextPurgeResult {
  const PlaintextPurgeResult({
    required this.removed,
    required this.failedIds,
    this.failedCiphertexts = const <String>{},
  });

  const PlaintextPurgeResult.empty()
    : removed = 0,
      failedIds = const <int>{},
      failedCiphertexts = const <String>{};

  /// Records confirmed present before the call and confirmed removed after it.
  final int removed;

  /// Ids whose plaintext may still be on disk: the backend refused the commit,
  /// or threw before the id was reached. Safe to retry — purging is idempotent.
  final Set<int> failedIds;

  /// Ciphertexts whose pending-send record — the SENDER's own outgoing
  /// plaintext — may still be on disk. Tracked separately from [failedIds]
  /// because that store is keyed by ciphertext and a caller retrying needs the
  /// key, not the id.
  final Set<String> failedCiphertexts;

  bool get isComplete => failedIds.isEmpty && failedCiphertexts.isEmpty;
}

/// Outcome of [EncryptionService.clearDecryptedContentCache].
///
/// Separate from [PlaintextPurgeResult] because a whole-store wipe cannot
/// always name what it failed on: when the key enumeration itself throws, the
/// failure is recorded as a prefix rather than a message id.
class LocalHistoryWipeResult {
  const LocalHistoryWipeResult({
    required this.removed,
    required this.failedKeys,
  });

  /// Records confirmed removed and confirmed committed.
  final int removed;

  /// Keys — or `<prefix>*` markers — whose plaintext may still be on disk.
  final Set<String> failedKeys;

  /// Only this licenses telling the user their history is gone.
  bool get isComplete => failedKeys.isEmpty;
}

/// The one store scan building [EncryptionService]'s wire-id cache for
/// [userId], with every stamp saved while it runs: its read may predate them.
class _WireClaimsScan {
  _WireClaimsScan(this.userId);

  final int userId;
  final Map<WireKey, Set<int>> saved = {};
  late final Future<Map<WireKey, Set<int>>?> claims;
}

/// Both sides of the verify-security-keys ceremony (spec §12 amendment
/// (xlvii) clause 2).
///
/// The dialog used to display [pinnedFingerprint] while its confirm button
/// promoted a stored candidate nobody had seen, so the user compared one number
/// and adopted another. Adoption now pins exactly [offeredIdentityBase64] — the
/// key whose fingerprint was on screen.
class PeerIdentityVerification {
  const PeerIdentityVerification({
    this.pinnedFingerprint,
    this.offeredFingerprint,
    this.offeredIdentityBase64,
    this.offeredWasServed = false,
    this.offerMatchesPin = false,
    this.verified = false,
    this.verifiedUnknown = false,
    this.pinnedIdentityBase64,
  });

  /// Fingerprint of the account anchor this device already accepted, or null
  /// on genuine first contact with the account.
  final String? pinnedFingerprint;

  /// Fingerprint of the key an acknowledgement would pin, or null when there is
  /// nothing NEW to compare — either no offer at all, or an offer that already
  /// equals the pin (see [offerMatchesPin]). Never equal to
  /// [pinnedFingerprint]: rendering the same number under "new" and "previous"
  /// labels reads as a mismatch.
  final String? offeredFingerprint;

  /// Base64 of the offered key, passed straight back to
  /// [EncryptionService.acknowledgePeerIdentity] so what was verified is what
  /// gets pinned.
  final String? offeredIdentityBase64;

  /// The offer came from a FRESH server fetch rather than a stored candidate —
  /// the (xlvii) clause 3 shape, where the peer completed §6.2 and no inbound
  /// ciphertext ever got far enough to leave a candidate behind. Worth telling
  /// the user apart: nothing about this key has been corroborated by a message
  /// that actually decrypted, so the out-of-band comparison is the only check
  /// there is.
  final bool offeredWasServed;

  /// The offered key IS the pinned one, so nothing actually changed.
  ///
  /// Kept as an offer rather than discarded: clause 1 clears a warning only
  /// when the anchor advances, so discarding this left a standing alarm with no
  /// control to resolve it — an alarm the user cannot act on, which is the dead
  /// end this amendment exists to remove. Re-affirming the compared key is a
  /// legitimate resolution; the UI presents it as "unchanged", not as a change.
  final bool offerMatchesPin;

  /// The user verified the pinned key of this peer (decision 152).
  final bool verified;

  /// The verified record could not be read, so [verified] says nothing: the
  /// UI must not claim either state.
  final bool verifiedUnknown;

  /// Base64 of the pinned anchor this verification DISPLAYED, passed back to
  /// [EncryptionService.markPeerVerified] so what was compared is what is bound.
  final String? pinnedIdentityBase64;

  /// Is there a key to adopt?
  bool get hasOffer =>
      offeredIdentityBase64 != null && offeredIdentityBase64!.isNotEmpty;
}

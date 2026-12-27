import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';

import '../../utils/e2e_persistent_diag.dart';
import '../api_exception.dart';
import '../api_service.dart';
import '../auth_token_store.dart';
import 'contact_backup.dart';
import 'contact_record.dart';
import 'contact_store.dart';

/// A password change was abandoned because the contact backup's re-wrap
/// could not be published.
///
/// Thrown when the change would ORPHAN the row: either this session holds a
/// backup it could not re-wrap ([ContactBackupService.holdsOpenableBackup]),
/// or it does not KNOW what the server holds
/// ([ContactBackupService.rowStatusUnknown]). The user loses nothing by
/// retrying once the server answers; going ahead would lock the backup
/// permanently, because the password that opens the stored row is exactly
/// the one the change destroys.
class ContactBackupRewrapRefused implements Exception {
  @override
  String toString() => 'ContactBackupRewrapRefused';
}

/// What this session can do with the server-held contact backup.
enum ContactBackupState {
  /// Nothing resolved yet — no session, or the login resolve is in flight.
  idle,

  /// The content key is in hand: restore has run and uploads are enabled.
  ready,

  /// A row exists that THIS session cannot open (the password did not derive
  /// any wrap's key, or another device re-minted the content key behind a
  /// phrase restore). Uploads are DISABLED: overwriting would replace a row
  /// someone can still open with one nobody can.
  locked,

  /// The server could not be asked. Uploads are disabled for now; the next
  /// login tries again.
  unreachable,
}

/// Owns the account's server-held contact backup (metadata-privacy PR2.4).
///
/// Lifecycle, in the order it actually happens:
///  1. A password door ([onSession] with a password) resolves the row: GET,
///     then either the CACHED content key matches the row's `ckId` — the
///     common path, no PBKDF2 at all — or one PBKDF2-600k derivation opens a
///     wrap. A 404 means this account has no row yet, so this client mints
///     the salt and the content key and the first store mutation uploads.
///  2. `ConnectionProvider.connect()` awaits [ready] within a budget and
///     calls [applyRestore] AFTER the store is open and BEFORE the socket, so
///     a wiped device shows its contacts before the first `friendsList`.
///  3. Every committed store mutation calls [scheduleUpload] through
///     `ContactStore.onChanged`. Change-driven, never timer-driven: a store
///     that failed to open or was never written to emits nothing, so it can
///     never overwrite a good row with an empty one.
///
/// Two refusals are load-bearing and neither is an error path:
///  * [ContactBackupState.locked] never writes. The local graph is not worth
///    more than a row other devices can still open.
///  * A 401 marks the upload dirty instead of dropping it; the next session
///    flushes it.
class ContactBackupService {
  ContactBackupService({
    required ApiService api,
    required AuthTokenStore tokens,
    ContactBackupCodec? codec,
    Duration uploadDebounce = const Duration(seconds: 5),
    Duration uploadJitter = Duration.zero,
    Random? random,
    DateTime Function()? now,
  }) : _api = api,
       _tokens = tokens,
       _codec = codec ?? ContactBackupCodec(),
       _uploadDebounce = uploadDebounce,
       _uploadJitter = uploadJitter,
       _random = random ?? Random.secure(),
       _now = now ?? DateTime.now;

  final ApiService _api;
  final AuthTokenStore _tokens;
  final ContactBackupCodec _codec;
  final Duration _uploadDebounce;

  /// Upper bound of the random delay put before every store-driven upload
  /// (metadata audit F2): a friend's new photo or address changes THEIR
  /// friends' backups too, so un-jittered PUTs from different accounts
  /// would line up in time and show the server the friend graph. Zero turns
  /// the delay off (tests). The stamp the server keeps is its own clock; a
  /// delay of hours is what decorrelates it.
  final Duration _uploadJitter;
  final Random _random;
  final DateTime Function() _now;

  /// When the pending jittered upload falls due, ms since the epoch. Mirrored
  /// in SharedPreferences (`contact_backup_due_<uid>`) so a restart neither
  /// uploads at once nor forgets the owed write.
  int? _dueAtMs;
  Timer? _dueTimer;

  /// Bumped by every [scheduleUpload]: an upload whose snapshot predates a
  /// change must not settle the due that change was folded into.
  int _changeGen = 0;

  static String _dueKey(int userId) => 'contact_backup_due_$userId';

  /// Account deletion: drops [userId]'s owed-upload time from this device.
  /// Logout keeps it (the write is still owed to the next login).
  static Future<void> forgetAccount(int userId) async {
    await (await SharedPreferences.getInstance()).remove(_dueKey(userId));
  }

  ContactStore? _store;
  int? _userId;
  String? _token;

  Uint8List? _ck;
  String? _ckId;
  String? _salt;
  int _rev = 0;
  List<ContactBackupWrap> _wraps = const [];

  /// The blob currently on the server, verbatim. Held so a WRAP-only change
  /// (a password change, a phrase enrolment, a prune) can be written without
  /// the store — those happen at doors where the store is not even open, and
  /// re-sealing there would publish an empty graph.
  String? _blob;

  /// The payload JSON this session last successfully published, verbatim.
  ///
  /// The upload's no-op gate compares against THIS rather than against the
  /// ciphertext, because a fresh GCM IV makes every re-seal of an identical
  /// graph different bytes. Null means "nothing published yet this session",
  /// which correctly forces the first upload.
  String? _uploadedPayload;

  /// The wrap the last [addWrap] published, so [retractWrap] can take back
  /// exactly that one when the operation it was staged for is then refused.
  ContactBackupWrap? _lastAddedWrap;

  /// The opened blob, held between the login resolve and [applyRestore] —
  /// the store is not open yet at resolve time.
  ContactBackupPayload? _pendingRestore;

  ContactBackupState _state = ContactBackupState.idle;
  Completer<void>? _resolving;

  /// Moves when a session ends or starts over: what awaited something across
  /// that belongs to nobody any more and writes nothing.
  int _session = 0;
  Timer? _debounce;
  bool _dirty = false;
  bool _uploading = false;

  /// Completes when the write now holding [_uploading] ends. A wrap write
  /// waits on it ([_commit] `waitForUpload`) instead of reading the upload
  /// in flight as its own failure.
  late Completer<void> _uploadDone;

  /// Set only when the server ANSWERED that this account has no row (a 404).
  /// Defaults false, so an unresolved or failed session reads as "unknown"
  /// rather than "nothing to lose" — the fail-safe direction for
  /// [rowStatusUnknown].
  bool _rowAbsent = false;

  /// Wraps this session has deliberately DROPPED, keyed `kind:ct`.
  ///
  /// [_rereadForRetry] re-reads the server's wrap set on a 409 so a wrap being
  /// ADDED is never lost. The same merge silently reverted every REMOVAL —
  /// republishing the superseded password the prune exists to kill, or the
  /// stray wrap [retractWrap] just took off, while answering `true`. Recording
  /// the intent is what makes a removal survive one lost race (G2 review M2,
  /// 2026-09-21). Cleared once the removal is published, and on a fresh
  /// resolve, where a previous session's intent means nothing.
  final Set<String> _retracted = <String>{};

  ContactBackupState get state => _state;

  /// Whether this session holds a content key that opens a row the server
  /// already has — i.e. whether there is a backup a password change could
  /// ORPHAN. False when no row exists, or when we could not open the one
  /// that does: in both cases changing the password takes nothing away.
  bool get holdsOpenableBackup =>
      _state == ContactBackupState.ready && _ck != null && _blob != null;

  /// Whether this session genuinely does not know what the server holds.
  ///
  /// [ContactBackupState.unreachable] covers two very different causes: the
  /// GET failed (we know nothing), and the GET answered 404 with no password
  /// available to mint under (we know there is nothing). A password change
  /// must be refused in the first case — once the server takes the new
  /// password, no later session can produce a wrap for a row this one never
  /// saw, so the backup would be locked forever — and must NOT be refused in
  /// the second, or an account with no backup at all cannot change its
  /// password from a restored session (G2 review M1, 2026-09-21).
  bool get rowStatusUnknown =>
      _state == ContactBackupState.unreachable && !_rowAbsent;

  /// The server ANSWERED that this account has no backup row, and this
  /// session holds no password to mint one under (a restored session). A
  /// typed-password door never comes for a 365-day sliding session, so the app
  /// asks (decisions R76, 94): see [mintFromPassword].
  bool get awaitsPasswordToMint =>
      _state == ContactBackupState.unreachable && _rowAbsent;

  /// Settles when the in-flight login resolve finishes. Already-complete when
  /// none is running, so a caller may always await it.
  Future<void> get ready => _resolving?.future ?? Future<void>.value();

  /// Wires the store whose mutations drive uploads. Idempotent.
  void attach(ContactStore store) {
    if (identical(_store, store)) return;
    _store?.onChanged = null;
    _store = store;
    store.onChanged = scheduleUpload;
  }

  /// A fresh access token for the same account (silent refresh, §6.2 rebind).
  void onToken(String token) {
    _token = token;
    if (_dirty) scheduleUpload();
  }

  /// Resolve the row for [userId].
  ///
  /// [password] is the account password in the ONLY moment it exists — the
  /// login/register/recover call. [phrase] is the recovery phrase when the
  /// caller came through the phrase door; it is tried after the password so
  /// a wiped device whose owner forgot the password still gets its graph.
  ///
  /// Never throws: every failure lands in [state].
  Future<void> onSession({
    required int userId,
    required String token,
    String? password,
    String? phrase,
  }) async {
    final session = _session;
    // A loop, not one await: every caller queued on one gate wakes in the
    // same round, and only the first may take the next gate. The rest see it
    // and wait again, so resolves run one after the other.
    for (var gate = _resolving; gate != null && !gate.isCompleted;) {
      await gate.future;
      gate = _resolving;
    }
    // Signed out while it waited, and not in again to this account.
    if (session != _session && _userId != userId) return;
    if (_userId != userId) {
      _resetSession();
      _userId = userId;
    }
    _token = token;
    final gate = Completer<void>();
    _resolving = gate;
    try {
      await _resolveRow(password: password, phrase: phrase);
    } on Object catch (e) {
      // The doc comment promises this never throws, and it has to be true:
      // every caller fires it unawaited from a credential door, so an escape
      // is an unhandled async error — which `flutter_test` turns into a
      // failed test and a release build turns into a silent zone error. A
      // refused primitive (webcrypto absent on a bare host, a Keystore
      // fault) is exactly that shape.
      // Sticky-state hazard: `onSession` skips `_resetSession` for the SAME
      // account, so a 404 earlier in this session left `_rowAbsent` true.
      // Ignorance must outrank a stale answer, or a password change orphans a
      // row another device minted in between.
      _rowAbsent = false;
      _state = ContactBackupState.unreachable;
      E2ePersistentDiag.record('CONTACT_BACKUP_RESOLVE_FAILED', {
        'error': e.runtimeType.toString(),
      });
    } finally {
      if (!gate.isCompleted) gate.complete();
    }
    await onAnswer?.call();
  }

  /// Mints the row from [password] for a session that restored without one,
  /// then uploads the store's view. The caller MUST have verified [password]
  /// against the account: a wrap made from a mistyped string opens for
  /// nobody, and a row nobody opens locks the backup for good. Runs the
  /// login resolve again, so a row another device minted meanwhile is opened
  /// instead of replaced. True once the server holds a row this session
  /// opens: this device's view, or that other device's row, and then the
  /// write of this device's view may still be owed. False while the keys of
  /// this install are not in order ([mayPublish]): owed until they are.
  Future<bool> mintFromPassword(String password) async {
    final userId = _userId;
    final token = _token;
    if (userId == null || token == null || !awaitsPasswordToMint) return false;
    await onSession(userId: userId, token: token, password: password);
    if (_state != ContactBackupState.ready) return false;
    return await uploadNow() || _blob != null;
  }

  /// Publishes a row a password login MINTED but could not write: at the
  /// login door the store is not open yet, so `_mint` only marks the view
  /// dirty and the first store change carried it. An account whose graph never
  /// changes therefore stayed off the server however often it logged in
  /// (found on the 2026-09-30 Android drive). `ConnectionProvider` calls this
  /// once the restore is settled. No-op unless a write is owed.
  Future<void> flushPending() async {
    if (_dirty && _state == ContactBackupState.ready) await uploadNow();
  }

  /// Issue #208: the store this account's graph lived in is being emptied
  /// for a new device life (a link, a stale phrase restore or a reset's
  /// disposal). Resolves the row again exactly as a
  /// cold start does — the cached key opens it and re-arms the restore — so
  /// the next open fills the empty store. Meanwhile no upload may go out:
  /// first the session is idle, then the pending restore refuses them, and
  /// either is what keeps an empty view off the server's only copy.
  Future<void> restartForEmptiedStore() async {
    final userId = _userId;
    final token = _token;
    if (userId == null || token == null) return;
    _resetSession();
    await onSession(userId: userId, token: token);
  }

  /// Issue #208: false while this install is not a live device of the
  /// account (the link gate: a revoked device signed back in, or a keyless
  /// one). Its store holds the view of the device it used to be, and
  /// publishing that would replace the account's graph — a friendship the
  /// other devices made since came back to a later link as a pending
  /// invitation. A refused upload stays owed while gated; the fresh device
  /// life that ends the gate (a link, a stale restore, a reset's disposal)
  /// drops it with the old store ([restartForEmptiedStore]): it was the old
  /// life's view, never this device's. False too until this session has
  /// looked at its keys: before that nobody knows which install this is, and
  /// an empty view would take the row from the device that has the contacts.
  bool Function()? mayPublish;

  /// Called at the end of every [onSession], which waits for it: the restore
  /// an answer brought is due, and the write it owes.
  Future<void> Function()? onAnswer;

  /// Writes every restored contact this device has LOST
  /// (`ContactStoreEnded.lost`), and the account's own profile when the store
  /// has none. Upgrade-only by construction: a local record always wins,
  /// because it is newer than any blob by definition (the blob was written
  /// FROM a local record), and a person taken out here stays out.
  ///
  /// Returns how many rows it wrote.
  Future<int> applyRestore() async {
    final payload = _pendingRestore;
    final store = _store;
    final userId = _userId;
    if (payload == null || store == null || userId == null) return 0;
    if (!store.isOpen || store.userId != userId) return 0;
    if (payload.userId != userId) {
      // A blob for another account cannot be this account's graph.
      _pendingRestore = null;
      E2ePersistentDiag.record('CONTACT_BACKUP_FOREIGN', const {});
      return 0;
    }

    // A `former` record, which an older build's copy can hold, is no contact.
    final copied = [
      for (final record in payload.contacts)
        if (record.state != ContactState.former) record,
    ];
    final missing = [
      for (final record in copied)
        if (store.lost(record)) record,
    ];
    if (missing.isNotEmpty) {
      final ok = await store.restore(missing);
      await store.settled;
      if (!ok) {
        // The rows are NOT on disk. `restore` answers false on a refused
        // commit — the exact failure of the storage-flaky device that is the
        // only one ever to reach here. KEEPING the payload keeps uploads
        // blocked, so a store view that is missing those peers can never
        // replace the server's complete one; the next login retries.
        E2ePersistentDiag.record('CONTACT_BACKUP_RESTORE_FAILED', {
          'missing': missing.length,
        });
        return 0;
      }
    }
    // Another answer may have come meanwhile: it has its own turn.
    if (identical(_pendingRestore, payload)) _pendingRestore = null;
    // The copy is older than a removal made here. The upload that removal owed
    // is still to come, or was lost with a session that could not open the
    // backup ([_dirty] is memory only): owed again then, by the same random
    // delay. One that has its time already keeps it.
    if (copied.any(store.endedHere)) scheduleUpload();
    await store.forgetEnded(stillNamed: {for (final c in copied) c.userId});
    if (store.self == null && payload.self != null) {
      await store.setSelf(payload.self!);
    }
    // The login fills the self row from the server profile BEFORE this runs,
    // so the photo is applied on its own (decision 138): the backup's
    // reference — a removal included — when it outranks the one held. Friends
    // are owed the restored reference only when a lower one was published
    // meanwhile (a photo set on this device before the restore).
    final restored = payload.self?.avatar;
    if (restored != null) {
      await store.updateSelfPhoto(
        (current) => restored.supersedes(current.avatar)
            ? (avatar: restored, pending: current.avatar != null)
            : null,
      );
    }
    // F4: a restore that adds nothing is logged too, so a device that restored
    // an outdated row is visible in its diag instead of silent.
    E2ePersistentDiag.record('CONTACT_BACKUP_RESTORED', {
      'count': missing.length,
      'contacts': payload.contacts.length,
    });
    return missing.length;
  }

  /// Adds a wrap of the content key under [secret] WITHOUT re-sealing the
  /// blob, and uploads it immediately.
  ///
  /// Called before a password change, which is the only order that works:
  /// `setPassword` revokes every token, so a wrap uploaded afterwards would
  /// need a fresh session to carry it. Additive for a password (the old wrap
  /// keeps other devices working until each proves the new one at its next
  /// login); replacing for a phrase (only one phrase is ever live).
  Future<bool> addWrap({
    required ContactWrapKind kind,
    required String secret,
  }) async {
    final ck = _ck;
    final salt = _salt;
    if (ck == null || salt == null || _state != ContactBackupState.ready) {
      return false;
    }
    final ContactBackupWrap fresh;
    try {
      final key = await _codec.deriveWrapKey(
        kind: kind,
        secret: secret,
        salt: salt,
      );
      fresh = await _codec.wrap(kind: kind, wrapKey: key, ck: ck);
    } on ContactBackupCorrupt {
      return false;
    }
    // A phrase wrap REPLACES the previous one — only one phrase is ever
    // live. A password wrap is ADDITIVE, but two is the whole window: the
    // one other devices still hold, and the one this change introduces.
    final kept = <ContactBackupWrap>[
      for (final w in _wraps)
        if (!(w.kind == ContactWrapKind.phrase &&
            kind == ContactWrapKind.phrase))
          w,
    ];
    if (kind == ContactWrapKind.password) {
      while (kept.where((w) => w.kind == ContactWrapKind.password).length > 1) {
        kept.removeAt(
          kept.indexWhere((w) => w.kind == ContactWrapKind.password),
        );
      }
    }
    _setWraps([...kept, fresh]);
    _lastAddedWrap = fresh;
    return _putWraps();
  }

  /// The copy as it is needed NOW: somebody is about to change the phone (new
  /// words, a history file handed on), and what they take along must name
  /// everybody, not everybody of six hours ago (owner, 2026-12-27). A start
  /// without a network has not read the row yet, and a session that never read
  /// it can write nothing: it is read first. Never throws; what did not go up
  /// stays owed.
  Future<bool> publishNow() async {
    final userId = _userId;
    final token = _token;
    if (userId == null || token == null) return false;
    try {
      if (_state != ContactBackupState.ready) {
        await onSession(userId: userId, token: token);
      }
      return _userId == userId && await flushOwedNow();
    } on Object catch (e) {
      E2ePersistentDiag.record('CONTACT_BACKUP_PUBLISH_FAILED', {
        'error': e.runtimeType.toString(),
      });
      return false;
    }
  }

  /// New words were stored: the owed change goes up ([publishNow]), then the
  /// words get their door to the copy, whether or not that upload went well.
  Future<void> phraseEnrolled(String phrase) async {
    final userId = _userId;
    await publishNow();
    // Another account's copy must never open with these words.
    if (userId == null || _userId != userId) return;
    await addWrap(kind: ContactWrapKind.phrase, secret: phrase);
  }

  static String _wrapKey(ContactBackupWrap w) => '${w.kind.name}:${w.ct}';

  /// Assigns [next] as the wrap set, remembering every wrap that just
  /// disappeared so a 409 retry cannot resurrect it. Every INTENTIONAL change
  /// to `_wraps` goes through here; adoption of a server answer does not.
  void _setWraps(List<ContactBackupWrap> next) {
    final keep = next.map(_wrapKey).toSet();
    for (final w in _wraps) {
      final key = _wrapKey(w);
      if (!keep.contains(key)) _retracted.add(key);
    }
    _retracted.removeAll(keep);
    _wraps = next;
  }

  /// Removes the wrap [addWrap] most recently published for [kind], if it is
  /// still the one on the row.
  ///
  /// The caller is a password change the SERVER then refused: the wrap it
  /// staged is derived from a string that is not this account's password,
  /// and a live second door made of a user-typed (often reused) string is
  /// not something to leave on a server row until the next login prunes it.
  /// Best effort — a failure is harmless, since that next login prunes every
  /// wrap the live password does not open.
  Future<bool> retractWrap({required ContactWrapKind kind}) async {
    final stray = _lastAddedWrap;
    if (stray == null || stray.kind != kind) return false;
    if (!_wraps.any((w) => w.kind == stray.kind && w.ct == stray.ct)) {
      return false;
    }
    _setWraps([
      for (final w in _wraps)
        if (!(w.kind == stray.kind && w.ct == stray.ct)) w,
    ]);
    _lastAddedWrap = null;
    if (_wraps.isEmpty) {
      // Never publish a row nobody can open; keep the stray rather than that.
      _setWraps([stray]);
      return false;
    }
    return _putWraps();
  }

  /// Debounced upload. Coalesces the burst of write-throughs a reconnect's
  /// four server lists produce into one PUT.
  void scheduleUpload() {
    _changeGen++;
    if (_state != ContactBackupState.ready) {
      _dirty = true;
      return;
    }
    if (_uploadJitter > Duration.zero) {
      // One pending write absorbs every later change: the delay is fixed
      // when the first one lands, never pushed back by the next.
      if (_dueAtMs == null) {
        final span = _uploadJitter.inMilliseconds;
        _setDue(_now().millisecondsSinceEpoch + _random.nextInt(span + 1));
      }
      return;
    }
    _debounce?.cancel();
    _debounce = Timer(_uploadDebounce, () {
      unawaited(uploadNow());
    });
  }

  /// Writes an owed store-driven upload NOW instead of at its jittered due.
  ///
  /// For the primary approving a link (F4, release-1 drive 2026-12-17): the
  /// new device restores the row the server holds, so a friend added within
  /// the 0-6 h delay would be missing from it. The server sees the link at
  /// that moment anyway, so writing then shows it nothing the jitter hides.
  /// True when nothing was owed or the server now holds this view; false
  /// leaves the upload owed on its timer.
  ///
  /// A write already in flight is waited out first: it may predate the change
  /// the link needs, and `_commit` would refuse a second write beside it.
  Future<bool> flushOwedNow() async {
    while (_uploading) {
      await _uploadDone.future;
    }
    if (_dueAtMs == null && !_dirty) return true;
    _dueTimer?.cancel();
    _dueTimer = null;
    final ok = await uploadNow();
    if (!ok && _dueAtMs != null && _dueTimer == null) _armDueTimer();
    return ok;
  }

  void _setDue(int atMs) {
    _dueAtMs = atMs;
    final userId = _userId;
    if (userId != null) {
      SharedPreferences.getInstance()
          .then((p) => p.setInt(_dueKey(userId), atMs))
          .ignore();
    }
    _armDueTimer();
  }

  void _armDueTimer() {
    _dueTimer?.cancel();
    final at = _dueAtMs;
    if (at == null) return;
    final wait = at - _now().millisecondsSinceEpoch;
    _dueTimer = Timer(Duration(milliseconds: wait < 0 ? 0 : wait), () async {
      _dueTimer = null;
      final ok = await uploadNow();
      if (ok) return;
      // A refused or failed write stays owed — `_dirty` (some refusals, a
      // store not open yet, do not set it), and the disk due for a restart —
      // but must not hold the slot: with `_dueAtMs` still set, every later
      // change would be absorbed by a timer that already fired. The next
      // change draws a new delay; the next connect's [flushPending] carries
      // it if none comes.
      _dirty = true;
      if (_dueAtMs == at) _dueAtMs = null;
    });
  }

  /// An upload the server now holds covers whatever was owed — unless a
  /// change landed after its snapshot ([gen] is the [_changeGen] read before
  /// it): a timer still pending then carries that change, and a slot whose
  /// timer already fired (or was freed by a timer refused during this very
  /// upload) draws a fresh delay.
  void _settleDue(int gen) {
    if (gen == _changeGen) {
      _clearDue();
    } else if (_dueTimer == null) {
      _dueAtMs = null;
      scheduleUpload();
    }
  }

  void _clearDue() {
    _dueTimer?.cancel();
    _dueTimer = null;
    _dueAtMs = null;
    final userId = _userId;
    if (userId != null) {
      SharedPreferences.getInstance()
          .then((p) => p.remove(_dueKey(userId)))
          .ignore();
    }
  }

  /// Re-arms an upload a previous run owed (its due time is kept on disk).
  Future<void> _resumeDue() async {
    final userId = _userId;
    if (userId == null || _uploadJitter <= Duration.zero) return;
    final at = (await SharedPreferences.getInstance()).getInt(_dueKey(userId));
    if (at == null || _userId != userId || _dueAtMs != null) return;
    _dueAtMs = at;
    _armDueTimer();
  }

  /// Writes the CURRENT wraps against the blob the server already holds.
  /// Used by every wrap-only change; never touches the graph.
  ///
  /// The blob is read PER ATTEMPT, not captured: a 409 means another device
  /// published a newer blob, `_rereadForRetry` replaces `_blob` with it, and
  /// republishing a pre-409 snapshot would delete that device's contacts
  /// from the only server-side copy while answering `true`.
  Future<bool> _putWraps() async {
    if (_blob == null) {
      // Nothing uploaded yet (a freshly minted row). The staged wraps ride
      // along with the first real upload.
      _dirty = true;
      return false;
    }
    return _commit(waitForUpload: true, () async {
      final blob = _blob;
      if (blob == null) throw ContactBackupCorrupt('blob_gone');
      return blob;
    });
  }

  /// Seals the store's current view and writes it. Returns whether the server
  /// holds this view now.
  Future<bool> uploadNow() async {
    final store = _store;
    final userId = _userId;
    if (store == null || userId == null) return false;
    if (_state != ContactBackupState.ready) {
      _dirty = true;
      return false;
    }
    if (mayPublish?.call() == false) {
      _dirty = true;
      return false;
    }
    // A store that is not open for THIS account has no view to publish, and
    // publishing "nothing" would destroy the row a wiped device needs.
    if (!store.isOpen || store.userId != userId) return false;
    // A store that could not read every row on disk has a view SMALLER than
    // the device holds, and this write is a FULL replacement: publishing it
    // would delete peers that still exist locally from the only server copy,
    // leaving the unreadable rows as their sole survivors.
    if (store.undeterminedCount > 0) {
      _dirty = true;
      return false;
    }
    // The restore has not been applied yet, so the store is missing rows the
    // blob still holds. Uploading here would delete them server-side.
    if (_pendingRestore != null) {
      _dirty = true;
      return false;
    }
    // The no-op decision is made HERE, on the PLAINTEXT, and the server's
    // byte compare is only a backstop.
    //
    // It cannot be the other way round: `AesGcmContentSealer` draws a fresh
    // IV per seal, so re-sealing an identical graph produces different bytes
    // every time and `existing.blob === dto.blob` can never be true for this
    // path. Deciding on the ciphertext would leave `updatedAt` moving on
    // every upload — the `key_bundles.updatedAt` presence clock, rebuilt.
    //
    // Comparing the payload also fixes a leak the store cannot see: the blob
    // carries `toBackupJson()`, which DROPS `queues` and `legacy`, while
    // `ContactStore.onChanged` fires on any `toJson()` difference. A bare
    // `legacy` change (a conversation id arriving from the server) would
    // otherwise re-stamp the row and tell the server "this account was
    // listed into a conversation at T" — data deliberately excluded from the
    // backup in the first place.
    await store.settled;
    final gen = _changeGen;
    final payload = ContactBackupPayload(
      userId: userId,
      self: store.self,
      // A `former` record waits only for its queue's delete: no contact.
      contacts: [
        for (final record in store.all)
          if (record.state != ContactState.former) record,
      ],
    );
    final fingerprint = jsonEncode(payload.toJson());
    if (fingerprint == _uploadedPayload) {
      _dirty = false;
      _settleDue(gen);
      return true;
    }
    final ok = await _commit(() async => _codec.sealPayload(_ck!, payload));
    if (ok) {
      _uploadedPayload = fingerprint;
      _settleDue(gen);
    }
    return ok;
  }

  /// Logout: the content key dies with the session, by design. The next
  /// password login unwraps it again from the row.
  Future<void> clear() async {
    _debounce?.cancel();
    _dueTimer?.cancel();
    _store?.onChanged = null;
    _store = null;
    _resetSession();
    _userId = null;
    _token = null;
    await _tokens.clearContactBackupKey();
  }

  // ---------- internals ----------

  void _resetSession() {
    _session++;
    _uploading = false;
    _debounce?.cancel();
    _debounce = null;
    _dueTimer?.cancel();
    _dueTimer = null;
    _dueAtMs = null;
    _ck = null;
    _ckId = null;
    _salt = null;
    _rev = 0;
    _wraps = const [];
    _blob = null;
    _uploadedPayload = null;
    _lastAddedWrap = null;
    _pendingRestore = null;
    _dirty = false;
    _rowAbsent = false;
    _retracted.clear();
    _state = ContactBackupState.idle;
  }

  /// GET the row and establish the content key, or decide why we cannot.
  Future<void> _resolveRow({String? password, String? phrase}) async {
    final userId = _userId;
    final token = _token;
    if (userId == null || token == null) return;

    final Map<String, dynamic>? raw;
    try {
      raw = await _api.fetchContactBackup(token);
    } on Object {
      if (_state == ContactBackupState.ready) return; // asked again: see below
      // A failed GET is ignorance, and it must OUTRANK a 404 answered earlier
      // in the same session (`onSession` does not reset for the same account).
      _rowAbsent = false;
      _state = ContactBackupState.unreachable;
      E2ePersistentDiag.record('CONTACT_BACKUP_UNREACHABLE', const {});
      return;
    }

    if (raw == null) {
      // The server ANSWERED: this account has no row. That is knowledge, and
      // `rowStatusUnknown` must not read it as ignorance.
      _rowAbsent = true;
      // A door that lost the profile asks again, and the answer can cross the
      // first copy on its way out. The key that copy is under stays: a second
      // one would replace it on this device, and the row would open for nobody.
      if (_state == ContactBackupState.ready) return;
      // No row. Only a session that can also make a wrap may mint one — a
      // content key nobody can unwrap is worse than no backup at all.
      if (password == null) {
        _state = ContactBackupState.unreachable;
        return;
      }
      await _mint(password: password, phrase: phrase);
      return;
    }

    final ContactBackupRow row;
    try {
      row = ContactBackupRow.fromJson(raw);
    } on ContactBackupCorrupt catch (e) {
      _state = ContactBackupState.locked;
      E2ePersistentDiag.record('CONTACT_BACKUP_CORRUPT', {'reason': e.reason});
      return;
    }
    _rowAbsent = false;
    _retracted.clear();
    _rev = row.rev;
    _salt = row.salt;
    _ckId = row.ckId;
    _wraps = row.wraps;
    _blob = row.blob;

    // 1. The cached key, when it is the row's key. No derivation at all —
    //    this is what every ordinary login takes.
    final cached = await _tokens.readContactBackupKey(userId);
    if (cached != null && cached.ckId == row.ckId) {
      final bytes = _decodeKey(cached.ck);
      if (bytes != null) {
        await _adopt(bytes, row, persist: false);
        // The prune must not depend on the cache having been DESTROYED at
        // the previous logout: a refused delete would otherwise leave a
        // superseded password opening the backup forever. Costs one PBKDF2,
        // and only when the row actually carries more than one password
        // wrap — the ordinary login still pays nothing.
        if (password != null && _state == ContactBackupState.ready) {
          await _pruneSupersededPasswordWraps(password);
        }
        return;
      }
    }

    // 2. A secret we hold in this one moment.
    for (final attempt in [
      if (password != null) (ContactWrapKind.password, password),
      if (phrase != null) (ContactWrapKind.phrase, phrase),
    ]) {
      final ck = await _tryWraps(row, attempt.$1, attempt.$2);
      if (ck == null) continue;
      await _adopt(ck, row, persist: true);
      if (attempt.$1 == ContactWrapKind.phrase && password != null) {
        // The phrase door just changed the password, so the row's password
        // wrap is under the OLD one and nothing would open it next login.
        await addWrap(kind: ContactWrapKind.password, secret: password);
      } else if (attempt.$1 == ContactWrapKind.password) {
        await _pruneSupersededPasswordWraps(attempt.$2);
      }
      return;
    }

    _state = ContactBackupState.locked;
    E2ePersistentDiag.record('CONTACT_BACKUP_LOCKED', {
      'wraps': row.wraps.length,
      'hadSecret': (password != null || phrase != null).toString(),
    });
  }

  Future<Uint8List?> _tryWraps(
    ContactBackupRow row,
    ContactWrapKind kind,
    String secret,
  ) async {
    final candidates = [
      for (final w in row.wraps)
        if (w.kind == kind) w,
    ];
    if (candidates.isEmpty) return null;
    final Uint8List key;
    try {
      key = await _codec.deriveWrapKey(
        kind: kind,
        secret: secret,
        salt: row.salt,
      );
    } on ContactBackupCorrupt {
      return null;
    }
    for (final candidate in candidates) {
      final ck = await _codec.unwrap(candidate, key);
      if (ck != null) return ck;
    }
    return null;
  }

  /// Takes [ck] as this session's key, opens the blob, and goes ready.
  Future<void> _adopt(
    Uint8List ck,
    ContactBackupRow row, {
    required bool persist,
  }) async {
    _ck = ck;
    _ckId = row.ckId;
    if (persist) {
      await _tokens.writeContactBackupKey(
        userId: _userId!,
        ckId: row.ckId,
        ck: base64Url.encode(ck).replaceAll('=', ''),
      );
    }
    try {
      final opened = await _codec.openPayload(ck, row.blob);
      _pendingRestore = opened;
      // The server's view IS an upload this session would otherwise repeat.
      // Without seeding it, `uploadNow`'s fingerprint starts null, so the
      // restore's own writes (`applyRestore` → `onChanged` → `scheduleUpload`)
      // publish a byte-identical graph and move `rev` + `updatedAt` — a
      // per-restore clock telling the server "this account lost its storage
      // at T". Same leak class the plaintext no-op guard exists to close,
      // one wipe later. Canonical ordering (`toJson` sorts by `userId`) is
      // what makes this comparison survive a differing insertion order.
      _uploadedPayload = jsonEncode(opened.toJson());
    } on ContactBackupCorrupt catch (e) {
      _pendingRestore = null;
      E2ePersistentDiag.record('CONTACT_BACKUP_BLOB_UNREADABLE', {
        'reason': e.reason,
      });
      // Only ONE reason earns the right to overwrite the row: a key this
      // session PROVED against a wrap, whose GCM open still failed — that
      // blob is genuinely broken and the local graph is the only truth.
      //
      // Everything else must lock instead. `payload_shape` is exactly what a
      // NEWER blob version produces (`fromJson` refuses `v != 1`), so going
      // ready here would let an older build destroy a backup a newer one
      // still reads — the one case the version check exists to prevent. And
      // on the CACHED-key branch (`persist == false`) nothing verified the
      // key against a wrap at all; the `ckId` label alone is not proof, so a
      // stale cache would re-seal the row under a key no wrap opens.
      if (e.reason != 'blob_auth' || !persist) {
        _state = ContactBackupState.locked;
        return;
      }
    }
    _state = ContactBackupState.ready;
    await _resumeDue();
    if (_dirty) scheduleUpload();
  }

  Future<void> _mint({required String password, String? phrase}) async {
    final (ck, ckId) = ContactBackupCodec.mintContentKey();
    final salt = ContactBackupCodec.mintSalt();
    final wraps = <ContactBackupWrap>[];
    try {
      wraps.add(
        await _codec.wrap(
          kind: ContactWrapKind.password,
          wrapKey: await _codec.deriveWrapKey(
            kind: ContactWrapKind.password,
            secret: password,
            salt: salt,
          ),
          ck: ck,
        ),
      );
      if (phrase != null) {
        wraps.add(
          await _codec.wrap(
            kind: ContactWrapKind.phrase,
            wrapKey: await _codec.deriveWrapKey(
              kind: ContactWrapKind.phrase,
              secret: phrase,
              salt: salt,
            ),
            ck: ck,
          ),
        );
      }
    } on ContactBackupCorrupt {
      _state = ContactBackupState.unreachable;
      return;
    }
    _ck = ck;
    _ckId = ckId;
    _salt = salt;
    _wraps = wraps;
    _rev = 0;
    _blob = null;
    _pendingRestore = null;
    await _tokens.writeContactBackupKey(
      userId: _userId!,
      ckId: ckId,
      ck: base64Url.encode(ck).replaceAll('=', ''),
    );
    _state = ContactBackupState.ready;
    // Nothing is uploaded here: the store is not open yet, and the first
    // write-through after connect is what carries the real graph.
    _dirty = true;
  }

  /// A password login proves which password wrap is live; every other one is
  /// a superseded password that must stop opening the backup.
  Future<void> _pruneSupersededPasswordWraps(String password) async {
    final passwordWraps = _wraps
        .where((w) => w.kind == ContactWrapKind.password)
        .length;
    if (passwordWraps < 2) return;
    final ck = _ck;
    final salt = _salt;
    if (ck == null || salt == null) return;
    try {
      final key = await _codec.deriveWrapKey(
        kind: ContactWrapKind.password,
        secret: password,
        salt: salt,
      );
      final live = <ContactBackupWrap>[];
      for (final w in _wraps) {
        if (w.kind != ContactWrapKind.password) {
          live.add(w);
        } else if (await _codec.unwrap(w, key) != null) {
          live.add(w);
        }
      }
      if (live.length == _wraps.length) return;
      _setWraps(live);
    } on ContactBackupCorrupt {
      return;
    }
    await _putWraps();
  }

  /// One PUT, with exactly one re-read-and-retry on a 409.
  ///
  /// The 409 is the server refusing a write against a rev it no longer holds
  /// — another device wrote. Re-reading is the whole recovery: if the row is
  /// still ours (same salt, same ckId) we write again on top of it; if it is
  /// not, we are [ContactBackupState.locked] and must leave it alone.
  ///
  /// [produce] is called per attempt so a retry publishes the store as it is
  /// NOW, not a snapshot the 409 already proved stale.
  ///
  /// A wrap write ([waitForUpload]) queues behind a write in flight rather
  /// than answering `false`: `resetPassword` reads that `false` as "the
  /// backup could not be re-wrapped" and refuses the password change, though
  /// only a debounced upload was running. A graph upload still answers
  /// `false` and stays owed, because the in-flight one coalesces it.
  Future<bool> _commit(
    Future<String> Function() produce, {
    bool waitForUpload = false,
  }) async {
    while (waitForUpload && _uploading) {
      await _uploadDone.future;
    }
    final token = _token;
    final ckId = _ckId;
    final salt = _salt;
    if (token == null || ckId == null || salt == null || _ck == null) {
      return false;
    }
    if (_uploading) {
      _dirty = true;
      return false;
    }
    final session = _session;
    _uploading = true;
    final done = _uploadDone = Completer<void>();
    _debounce?.cancel();
    _debounce = null;
    try {
      for (var attempt = 0; attempt < 2; attempt++) {
        final String blob;
        try {
          blob = await produce();
        } on ContactBackupCorrupt {
          return false;
        }
        if (session != _session) return false;
        try {
          final answer = await _api.putContactBackup(
            token,
            baseRev: _rev,
            salt: salt,
            ckId: ckId,
            wraps: [for (final w in _wraps) w.toJson()],
            blob: blob,
          );
          if (session != _session) return false;
          final rev = answer['rev'];
          if (rev is int) _rev = rev;
          _blob = blob;
          _dirty = false;
          // The removals this write carried are now the server's state, so
          // the intent has been spent. A LATER 409 must not keep filtering
          // them out of a set another device may legitimately have re-added.
          _retracted.clear();
          return true;
        } on ApiException catch (e) {
          // 401: the access token expired mid-flight. Never a dropped
          // mutation — the next token refresh flushes it.
          if (e.statusCode != 409 || attempt == 1) {
            _dirty = true;
            return false;
          }
        } on Object {
          _dirty = true;
          return false;
        }
        if (!await _rereadForRetry(token, ckId, salt, session)) return false;
      }
      return false;
    } finally {
      if (session == _session) _uploading = false;
      done.complete();
    }
  }

  /// Re-reads the row after a 409 and reports whether a retry is legitimate.
  Future<bool> _rereadForRetry(
    String token,
    String ckId,
    String salt,
    int session,
  ) async {
    final Map<String, dynamic>? raw;
    try {
      raw = await _api.fetchContactBackup(token);
    } on Object {
      _dirty = true;
      return false;
    }
    if (session != _session) return false;
    if (raw == null) {
      // The row vanished (account reset elsewhere). Writing ours back under
      // baseRev 0 is a creation, which is exactly right.
      _rev = 0;
      return true;
    }
    final ContactBackupRow row;
    try {
      row = ContactBackupRow.fromJson(raw);
    } on ContactBackupCorrupt {
      _state = ContactBackupState.locked;
      _dirty = true;
      return false;
    }
    if (row.ckId != ckId || row.salt != salt) {
      // Another device re-minted behind a phrase restore. Our key cannot open
      // the row and our password is long gone, so this session stops writing.
      _state = ContactBackupState.locked;
      _dirty = true;
      E2ePersistentDiag.record('CONTACT_BACKUP_REKEYED', const {});
      return false;
    }
    _rev = row.rev;
    // Another device published; whatever we last sent is no longer what the
    // row holds, so the no-op gate must not short-circuit the next upload.
    _uploadedPayload = null;
    // Adopt the server's blob so a wrap-only retry publishes the NEWER graph
    // rather than the one this attempt started with.
    _blob = row.blob;
    // Adopt the server's wrap set, but never LOSE a wrap this commit is
    // carrying. `addWrap` and the prune reach `_commit` with a locally built
    // set, and dropping it here would answer `true` after publishing the OLD
    // wraps — for a password change that means the row ends up openable only
    // by a password `resetPassword` is about to destroy, and the backup is
    // gone for good.
    final merged = [
      for (final w in row.wraps)
        if (!_retracted.contains(_wrapKey(w))) w,
    ];
    for (final mine in _wraps) {
      if (!merged.any((w) => w.kind == mine.kind && w.ct == mine.ct)) {
        merged.add(mine);
      }
    }
    _wraps = merged;
    return true;
  }

  static Uint8List? _decodeKey(String encoded) {
    try {
      final padded = encoded.padRight((encoded.length + 3) & ~3, '=');
      final bytes = base64Url.decode(padded);
      return bytes.length == 32 ? bytes : null;
    } on Object {
      return null;
    }
  }
}

/// Production upper bound of the random delay before a store-driven upload.
const Duration kContactBackupUploadJitter = Duration(hours: 6);

import 'dart:async';
import 'dart:convert';

import '../../models/profile_photo.dart';
import '../../models/user_model.dart';
import '../../utils/e2e_persistent_diag.dart';
import '../../utils/message_ids.dart';
import '../encryption/content_kv.dart';
import '../encryption/content_kv_opener_stub.dart'
    if (dart.library.io) '../encryption/content_kv_opener_io.dart'
    show contactStoreAccepts;
import '../encryption/session_cross_context_lock.dart';
import 'contact_record.dart';

part 'contact_store_alive.dart';
part 'contact_store_ended.dart';
part 'contact_store_inbox.dart';
part 'contact_store_lookups.dart';
part 'contact_store_owed_deletes.dart';
part 'contact_store_notifiers.dart';
part 'contact_store_siblings.dart';

/// The store could not be opened for this session. [stage] names the first
/// check that failed; the caller records it and runs WITHOUT local contacts
/// (the server lists still fill the UI while the legacy path exists).
class ContactStoreUnavailable implements Exception {
  const ContactStoreUnavailable(this.stage);

  final String stage;

  @override
  String toString() => 'ContactStoreUnavailable($stage)';
}

/// The client-owned contact list (metadata-privacy design §4.1): one
/// [ContactRecord] per peer, persisted under the account's `e2e_<uid>_`
/// namespace in the platform content store, so the app knows its contacts
/// with no server round trip — and, after Phase 4, with no server copy at
/// all.
///
/// Storage rules, each load-bearing:
///  * The backend is the SAME [ContentKv] the message cache uses, handed in
///    by `EncryptionService.contentKv` — never a second opener call. That keeps the
///    memo, the rejected-open retry and the test seams in one place, and on
///    web it inherits the locked-passcode rethrow (a locked vault must not
///    write contacts in cleartext any more than messages).
///  * On a phone the store REFUSES anything but the SQLCipher backend
///    ([contactStoreAccepts]): prefs is cleartext XML. The Android opener no
///    longer falls back to prefs (hardening A3); this is the second lock.
///  * Keys `e2e_<uid>_contact_v1_<peerUserId>` (+ `…_self`) sit INSIDE the
///    `e2e_<uid>_` namespace so account deletion's `clearAllKeys` sweeps them;
///    no other clear/erase path touches that prefix.
///  * An undecodable row (a `v` this build cannot read, a web row whose seal
///    key was lost, garbage) is UNDETERMINED: skipped, counted, never
///    deleted, and never turned into "no contacts". The first server list or
///    the PR2.4 restore rewrites it.
///  * A person taken out ([remove]) leaves a MARK in the row
///    ([ContactRecord.isMark]), so a restore of an older copy can tell "taken
///    out here" from "lost here" (`contact_store_ended.dart`). The mark is
///    the row, so it goes with the store it speaks of.
///  * Every write is read-modify-write under ONE cross-context lock per
///    account (web tabs) and one in-process queue (everywhere), re-reading
///    ground truth inside the lock so a concurrent tab's write is never
///    clobbered.
class ContactStore {
  ContactStore({
    required Future<ContentKv> Function() open,
    UserModel? Function()? selfProfile,
    SessionCrossContextLockRunner lock = runSessionCrossContextLocked,
    bool Function(ContentKv kv) accepts = contactStoreAccepts,
    DateTime Function()? now,
  }) : _open = open,
       _selfProfile = selfProfile,
       _lock = lock,
       _accepts = accepts,
       _now = now ?? DateTime.now;

  final Future<ContentKv> Function() _open;

  /// The signed-in account's own profile (the auth session's), consulted at
  /// [open] so [self] is known from the first session on — a brand-new
  /// account has pending requests to hydrate long before its first
  /// `conversationsList` (the only wire that otherwise names us).
  final UserModel? Function()? _selfProfile;
  final SessionCrossContextLockRunner _lock;
  final bool Function(ContentKv kv) _accepts;
  final DateTime Function() _now;

  static String keyPrefix(int userId) => 'e2e_${userId}_contact_v1_';
  static String recordKey(int userId, int peerUserId) =>
      '${keyPrefix(userId)}$peerUserId';
  static String selfKey(int userId) => '${keyPrefix(userId)}self';
  static String lockName(int userId) => 'fireplace-contacts-$userId';

  /// This DEVICE's box request queue (metadata-privacy PR3.1, design §4.4).
  /// Deliberately OUTSIDE [keyPrefix]: every `contact_v1_` row is copied
  /// verbatim by the history file backup and read as a peer by the sweeps,
  /// and this row holds per-device private halves — a second install of the
  /// account importing it would take over this device's request queue.
  /// Inside `e2e_<uid>_`, so account deletion's `clearAllKeys` sweeps it; a
  /// sealed family on web (`SealedWebContentKv`).
  static String requestQueueKey(int userId) => 'e2e_${userId}_boxreq_v1';
  static const int requestQueueVersion = 1;

  /// This device's box SELF-queue and its siblings' addresses (PR3.1 sibling
  /// queues, `contact_store_siblings.dart`): outside [keyPrefix] for the
  /// [requestQueueKey] reasons, and no backup carries it (decision 28).
  static String siblingsKey(int userId) => 'e2e_${userId}_boxsib_v1';

  /// The next local message id (decision 14). Plain: it names no one. Bumped
  /// under the account's cross-context lock and never lowered, so an id is
  /// never handed out twice — not after its record is deleted, expired or
  /// retired, not by two web tabs, and not across a device life (issue
  /// #208: the fresh-start wipe keeps this row).
  static String localIdCounterKey(int userId) => 'e2e_${userId}_boxlid_v1';

  /// Queues of an ended device life still owed a box delete (issue #208,
  /// `contact_store_owed_deletes.dart`): the fresh-start wipe keeps this row
  /// so the next life deletes them; a sealed family on web.
  static String owedQueueDeletesKey(int userId) => 'e2e_${userId}_boxgone_v1';

  /// Which normal inbound queues have an active box push notifier, and for
  /// which push target (E9, `contact_store_notifiers.dart`): outside
  /// [keyPrefix] for the [requestQueueKey] reasons; no backup carries it.
  static String notifiersKey(int userId) => 'e2e_${userId}_boxntf_v1';
  static const int notifiersVersion = 1;

  /// When each sibling was last heard and sent `alive`, and which the user
  /// kept (decisions 101 B and 103, `contact_store_alive.dart`): outside
  /// [keyPrefix] for the [requestQueueKey] reasons; no backup carries it.
  static String siblingAliveKey(int userId) => 'e2e_${userId}_boxalive_v1';
  static const int siblingAliveVersion = 1;

  /// When each FRIEND was last looked up by handle for its request queues
  /// (decision 120's 24 h bound, E114n, `contact_store_lookups.dart`): outside
  /// [keyPrefix] for the [requestQueueKey] reasons; no backup carries it, and
  /// it never leaves the device. Inside `e2e_<uid>_`, so account deletion
  /// sweeps it; a sealed family on web.
  static String friendLookupKey(int userId) => 'e2e_${userId}_boxlook_v1';
  static const int friendLookupVersion = 1;

  int? _userId;
  ContentKv? _kv;
  final Map<int, ContactRecord> _records = <int, ContactRecord>{};

  /// Who was taken out on this device, and when: the rows that are a mark.
  /// Only the restore asks (`contact_store_ended.dart`).
  final Map<int, DateTime> _ended = <int, DateTime>{};
  UserModel? _self;
  bool _selfPending = false;
  ContactQueue? _requestQueue;
  bool _requestQueueUnsupported = false;

  /// The one-row books ([_BookRow]), each in its own part file. [open] loads
  /// and [close] resets every one in [_bookRows], in this order.
  final _siblingRow = _BookRow<_SiblingBook>(
    key: siblingsKey,
    empty: _SiblingBook.empty,
    decode: _SiblingBook.decode,
    encode: (book) => jsonEncode(book.toJson()),
    write: _BookWrite.whenEncodingDiffers,
  );
  final _notifierRow = _BookRow<_NotifierBook>(
    key: notifiersKey,
    empty: _NotifierBook.empty,
    decode: _NotifierBook.decode,
    encode: (book) => book.encode(),
    write: _BookWrite.always,
  );
  final _aliveRow = _BookRow<_AliveBook>(
    key: siblingAliveKey,
    empty: _AliveBook.empty,
    decode: _AliveBook.decode,
    encode: (book) => book.encode(),
    write: _BookWrite.whenEncodingDiffers,
  );
  final _lookupRow = _BookRow<_LookupBook>(
    key: friendLookupKey,
    empty: _LookupBook.empty,
    decode: _LookupBook.decode,
    encode: (book) => book.encode(),
    write: _BookWrite.unlessSameBook,
  );

  /// Only `key`, `loader` and `reset` may be read through this list: `encode`
  /// and `decode` take `T`, so reaching them through `_BookRow<Object>` would
  /// throw a `TypeError`. They go through the typed field, in `_updateBook`.
  late final List<_BookRow<Object>> _bookRows = [
    _siblingRow,
    _notifierRow,
    _aliveRow,
    _lookupRow,
  ];

  int _undetermined = 0;

  /// The box delivery journal ([BoxInboxEntry]), keyed `rid.id`.
  final Map<String, BoxInboxEntry> _inbox = <String, BoxInboxEntry>{};
  Future<void> _queue = Future<void>.value();

  /// Bumped by [open] and [close]. A queued mutation captures it and refuses
  /// to run — or to touch the RAM view — under a later session: the
  /// [ContentKv] instance survives logout → login, so identity alone cannot
  /// tell the sessions apart.
  int _generation = 0;

  /// Fired once after any mutation that actually CHANGED a row on disk —
  /// never for a reconcile that found everything already equal, which is
  /// what most reconnects are.
  ///
  /// PR2.4's backup upload hangs off this: making the upload change-driven
  /// rather than timer-driven is what stops an empty or unopened store from
  /// ever overwriting a good server row, because a store nobody wrote to
  /// emits nothing.
  void Function()? onChanged;

  bool get isOpen => _kv != null;
  int? get userId => _userId;

  /// Completes when every mutation queued so far has settled (committed,
  /// refused, or skipped). Provider write-through is fire-and-forget; this is
  /// for the callers that need the disk to agree first — the PR2.4 backup
  /// upload, and tests.
  Future<void> get settled => _queue;

  /// This account's own profile as last written by [setSelf]; needed to build
  /// a `ConversationModel` (which names both parties) offline.
  UserModel? get self => _self;

  /// Rows present on disk that this build could not read at [open].
  int get undeterminedCount => _undetermined;

  List<ContactRecord> get all => List.unmodifiable(_records.values);

  ContactRecord? byUserId(int peerUserId) => _records[peerUserId];

  /// This device's request queue as last read or claimed; null when there is
  /// none, or the stored row is unreadable (replaceable) or a newer build's.
  ContactQueue? get requestQueue => _requestQueue;

  /// A NEWER build wrote the request-queue row: it is never overwritten.
  bool get requestQueueUnsupported => _requestQueueUnsupported;

  /// Opens the store for [userId] and loads every readable record. Throws
  /// [ContactStoreUnavailable]; a thrown open leaves the store closed. An
  /// open that a [close] (re-lock, logout) overtakes while it is awaiting
  /// finishes CLOSED rather than binding to a store the close revoked.
  Future<void> open(int userId) async {
    close();
    final generation = _generation;
    final ContentKv kv;
    try {
      kv = await _open();
    } on ContentStoreUnavailable catch (e) {
      throw ContactStoreUnavailable(e.locked ? 'locked' : e.stage);
    } on Object {
      throw const ContactStoreUnavailable('open');
    }
    if (!_accepts(kv)) throw const ContactStoreUnavailable('backend');

    final Map<String, Object?> rows;
    try {
      rows = await _readWhere(
        kv,
        (key) =>
            key.startsWith(keyPrefix(userId)) ||
            key == requestQueueKey(userId) ||
            _bookRows.any((row) => key == row.key(userId)) ||
            key.startsWith(_inboxPrefix(userId)),
      );
    } on Object {
      throw const ContactStoreUnavailable('read');
    }

    final prefix = keyPrefix(userId);
    final self = selfKey(userId);
    var undetermined = 0;
    final loaded = <int, ContactRecord>{};
    final ended = <int, DateTime>{};
    final request = _decodeRequest(rows.remove(requestQueueKey(userId)));
    final books = [
      for (final row in _bookRows) row.loader(rows.remove(row.key(userId))),
    ];
    final inbox = _takeInbox(rows, userId);
    _DecodedSelf? selfRow;
    for (final entry in rows.entries) {
      final key = entry.key;
      final value = entry.value;
      if (value is! String) {
        undetermined++;
        continue;
      }
      if (key == self) {
        selfRow = _decodeSelf(value);
        if (selfRow == null) undetermined++;
        continue;
      }
      final peerId = int.tryParse(key.substring(prefix.length));
      final row = peerId == null
          ? const _Decoded(null)
          : _decode(value, peerId);
      if (row.record case final record?) {
        loaded[peerId!] = record;
      } else if (row.endedAt case final at?) {
        ended[peerId!] = at;
      } else {
        undetermined++;
      }
    }
    if (undetermined > 0) {
      E2ePersistentDiag.record('CONTACT_STORE_UNDETERMINED', {
        'count': undetermined,
      });
    }

    if (_generation != generation) return;
    _generation++;
    _userId = userId;
    _kv = kv;
    _self = selfRow?.user;
    _selfPending = selfRow?.pending ?? false;
    _requestQueue = request.queue;
    _requestQueueUnsupported = request.unsupported;
    for (final adopt in books) {
      adopt();
    }
    _undetermined = undetermined;
    _inbox
      ..clear()
      ..addAll(inbox);
    _records
      ..clear()
      ..addAll(loaded);
    _ended
      ..clear()
      ..addAll(ended);
    final profile = _selfProfile?.call();
    if (profile != null && profile.id == userId) {
      // The auth profile never holds the end-to-end photo (the server does
      // not know it): the stored reference stays unless the profile names a
      // newer one.
      final merged = _mergeSelf(profile, _self?.avatar);
      _self = merged;
      unawaited(setSelf(merged));
    }
    _tellSelfAvatar();
  }

  /// Told this account's own photo reference (a photo, the cleared state or
  /// none) after the store opens and after every change of it: what the
  /// screens that show "me" read. Never throws into a store write.
  void Function(ProfilePhotoRef? avatar)? onSelfAvatarChanged;

  void _tellSelfAvatar() {
    try {
      onSelfAvatarChanged?.call(_self?.avatar);
    } on Object {
      // A listener must never be able to fail the store.
    }
  }

  /// Forgets the in-RAM view. Nothing on disk is touched.
  void close() {
    _generation++;
    _userId = null;
    _kv = null;
    _self = null;
    _selfPending = false;
    _requestQueue = null;
    _requestQueueUnsupported = false;
    for (final row in _bookRows) {
      row.reset();
    }
    _undetermined = 0;
    _records.clear();
    _ended.clear();
    _inbox.clear();
  }

  /// Read-modify-write of one record. [mutate] sees the record as it is ON
  /// DISK right now (null when absent or unreadable) and returns the record
  /// to keep, or null to leave the row untouched. Returns whether every
  /// write committed; an unchanged record is reported committed without
  /// touching the store.
  Future<bool> update(
    int peerUserId,
    ContactRecord? Function(ContactRecord? current) mutate,
  ) => reconcile([peerUserId], (_, current) => mutate(current));

  /// [record] with [idk] on every address it holds untagged, else null (no
  /// write). Both lists: the addresses a friend handed us and the request
  /// addresses a first contact served.
  static ContactRecord? _tagged(ContactRecord record, String idk) {
    final origin = record.boxOrigin;
    final outboundUntagged = record.outbound.any((o) => o.idk == null);
    final servedUntagged = origin?.addresses.any((a) => a.idk == null) ?? false;
    if (!outboundUntagged && !servedUntagged) return null;
    ContactOutbound tag(ContactOutbound o) =>
        o.idk == null ? o.copyWith(idk: idk) : o;
    return record.copyWith(
      outbound: [for (final o in record.outbound) tag(o)],
      boxOrigin: servedUntagged
          ? origin!.copyWith(
              addresses: [for (final a in origin.addresses) tag(a)],
            )
          : null,
    );
  }

  /// Stamp-before-move and first-pin tagging: [peerUserId]'s untagged
  /// addresses get [idk] (the anchor they were learned under: the OLD one
  /// when the anchor is about to move, the new pin at a first pin). One
  /// store update, idempotent; true when the write committed (or there was
  /// nothing to write), false for a closed store or a failed write.
  Future<bool> stampUntaggedAddresses(int peerUserId, String idk) =>
      update(peerUserId, (current) {
        return current == null ? null : _tagged(current, idk);
      });

  /// The one migration: every FRIEND whose anchor is pinned ([anchorOf],
  /// null when none) has its untagged addresses tagged with it; a friend
  /// with no anchor yet is tagged at its first pin
  /// ([stampUntaggedAddresses]). Idempotent and PER RECORD: one update per
  /// changed record, each guarded on its own, so a record whose write is
  /// refused (or throws) never stops the others; it stays untagged (closed
  /// for messages) and the next run retries it. True when every record is
  /// tagged.
  Future<bool> tagUntaggedAddresses(
    String? Function(int peerId) anchorOf,
  ) async {
    final due = [
      for (final r in all)
        if (r.state == ContactState.friend &&
            anchorOf(r.userId) != null &&
            _tagged(r, '') != null)
          r.userId,
    ];
    var complete = true;
    for (final peerId in due) {
      try {
        final ok = await update(peerId, (current) {
          final anchor = anchorOf(peerId);
          if (current == null || anchor == null) return null;
          if (current.state != ContactState.friend) return null;
          return _tagged(current, anchor);
        });
        if (!ok) complete = false;
      } on Object {
        complete = false;
      }
    }
    return complete;
  }

  /// Decision B, the re-announce: our own queues for a friend forget what
  /// was acknowledged or handed (so the handoff pass finds them due again)
  /// and the record's [ContactRecord.reannounced] is set, in ONE write per
  /// record. [everyone]: every friend (our identity was re-minted while the
  /// store was kept); otherwise only the records a build before this one
  /// wrote (`reannounced` false: the one-time upgrade). Returns the friends
  /// whose record changed and whether every write committed.
  Future<({List<int> changed, bool complete})> reannounceOwn({
    required bool everyone,
  }) async {
    final due = [
      for (final r in all)
        if (r.state == ContactState.friend && (everyone || !r.reannounced))
          r.userId,
    ];
    final changed = <int>[];
    var complete = true;
    for (final peerId in due) {
      var touched = false;
      try {
        final ok = await update(peerId, (current) {
          if (current == null || current.state != ContactState.friend) {
            return null;
          }
          if (!everyone && current.reannounced) return null;
          final queues = [
            for (final q in current.queues)
              q.withoutHandoffState(quiet: !everyone),
          ];
          final cleared = [
            for (var i = 0; i < queues.length; i++)
              if (!identical(queues[i], current.queues[i])) i,
          ].isNotEmpty;
          if (!cleared && current.reannounced) return null;
          touched = cleared;
          return current.copyWith(queues: queues, reannounced: true);
        });
        if (!ok) {
          complete = false;
        } else if (touched) {
          changed.add(peerId);
        }
      } on Object {
        complete = false;
      }
    }
    return (changed: changed, complete: complete);
  }

  /// [update] for a whole server list, plus the membership decision, in ONE
  /// lock over ONE ground-truth read: every listed peer goes through
  /// [mutate]; every OTHER readable record on disk goes through [sweep],
  /// which returns null to remove it, the record itself to keep it, or a
  /// rewritten one. Deciding membership here — on disk state, inside the
  /// lock — is what keeps two list events that land in one I/O window from
  /// pruning on a RAM view the first event has not yet updated.
  ///
  /// A `conversationsList` of fifty peers on a reconnect costs one
  /// enumeration and zero seals: only rows whose JSON changed are written.
  ///
  /// A row a NEWER build wrote (`v` above [ContactRecord.currentVersion]) is
  /// neither rewritten nor swept — it may hold material this build cannot
  /// see. Any other unreadable row (lost seal key, garbage) is replaced when
  /// a mutation names its peer: the server payload is strictly more than the
  /// nothing it held.
  ///
  /// A mark ([ContactRecord.isMark]) is nobody: [mutate] gets null for it,
  /// and what it returns replaces it; [sweep] never sees one. A record that
  /// comes out as one is written as one, stripped and stamped now; a [sweep]
  /// that returns null leaves none.
  Future<bool> reconcile(
    Iterable<int> peerUserIds,
    ContactRecord? Function(int peerUserId, ContactRecord? current) mutate, {
    ContactRecord? Function(ContactRecord unlisted)? sweep,
  }) => _reconcile(
    peerUserIds,
    (peerId, current) => mutate(peerId, current.record),
    sweep: sweep,
  );

  /// [reconcile], with the row as it was read: a mark told from no row.
  Future<bool> _reconcile(
    Iterable<int> peerUserIds,
    ContactRecord? Function(int peerUserId, _Decoded current) mutate, {
    ContactRecord? Function(ContactRecord unlisted)? sweep,
  }) {
    final kv = _kv;
    final userId = _userId;
    final generation = _generation;
    if (kv == null || userId == null) return Future.value(false);
    final ids = peerUserIds.toList(growable: false);
    if (ids.isEmpty && sweep == null) return Future.value(true);
    return _serial(
      () => _lock(lockName(userId), () async {
        if (_generation != generation) return false;
        final rows = await _readNamespace(kv, userId);
        final prefix = keyPrefix(userId);
        var ok = true;

        Future<void> write(int peerId, String key, ContactRecord kept) async {
          final next = kept.isMark ? _markOf(kept) : kept;
          final encoded = jsonEncode(next.toJson());
          if (encoded != rows[key]) {
            if (!await kv.setString(key, encoded)) {
              ok = false;
              return;
            }
            _mutated = true;
          }
          if (_generation == generation) _hold(peerId, next);
        }

        Future<void> erase(int peerId, String key) async {
          if (!await kv.remove(key)) {
            ok = false;
            return;
          }
          _mutated = true;
          if (_generation == generation) _records.remove(peerId);
        }

        final listed = ids.toSet();
        for (final peerId in ids) {
          final key = recordKey(userId, peerId);
          final current = _decode(rows[key], peerId);
          if (current.unsupported) continue;
          final next = mutate(peerId, current);
          if (next != null) await write(peerId, key, next);
        }

        if (sweep == null) return ok;
        for (final entry in rows.entries) {
          final peerId = int.tryParse(entry.key.substring(prefix.length));
          if (peerId == null || listed.contains(peerId)) continue;
          final current = _decode(entry.value, peerId).record;
          if (current == null) continue;
          final next = sweep(current);
          if (next == null) {
            await erase(peerId, entry.key);
          } else if (!identical(next, current)) {
            await write(peerId, entry.key, next);
          }
        }
        return ok;
      }),
    );
  }

  /// Takes the person out: ONE write puts the mark ([ContactRecord.mark]) in
  /// place of the record and of all it held, so no kill leaves neither.
  /// Taking out somebody with no record succeeds and marks nobody.
  Future<bool> remove(int peerUserId) {
    final generation = _generation;
    return _reconcile([peerUserId], (_, current) {
      final shown = _generation == generation ? _records[peerUserId] : null;
      final record = current.record ?? (current.endedAt == null ? shown : null);
      if (record == null) {
        // Another tab took out the person this view still shows.
        if (shown != null) _records.remove(peerUserId);
        return null;
      }
      return record.copyWith(state: ContactState.former, queues: const []);
    });
  }

  /// Records this account's own profile (see [self]).
  Future<bool> setSelf(UserModel user) {
    final kv = _kv;
    final userId = _userId;
    if (kv == null || userId == null || user.id != userId) {
      return Future.value(false);
    }
    final generation = _generation;
    return _serial(
      () => _lock(lockName(userId), () async {
        if (_generation != generation) return false;
        final key = selfKey(userId);
        // The photo state is the photo path's, never a profile refresh's:
        // what is on disk wins unless the new profile names a newer one.
        final onDisk = _decodeSelf(kv.getString(key));
        final merged = _mergeSelf(user, onDisk?.user.avatar);
        final pending = onDisk?.pending ?? false;
        final encoded = jsonEncode(_selfToJson(merged, pending: pending));
        if (kv.getString(key) != encoded) {
          if (!await kv.setString(key, encoded)) return false;
          _mutated = true;
        }
        if (_generation == generation) {
          _self = merged;
          _selfPending = pending;
          _tellSelfAvatar();
        }
        return true;
      }),
    );
  }

  /// This account's own photo as the self row holds it: the reference (a
  /// cleared one included) and whether a frame to a friend or sibling is
  /// still owed (`pending`).
  SelfPhotoState get selfPhoto =>
      (avatar: _self?.avatar, pending: _selfPending);

  /// Read-modify-write of [selfPhoto] on the self row, seen as it is ON
  /// DISK. [mutate] returns the state to keep, or null to leave it. False
  /// when there is no self row to hold it or the write did not commit.
  Future<bool> updateSelfPhoto(
    SelfPhotoState? Function(SelfPhotoState current) mutate,
  ) {
    final kv = _kv;
    final userId = _userId;
    if (kv == null || userId == null) return Future.value(false);
    final generation = _generation;
    return _serial(
      () => _lock(lockName(userId), () async {
        if (_generation != generation) return false;
        final key = selfKey(userId);
        final row = (await _readWhere(kv, (k) => k == key))[key];
        final onDisk = row is String ? _decodeSelf(row) : null;
        final base = onDisk?.user ?? _self;
        if (base == null) return false;
        final next = mutate((
          avatar: base.avatar,
          pending: onDisk?.pending ?? _selfPending,
        ));
        if (next == null) return true;
        final user = next.avatar == null
            ? base.copyWith(clearAvatar: true)
            : base.copyWith(avatar: next.avatar);
        final encoded = jsonEncode(_selfToJson(user, pending: next.pending));
        if (row != encoded) {
          if (!await kv.setString(key, encoded)) return false;
          _mutated = true;
        }
        if (_generation == generation) {
          _self = user;
          _selfPending = next.pending;
          _tellSelfAvatar();
        }
        return true;
      }),
    );
  }

  /// [profile] with the photo reference that is newer: [held] (the one
  /// already kept) unless the profile names a strictly higher counter.
  static UserModel _mergeSelf(UserModel profile, ProfilePhotoRef? held) {
    final named = profile.avatar;
    if (named != null && named.supersedes(held)) return profile;
    if (held == null) return profile;
    return profile.copyWith(avatar: held);
  }

  /// Stores [candidate] as this device's request queue UNLESS a readable one
  /// is already on disk — another tab of this device claimed first — in
  /// which case that one is kept and returned; the caller deletes its own
  /// from the box, so exactly one queue is ever published per device. Null
  /// when nothing could be decided: the store is closed, the write did not
  /// commit, or a newer build owns the row.
  ///
  /// Never fires [onChanged]: the contact backup does not carry this row.
  Future<ContactQueue?> claimRequestQueue(ContactQueue candidate) {
    final kv = _kv;
    final userId = _userId;
    if (kv == null || userId == null) return Future.value();
    final generation = _generation;
    ContactQueue? kept;
    return _serial(
      () => _lock(lockName(userId), () async {
        if (_generation != generation) return false;
        final key = requestQueueKey(userId);
        final current = _decodeRequest(
          (await _readWhere(kv, (k) => k == key))[key],
        );
        if (current.unsupported) return false;
        final onDisk = current.queue;
        if (onDisk == null) {
          final encoded = jsonEncode({
            'v': requestQueueVersion,
            'queue': candidate.toJson(),
          });
          if (!await kv.setString(key, encoded)) return false;
        }
        kept = onDisk ?? candidate;
        if (_generation == generation) _requestQueue = kept;
        return true;
      }),
    ).then((ok) => ok ? kept : null);
  }

  /// Forgets the request queue [rid] — the box refused it (deleted or
  /// reaped), so its sid must never be published again. A row holding a
  /// DIFFERENT queue (another tab already replaced it) is left alone.
  Future<bool> dropRequestQueue(String rid) {
    final kv = _kv;
    final userId = _userId;
    if (kv == null || userId == null) return Future.value(false);
    final generation = _generation;
    return _serial(
      () => _lock(lockName(userId), () async {
        if (_generation != generation) return false;
        final key = requestQueueKey(userId);
        final current = _decodeRequest(
          (await _readWhere(kv, (k) => k == key))[key],
        );
        if (current.unsupported) return false;
        if (current.queue?.rid == rid && !await kv.remove(key)) return false;
        if (_generation == generation && _requestQueue?.rid == rid) {
          _requestQueue = null;
        }
        return true;
      }),
    );
  }

  /// Read-modify-write of one book row under the account lock, from GROUND
  /// TRUTH. [mutate] returns the book to keep, or null to refuse (the RAM
  /// view then takes what is on disk). False when nothing could be written:
  /// closed, uncommitted, or — telling [onRefused] — a newer build's row or
  /// a refusing [mutate]. Whether a kept book is written is the row's
  /// [_BookWrite]. Never fires [onChanged]: no backup carries a book.
  Future<bool> _updateBook<T extends Object>(
    _BookRow<T> row,
    T? Function(T current) mutate, {
    void Function()? onRefused,
  }) {
    final kv = _kv;
    final userId = _userId;
    if (kv == null || userId == null) return Future.value(false);
    final generation = _generation;
    return _serial(
      () => _lock(lockName(userId), () async {
        if (_generation != generation) return false;
        final key = row.key(userId);
        final raw = (await _readWhere(kv, (k) => k == key))[key];
        final current = row.decode(raw);
        if (current == null) {
          onRefused?.call();
          return false;
        }
        final next = mutate(current);
        if (next == null) {
          onRefused?.call();
          if (_generation == generation) row.book = current;
          return false;
        }
        // Encoded ONCE: the compare and the write take the same string, as
        // each hand-written book did (`jsonEncode` of the sibling book is not
        // free).
        final encoded = row.encode(next);
        final write = switch (row.write) {
          _BookWrite.always => true,
          _BookWrite.whenEncodingDiffers => encoded != raw,
          _BookWrite.unlessSameBook =>
            !identical(next, current) && encoded != raw,
        };
        if (write && !await kv.setString(key, encoded)) return false;
        if (_generation == generation) row.book = next;
        return true;
      }),
    );
  }

  /// In-process serialization: the native lock runner is a pass-through, and
  /// two overlapping list events (friends + conversations at connect) must not
  /// interleave their read-then-write on the same rows. A mutation that
  /// THROWS (an enumeration failure under the lock, a refused Web Lock)
  /// answers `false` like a refused commit — every provider call site is
  /// fire-and-forget, so a rejection would otherwise surface as an unhandled
  /// async error and the store would go stale without a trace.
  Future<bool> _serial(Future<bool> Function() action) {
    final run = _queue
        .then((_) {
          _mutated = false;
          return action();
        })
        .then<bool>(
          (ok) => ok,
          onError: (Object e) {
            E2ePersistentDiag.record('CONTACT_STORE_WRITE_FAILED', {
              'error': e.runtimeType.toString(),
            });
            return false;
          },
        )
        .then<bool>((ok) {
          // AFTER the queue slot's work, so a listener that reads the store
          // (the backup upload does) sees the committed view, and a listener
          // that throws cannot poison the mutation's own result.
          if (_mutated) {
            _mutated = false;
            try {
              onChanged?.call();
            } on Object {
              // A backup scheduler must never be able to fail a write.
            }
          }
          return ok;
        });
    _queue = run.then<void>((_) {});
    return run;
  }

  /// Set by the mutators when a row actually changed on disk; read and reset
  /// by [_serial]. Safe as one field because [_serial] is the only runner and
  /// it is strictly serial.
  bool _mutated = false;

  /// Every row under this account's contact prefix, from GROUND TRUTH where the
  /// backend has a stale-able cache (web) and from the loaded view elsewhere.
  /// Never `reload()`: refilling the prefs cache across an await is the
  /// 2026-07-29 incident class for every other family's in-flight write.
  static Future<Map<String, Object?>> _readNamespace(
    ContentKv kv,
    int userId,
  ) => _readWhere(kv, (key) => key.startsWith(keyPrefix(userId)));

  static Future<Map<String, Object?>> _readWhere(
    ContentKv kv,
    bool Function(String key) wanted,
  ) async {
    final snapshot = await kv.authoritativeSnapshot();
    if (snapshot != null) {
      return <String, Object?>{
        for (final e in snapshot.entries)
          if (wanted(e.key)) e.key: e.value,
      };
    }
    return <String, Object?>{
      for (final key in kv.getKeys())
        if (wanted(key)) key: kv.getString(key),
    };
  }

  /// The request-queue row: `queue` null with `unsupported` false = absent
  /// or unreadable (garbage, a web row whose seal key was lost) — replaceable,
  /// because a fresh queue plus a re-publish loses at most the requests
  /// waiting in the old one. `unsupported` = a newer build's row, off limits.
  static ({ContactQueue? queue, bool unsupported}) _decodeRequest(Object? raw) {
    if (raw is! String) return (queue: null, unsupported: false);
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return (queue: null, unsupported: false);
      }
      final v = decoded['v'];
      if (v is int && v > requestQueueVersion) {
        return (queue: null, unsupported: true);
      }
      final queue = ContactQueue.fromJson(
        decoded['queue'] as Map<String, dynamic>,
      );
      return (queue: queue, unsupported: false);
    } on Object {
      return (queue: null, unsupported: false);
    }
  }

  /// A row as this build sees it. `unsupported` = a newer build wrote it (or
  /// its body names another peer): present, opaque, and off limits to every
  /// mutation. `endedAt` = a mark ([ContactRecord.isMark]) and its moment.
  /// All three unset = absent or unreadable.
  static _Decoded _decode(Object? raw, int peerUserId) {
    if (raw is! String) return const _Decoded(null);
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return const _Decoded(null);
      final v = decoded['v'];
      if (v is int && v > ContactRecord.currentVersion) {
        return const _Decoded(null, unsupported: true);
      }
      final record = ContactRecord.fromJson(decoded);
      // The key names the peer; a body that disagrees is not this contact.
      if (record.userId != peerUserId) {
        return const _Decoded(null, unsupported: true);
      }
      return record.isMark
          ? _Decoded(null, endedAt: record.boxOrigin?.at ?? _longAgo)
          : _Decoded(record);
    } on Object {
      return const _Decoded(null);
    }
  }

  static _DecodedSelf? _decodeSelf(String? raw) {
    if (raw == null) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      return (
        user: UserModel.fromJson(
          decoded,
        ).copyWith(avatar: ProfilePhotoRef.fromJson(decoded['avatar'])),
        pending: decoded['avPending'] == true,
      );
    } on Object {
      return null;
    }
  }

  static Map<String, dynamic> _selfToJson(
    UserModel user, {
    required bool pending,
  }) => {
    'id': user.id,
    'username': user.username,
    'tag': user.tag,
    if (user.avatar != null) 'avatar': user.avatar!.toJson(),
    if (pending) 'avPending': true,
  };
}

/// What this account's own photo is on this device ([ContactStore.selfPhoto]).
typedef SelfPhotoState = ({ProfilePhotoRef? avatar, bool pending});

typedef _DecodedSelf = ({UserModel user, bool pending});

class _Decoded {
  const _Decoded(this.record, {this.unsupported = false, this.endedAt});

  final ContactRecord? record;
  final bool unsupported;
  final DateTime? endedAt;
}

/// When [ContactStore._updateBook] writes the book its mutate kept.
/// `always` writes even when the row already holds this encoding; the other
/// two skip that write. `whenEncodingDiffers` and `unlessSameBook` part only
/// when the mutate hands back the very book it got over an absent or
/// unreadable row: the first replaces it, the second leaves it.
enum _BookWrite {
  /// Every time, an identical encoding included (the notifier book).
  always,

  /// Unless the row already holds exactly this encoding: an absent or
  /// unreadable row is written even when the mutate changed nothing.
  whenEncodingDiffers,

  /// [whenEncodingDiffers], and never when the mutate handed back the very
  /// book it was given: an absent or unreadable row then stays as it is.
  unlessSameBook,
}

/// One single-row "book" of the store: a row outside
/// [ContactStore.keyPrefix] that holds one versioned JSON value, with its RAM
/// view. [decode] answers null for a NEWER build's row — off limits, never
/// overwritten, [unsupported] after [ContactStore.open] — and [empty] for an
/// absent or unreadable one, which is replaceable.
class _BookRow<T extends Object> {
  _BookRow({
    required this.key,
    required this.empty,
    required this.decode,
    required this.encode,
    required this.write,
  }) : book = empty;

  final String Function(int userId) key;
  final T empty;
  final T? Function(Object? raw) decode;
  final String Function(T book) encode;
  final _BookWrite write;

  /// The book as last read or written.
  T book;

  /// A NEWER build wrote the row found at open.
  bool unsupported = false;

  /// Decodes [raw] now; the returned call makes it the RAM view.
  void Function() loader(Object? raw) {
    final decoded = decode(raw);
    return () {
      book = decoded ?? empty;
      unsupported = decoded == null;
    };
  }

  void reset() {
    book = empty;
    unsupported = false;
  }
}

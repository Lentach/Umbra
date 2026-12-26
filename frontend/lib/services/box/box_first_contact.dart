import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../../models/profile_photo.dart';
import '../../utils/e2e_envelope.dart';
import '../../utils/message_ids.dart';
import '../contacts/contact_record.dart';
import '../contacts/contact_store.dart';
import 'box_friends.dart';
import 'queue_keys.dart';

/// What the messaging side needs from the box session for a first contact
/// (metadata-privacy slice (f)). `BoxSession` is the one implementation.
abstract interface class BoxFirstContactLink {
  /// The contact records a first contact makes ([BoxFirstContact]).
  BoxFirstContact get firstContact;

  /// Seals a request frame [body] to [to], a peer device's public request
  /// queue, and sends it: `BoxOutbox.deliver` for first contact, which also
  /// tells the box's "full" refusal apart ([BoxRequestSend.busy]).
  Future<BoxRequestSend> deliverRequest(ContactOutbound to, Uint8List body);

  /// Whether the box is there: every `subscribe` of its connection answered.
  bool get boxReady;

  /// True when it next turns [boxReady], false when this session ended first.
  Future<bool> whenBoxReady();

  /// This device's inbound queue for [userId] (a `pendingOut` record, E15b),
  /// created, stored and subscribed now — the address our request offers.
  /// Null when the box or the store refused.
  Future<ContactQueue?> firstContactQueue(int userId);

  /// [userId] became a friend over the box: the item-5 handoff pass runs and
  /// covers its devices from the request addresses the record holds (E15d).
  void firstContactFriend(int userId);

  /// The accept of [userId]'s request from its [deviceId] (E15d): the queue
  /// its request offered is stored as that device's address, acked, and
  /// ours handed into it with our [profile] (decision 55) — the item-5
  /// handoff's store → ack → hand-back, on a record already `friend`.
  /// [learnedUnder]: the identity the request was authenticated under, as in
  /// [BoxFriendLink.takeFriendHandoff].
  Future<FriendWrite> acceptFirstContact(
    int userId,
    int deviceId, {
    required String sid,
    required String sealPub,
    required E2eProfile profile,
    required String? learnedUnder,
  });

  /// A pending request of [userId]'s expired (E15i): this device's queues
  /// for it are deleted from the box, then the record is forgotten — kept
  /// when a queue could not be deleted now, so the next run tries again.
  Future<void> retireFirstContact(int userId);

  /// The end of a friendship made over the box (E15j): the record is over
  /// first, every queue this device holds for [userId] is owed its delete
  /// ([BoxFirstContact.letQueuesGo]), then the record goes — or, for a [block],
  /// stays as `blocked`, so the box drops its frames. All of it on this device;
  /// the box deletes the queues after that, and nobody waits for it.
  ///
  /// [began]: the record the end began with. An end waits for the network
  /// before it writes, so what stands for the person may be another by now
  /// (#468): a removal ends the friendship it began with and nothing else, not
  /// a new invitation of theirs and not a block. A block is about the person
  /// and always holds; for one who has no record any more it takes the name
  /// from [began] or [name].
  Future<void> endBoxFriendship(
    int userId, {
    required bool block,
    ContactRecord? began,
    ContactName? name,
  });

  /// Runs [send] while [to] counts as an address of [userId]: the queue an
  /// account hands us although we ended the friendship, which no record keeps
  /// (`FriendshipEnd.tellEnded`). The friend gate judges the write as any.
  Future<T> whileParting<T>(
    int userId,
    ContactOutbound to,
    Future<T> Function() send,
  );

  /// Offers what the journal holds of [userId] to the reader again, for what
  /// this device made of the account has changed; with [requests] only the
  /// first-contact requests that wait ([BoxFirstContact.waits]). Not to be
  /// awaited: a read may ask for it.
  void offerAgain(int userId, {bool requests = false});

  /// The request queues a handle lookup of friend [userId] served (E114b):
  /// where the item-5 handoff goes for a device that has handed us nothing,
  /// for this process. Replaces what an earlier lookup served.
  void takeServedAddresses(int userId, List<ContactOutbound> addresses);

  /// Decision 113, the account is being deleted: deletes every queue this
  /// device holds from the box — each contact's inbound queue, the
  /// self-queue and the ones it is retiring, and the request queue. Best
  /// effort: one the box does not confirm stays for its reaper (30 d).
  /// Tells nobody anything; the goodbyes are the caller's.
  Future<void> retireAccountQueues();
}

/// How a friend request sent from a search answer went (E15a): [sent] over
/// the box; [busy] — no device took it and the box refused for being full
/// (`quota_exceeded`: a request queue stops at the OPEN band; plan D2,
/// decision 145: the sender sees "servers are busy, try later"); [failed] —
/// anything else: the box could not take every frame, or some device on
/// either side is not on the box. Nothing is sent any other way.
enum FirstContactSend { sent, busy, failed }

/// What one first-contact request frame came to ([BoxFirstContactLink.deliverRequest]).
enum BoxRequestSend {
  /// The box stored it in the peer's request queue.
  taken,

  /// `quota_exceeded`: the box is full (a request queue stops at the open
  /// band, plan D2).
  busy,

  /// Anything else: another refusal, no answer, a seal that failed.
  failed,
}

/// How accepting a box request went (E15d, decision 53): [unverified] — the
/// accept-time lookup did not vouch for the key the request carries, so it
/// was dropped unaccepted; [failed] — nothing could be decided now (no
/// answer, the box or E2E not ready), and the request stays.
enum FirstContactAccept { accepted, unverified, failed }

/// What a first contact's request CLAIMS its sender is, carried outside
/// Signal (`BoxFrame.carriedClaim`): unauthenticated until the accept-time
/// lookup (decision 53).
typedef FirstContactClaim = ({String username, String tag});

/// One device of an account as a search answer serves it: its CLAIMED
/// pre-key `bundle` (wire.md "First contact") and its `request` address,
/// null until that device publishes one (an app that predates the box).
typedef FirstContactDevice = ({
  int deviceId,
  Map<String, dynamic> bundle,
  ContactOutbound? request,
});

/// An account as `searchUsersResult` serves it to a first contact — or as a
/// sibling relays that answer (E15e, [toSiblingJson]): the server's word,
/// so what the old path would trust (the bundle's identity, the list the
/// `authorization` record signs).
class FirstContactPeer {
  const FirstContactPeer({
    required this.userId,
    required this.profile,
    required this.devices,
    this.authorization,
  });

  static final RegExp _boxId32 = RegExp(
    r'^[A-Za-z0-9_-]{42}[AEIMQUYcgkosw048]$',
  );

  /// Null for an entry naming no device (the server served nothing to
  /// reach, amendment (xlv)) or not shaped as the wire says.
  static FirstContactPeer? fromSearchEntry(Object? json) {
    if (json case {
      'id': final int userId,
      'username': final String username,
      'tag': final String tag,
      'devices': final List<Object?> rawDevices,
    }) {
      final devices = <FirstContactDevice>[];
      for (final raw in rawDevices) {
        if (raw case {
          'deviceId': final int deviceId,
          'bundle': final Map<String, dynamic> bundle,
        } when bundle['identityPublicKey'] is String) {
          final (sid, sealPub) = (raw['requestSid'], raw['sealPub']);
          devices.add((
            deviceId: deviceId,
            bundle: bundle,
            request:
                sid is String &&
                    sealPub is String &&
                    _boxId32.hasMatch(sid) &&
                    _boxId32.hasMatch(sealPub)
                ? ContactOutbound(
                    peerDeviceId: deviceId,
                    sid: sid,
                    sealPub: sealPub,
                    // The identity this served device's bundle carries: the
                    // key the lookup's answer was verified under.
                    idk: bundle['identityPublicKey'] as String,
                  )
                : null,
          ));
        }
      }
      if (devices.isEmpty) return null;
      final map = json as Map<String, dynamic>;
      final authorization = map['authorization'];
      return FirstContactPeer(
        userId: userId,
        profile: (username: username, tag: tag),
        devices: devices,
        authorization: authorization is Map<String, dynamic>
            ? authorization
            : null,
      );
    }
    return null;
  }

  final int userId;
  final FirstContactClaim profile;
  final List<FirstContactDevice> devices;

  /// The byte-exact `deviceList` record; null for an account never enrolled.
  final Map<String, dynamic>? authorization;

  /// The identity key every device's bundle carries; null when they
  /// disagree (§3: one identity per account — anything else is refused).
  String? get identityKey {
    final keys = {
      for (final d in devices) d.bundle['identityPublicKey'] as String,
    };
    return keys.length == 1 ? keys.single : null;
  }

  /// Every served device has a request address (E15a's peer half).
  bool get allOnBox => devices.every((d) => d.request != null);

  /// The request addresses the served devices published.
  List<ContactOutbound> get addresses => [
    for (final d in devices) ?d.request,
  ];

  /// Every served device's bundle WITHOUT its one-time pre-key, by device:
  /// what the contact record keeps to build a session later with no bundle
  /// fetch ([ContactBoxOrigin.bundles]). The searcher's own first session
  /// spends the one-time pre-key; any later one builds from the signed
  /// pre-key.
  Map<int, Map<String, dynamic>> get servedBundles => {
    for (final d in devices)
      d.deviceId: {
        for (final MapEntry(:key, :value) in d.bundle.entries)
          if (key != 'oneTimePreKeyId' && key != 'oneTimePreKeyPublic')
            key: value,
      },
  };

  /// The answer as a sibling gets it (E15e), in the search entry's own
  /// shape: every bundle as [servedBundles] keeps it.
  Map<String, dynamic> toSiblingJson() {
    final bundles = servedBundles;
    return {
      'id': userId,
      'username': profile.username,
      'tag': profile.tag,
      'authorization': authorization,
      'devices': [
        for (final d in devices)
          {
            'deviceId': d.deviceId,
            'bundle': bundles[d.deviceId],
            'requestSid': d.request?.sid,
            'sealPub': d.request?.sealPub,
          },
      ],
    };
  }
}

/// First contact over request queues (metadata-privacy PR3.1 slice (f),
/// owner decisions 52–55, engineering calls E15a–E15k in
/// `docs/plans/2026-09-25-metadata-pr31-remainder.md` § Item 7).
///
/// This half owns the contact records a request makes: a stranger's request
/// is KEPT undecrypted as a `pendingIn` record ([keep], E15c) — libsignal's
/// PreKey decrypt would pin whatever identity key the frame brings, so the
/// frame waits for the accept-time check — capped at [maxKept]; a decline
/// forgets it and tells nobody ([decline], decision 54); a pending request
/// either way ends [lifetime] after it began ([expired] / [forget], E15i).
class BoxFirstContact {
  BoxFirstContact({required ContactStore store, DateTime Function()? now})
    : _store = store,
      _now = now ?? DateTime.now;

  final ContactStore _store;
  final DateTime Function() _now;

  /// The most box requests kept at once: the request queue's own cap, so a
  /// flood evicts the oldest here as it does on the box.
  static const int maxKept = 50;

  /// A pending request ends after the box TTL: the queue it offers retires
  /// then (E15i).
  static const Duration lifetime = Duration(days: 30);

  static const int _maxUsername = 64;
  static const int _maxTag = 16;

  /// [userId]'s record as the store holds it now.
  ContactRecord? contactOf(int userId) => _store.byUserId(userId);

  /// This account's own profile as a request and an accept carry it
  /// (decision 55): the store's self row, seeded from the auth profile.
  /// Its photo is the end-to-end reference (decision 138) when there is a
  /// photo — never a cleared one. Null before the store knows it.
  E2eProfile? get ownProfile {
    final self = _store.self;
    if (self == null) return null;
    final avatar = self.avatar;
    return (
      username: self.username,
      tag: self.tag,
      avatar: avatar != null && avatar.hasPhoto ? avatar : null,
    );
  }

  /// A fresh search answer for [peer], a friendship or request made over
  /// the box (the list lookup of E15h): its devices' request addresses and
  /// served bundles replace the held ones, so a later session builds from
  /// the newest signed pre-key. Anything else a record is, is left alone.
  Future<bool> refreshServed(FirstContactPeer peer) => _store.update(
    peer.userId,
    (current) {
      final origin = current?.boxOrigin;
      if (current == null || origin == null) return null;
      return current.copyWith(
        boxOrigin: origin.copyWith(
          addresses: peer.addresses,
          bundles: peer.servedBundles,
        ),
      );
    },
  );

  /// The claim in [raw], or null for anything but `{u, g}` with two
  /// non-empty strings in bounds.
  static FirstContactClaim? parseClaim(String? raw) {
    if (raw == null) return null;
    final Object? json;
    try {
      json = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (json
        case {
          'u': final String username,
          'g': final String tag,
        }
        when username.isNotEmpty &&
            username.length <= _maxUsername &&
            tag.isNotEmpty &&
            tag.length <= _maxTag) {
      return (username: username, tag: tag);
    }
    return null;
  }

  /// The claim this account's own request carries.
  static String encodeClaim(FirstContactClaim claim) =>
      jsonEncode({'u': claim.username, 'g': claim.tag});

  static bool _boxRequest(ContactRecord record) =>
      record.isBoxRequest(ContactState.pendingIn);

  /// The most frames kept per requesting device: a re-sent request joins
  /// the earlier one, and a forged frame naming the account never REPLACES
  /// the real one (review), while a flood from one "device" stays bounded.
  static const int maxFramesPerDevice = 3;

  /// The most frames one request keeps, whichever devices they claim (the
  /// device id is an unauthenticated header, 1..100): the newest stay, as a
  /// device's own do. Forged frames may crowd a real one out (decision 57);
  /// they may not fill this device's storage (G5, BOX-KEPT-STORAGE).
  static const int maxFramesPerRequest = 6;

  /// The most Signal bytes one kept frame may carry. A real request — a
  /// PreKey message around the largest profile a request can hold — is
  /// about 800 B (measured on real Signal, G5); a larger frame is no
  /// request of ours and is not kept.
  static const int maxKeptSignalBytes = 4096;

  /// The Signal bytes every kept request together may hold; past it the
  /// oldest requests go, as past [maxKept].
  static const int maxKeptBytes = 256 * 1024;

  /// Keeps [userId]'s device [deviceId]'s request [signal] undecrypted
  /// under the [claim] it carries, with the journal's [localId] as the id
  /// its later decrypt is replayed under (an accept that fails after the
  /// decrypt reads the same plaintext again, never a spent ratchet). The
  /// frame and its claim are unauthenticated: a record that exists keeps
  /// its name and its frames, and the new one joins them — the newest
  /// [maxFramesPerDevice] of a device, [maxFramesPerRequest] of the request.
  /// False — nothing written — for a frame of more than
  /// [maxKeptSignalBytes], and for an account this device already stands
  /// with otherwise (E15c): a friend, a blocked one, one we asked (the
  /// caller reads that as an accept, E15f), one whose request the server
  /// carries, and a `former` contact — its queues are material no server
  /// can re-supply, and an unauthenticated frame must never be able to make
  /// it a request someone then declines or lets expire. Its age counts from
  /// [receivedAt]: one that waited in the journal ([waits]) lives no longer
  /// than the queue it offers.
  Future<bool> keep({
    required int userId,
    required int deviceId,
    required String signal,
    required FirstContactClaim claim,
    int? localId,
    DateTime? receivedAt,
  }) async {
    if (_signalBytes(signal) > maxKeptSignalBytes) return false;
    final at = receivedAt ?? _now();
    var kept = false;
    final ok = await _store.update(userId, (current) {
      final state = current?.state;
      // A request we sent that is no longer shown (decision 54: it expired
      // on our side) is not an ask any more: their request is a new one,
      // and the record keeps the old request's queues so they can still
      // be deleted (review of the 60-d sent lifetime).
      final lapsedAsk =
          current != null &&
          _pendingOverBox(current) &&
          state == ContactState.pendingOut &&
          !shownPending(current, _now());
      if (current != null && !_boxRequest(current) && !lapsedAsk) return null;
      final request = KeptRequest(
        deviceId: deviceId,
        signal: signal,
        at: at,
        localId: localId,
        claim: claim,
      );
      final origin = current?.boxOrigin;
      kept = true;
      if (current != null &&
          origin != null &&
          state == ContactState.pendingIn) {
        if (origin.kept.any((k) => k.signal == signal)) return null;
        final own = origin.kept.where((k) => k.deviceId == deviceId).length;
        var drop = own + 1 - maxFramesPerDevice;
        final joined = [
          for (final k in origin.kept)
            if (k.deviceId != deviceId || drop-- <= 0) k,
          request,
        ];
        final excess = joined.length - maxFramesPerRequest;
        return current.copyWith(
          boxOrigin: origin.copyWith(
            kept: excess > 0 ? joined.sublist(excess) : joined,
          ),
        );
      }
      // A new request — or theirs after ours lapsed, which keeps the name
      // our own search verified.
      return (current ??
              ContactRecord(
                userId: userId,
                username: claim.username,
                tag: claim.tag,
                state: ContactState.pendingIn,
              ))
          .copyWith(
            state: ContactState.pendingIn,
            boxOrigin: ContactBoxOrigin(at: at, kept: [request]),
          );
    });
    if (!ok || !kept) return false;
    await _trim();
    return true;
  }

  /// Drops the oldest box requests beyond [maxKept], and beyond
  /// [maxKeptBytes] of kept Signal bytes.
  Future<void> _trim() async {
    int bytesOf(ContactRecord r) =>
        r.boxOrigin!.kept.fold(0, (sum, k) => sum + _signalBytes(k.signal));
    final requests = [
      for (final r in _store.all)
        if (_boxRequest(r)) r,
    ]..sort((a, b) => a.boxOrigin!.at.compareTo(b.boxOrigin!.at));
    var count = requests.length;
    var bytes = requests.fold(0, (sum, r) => sum + bytesOf(r));
    final evicted = <int>[];
    for (final r in requests) {
      if (count <= maxKept && bytes <= maxKeptBytes) break;
      evicted.add(r.userId);
      count--;
      bytes -= bytesOf(r);
    }
    if (evicted.isNotEmpty) await drop(evicted);
  }

  /// Whether the request of somebody with [record] waits: of a friend that has
  /// handed us its queue, or of one we asked while this device holds no queue
  /// for them, because another device of ours asked or this one is about to.
  static bool _holdsBack(ContactRecord? record) =>
      record != null &&
      (record.state == ContactState.friend
          ? record.outbound.isNotEmpty
          : record.isBoxRequest(ContactState.pendingOut) &&
                record.queues.isEmpty);

  /// Whether [entry], a request of somebody this device lists as a friend,
  /// waits unread in the journal. They removed us and asked again, and their
  /// goodbye, on another queue, is not here yet: when it ends the friendship
  /// the request is offered again ([BoxFirstContactLink.offerAgain]). Until
  /// then it says nothing to anybody and ends nothing, for anyone can put one
  /// in a friend's name on the public queue.
  ///
  /// Not when that friend has handed us no queue yet: our other device
  /// accepted, and this is the request it accepted, read after its word. Of
  /// somebody we asked it waits while this device holds no queue for them.
  ///
  /// No longer than the box could still bring that goodbye, no larger than one
  /// that is kept, and the newest [maxFramesPerRequest] of a person and
  /// [maxKept] of everybody: the oldest beyond are finished here.
  Future<bool> waits(BoxInboxEntry entry) async {
    if (_now().difference(entry.receivedAt) > kBoxRedeliveryWindow ||
        _signalBytes(entry.signal ?? '') > maxKeptSignalBytes ||
        !_holdsBack(_store.byUserId(entry.peerUserId))) {
      return false;
    }
    final all = waiting();
    final theirs = waiting(entry.peerUserId);
    final over = {
      for (final (of, most) in [
        (theirs, maxFramesPerRequest),
        (all, maxKept),
      ])
        for (final e in of.take(max(0, of.length - most))) e.localId: e,
    };
    for (final MapEntry(:key, :value) in over.entries) {
      if (key != entry.localId) await dismiss(value);
    }
    return !over.containsKey(entry.localId);
  }

  /// The requests that wait ([waits]), of [userId] or of everybody, in the
  /// order they came.
  List<BoxInboxEntry> waiting([int? userId]) => [
    for (final e in _store.pendingInbox)
      if (e.viaRequestQueue &&
          e.carriedClaim != null &&
          (userId == null || e.peerUserId == userId) &&
          _holdsBack(_store.byUserId(e.peerUserId)))
        e,
  ];

  /// Whether a friendship with [userId] may have ended here in the time the
  /// box keeps a message ([ContactStoreEnded.tookOut]).
  bool tookOut(int userId) => _store.tookOut(userId);

  /// Whether our request to [userId] that offered the queue [name] is over: it
  /// went with them when they were taken out ([ContactStoreEnded.isOver]).
  bool isOver(int userId, String name) => _store.isOver(userId, name);

  /// Whether [entry] came before the friendship with its sender, a friend now,
  /// began here.
  bool cameBefore(BoxInboxEntry entry) {
    final friend = _store.byUserId(entry.peerUserId);
    final since = friend?.legacy.conversationCreatedAt;
    return friend?.state == ContactState.friend &&
        since != null &&
        entry.receivedAt.isBefore(since);
  }

  /// What came on our request queue in the name of [userId]'s [deviceId], a
  /// request apart, and is not finished, in the order it came.
  List<BoxInboxEntry> handoffs(int userId, int deviceId) => [
    for (final e in _store.pendingInbox)
      if (e.viaRequestQueue &&
          e.carriedClaim == null &&
          e.peerUserId == userId &&
          e.senderDeviceId == deviceId)
        e,
  ];

  /// What came from [userId] on a contact's queue and is not finished, in the
  /// order it came.
  List<BoxInboxEntry> unread(int userId) => [
    for (final e in _store.pendingInbox)
      if (e.peerUserId == userId &&
          !e.viaRequestQueue &&
          !e.viaSelfQueue &&
          e.signal != null)
        e,
  ];

  /// Finishes [entry], a request or a handoff that waited, unread.
  Future<void> dismiss(BoxInboxEntry entry) => _store.markInboxConsumed(entry);

  /// Every queue still held on a record nobody writes over any more, a
  /// `former` or a `blocked` one, goes from it to the owed deletes
  /// (`boxgone_v1`), and the `former` record goes: only so does a queue never
  /// serve two friendships, whose frames nothing could then tell apart. A
  /// build before this one left such records behind, and an end cut off by the
  /// end of the app leaves a `former` one, with or without a queue.
  ///
  /// The owed row is written BEFORE the record lets go of the only auth key,
  /// and never for a contact in any other state: a kill in between would
  /// delete the queue of a friend. False when a queue is still held: the store
  /// took a write no more.
  Future<bool> letQueuesGo([int? userId]) async {
    bool ended(ContactRecord r) =>
        r.state == ContactState.former ||
        r.state == ContactState.blocked && r.queues.isNotEmpty;
    var all = true;
    for (final record in [
      for (final r in _store.all)
        if ((userId == null || r.userId == userId) && ended(r)) r,
    ]) {
      final owed = {
        for (final q in record.queues)
          if (QueueKeys.authOf(q) != null) (rid: q.rid, key: q.authPriv),
      };
      final gone = {for (final q in record.queues) q.rid};
      all =
          (owed.isEmpty || await _store.addOwedQueueDeletes(owed)) &&
          await _store.reconcile(
            const [],
            (_, current) => current,
            sweep: (r) {
              if (r.userId != record.userId || !ended(r)) return r;
              final left = [
                for (final q in r.queues)
                  if (!gone.contains(q.rid)) q,
              ];
              return left.isEmpty && r.state == ContactState.former
                  ? null
                  : r.copyWith(queues: left);
            },
          ) &&
          all;
    }
    return all;
  }

  /// The Signal bytes of a `"{type}:{base64}"` frame, from its length.
  static int _signalBytes(String signal) {
    final chars = signal.length - signal.indexOf(':') - 1;
    final padding = signal.endsWith('==')
        ? 2
        : signal.endsWith('=')
        ? 1
        : 0;
    return chars * 3 ~/ 4 - padding;
  }

  /// The user declined [userId]'s request: it goes, and nothing is sent
  /// anywhere (decision 54). False for a request the server carries.
  Future<bool> decline(int userId) async {
    final record = _store.byUserId(userId);
    if (record == null || !_boxRequest(record)) return false;
    await drop([userId], takenOut: true);
    return true;
  }

  /// An accept looked [claim] up and the answer did not vouch for it: the
  /// frames under that claim go (a frame with none is under the record's
  /// name). True when the request stays — other frames claim another name,
  /// which the record now shows, for another accept; false when nothing of
  /// it is left to keep (the caller then drops the request).
  Future<bool> dropClaim(int userId, FirstContactClaim claim) async {
    var remains = false;
    await _store.update(userId, (current) {
      final origin = current?.boxOrigin;
      if (current == null || origin == null || !_boxRequest(current)) {
        return null;
      }
      final shown = (username: current.username, tag: current.tag);
      final left = [
        for (final k in origin.kept)
          if ((k.claim ?? shown) != claim) k,
      ];
      final next = left.firstOrNull?.claim;
      if (next == null) return null;
      remains = true;
      return current.copyWith(
        username: next.username,
        tag: next.tag,
        boxOrigin: origin.copyWith(kept: left),
      );
    });
    return remains;
  }

  /// Ends the box requests of [userIds], either way. A record still holding
  /// a queue of ours — our request's, or our earlier one that lapsed into
  /// theirs — is not forgotten: it holds the only copy of that queue's auth
  /// key. It turns `former` instead, hidden from every list and refusing
  /// new frames, until the queue is deleted or owed ([letQueuesGo]).
  /// [takenOut] as in [ContactStore.reconcile]: a declined
  /// request, never one that ran out or that [_trim] threw out, or a flood of
  /// forged ones would fill the store with marks.
  Future<void> drop(Iterable<int> userIds, {bool takenOut = false}) async {
    final ids = userIds.toSet();
    await _store.reconcile(
      const [],
      (_, current) => current,
      takenOut: takenOut,
      sweep: (record) {
        if (!ids.contains(record.userId) || !_pendingOverBox(record)) {
          return record;
        }
        if (record.queues.isEmpty) return null;
        return record.copyWith(
          state: ContactState.former,
          boxOrigin: ContactBoxOrigin(at: record.boxOrigin!.at),
        );
      },
    );
  }

  /// A request THIS device SENT stays until an accept sent on its last day
  /// could still be read: [lifetime] plus the box TTL, so the queue it
  /// offered is never deleted under an accept in flight (E15i, review;
  /// traps: never delete a queue anyone may still send into). The requests
  /// screen stops showing it after [lifetime] ([shownPending]).
  static const Duration sentLifetime = Duration(days: 60);

  /// Whether [record], a pending box request, is still shown to the user
  /// at [now]: until [lifetime] after it began (decision 54).
  static bool shownPending(ContactRecord record, DateTime now) {
    final at = record.boxOrigin?.at;
    return at != null && !now.isAfter(at.add(lifetime));
  }

  /// The box records whose queues are due for deletion: a pending request
  /// received more than [lifetime] ago, and one sent more than [sentLifetime]
  /// ago. What a dropped one still holds is [letQueuesGo]'s.
  Future<List<int>> expired() async {
    await _store.settled;
    final now = _now();
    return [
      for (final r in _store.all)
        if (_pendingOverBox(r) &&
            r.boxOrigin!.at.isBefore(
              now.subtract(
                r.state == ContactState.pendingOut ? sentLifetime : lifetime,
              ),
            ))
          r.userId,
    ];
  }

  /// Removes the records of [userIds] still pending over the box, or
  /// dropped ([drop]), that hold no queue of ours any more — a record is
  /// the only holder of its queues' auth keys, so one still holding a
  /// queue stays for the next retire; anything else a record became
  /// meanwhile is left alone. Decided on disk state inside the store's
  /// lock (a sweep: `reconcile`'s mutate never erases).
  Future<void> forget(Iterable<int> userIds) {
    final ids = userIds.toSet();
    if (ids.isEmpty) return Future.value();
    return _store.reconcile(
      const [],
      (_, current) => current,
      sweep: (record) =>
          ids.contains(record.userId) &&
              record.queues.isEmpty &&
              (_pendingOverBox(record) || _dropped(record))
          ? null
          : record,
    );
  }

  static bool _dropped(ContactRecord record) =>
      record.state == ContactState.former && record.boxOrigin != null;

  static bool _pendingOverBox(ContactRecord record) =>
      record.isBoxRequest(ContactState.pendingIn) ||
      record.isBoxRequest(ContactState.pendingOut);

  /// This account asked [userId] over the box (E15b) — or a sibling did and
  /// said so (E15e): a `pendingOut` record under [profile], holding the
  /// peer devices' request [addresses] and served [bundles] from the search
  /// answer. False for a friend, a blocked account, and a request the
  /// server carries. No queue of a friendship that ended comes with it
  /// ([letQueuesGo]): what still lies on one would count as their accept.
  /// [offered]: the queue a sibling's request offers
  /// ([ContactBoxOrigin.offered]).
  Future<bool> asked({
    required int userId,
    required FirstContactClaim profile,
    required List<ContactOutbound> addresses,
    Map<int, Map<String, dynamic>> bundles = const {},
    String? offered,
  }) async {
    if (_store.byUserId(userId)?.state == ContactState.former) {
      await letQueuesGo(userId);
    }
    var asked = false;
    final ok = await _store.update(userId, (current) {
      final state = current?.state;
      if (current != null &&
          (state != ContactState.former || current.queues.isNotEmpty) &&
          !current.isBoxRequest(ContactState.pendingOut)) {
        return null;
      }
      asked = true;
      final base =
          current ??
          ContactRecord(
            userId: userId,
            username: profile.username,
            tag: profile.tag,
            state: ContactState.pendingOut,
          );
      // Asking again keeps the request's age only while it is still shown:
      // a re-send after it lapsed (decision 54) is a new request, and its
      // queue must live its own full span (review).
      final now = _now();
      final keepAge =
          state == ContactState.pendingOut && shownPending(current!, now);
      return base.copyWith(
        state: ContactState.pendingOut,
        username: profile.username,
        tag: profile.tag,
        // A `former` record swept from a server request still names it: a
        // box request never does (every box rule reads `requestId == null`).
        legacy: base.legacy.copyWith(clearRequest: true),
        boxOrigin: ContactBoxOrigin(
          at: keepAge ? current.boxOrigin!.at : now,
          addresses: addresses,
          bundles: bundles,
          offered:
              offered ?? (keepAge ? current.boxOrigin!.offered : null),
        ),
      );
    });
    return ok && asked;
  }

  /// [userId]'s pending box request — either way — became a friendship
  /// (E15d, E15e, E15f): `friend` under its local chat id (decision 52),
  /// with the VERIFIED [profile] when the accept looked it
  /// up, and the peer's request [addresses] and served [bundles] when
  /// known; the kept frames go. [offered]: the request of ours they accepted,
  /// by name; it stays with the friendship. False for anything that is not a
  /// pending box request.
  Future<bool> befriend(
    int userId, {
    FirstContactClaim? profile,
    ProfilePhotoRef? avatar,
    List<ContactOutbound>? addresses,
    Map<int, Map<String, dynamic>>? bundles,
    String? offered,
  }) async {
    var befriended = false;
    final ok = await _store.update(userId, (current) {
      final origin = current?.boxOrigin;
      if (current == null || origin == null || !_pendingOverBox(current)) {
        return null;
      }
      befriended = true;
      return current.copyWith(
        state: ContactState.friend,
        username: profile?.username,
        tag: profile?.tag,
        avatar: avatar,
        legacy: current.legacy.copyWith(
          conversationId: localConversationIdFor(userId),
          conversationCreatedAt: _now(),
        ),
        boxOrigin: ContactBoxOrigin(
          at: origin.at,
          addresses: addresses ?? origin.addresses,
          bundles: bundles ?? origin.bundles,
          offered: offered ?? origin.offered,
        ),
      );
    });
    return ok && befriended;
  }
}

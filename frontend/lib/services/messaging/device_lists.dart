import 'dart:async';
import 'dart:convert';

import '../../models/message_model.dart';
import '../../providers/encryption_provider.dart' show CarriedListOutcome;
import '../../utils/e2e_persistent_diag.dart';
import '../../utils/message_ids.dart';
import '../box/box_device_list_refresh.dart';
import '../box/box_first_contact.dart';
import '../contacts/contact_record.dart';
import '../device_list/device_list_cache.dart';
import '../device_list/sender_list_info.dart';
import 'account_scope.dart';
import 'box_link_slot.dart';
import 'chat_directory.dart';
import 'flow_log.dart';
import 'frame_sender.dart';
import 'shell_notice.dart';
import 'signal_port.dart';

/// Which reset of the device lists' RAM state the shell asks for: every one
/// forgets this connect's lookups and a pending retry; a fresh connect and a
/// sign-out also forget which stale views were answered.
enum ListReset { freshConnect, reconnect, signOut, dispose }

/// What the sender's verified device list says about the device that made a
/// frame ([DeviceLists.judgeOrigin]).
enum OriginVerdict {
  /// Named live, or device 1 of an account whose list cannot be verified
  /// now: the frame is read.
  live,

  /// Named REVOKED by the held list: a verdict, the frame is finished
  /// unread.
  revoked,

  /// Not named, or no list could be verified: the frame waits, for as long
  /// as the box could still redeliver it.
  undecided,
}

/// The device lists the box code reads and moves: this connect's lookups and
/// the session pre-build behind each (decisions 21, 38, 51), what a list says
/// about a frame's origin, the lists devices carry to each other inside E2E
/// (slice (e), E50a-E50f), and who is covered or live by the lists held. No
/// other messaging module asks the server for a friend's device list (the
/// device seals may ask for our own).
///
/// A frame never times a lookup of a list that is held: a lookup at the
/// moment a frame is read or sent would name the pair to the server (E50f,
/// decision 21).
abstract interface class DeviceLists implements ListReadiness {
  /// A user's lookup and the pre-build behind it went through: what waited
  /// for its sessions may go.
  ShellNotice get ready;

  /// A pass over the lists was started ([refresh], or a carried list that
  /// moved one): what a device is still owed may go again.
  ShellNotice get refreshed;

  /// Looks up every device list a box send reads, unless this connect
  /// already verified it. Called when E2E or the account socket becomes
  /// ready and when the contact store opens late — never by a send
  /// (decision 21). A lookup before E2E is ready fails locally, emits
  /// nothing, and is looked up again when E2E-ready calls this.
  void refresh();

  /// The E2E layer dropped [user]'s verified list (a rebuild request, an
  /// identity change, the own account's `deviceListChanged`): a box send
  /// that reads it waits for a fresh lookup.
  void invalidate(int user);

  /// Is the device that PRODUCED [m]'s ciphertext still live in the sender's
  /// verified device list (spec §12 amendments (e)/(xxvii))?
  ///
  /// Fail-closed, but only on VERIFIED data, and never with a terminal
  /// verdict on a row: a refused row is never stamped `[Decryption failed]`.
  /// Nothing failed here — we either refused a revoked sender or do not yet
  /// know.
  ///
  /// Never times a lookup of a list it holds: a box frame must not name the
  /// pair to the server at the moment it is read (E50f). A list held by NO
  /// verified copy is asked once; a failed lookup refuses device ≥ 2 and
  /// accepts device 1 (§5.5 refuses to revoke a primary at all).
  Future<OriginVerdict> judgeOrigin(MessageModel m);

  /// Whether friend [user]'s VERIFIED list names [device] live: the held
  /// list, else one lookup. False when it cannot be verified. A
  /// friend is never looked up here (E114e): its lookup is a search that
  /// spends one-time pre-keys and names the pair (E15h), and this runs on
  /// frame reads — a frame never times a lookup.
  Future<bool> friendDeviceIsLive(int user, int device);

  /// Adopts the device list friend [user]'s device carried ([json]: the
  /// authorization record) — outside Signal on a request-queue handoff, or
  /// a `list_update` inside it (slice (e), E50a/E50b). A list that moved
  /// re-reads what the box derives from it: this connect's entry for the
  /// user and the session pre-build ([refresh]). Never a server lookup
  /// unless the DAK is not the one the server served. True when a device the
  /// held list named live no longer is (a revoke: the caller runs the
  /// handoff pass, which rotates our queue, E50e).
  Future<bool> adoptCarried(int user, Object? json);

  /// Reacts to the claim a box frame from [boxDevice] of [sender] makes
  /// about the device lists it was addressed from (spec §12 (xv)/(xvi),
  /// E50f).
  ///
  /// Deliberately modest: a view of OUR list older than ours is answered with
  /// our list into that device's queue, and a durable diagnostic is kept when
  /// our OWN verified data confirms the sender is frozen. A claim by itself
  /// never changes trust, never blocks a send, never raises the identity
  /// surface (I7), and never times a lookup: a lookup timed by a box frame
  /// would name the pair; the sender's own announcements carry its list
  /// (decision 51).
  void heardClaim(int sender, Object? rawClaim, {required int boxDevice});

  /// Whether [peer] is a friend made over the box (owner decision 52): the
  /// server does not know the pair, so no request naming it
  /// (`requestSessionRebuild`) is ever made for it.
  bool isBoxOnly(int peer);

  /// Whether the chat with [peer] shows the "older app" notice (owner
  /// decision 48): this device is on the box, [peer] is a friend, and its
  /// messages cannot go out because some live device of the friend has
  /// handed us no queue — the peer half of the frame sender's route rule,
  /// read from the same record and list. Never blocks a send.
  bool friendPending(int peer);

  /// This device's id and the device ids the own VERIFIED list names live —
  /// what the box's rotation on revoke (E6/E7) acts on. Null when E2E is not
  /// ready, the device id is not confirmed by `socketReady` (a guess would
  /// let this device prune the real one), or the list cannot be verified
  /// now. Read from the verified cache when held; never tied to a send.
  Future<({int self, Set<int> live})?> ownLive();

  /// The device ids friend [user]'s VERIFIED list names live, which the
  /// box's friend handoff hands to; null when it cannot be verified now.
  Future<Set<int>?> friendLive(int user);

  /// [friendLive] from the HELD list only: never a fetch (the upgrade
  /// one-shot's quiet pass).
  Future<Set<int>?> cachedFriendLive(int user);

  /// Whether a handoff to friend [user]'s [device] can be sealed with NO
  /// server fetch: a held list names it live and its session exists and
  /// needs no rebuild (the seal then asks no list and builds no session).
  Future<bool> friendSessionUsable(int user, int device);

  /// The device ids friend [user]'s HELD verified list names revoked — what
  /// the box's handoff pass rotates our queue away from (slice (e), E50e).
  /// Never a lookup: a list not held names nothing.
  Future<Set<int>?> friendRevoked(int user);

  /// This account's device list as its authorization record — what a
  /// request-queue handoff carries (decision 50). Null when not enrolled or
  /// not verifiable now. The own list names only the caller.
  Future<Map<String, dynamic>?> ownList();

  /// One search of a handle and its raw answer; null: none came
  /// (`FriendsProvider.lookupHandle`). Unset until the shell is wired.
  Future<List<Object?>?> Function(String handle)? get lookupHandle;
  set lookupHandle(Future<List<Object?>?> Function(String handle)? lookup);

  /// The `authorization` record of friend [user], made over the box or before it
  /// (decision 114), from one search of their handle: the server is never asked
  /// for a friend's list by id, which would name the pair. Asked ONLY by the
  /// encryption layer's own list fetch, which bounds it: every search spends a
  /// one-time pre-key of each of their devices. Anybody else asks
  /// [relookupFriend].
  ///
  /// Their request queues are kept for this process (`takeServedAddresses`,
  /// where the handoff goes until that device hands us its own queue); on a
  /// friendship made over the box the fresh bundles are kept too. The answer's
  /// identity becomes the account anchor when none is held: a friend restored
  /// from the contact backup, which carries no keys (E38d). Throws when no
  /// answer names that account.
  Future<Map<String, dynamic>?> listByHandle(int user);

  /// Looks friend [user] up for the request queues of their devices
  /// (`BoxFriendHandoff.addressLookup`, E114b): [listByHandle] keeps them, and
  /// the list it serves is adopted like any other. False, with nothing asked,
  /// while E2E is not ready (the caller asks again later). Throws when the
  /// lookup is spent (the first of a process, then one per event that owes it,
  /// E114m) or answers nothing: the caller then adds no address.
  Future<bool> relookupFriend(int user);

  /// The shell's reset of [kind].
  void reset(ListReset kind);
}

/// [DeviceLists] over the encryption layer's verified lists
/// ([DeviceListSource]), the account's box links and this connect's lookups
/// ([BoxDeviceListRefresh]).
final class BoxDeviceLists implements DeviceLists {
  BoxDeviceLists({
    required AccountView account,
    required SignalPort signal,
    required DeviceListSource source,
    required BoxLinkSource box,
    required ChatDirectory chats,
  }) : _account = account,
       _signal = signal,
       _source = source,
       _box = box,
       _chats = chats;

  final AccountView _account;
  final SignalPort _signal;
  final DeviceListSource _source;
  final BoxLinkSource _box;
  final ChatDirectory _chats;

  @override
  final ShellNotice ready = ShellNotice();

  @override
  final ShellNotice refreshed = ShellNotice();

  /// A revoke announcement is running (E50d): one at a time.
  bool _announcing = false;

  /// `peer:device:ownVersion` this session already answered with our list
  /// because its frame showed a stale view of it (E50f).
  final Set<String> _staleViewsAnswered = {};

  /// This connect's lookups of every device list a box send reads (decision
  /// 21): each box-covered peer's, plus the account's own once any peer is
  /// covered — each followed by the session pre-build for that user's
  /// box-covered devices (decision 38).
  ///
  /// Decision 51: a peer's list is asked of the server only when none is
  /// held, or when this device was off the box longer than the box TTL (an
  /// announcement may have expired unread, E50c); otherwise the held one —
  /// kept across restarts, moved by E2E announcements — stands. The own
  /// list is looked up every time (it names only the caller) and is what
  /// a revoke announcement is decided on (E50d).
  late final BoxDeviceListRefresh _lookups = BoxDeviceListRefresh(
    users: () {
      final covered = _box.outbox?.coveredPeers().toList() ?? const <int>[];
      final own = _account.userId;
      return [if (covered.isNotEmpty && own != null) own, ...covered];
    },
    fetch: _fetch,
    prebuild: _prebuild,
    onReady: (_) => ready.raise(),
  );

  @override
  Future<void>? readyFor(int userId) => _lookups.readyFor(userId);

  @override
  void refresh() {
    _lookups.refresh();
    refreshed.raise();
  }

  @override
  void invalidate(int user) => _lookups.invalidate(user);

  /// The OWN list is asked by id (it names only the caller). A covered peer
  /// is always a friend, whose list is the one held or one handle lookup
  /// (decision 114, E114a): never named to the server by id.
  Future<void> _fetch(int user) async {
    if (!_signal.isWired) throw StateError('no encryption provider');
    if (user == _account.userId) {
      await _source.getVerifiedDeviceList(user, forceRefresh: true);
      _markListsReady();
      unawaited(_announceIfRevoked());
      return;
    }
    try {
      await _source.getVerifiedDeviceList(
        user,
        forceRefresh: _source.peerListOwedByServer(user),
      );
    } finally {
      // Every answer — a refused list throws but still counts as answered
      // (E50c) — may be the last owed one that lets the stamp be written.
      _markListsReady();
    }
  }

  /// E50c's "box-ready" stamp, written only while this device is on the box
  /// (its request queue is published): an account socket that keeps
  /// reconnecting while the box stays unreachable must not keep the stamp
  /// fresh.
  void _markListsReady() {
    if (_box.friends?.onBox ?? false) {
      _source.markBoxListsReady(_box.outbox?.coveredPeers() ?? const <int>[]);
    }
  }

  /// The session pre-build for [user] (decision 38, E38a), run by
  /// [_lookups] right after it verified [user]'s list — at a connect, a
  /// list change or a backoff retry, never at a send: every box-covered
  /// live device on that list with no usable session gets
  /// [DeviceListSource.ensureSession], which fetches its pre-key bundle.
  /// Box-covered means a peer device the contact record holds an address
  /// for or, for our own account, a sibling with a self-queue address; this
  /// device is never one. One device at a time; every device is tried, then
  /// the first failure is rethrown so the refresh retries on its backoff.
  Future<void> _prebuild(int user) async {
    final outbox = _box.outbox;
    final own = _account.userId;
    if (!_signal.isWired || outbox == null || own == null) return;
    final list = _signal.cachedDeviceList(user);
    // Dropped since the lookup: the invalidation started the next pass.
    if (list == null) throw StateError('device list dropped');
    final addressed = user == own
        ? outbox.siblingAddresses()
        : outbox.addressesFor(user);
    (Object, StackTrace)? failure;
    for (final device in list.liveDeviceIds) {
      if (user == own && device == _signal.ownDeviceId) continue;
      if (!addressed.containsKey(device)) continue;
      if (await boxSessionUsable(_signal, user, device)) continue;
      e2eFlowLog('BOX_SESSION_PREBUILD', {'userId': user, 'device': device});
      try {
        await _source.ensureSession(user, deviceId: device);
      } on Object catch (e, st) {
        e2eFlowLog('BOX_SESSION_PREBUILD_FAILED', {
          'userId': user,
          'device': device,
          'error': e.runtimeType.toString(),
        });
        failure ??= (e, st);
      }
    }
    if (failure != null) Error.throwWithStackTrace(failure.$1, failure.$2);
  }

  @override
  Future<OriginVerdict> judgeOrigin(MessageModel m) async {
    if (!_signal.isWired) return OriginVerdict.undecided;
    final originDeviceId = m.originDeviceId ?? 1;
    // A list held now that names the device REVOKED is a verdict; an absent
    // device is only not known yet.
    OriginVerdict refused() {
      final held = _signal.cachedDeviceList(m.senderId)?.devices ?? const [];
      return held.any(
            (d) => d.deviceId == originDeviceId && d.revokedAtMs != null,
          )
          ? OriginVerdict.revoked
          : OriginVerdict.undecided;
    }

    OriginVerdict judge(VerifiedDeviceList list) {
      if (list.isLiveDevice(originDeviceId)) return OriginVerdict.live;
      e2eFlowLog('DECRYPT_REFUSED_REVOKED_ORIGIN', {
        'msgId': m.id,
        'senderId': m.senderId,
        'originDeviceId': originDeviceId,
        'listVersion': list.version,
      });
      return refused();
    }

    final cached = _signal.cachedDeviceList(m.senderId);
    if (cached != null) return judge(cached);
    // No verified list held for this sender yet: one lookup rather than
    // deferring the row. A box peer's list is kept, so this runs only for a
    // list never kept (the first start after upgrading) or dropped since — a
    // named residual of E50f, since nothing re-offers a held box frame once
    // the connect refresh lands.
    try {
      return judge(await _source.getVerifiedDeviceList(m.senderId));
    } on Object catch (e) {
      // The lookup itself failed (timeout, no TOFU identity, bad chain — the
      // fail-closed contract of `getVerifiedDeviceList`). Device 1 keeps its
      // pre-multi-device behaviour and is read: refusing it would let one
      // broken lookup silence every chat of a single-device account.
      // `originDeviceId >= 2` exists only under multi-device, so a row we
      // cannot verify is withheld.
      if (originDeviceId == 1) {
        e2eFlowLog('ACCEPT_GATE_LIST_UNAVAILABLE_DEVICE1', {
          'msgId': m.id,
          'senderId': m.senderId,
          'error': e.toString(),
        });
        return OriginVerdict.live;
      }
      e2eFlowLog('DECRYPT_WITHHELD_NO_LIST', {
        'msgId': m.id,
        'senderId': m.senderId,
        'originDeviceId': originDeviceId,
        'error': e.toString(),
      });
      return refused();
    }
  }

  @override
  Future<bool> friendDeviceIsLive(int user, int device) async {
    if (!_signal.isWired) return false;
    try {
      final held = _signal.cachedDeviceList(user);
      if (held == null && (_source.listIsByHandle(user) || isBoxOnly(user))) {
        return false;
      }
      final list = held ?? await _source.getVerifiedDeviceList(user);
      return list.isLiveDevice(device);
    } on Object {
      return false;
    }
  }

  @override
  Future<bool> adoptCarried(int user, Object? json) async {
    if (!_signal.isWired || json == null) return false;
    Object? auth = json;
    if (json is String) {
      try {
        auth = jsonDecode(json);
      } on FormatException {
        auth = null;
      }
    }
    final before = _signal.cachedDeviceList(user)?.liveDeviceIds ?? const [];
    final outcome = await _source.adoptCarriedDeviceList(user, auth);
    e2eFlowLog('BOX_LIST_CARRIED', {'peer': user, 'outcome': outcome.name});
    if (outcome != CarriedListOutcome.adopted &&
        outcome != CarriedListOutcome.refetched) {
      return false;
    }
    _lookups.invalidate(user);
    refresh();
    final after = _signal.cachedDeviceList(user)?.liveDeviceIds ?? const [];
    return before.any((d) => !after.contains(d));
  }

  /// E50d: the own list was just verified; when it no longer names live a
  /// device the last fully announced own list did (a revoke), this
  /// surviving device sends it to every live device of every friend it
  /// holds an address for, and records it once the box took every frame
  /// (else the next connect's own lookup tries again). A list that only
  /// ADDED devices is recorded unsent: the new device's own handoff carries
  /// it (decision 50). The first list this device ever sees is recorded as
  /// the baseline.
  Future<void> _announceIfRevoked() async {
    final own = _account.userId;
    final link = _box.friends;
    if (!_signal.isWired || own == null || link == null || _announcing) return;
    final list = _signal.cachedDeviceList(own);
    final version = list?.version;
    final auth = list?.authorization;
    if (list == null || version == null || auth == null) return;
    // A device the list no longer names live is not a survivor.
    if (!_signal.ownDeviceIdConfirmed ||
        !list.isLiveDevice(_signal.ownDeviceId)) {
      return;
    }
    final live = list.liveDeviceIds;
    final last = _source.announcedOwnList;
    if (last != null && last.version >= version) return;
    final revoked = last != null && last.live.any((d) => !live.contains(d));
    if (!revoked) {
      await _source.recordAnnouncedOwnList(version, live);
      return;
    }
    _announcing = true;
    try {
      if (await link.announceOwnList(auth)) {
        await _source.recordAnnouncedOwnList(version, live);
      }
    } finally {
      _announcing = false;
    }
  }

  @override
  void heardClaim(int sender, Object? rawClaim, {required int boxDevice}) {
    final me = _account.userId;
    if (!_signal.isWired || me == null || sender == me) return;
    final claim = SenderListInfo.fromJson(rawClaim);
    if (claim == null) return;
    _answerStaleView(sender, boxDevice, claim.peerVersion);

    final ourPeerView = _signal.cachedDeviceList(sender);
    final ourOwnView = _signal.cachedDeviceList(me);
    final outcome = SenderListInfoChecker.evaluate(
      claim: claim,
      ourVersionOfPeer: ourPeerView?.version,
      ourHashOfPeer: ourPeerView?.listHash,
      ourOwnVersion: ourOwnView?.version,
      ourOwnHash: ourOwnView?.listHash,
    );

    switch (outcome) {
      case SenderListInfoOutcome.consistent:
      case SenderListInfoOutcome.ownDevicesSyncing:
        break;
      case SenderListInfoOutcome.refreshPeerList:
        e2eFlowLog('SENDER_LIST_INFO_NEWER_ON_BOX', {
          'senderId': sender,
          'claimedVersion': claim.ownVersion,
        });
      case SenderListInfoOutcome.peerListFrozen:
        // Our OWN verified data disagrees with what the sender claims about its
        // own list. That is a real inconsistency between two signed views — but
        // the claimed version and hash are peer-controlled and NOT DAK-signed,
        // so the durable record is DEDUPED per sender. The ring holds 80 entries
        // and evicts oldest-first, so recording one row per message would let a
        // peer forging a mismatch on every message evict every other piece of
        // forensic evidence (`CONTENT_KEY_LOST`, `OWN_IDENTITY_REPLACED`, …).
        // One surviving row per peer is all an operator needs; the flow log
        // (ring-only, not durable) keeps the per-message detail.
        E2ePersistentDiag.recordDeduped(
          'SENDER_LIST_INFO_FROZEN',
          {
            'senderId': sender,
            'claimedVersion': claim.ownVersion,
            'ourVersion': ourPeerView?.version,
          },
          matchAll: ['senderId: $sender,'],
        );
        e2eFlowLog('SENDER_LIST_INFO_FROZEN', {
          'senderId': sender,
          'claimedVersion': claim.ownVersion,
          'ourVersion': ourPeerView?.version,
        });
    }
  }

  /// E50f: friend [peer]'s box frame from [device] shows its view of OUR
  /// list, [claimedVersion], older than ours: answered with our list into
  /// that device's queue — once per device and own version this session —
  /// so it stops addressing a device we revoked, or learns one we linked,
  /// without asking the server.
  void _answerStaleView(int peer, int device, int? claimedVersion) {
    final own = _account.userId;
    final link = _box.friends;
    if (own == null || link == null || claimedVersion == null) return;
    final ours = _signal.cachedDeviceList(own);
    final version = ours?.version;
    final auth = ours?.authorization;
    if (version == null || auth == null || claimedVersion >= version) return;
    if (!_staleViewsAnswered.add('$peer:$device:$version')) return;
    unawaited(
      link.sendListUpdate(peer, device, auth).then((sent) {
        e2eFlowLog('BOX_LIST_UPDATE_ANSWERED', {
          'peer': peer,
          'device': device,
          'sent': sent,
        });
        // Not taken: the next frame from that device may ask again.
        if (!sent) _staleViewsAnswered.remove('$peer:$device:$version');
      }),
    );
  }

  @override
  bool isBoxOnly(int peer) =>
      _box.friends?.contactOf(peer)?.boxOrigin != null ||
      _chats.chat(localConversationIdFor(peer)) != null;

  @override
  bool friendPending(int peer) {
    final link = _box.friends;
    if (link == null || _box.outbox == null || !link.onBox) return false;
    if (link.contactOf(peer)?.state != ContactState.friend) return false;
    return !_covers(peer);
  }

  /// Whether [peer] is box-covered now, synchronously: the peer half of
  /// [FrameSender.route]'s rule on the list held, whatever the box's state.
  /// With no list held, any address counts — covered as far as we know, as
  /// [FrameSender.route] fails closed on a list it cannot verify.
  bool _covers(int peer) {
    final addresses = _box.outbox?.addressesFor(peer) ?? const {};
    if (addresses.isEmpty) return false;
    final list = _held(peer);
    return list == null || boxCoversLive(list.liveDeviceIds, addresses);
  }

  /// [user]'s held list; none, too, while the encryption layer is not wired:
  /// a chat can be on screen before it is.
  VerifiedDeviceList? _held(int user) =>
      _signal.isWired ? _signal.cachedDeviceList(user) : null;

  @override
  Future<({int self, Set<int> live})?> ownLive() async {
    final own = _account.userId;
    if (own == null || !_signal.isE2EReady || !_signal.ownDeviceIdConfirmed) {
      return null;
    }
    try {
      final verified =
          _signal.cachedDeviceList(own) ??
          await _source.getVerifiedDeviceList(own);
      return (self: _signal.ownDeviceId, live: verified.liveDeviceIds.toSet());
    } on Object {
      return null;
    }
  }

  @override
  Future<Set<int>?> friendLive(int user) async {
    if (!_signal.isE2EReady) return null;
    try {
      final list =
          _signal.cachedDeviceList(user) ??
          await _source.getVerifiedDeviceList(user);
      return list.liveDeviceIds.toSet();
    } on Object {
      return null;
    }
  }

  @override
  Future<Set<int>?> cachedFriendLive(int user) async {
    if (!_signal.isE2EReady) return null;
    return _signal.cachedDeviceList(user)?.liveDeviceIds.toSet();
  }

  @override
  Future<bool> friendSessionUsable(int user, int device) async {
    if (!_signal.isE2EReady) return false;
    try {
      final list = _signal.cachedDeviceList(user);
      return list != null &&
          list.isLiveDevice(device) &&
          await boxSessionUsable(_signal, user, device);
    } on Object {
      return false;
    }
  }

  @override
  Future<Set<int>?> friendRevoked(int user) async {
    final list = _held(user);
    if (list == null) return null;
    return {
      for (final d in list.devices)
        if (d.revokedAtMs != null) d.deviceId,
    };
  }

  @override
  Future<Map<String, dynamic>?> ownList() async {
    final own = _account.userId;
    if (own == null || !_signal.isE2EReady) return null;
    try {
      final list =
          _signal.cachedDeviceList(own) ??
          await _source.getVerifiedDeviceList(own);
      return list.authorization;
    } on Object {
      return null;
    }
  }

  @override
  Future<List<Object?>?> Function(String handle)? lookupHandle;

  @override
  Future<Map<String, dynamic>?> listByHandle(int user) async {
    final link = _box.firstContact;
    final lookup = lookupHandle;
    final record = link?.firstContact.contactOf(user);
    if (link == null || lookup == null || record == null) {
      throw StateError('box peer $user: no lookup');
    }
    final answer = await lookup('${record.username}#${record.tag}');
    final peer = answer == null || answer.isEmpty
        ? null
        : FirstContactPeer.fromSearchEntry(answer.first);
    if (peer == null || peer.userId != user) {
      throw StateError('box peer $user: no search answer');
    }
    await link.firstContact.refreshServed(peer);
    link.takeServedAddresses(user, peer.addresses);
    final identity = peer.identityKey;
    if (_signal.isWired && identity != null) {
      try {
        // Pins only when no anchor is held; a pinned key that differs is a
        // key change, which stays a human's call ((xlvi)), and the caller's
        // check under the held anchor decides as before.
        await _source.adoptServedAccount(
          user,
          identityKey: identity,
          authorization: peer.authorization,
        );
      } on DeviceListVerificationException catch (e) {
        // Judged again by the caller under whatever anchor is held.
        e2eFlowLog('BOX_LIST_LOOKUP_NOT_ADOPTED', {
          'userId': user,
          'reason': e.reason,
        });
      }
    }
    return peer.authorization;
  }

  @override
  Future<bool> relookupFriend(int user) async {
    if (!_signal.isE2EReady) return false;
    await _source.getVerifiedDeviceList(user, forceRefresh: true);
    return true;
  }

  /// RAM only. The announcement's flag is released only by its own run.
  @override
  void reset(ListReset kind) {
    _lookups.reset();
    switch (kind) {
      case ListReset.freshConnect:
      case ListReset.signOut:
        _staleViewsAnswered.clear();
      case ListReset.reconnect:
      case ListReset.dispose:
        break;
    }
  }
}

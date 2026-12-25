import 'dart:async';
import 'dart:convert';
import 'dart:math';

import '../../utils/e2e_diag_log.dart';
import '../../utils/e2e_envelope.dart';
import '../../utils/e2e_persistent_diag.dart';
import '../contacts/contact_record.dart';
import '../contacts/contact_store.dart';
import '../device_list/device_list_canonical.dart';
import 'box_client.dart';
import 'box_frame.dart';
import 'box_friend_gate.dart';
import 'box_friends.dart';
import 'box_wire.dart';
import 'queue_keys.dart';
import 'queue_seal.dart';

/// How long a pass waits after a refusal that named no `retryAfter`.
const Duration kFriendHandoffRetry = Duration(seconds: 30);

/// How long a device that has not acknowledged a handoff waits before it is
/// handed the same queue again. Every handoff is one more blob in that
/// device's queue until it reads it — a friend away for weeks would
/// otherwise collect one per reconnect of ours (review).
const Duration kFriendHandoffResend = Duration(hours: 24);

/// How soon a friend is looked up by handle again for the request queues of its
/// devices, whatever the process (decision 120, E114n): "once per 24 h per
/// still-unrouted friend". Remembered by the contact store ([ContactStoreFriendLookups]),
/// so a PWA opened ten times a day asks once.
const Duration kFriendLookupInterval = Duration(hours: 24);

/// Whether friend `userId`'s device `deviceId` has answered this device's
/// Signal session with it (issue #208, `EncryptionProvider.friendAnsweredSession`).
typedef SessionAnswered = Future<bool> Function(int userId, int deviceId);

/// Moves every existing friendship onto the box (metadata-privacy item 5,
/// slice (d), owner decision 47): this device's inbound queue for each
/// friend is handed, as an E2E `queue_handoff`, to every live device of that
/// friend that has not acknowledged it.
///
/// Where a handoff goes: the queue that friend's device handed US, when we
/// hold one (a normal frame, E20c); otherwise that device's public REQUEST
/// queue as a handle lookup of the friend served it (E114b; an
/// account-bearing frame) — the server's `friendsList` is not read, it stops
/// answering at Phase 4 step 4. A device on an app that predates the box
/// publishes no request queue and gets nothing: an old app never sees a
/// handoff. The later side to update hands off first, and the earlier one
/// hands back on receipt ([BoxFriendLink.takeFriendHandoff]), so neither
/// side needs to reconnect.
///
/// A pass runs once the account socket, E2E, the box and the store are all
/// ready on this connect (the sibling swap's gate, E3), again when a friends
/// list arrives and when a friend's device list changes, and visits EVERY
/// friend (E114c): one with a live device no address is held for, whose
/// handoff is due, is looked up by handle once per process and once per
/// [kFriendLookupInterval] (decision 120, E114n), so a pair that never had a
/// route gets one. A device is handed
/// a given queue at most once per connect, and again only
/// [kFriendHandoffResend] after the last time ([ContactQueue.handedAt],
/// kept across connects) — sooner once it is heard from ([friendHeard]). No
/// queue is created for a friend with no device to hand it to. A pass makes
/// its queues first, subscribes the new ones in ONE frame, and only then
/// hands them: a queue the box does not follow yet is never handed. Asking
/// again for one is [BoxClient]'s alone; once the box follows it, another
/// pass hands it ([subscribeAnswered]). `rate_limited` on a create or a send
/// stops the pass and runs it again after `retryAfter`.
class BoxFriendHandoff {
  BoxFriendHandoff({
    required BoxClient box,
    required ContactStore store,
    required QueueKeys keys,
    required QueueSeal seal,
    required void Function() queueCreated,
    DateTime Function()? now,
  }) : _box = box,
       _store = store,
       _keys = keys,
       _seal = seal,
       _queueCreated = queueCreated,
       _now = now ?? DateTime.now;

  final BoxClient _box;
  final ContactStore _store;
  final QueueKeys _keys;
  final QueueSeal _seal;
  final void Function() _queueCreated;
  final DateTime Function() _now;

  /// The Signal side and the verified lists; nothing is handed until both
  /// are wired.
  FriendEncrypt? encrypt;

  /// The friend write gate; every friend-lane write here passes it. Null
  /// only for a bare handoff under test.
  FriendGate? gate;

  /// The permit to seal for [userId] toward [to], or null while the gate is
  /// closed (`_gateClosed`).
  FriendPermit? _permit(int userId, ContactOutbound to) =>
      gate?.permitFor(userId, to: [to]);

  bool _gateClosed(FriendPermit? permit) => gate != null && permit == null;

  /// Request addresses already served for [userId] (the tap's lookup, a
  /// search answer): where a frame may go besides the stored address.
  Iterable<ContactOutbound> requestAddresses(int userId) => [
    ...?_served[userId]?.values,
    ...?_store.byUserId(userId)?.boxOrigin?.addresses,
  ];
  FriendLiveDevices? liveDevices;

  /// [liveDevices] from the HELD list only, never a fetch: what a quiet
  /// friend ([holdQuiet]) is read by. Null: [liveDevices] stands in.
  FriendLiveDevices? cachedLiveDevices;

  /// Whether a handoff to friend `userId`'s `device` can be sealed with no
  /// server fetch: a session that needs no (re)build and a held list that
  /// names it live. Null: always (a bare handoff under test).
  Future<bool> Function(int userId, int device)? sessionUsable;

  /// This account's device list as its authorization record, carried
  /// outside Signal on every request-queue frame (slice (e), decision 50):
  /// a newly linked device announces itself to a friend whose list predates
  /// it. Null, or answering null (not enrolled, not verifiable now): the
  /// frame carries none.
  Future<Map<String, dynamic>?> Function()? ownDeviceList;

  /// The device ids a friend's VERIFIED list names REVOKED (slice
  /// (e), E50e); null or empty: none known.
  Future<Set<int>?> Function(int userId)? revokedDevices;

  /// Whether a friend device has answered this device's Signal session with
  /// it (issue #208). Null: never asked, every held address is used as
  /// before.
  SessionAnswered? answered;

  /// Each friend device's request queue as that friend's last handle lookup
  /// served it, by friend and device (E114b). RAM only: a request queue
  /// changes when its device re-publishes, and the next process asks again
  /// when a handoff is due (E114c). Replaced per friend by every lookup.
  final Map<int, Map<int, ContactOutbound>> _served = {};

  /// Friends whose request queues this process already asked for — by
  /// [addressLookup], or by the lookup that served their list: one lookup
  /// each, however many passes. A lookup that could not be made (not ready)
  /// is not counted: it is asked again on the next pass.
  final Set<int> _addressesAsked = {};

  /// One handle lookup of friend `userId`, whose answer reaches
  /// [takeServedAddresses] (`MessagingProvider.lookupFriendAddresses`).
  /// Completes true when the lookup was made, whatever it answered; false
  /// when this device is not ready to ask yet (nothing was spent). Throws
  /// when the lookup is spent or answers nothing. Null: nothing can be
  /// looked up, and no address is ever learned.
  Future<bool> Function(int userId)? addressLookup;

  /// The last `BOX_ROUTES` numbers written, so only a change is.
  (int, int, int)? _routesLogged;

  /// `user:device:sid` handed this connect.
  final Set<String> _handed = {};

  /// `user:device` handed our queue again because it was heard from, this
  /// session ([friendHeard]).
  final Set<String> _heard = {};

  /// Friends whose handoff is QUIET until their next handoff step has run,
  /// in ANY pass: no list, bundle or handle lookup is fetched for them, and
  /// a device that cannot be sealed for with what is held is skipped. The
  /// upgrade one-shot's re-announce holds it BEFORE it clears the handoff
  /// state, so no pass can find the devices due first (review 3, P2-1: a
  /// re-announce is no reason to ask the server). What it cleared stays
  /// quiet after this mark ends, durably: [ContactQueue.quietCleared].
  final Set<int> _quiet = {};

  /// `user:device:listVersion` our own list was announced to (E50d).
  final Set<String> _announced = {};

  /// `user:device:stage:code` already in the durable log this session.
  final Set<String> _failures = {};

  /// The last pass left out a queue the box does not follow yet.
  bool _waitsForBox = false;

  bool _accountReady = false;
  bool _e2eReady = false;
  bool _running = false;
  bool _again = false;

  /// Completed by the next pass that STARTS after they were added
  /// ([handQuietly]).
  List<Completer<void>> _passWaiters = [];
  bool _disposed = false;
  Timer? _retry;

  void accountReady() {
    _accountReady = true;
    _handed.clear();
    run();
  }

  /// The account socket dropped; E2E readiness is per connect.
  void accountLost() {
    _accountReady = false;
    _e2eReady = false;
    _retry?.cancel();
    _retry = null;
  }

  void e2eReady() {
    _e2eReady = true;
    run();
  }

  /// The box answered a subscribe ([BoxClient.onSubscribeAnswered]): a queue
  /// the last pass left out may be handed now.
  void subscribeAnswered() {
    if (_waitsForBox) run();
  }

  /// The request queues a handle lookup of friend [userId] served (E114b),
  /// one per live device that published one: where a handoff goes until that
  /// device hands us its own queue. Replaces what an earlier lookup served.
  void takeServedAddresses(int userId, Iterable<ContactOutbound> addresses) {
    _served[userId] = {for (final a in addresses) a.peerDeviceId: a};
    _addressesAsked.add(userId);
    // Every handle lookup that served this friend's addresses counts toward
    // the 24 h, whoever made it (the list fetch, an event, the pass).
    unawaited(_store.noteFriendLookup(userId, _now()));
  }

  /// Asks for [userId]'s request queues by handle and waits for the answer to
  /// be taken ([takeServedAddresses]). The pass asks a friend once per process
  /// and, through [_lookupDue], once per [kFriendLookupInterval] across
  /// processes; the lookup is also inside the E2E layer's own budget (the
  /// first of a process, then one per event, E114m), which can refuse it as
  /// spent. One that fails adds nothing and is logged once per friend and
  /// error type. Completes true when the lookup was made (it may have
  /// failed), false when it could not be made yet.
  Future<bool> lookupAddresses(int userId) async {
    final lookup = addressLookup;
    if (lookup == null || _disposed) return false;
    // Marked before the await, so a second caller meanwhile does not ask.
    _addressesAsked.add(userId);
    try {
      // An answer reached [takeServedAddresses], which stamped it.
      if (await lookup(userId)) return true;
    } on Object catch (e) {
      // Spent, unanswered or unverifiable: no address is learned and nothing
      // stamped it. The lookup was made (or an earlier one this process was),
      // so it counts toward the 24 h like any other.
      unawaited(_store.noteFriendLookup(userId, _now()));
      _failed(
        'lookup',
        e.runtimeType.toString(),
        userId: userId,
        extra: {'userId': userId},
      );
      return true;
    }
    // Not ready: nothing was asked, so nothing is spent.
    _addressesAsked.remove(userId);
    return false;
  }

  /// Whether friend [userId] may be looked up now for its request queues: not
  /// within [kFriendLookupInterval] of the last lookup of it, which the store
  /// remembers across processes (decision 120, E114n). A stamp in the future
  /// (the clock went back) counts as due, or the friend would wait for the
  /// clock to catch up; the lookup it allows stamps the friend at the earlier
  /// time, which replaces it (`ContactStore.noteFriendLookup`), so that is one
  /// extra lookup and not one per start.
  bool _lookupDue(int userId) {
    final at = _store.friendLookedUpAt(userId);
    if (at == null) return true;
    final age = _now().difference(at);
    return age.isNegative || age >= kFriendLookupInterval;
  }

  /// Whether our [queue] — the current one when none is given, none yet
  /// counts as owed — is still owed to [userId]'s [device]: not
  /// acknowledged, not handed this connect, and never handed or last handed
  /// [kFriendHandoffResend] ago.
  bool _handoffDue(int userId, int device, [ContactQueue? queue]) {
    final q = queue ?? _store.byUserId(userId)?.queues.firstOrNull;
    if (q == null) return true;
    if (q.ackedBy.contains(device) ||
        _handed.contains('$userId:$device:${q.sid}')) {
      return false;
    }
    final last = q.handedAt[device];
    return last == null || _now().difference(last) >= kFriendHandoffResend;
  }

  /// Writes `BOX_ROUTES {friends, routed, owed}` to the durable log when the
  /// numbers changed (E114c): the friends this device holds, those it holds
  /// at least one address for, and those it holds none for. The per-device
  /// proof that a friendship moved onto the box — local, no server effect.
  void noteRoutes() {
    var friends = 0;
    var routed = 0;
    for (final record in _store.all) {
      if (record.state != ContactState.friend) continue;
      friends++;
      if (record.outbound.isNotEmpty) routed++;
    }
    final now = (friends, routed, friends - routed);
    // An account with no friend has nothing to prove: no line until it has one.
    if (now == _routesLogged || (friends == 0 && _routesLogged == null)) return;
    _routesLogged = now;
    E2ePersistentDiag.record('BOX_ROUTES', {
      'friends': friends,
      'routed': routed,
      'owed': friends - routed,
    });
  }

  /// Friend [userId]'s pinned identity moved (both movers): what its devices
  /// acknowledged or were handed under the old identity proves nothing, so
  /// every queue of ours for it forgets both and our handoff is due again.
  /// It goes only where [targetOf] allows for a stale address: a request
  /// address already served, else nowhere (no lookup, E114c's included).
  Future<void> anchorMoved(int userId) async {
    if (_disposed) return;
    await _store.update(userId, (current) {
      if (current == null) return null;
      final queues = [for (final q in current.queues) q.withoutHandoffState()];
      final changed = [
        for (var i = 0; i < queues.length; i++)
          if (!identical(queues[i], current.queues[i])) i,
      ];
      return changed.isEmpty ? null : current.copyWith(queues: queues);
    });
    friendChanged(userId);
  }

  /// Friends [users] are handed quietly from now ([_quiet]); ended by
  /// [handQuietly], or [releaseQuiet] when nothing was cleared.
  void holdQuiet(Iterable<int> users) => _quiet.addAll(users);

  /// Quiet no more for [users].
  void releaseQuiet(Iterable<int> users) => _quiet.removeAll(users);

  /// [changed] must be handed our queue again (as [friendChanged]) by a pass
  /// that starts now, quietly: [held] stay quiet ([holdQuiet]) until that
  /// pass has run, and not a pass of an earlier moment may end it (one
  /// already running could otherwise finish its step first and find the
  /// devices due only after the quiet mark was gone).
  void handQuietly(Iterable<int> changed, {required Iterable<int> held}) {
    for (final userId in changed) {
      _handed.removeWhere((key) => key.startsWith('$userId:'));
    }
    final done = Completer<void>();
    _passWaiters.add(done);
    unawaited(done.future.then((_) => releaseQuiet(held)));
    run();
  }

  /// [userId]'s devices may have changed, or it must be handed our queue
  /// again now ([BoxFriendLink.handOffTo]).
  void friendChanged(int userId) {
    _handed.removeWhere((key) => key.startsWith('$userId:'));
    run();
  }

  /// A message from friend [userId]'s device [deviceId] was read
  /// ([BoxFriendLink.friendHeard]): a device that has not acknowledged our
  /// queue, was handed it on an earlier connect and still talks to us lost
  /// that handoff, so it gets it again now rather than a day later — once
  /// per device per session.
  void friendHeard(int userId, int deviceId) {
    if (_disposed) return;
    final record = _store.byUserId(userId);
    final queue = record?.queues.firstOrNull;
    final skipped = queue?.quietCleared.contains(deviceId) ?? false;
    if (record?.state != ContactState.friend ||
        queue == null ||
        queue.ackedBy.contains(deviceId) ||
        !(skipped || queue.handedAt.containsKey(deviceId)) ||
        _handed.contains('$userId:$deviceId:${queue.sid}') ||
        !_heard.add('$userId:$deviceId')) {
      return;
    }
    // A frame is no reason to ask the server either: the device was just
    // read, so a session exists, and a pass that finds none skips it.
    if (skipped) _quiet.add(userId);
    unawaited(
      _store
          .update(userId, (current) {
            final i =
                current?.queues.indexWhere((q) => q.sid == queue.sid) ?? -1;
            if (current == null || i < 0) return null;
            return current.copyWith(
              queues: [...current.queues]
                ..[i] = current.queues[i].withoutHanded(deviceId),
            );
          })
          .then(
            (_) => skipped
                ? handQuietly([userId], held: [userId])
                : friendChanged(userId),
          ),
    );
  }

  /// Records that [userId]'s [deviceId] was handed [sid] outside a pass (a
  /// hand-back on receipt, a re-key), so no pass repeats it this connect or
  /// before [kFriendHandoffResend].
  void noteHanded(int userId, int deviceId, String sid) {
    _handed.add('$userId:$deviceId:$sid');
    unawaited(_markHanded(userId, deviceId, sid));
  }

  Future<void> _markHanded(int userId, int deviceId, String sid) {
    final at = _now();
    return _store.update(userId, (current) {
      if (current == null) return null;
      final i = current.queues.indexWhere((q) => q.sid == sid);
      if (i < 0) return null;
      return current.copyWith(
        queues: [...current.queues]
          ..[i] = current.queues[i].withHanded(deviceId, at),
      );
    });
  }

  /// Where [userId]'s [deviceId] takes a handoff: the queue it handed us,
  /// else its request queue (account-bearing) — as this process's handle
  /// lookup of the friend served it ([takeServedAddresses]), or, for a
  /// friendship made over the box, as the search answer that made it did
  /// ([ContactBoxOrigin.addresses], slice (f)). Null: nowhere yet.
  ({ContactOutbound to, bool viaRequest})? targetOf(int userId, int deviceId) {
    final record = _store.byUserId(userId);
    final held = record?.outbound
        .where((o) => o.peerDeviceId == deviceId)
        .firstOrNull;
    if (held != null) return (to: held, viaRequest: false);
    final request = _requestOf(userId, deviceId);
    return request == null ? null : (to: request, viaRequest: true);
  }

  ContactOutbound? _requestOf(int userId, int deviceId) =>
      _served[userId]?[deviceId] ??
      _store
          .byUserId(userId)
          ?.boxOrigin
          ?.addresses
          .where((a) => a.peerDeviceId == deviceId)
          .firstOrNull;

  /// [targetOf] for a HANDOFF (issue #208). A held address the friend device
  /// never answered this device on came from the contact backup — the queue
  /// the friend made for ANOTHER device of this account — so the handoff
  /// there is a PreKey message (no session yet, or one this device opened
  /// unanswered, like the box connect's prebuild) the friend refuses unasked
  /// (`prekey_unasked`; a revoked device holds that queue's sid and the
  /// account identity too). A friend takes a new device of an enrolled
  /// account only on its request queue, with the account's signed list
  /// beside the frame. Such a device goes there — a known request queue,
  /// else none, so the pass looks the friend up. [requireAnswer] is given
  /// only for an enrolled account; an un-enrolled one carries no list, so
  /// its handoff keeps the held address (decision 88).
  Future<Map<int, _Target>> _handoffTargets(
    int userId,
    Iterable<int> live, {
    required SessionAnswered? requireAnswer,
  }) async {
    final targets = <int, _Target>{};
    for (final device in live) {
      final target = targetOf(userId, device);
      if (target == null) continue;
      // A held address learned under another identity than the pinned one
      // is stale: only a request address ALREADY served stands in for it,
      // else the device gets nothing now (never a lookup for it).
      if (!target.viaRequest && _staleHeld(userId, device)) {
        final request = _requestOf(userId, device);
        if (request != null) targets[device] = (to: request, viaRequest: true);
        continue;
      }
      if (requireAnswer != null &&
          !target.viaRequest &&
          !await requireAnswer(userId, device)) {
        final request = _requestOf(userId, device);
        if (request != null) targets[device] = (to: request, viaRequest: true);
        continue;
      }
      targets[device] = target;
    }
    return targets;
  }

  /// Whether the address held for [userId]'s [device] is stale.
  bool _staleHeld(int userId, int device) {
    final held = _store
        .byUserId(userId)
        ?.outbound
        .where((o) => o.peerDeviceId == device)
        .firstOrNull;
    return held != null && (gate?.isStale(userId, held) ?? false);
  }

  /// Seals [frame] to [target] — as an account-bearing frame of this
  /// account on a request queue — and sends it; the box's answer.
  Future<BoxResult<void>?> send(
    ({ContactOutbound to, bool viaRequest}) target,
    BoxFrame frame, {
    FriendPermit? permit,
  }) async {
    final own = _store.userId;
    final sid = boxB64Decode(target.to.sid, kBoxSidBytes);
    final sealPub = boxB64Decode(target.to.sealPub, 32);
    if (own == null || sid == null || sealPub == null) return null;
    String? list;
    if (target.viaRequest) {
      final auth = await ownDeviceList?.call();
      final json = auth == null ? null : jsonEncode(auth);
      if (json != null && BoxFrame.carriedListFits(json, frame.signal.length)) {
        list = json;
      } else if (json != null) {
        // A device history too long for the frame: the handoff goes out
        // without it, and the friend learns this device from the answer our
        // other devices give its next frame's stale view (E50f).
        E2eDiagLog.add('BOX_OWN_LIST_TOO_LONG', {'chars': json.length});
      }
    }
    if (_disposed) return null;
    final body = target.viaRequest
        ? BoxFrame(
            kind: frame.kind,
            senderDeviceId: frame.senderDeviceId,
            senderUserId: own,
            signal: frame.signal,
            carriedList: list,
          ).encode()
        : frame.encode();
    final blob = await _seal.seal(sealPub, body);
    if (blob == null || _disposed) return null;
    // The gate runs here, after every await, in the step of the write.
    final g = gate;
    if (g != null) {
      final why = g.refusalOf(permit, target.to.sid);
      if (why != null) {
        E2eDiagLog.add('BOX_FRIEND_WRITE_REFUSED', {'why': why.name});
        return null;
      }
    }
    // A handoff carries no message: quiet, so it never wakes the friend's
    // closed device with an empty "new message" card (decision 91).
    return _box.send(sid, blob, mode: BoxSendMode.quiet);
  }

  /// Runs a pass once every gate is open; one at a time, and a request made
  /// meanwhile runs another after it.
  void run() {
    if (_disposed ||
        !_accountReady ||
        !_e2eReady ||
        encrypt == null ||
        liveDevices == null ||
        _box.state != BoxState.ready ||
        !_store.isOpen) {
      return;
    }
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    final mine = _passWaiters;
    _passWaiters = [];
    unawaited(
      _pass().whenComplete(() {
        _running = false;
        for (final c in mine) {
          c.complete();
        }
        if (_again && !_disposed) {
          _again = false;
          run();
        }
      }),
    );
  }

  void dispose() {
    _disposed = true;
    _retry?.cancel();
  }

  Future<void> _pass() async {
    _waitsForBox = false;
    final made = <BoxQueueAuth>[];
    List<_Plan>? plans;
    try {
      plans = await _plan(made);
    } finally {
      // Whatever stopped the plan: the box client asks only for a queue it was
      // told of.
      await _box.subscribe(made);
    }
    if (plans == null) return;
    // A handoff invites that device to write into the queue: it goes out only
    // once the box follows the queue, or what the device writes is not read
    // before that, and is lost if the box reaps the queue unclaimed.
    for (final plan in plans) {
      if (_disposed || !_accountReady) return;
      if (!_box.follows(plan.queue.rid)) {
        _waitsForBox = true;
        continue;
      }
      if (!await _handTo(plan.userId, plan.queue, plan.to)) return;
    }
    // Only now, and in no order: a request queue names its account, a
    // friend's own queue names nobody, and one right behind the other would
    // say whose it is.
    _toRing.shuffle(Random.secure());
    while (_toRing.isNotEmpty) {
      if (_disposed || !_accountReady) return;
      await _toRing.removeLast()();
    }
  }

  /// Which queue goes to which devices of which friend, every queue made that
  /// this takes; the new ones are added to [made], for the caller to subscribe
  /// in ONE frame. Null when the pass has to stop: the account or this object
  /// is gone, or the box refused a queue for its limit (a retry is armed).
  Future<List<_Plan>?> _plan(List<BoxQueueAuth> made) async {
    final lookup = liveDevices;
    if (lookup == null) return null;
    // EVERY friend, an address held for it or not (E114c): one with a live
    // device no address is held for is looked up below, so a pair that never
    // had a route gets one with no server list.
    final friends = [
      for (final record in _store.all)
        if (record.state == ContactState.friend) record.userId,
    ];
    // The stamps of accounts that are no friend go; this also re-reads the row
    // from disk, so another tab's lookup is seen by the checks below.
    await _store.pruneFriendLookups(friends.toSet());
    // Every lookup starts in this one turn, so a connect's lists leave as
    // one batched frame (E20a).
    // A quiet friend is read from the held list only: no fetch.
    final cached = cachedLiveDevices ?? lookup;
    final lists = await Future.wait([
      for (final f in friends) _quiet.contains(f) ? cached(f) : lookup(f),
    ]);
    // Every queue the pass hands is made first, so its new ones go out in
    // ONE subscribe frame (chunked by the client past 256): the box counts
    // subscribe frames, 60 per 15 min per IP.
    final plans = <_Plan>[];
    // Issue #208: a handoff the friend device never answered takes a request
    // queue — for an enrolled account only, whose frame carries the signed
    // list there.
    final ask = answered;
    final requireAnswer = ask != null && await ownDeviceList?.call() != null
        ? ask
        : null;
    for (var i = 0; i < friends.length; i++) {
      if (_disposed || !_accountReady) return null;
      final live = lists[i];
      final userId = friends[i];
      // A quiet pass with no held list hands nobody; each device's next
      // frame does ([friendHeard]).
      if (live == null) continue;
      // Slice (e): a device the friend revoked loses its address here and,
      // when it held our queue, our queue moves on without it (E50e).
      final revoked = await revokedDevices?.call(userId);
      if (revoked != null && revoked.isNotEmpty) {
        await _rotateAwayFromRevoked(userId, revoked, made);
      }
      await _retireExpired(userId, live.difference(revoked ?? const {}));
      var targets = await _handoffTargets(
        userId,
        live,
        requireAnswer: requireAnswer,
      );
      // A live device no address is held for, and a handoff to it due: its
      // request queue is asked of the server ONCE this process, by handle
      // (E114c) — never again when the lookup that served this friend's list
      // already ran, which took its addresses — and not within
      // [kFriendLookupInterval] of the last lookup of this friend by any
      // process (decision 120, E114n).
      // A device whose held address is merely STALE is not "no address":
      // staleness never causes a lookup (only the person's tap does).
      if (live.any(
            (d) =>
                !targets.containsKey(d) &&
                !_staleHeld(userId, d) &&
                _handoffDue(userId, d) &&
                !(_store
                        .byUserId(userId)
                        ?.queues
                        .firstOrNull
                        ?.quietCleared
                        .contains(d) ??
                    false),
          ) &&
          addressLookup != null &&
          !_quiet.contains(userId) &&
          !_addressesAsked.contains(userId) &&
          _lookupDue(userId)) {
        await lookupAddresses(userId);
        if (_disposed || !_accountReady) return null;
        targets = await _handoffTargets(
          userId,
          live,
          requireAnswer: requireAnswer,
        );
      }
      if (targets.isEmpty) continue;
      final hadQueue = _store.byUserId(userId)?.queues.isNotEmpty ?? false;
      switch (await _keys.ensureInbound(userId, subscribe: false)) {
        case InboundQueueCreated(:final queue):
          if (!hadQueue) {
            if (QueueKeys.authOf(queue) case final auth?) made.add(auth);
            // A new queue gets its push notifier (E9) like every contact
            // queue.
            _queueCreated();
          }
          plans.add((userId: userId, queue: queue, to: targets));
        case InboundQueueNotCreated(:final answer):
          if (!_refused(answer, 'create', userId: userId)) return null;
        case InboundQueueNotStored():
          continue;
      }
    }
    noteRoutes();
    return plans;
  }

  /// Slice (e), E50e, for friend [userId] whose verified list names the
  /// devices [revoked] REVOKED:
  ///  * the address of a revoked device is dropped (E7's rule);
  ///  * when our current queue was handed to (or acked by) one, it ROTATES:
  ///    a new queue leads, subscribed with this pass's others and handed
  ///    below to the live devices; the old one retires — still read, so what
  ///    a live device sent before it learned the new one arrives — and is
  ///    deleted once the box TTL has passed since
  ///    ([QueueKeys.retireInbound]).
  /// Only a device the list NAMES revoked counts, never one it merely does
  /// not name: another tab of this device may have adopted a newer list
  /// (a new device's handoff) that this tab's list predates.
  Future<void> _rotateAwayFromRevoked(
    int userId,
    Set<int> revoked,
    List<BoxQueueAuth> made,
  ) async {
    final record = _store.byUserId(userId);
    if (record == null) return;
    if (record.outbound.any((o) => revoked.contains(o.peerDeviceId))) {
      await _store.update(userId, (current) {
        if (current == null) return null;
        final kept = [
          for (final o in current.outbound)
            if (!revoked.contains(o.peerDeviceId)) o,
        ];
        return kept.length == current.outbound.length
            ? null
            : current.copyWith(outbound: kept);
      });
    }
    final lead = record.queues.firstOrNull;
    if (lead != null &&
        lead.retiredAt == null &&
        lead.takenBy.any(revoked.contains)) {
      final next = await _keys.rotateInbound(userId, lead, now: _now());
      if (next != null) {
        if (QueueKeys.authOf(next) case final auth?) made.add(auth);
        _queueCreated();
        E2eDiagLog.add('BOX_FRIEND_QUEUE_ROTATED', {'peer': userId});
      }
    }
  }

  /// Deletes friend [userId]'s queues retired more than the box TTL ago
  /// (E50e): nothing a live device sent there can still arrive. A queue a
  /// device in [live] took ([ContactQueue.takenBy]) stays until that device
  /// has acknowledged the lead, or leaves the list (revoke), or the
  /// friendship ends: the box answers `ok` for a deleted queue, so what the
  /// device still writes there would be lost without a sign (review 3, P1;
  /// a hold can keep the lead from being handed for longer than the TTL).
  /// When the TTL has run out and it still stays, its retirement is
  /// re-stamped to now (review 4, P3-1): the box delivers a window of
  /// frames in flight, so the ack of the lead can be read while the old
  /// queue still holds what the device wrote before it moved; the delete
  /// comes one full TTL after the last re-stamp (a pass inside the TTL
  /// writes nothing).
  Future<void> _retireExpired(int userId, Set<int> live) async {
    final queues = _store.byUserId(userId)?.queues ?? const <ContactQueue>[];
    final lead = queues.firstOrNull;
    for (final queue in queues.skip(1)) {
      final at = queue.retiredAt;
      if (at == null || _now().difference(at) <= kBoxRedeliveryWindow) {
        continue;
      }
      if (queue.takenBy.any(
        (d) => live.contains(d) && !(lead?.ackedBy.contains(d) ?? false),
      )) {
        final now = _now();
        await _store.update(userId, (current) {
          final i = current?.queues.indexWhere((q) => q.rid == queue.rid) ?? -1;
          if (current == null || i < 1) return null;
          return current.copyWith(
            queues: [...current.queues]..[i] = current.queues[i].retired(now),
          );
        });
        continue;
      }
      await _keys.retireInbound(userId, queue);
    }
  }

  /// Sends [auth] — this account's device list — as a `list_update` to
  /// every live device of every friend this device holds an address for
  /// (E50d: a revoke, sent by every surviving device). True only when the
  /// box took every frame; a live device with no address is skipped (a
  /// request queue reads only handoffs; its own next handoff to us, or
  /// the stale-view answer of E50f, carries our list instead). A device
  /// that took this version is not sent it again by a retry in this
  /// process: one friend that cannot be reached must not cost every other
  /// friend a blob per connect.
  Future<bool> announceOwnList(Map<String, dynamic> auth) async {
    final lookup = liveDevices;
    final seal = encrypt;
    if (_disposed ||
        lookup == null ||
        seal == null ||
        _box.state != BoxState.ready ||
        !_store.isOpen) {
      return false;
    }
    final version = auth['listVersion'];
    final json = jsonEncode(E2eEnvelope.buildListUpdate(auth));
    var all = true;
    for (final record in _store.all) {
      if (record.state != ContactState.friend || record.outbound.isEmpty) {
        continue;
      }
      final live = await lookup(record.userId);
      if (live == null) {
        all = false;
        continue;
      }
      for (final to in record.outbound) {
        if (!live.contains(to.peerDeviceId)) continue;
        final key = '${record.userId}:${to.peerDeviceId}:$version';
        if (_announced.contains(key)) continue;
        final permit = _permit(record.userId, to);
        if (_gateClosed(permit)) {
          all = false;
          continue;
        }
        final frame = await seal(
          record.userId,
          to.peerDeviceId,
          json,
          permit: permit,
        );
        final answer = frame == null
            ? null
            : await send((to: to, viaRequest: false), frame, permit: permit);
        if (answer is BoxOk) {
          _announced.add(key);
        } else {
          all = false;
          _failed(
            'announce',
            _codeOf(answer),
            userId: record.userId,
            device: to.peerDeviceId,
          );
        }
      }
    }
    E2eDiagLog.add('BOX_OWN_LIST_ANNOUNCED', {'all': all});
    return all;
  }

  /// Hands [queue], our queue for [userId], to each device in [targets]
  /// that has not acknowledged it, at most once per connect and once per
  /// [kFriendHandoffResend]. False to stop the pass (rate limited: a retry
  /// is armed).
  Future<bool> _handTo(
    int userId,
    ContactQueue queue,
    Map<int, _Target> targets,
  ) async {
    String handoffOf(List<String> took) => jsonEncode(
      E2eEnvelope.buildQueueHandoff(
        sid: queue.sid,
        sealPub: queue.sealPub,
        took: took,
      ),
    );
    final handoff = handoffOf(const []);
    for (final MapEntry(key: device, value: target) in targets.entries) {
      if (!_handoffDue(userId, device, queue)) continue;
      final key = '$userId:$device:${queue.sid}';
      final seal = encrypt;
      if (_disposed || seal == null) return false;
      // The one-shot's cleared devices stay quiet in EVERY later pass and
      // after a restart (review 4, P2-1): a session that is not usable is
      // never made for them here.
      if ((_quiet.contains(userId) || queue.quietCleared.contains(device)) &&
          !await (sessionUsable?.call(userId, device) ?? true)) {
        continue;
      }
      final permit = _permit(userId, target.to);
      if (_gateClosed(permit)) continue;
      final frame = await seal(
        userId,
        device,
        // A device that hears of us by its public queue: which queues of its
        // account we hold tells it whether we accepted what another asked.
        target.viaRequest ? handoffOf(_heldNames(userId)) : handoff,
        permit: permit,
      );
      if (frame == null) {
        _failed('encrypt', 'no_frame', userId: userId, device: device);
        continue;
      }
      final answer = await send(target, frame, permit: permit);
      if (answer is BoxOk) {
        _handed.add(key);
        await _markHanded(userId, device, queue.sid);
        E2eDiagLog.add('BOX_FRIEND_HANDOFF_SENT', {
          'device': device,
          'viaRequest': target.viaRequest,
        });
        if (target.viaRequest && !queue.handedAt.containsKey(device)) {
          _toRing.add(() => _ring(userId, device, handoff));
        }
        continue;
      }
      if (answer is BoxRefused<void> && answer.code == BoxCode.rateLimited) {
        return _refused(answer, 'send', userId: userId, device: device);
      }
      _failed('send', _codeOf(answer), userId: userId, device: device);
    }
    return true;
  }

  /// The queues of friend [userId] this device holds, by name.
  List<String> _heldNames(int userId) => [
    for (final to
        in _store.byUserId(userId)?.outbound ?? const <ContactOutbound>[])
      ?boxQueueName(to.sid),
  ];

  /// The words to friends' own queues ([_ring]) that wait for the last handoff.
  final List<Future<void> Function()> _toRing = [];

  /// Somebody who lost every device and started the account over has a key no
  /// friend knows, and a friend's app finishes a frame under it unread on its
  /// public request queue: anyone may write there in any name. So the first
  /// [handoff] to friend [userId]'s [device] also goes to the queue that device
  /// made for this account, which the contact backup gave back: there it is
  /// held and the person is asked (decision 143) before the first message. Not
  /// the daily repeats: each is one more card for a friend who leaves the
  /// question alone.
  ///
  /// Only from a device its account's list names alone, under a number that is
  /// not the first. A linked device and one restored with the words stand on a
  /// list beside others and have the account's key; restored while the old list
  /// was out of reach, one stands alone, and its word asks the friend nothing.
  Future<void> _ring(int userId, int device, String handoff) async {
    final held = _store
        .byUserId(userId)
        ?.outbound
        .where((o) => o.peerDeviceId == device)
        .firstOrNull;
    final seal = encrypt;
    if (held == null || seal == null || !await _startedOver()) return;
    final permit = _permit(userId, held);
    if (_gateClosed(permit)) return;
    final frame = await seal(userId, device, handoff, permit: permit);
    if (frame == null) return;
    final answer = await send(
      (to: held, viaRequest: false),
      frame,
      permit: permit,
    );
    E2eDiagLog.add('BOX_FRIEND_RUNG', {
      'device': device,
      'ok': answer is BoxOk,
    });
  }

  Future<bool> _startedOver() async {
    final list = (await ownDeviceList?.call())?['listCanonical'] as String?;
    if (list == null) return false;
    final devices = parseCanonicalDeviceList(base64Decode(list)).devices;
    return devices.length == 1 && devices.single.deviceId > 1;
  }

  /// A refusal while handing off: a rate limit stops the pass and arms a
  /// retry; anything else is logged and the pass goes on.
  bool _refused(
    BoxResult<Object?> answer,
    String stage, {
    int? userId,
    int? device,
  }) {
    _failed(stage, _codeOf(answer), userId: userId, device: device);
    if (answer is! BoxRefused<Object?> || answer.code != BoxCode.rateLimited) {
      return true;
    }
    _retry?.cancel();
    _retry = Timer(answer.retryAfter ?? kFriendHandoffRetry, () {
      _retry = null;
      run();
    });
    return false;
  }

  /// Logs a failed step durably once per friend device, stage and code per
  /// session: a pass repeats on every connect and friends list, and the
  /// durable log keeps only [E2ePersistentDiag.kMaxEntries] lines. A repeat
  /// goes to the in-memory ring only.
  void _failed(
    String stage,
    String code, {
    int? userId,
    int? device,
    Map<String, Object?> extra = const {},
  }) {
    final data = {
      'device': ?device,
      'stage': stage,
      'code': code,
      ...extra,
    };
    if (_failures.add('${userId ?? '-'}:${device ?? '-'}:$stage:$code')) {
      E2ePersistentDiag.record('BOX_FRIEND_HANDOFF_FAILED', data);
    } else {
      E2eDiagLog.add('BOX_FRIEND_HANDOFF_FAILED', data);
    }
  }

  /// A box answer as the log names it; null is a blob that could not be
  /// sealed.
  static String _codeOf(BoxResult<Object?>? answer) => switch (answer) {
    BoxRefused<Object?>(:final code) => code.wire,
    BoxUnknown<Object?>(:final reason) => reason.name,
    _ => 'seal',
  };
}

typedef _Target = ({ContactOutbound to, bool viaRequest});

typedef _Plan = ({int userId, ContactQueue queue, Map<int, _Target> to});

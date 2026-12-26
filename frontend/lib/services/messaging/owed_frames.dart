import 'dart:async';

import 'package:clock/clock.dart';

import '../../utils/e2e_envelope.dart';
import '../box/box_outbox.dart';
import '../contacts/contact_record.dart';
import 'account_scope.dart';
import 'box_link_slot.dart';
import 'flow_log.dart';
import 'frame_sender.dart';
import 'kept_actions.dart';

/// The frames of box sends some device took and some did not (E19l; a box
/// message's too since E93a), sent again to the devices still owed them:
/// from 30 s, then 2, 10 and 30 min (the last repeats), given up past 30 d
/// or once another account signed in. A message's and a delete's are in RAM
/// only (decision 19). Our own pins, edits and reactions are kept on the
/// device as well ([KeptActions], decision 170), from before their first
/// frame. Also the ONE counter both the action and the message path number
/// their sends with.
abstract interface class OwedFrames {
  /// The number of the next send, actions and messages alike; never reset.
  int nextSeq();

  /// Owes [peerDevices] of [peer] and our [siblings] the frames of [json]
  /// and [copyJson] under [key], send [seq]; replaces what [key] owed.
  /// [message]: a box message's frames, whose peer copies may wake
  /// ([boxFrameMode]), not an action's.
  void owe(
    String key, {
    required int seq,
    required int peer,
    required bool message,
    required String json,
    required String copyJson,
    required Set<int> peerDevices,
    required Set<int> siblings,
  });

  /// The kept action [key] that waits; null when none does. What an earlier
  /// start left counts too: [loadKept] first.
  KeptAction? waiting(String key);

  /// Reads what an earlier start left, once after each [retryNow].
  Future<void> loadKept();

  /// Owes [action] and keeps it on the device; it takes the place of an
  /// older one of its key at once, on the device too once this completes.
  Future<void> oweKept(KeptAction action);

  /// Tries [action], kept this moment, for the first time.
  Future<FirstTry> tryKept(KeptAction action);

  /// [action] can never go by itself: gone, unless one of its place stands
  /// already.
  FirstTry refuse(KeptAction action);

  /// [key] owes nothing any more, here and on the device.
  void drop(String key);

  /// The kept actions of [conversationId] go, a running one too.
  void dropChat(int conversationId);

  /// [friend]'s account identity is another one now: an edit made under the one
  /// before ends here ([OwedFrameLadder]'s `onEnded`).
  void keyMoved(int friend);

  /// Every owed frame, sent again now: the box is ready again.
  void retryNow();

  /// What a try needs besides the box may be there now (the device lists, a
  /// session, the judged journal): what came too early for it goes again.
  void kick();

  /// A fresh connect keeps what is owed; a sign-out and the shell's dispose
  /// forget it (decision 19). The counter is never reset.
  void reset(SendReset kind);
}

/// What the first try of a kept action came to ([OwedFrames.tryKept]).
enum FirstTry {
  /// A device of the friend took it.
  taken,

  /// It goes out by itself: there is no connection, or no answer came. Also of
  /// one whose frame had left when a newer one took its place: that one goes.
  waits,

  /// A newer one has its place before a frame left, the person took it back,
  /// or its message is gone: the row is not its to settle any more.
  gone,

  /// Refused with a connection, and no frame of it can have arrived: it is
  /// owed to nobody. A newer one that has its place meanwhile stays.
  refused,
}

/// Waits between the retries of frames some device did not take (E19l);
/// the last repeats.
const List<Duration> _retryDelays = [
  Duration(seconds: 30),
  Duration(minutes: 2),
  Duration(minutes: 10),
  Duration(minutes: 30),
];

/// How long owed frames are sent again: the box TTL, past which a device
/// could no longer hold the target either.
const Duration _retryLife = Duration(days: 30);

/// The frames of ONE box action — or box message (E93a) — some device took
/// and some did not (E19l): its envelopes exactly as first sent — same
/// `ts`, same payload, since every action is idempotent or last-writer-wins
/// by `(s, w)` and `ts`, and a message's wire id drops a repeat — and the
/// devices still owed them. A device whose queue was full is never owed:
/// it is paused instead ([FrameSender]).
class _Owed {
  _Owed({
    required this.seq,
    required this.owner,
    required this.peer,
    required this.message,
    required this.jsons,
    required this.copyJsons,
    required this.since,
  }) : action = null,
       early = false;

  _Owed.kept(KeptAction kept, {required this.seq, required this.owner})
    : action = kept,
      early = true,
      peer = kept.peer,
      message = false,
      jsons = kept.jsons,
      copyJsons = kept.copyJsons,
      since = kept.at {
    peerDevices.addAll(kept.peerDevices);
    siblings.addAll(kept.siblings ?? const {});
  }

  /// The send it retries ([OwedFrames.nextSeq]).
  final int seq;
  final int owner;
  final int peer;

  /// A box message's frames ([boxFrameMode]: its peer copies may wake),
  /// not an action's.
  final bool message;

  /// One envelope, and its copy for our other devices. More than one only for
  /// a reaction taken off ([KeptAction.jsons]).
  final List<String> jsons;
  final List<String> copyJsons;
  final DateTime since;

  /// The kept action it is, with its state on the device.
  final KeptAction? action;

  final Set<int> peerDevices = {};
  final Set<int> siblings = {};
  int attempts = 0;
  Timer? timer;

  /// The try that runs now.
  Future<void>? running;

  /// No frame of the last try, or of the one that runs, was handed to the box
  /// yet.
  bool early;

  /// One more try follows the one that runs: what it lacks came meanwhile.
  bool again = false;

  /// The last try had a connection, and nothing of it can have arrived.
  bool refused = false;

  bool get owesNothing => switch (action) {
    // Our own devices are looked up at its first try.
    final kept? when !kept.reached || kept.siblings == null => false,
    _ => peerDevices.isEmpty && siblings.isEmpty,
  };
}

/// [OwedFrames] on [FrameSender]: it knows frames and devices, never rows.
final class OwedFrameLadder implements OwedFrames {
  OwedFrameLadder({
    required AccountView account,
    required BoxLinkSource box,
    required FrameSender frames,
    KeptActions? kept,
    void Function(KeptAction action)? onRead,
    void Function(KeptAction action)? onEnded,
  }) : _account = account,
       _box = box,
       _frames = frames,
       _kept = kept,
       _onRead = onRead,
       _onEnded = onEnded;

  final AccountView _account;
  final BoxLinkSource _box;
  final FrameSender _frames;

  /// Where our own actions wait on the device; null = in RAM alone.
  final KeptActions? _kept;

  /// Told each action an earlier start left: the app may have ended before
  /// its row was written.
  final void Function(KeptAction action)? _onRead;

  /// Told each action that stood and can never go, with nothing of it sent: its
  /// row is to be undone, and the person told. The device has forgotten it by
  /// then: a look at the device meanwhile would find it and tell it again.
  final void Function(KeptAction action)? _onEnded;

  /// What is owed, by key (an action's per chat, type and target; a
  /// message's per wire id): the frames still owed, sent again until taken
  /// or 30 d.
  final Map<String, _Owed> _retries = {};
  int _seq = 0;

  /// The account whose kept actions were read, and the end of that read.
  (int, Future<void>)? _loaded;

  @override
  int nextSeq() => ++_seq;

  @override
  void owe(
    String key, {
    required int seq,
    required int peer,
    required bool message,
    required String json,
    required String copyJson,
    required Set<int> peerDevices,
    required Set<int> siblings,
  }) {
    final own = _account.userId;
    if (own == null) return;
    final retry =
        _Owed(
            seq: seq,
            owner: own,
            peer: peer,
            message: message,
            jsons: [json],
            copyJsons: [copyJson],
            since: clock.now(),
          )
          ..peerDevices.addAll(peerDevices)
          ..siblings.addAll(siblings);
    drop(key);
    _retries[key] = retry;
    _schedule(key, retry);
  }

  // ---------- Our own actions, kept on the device ----------

  @override
  KeptAction? waiting(String key) => _retries[key]?.action;

  @override
  Future<void> loadKept() {
    final own = _account.userId;
    if (own == null) return Future.value();
    if (_loaded case (final account, final read) when account == own) {
      return read;
    }
    // On the web the lists are looked at a while before the records open. An
    // action read then would find no row to be shown on, and would not be read
    // a second time; the look that follows the encryption reads it.
    if (_kept?.recordsOpen == false) return Future.value();
    final read = _load(own);
    _loaded = (own, read);
    return read;
  }

  Future<void> _load(int own) async {
    final kept = _kept;
    if (kept == null) return;
    try {
      final held = await kept.all(own);
      if (own != _account.userId) return;
      for (final action in held.values) {
        // Tapped while this was read: the newer one stands.
        if (_retries.containsKey(action.key)) continue;
        final retry = _Owed.kept(action, seq: nextSeq(), owner: own);
        _retries[action.key] = retry;
        final ended = _endedByKey(action.key, retry);
        if (!ended) _schedule(action.key, retry);
        if (!ended || action.out) _onRead?.call(action);
      }
    } on Object catch (e) {
      // The next box ready reads again.
      _loaded = null;
      e2eFlowLog('BOX_ACTIONS_NOT_READ', {'error': e.runtimeType.toString()});
    }
  }

  @override
  Future<void> oweKept(KeptAction action) async {
    final own = _account.userId;
    if (own == null) return;
    final older = _retries.remove(action.key);
    older?.timer?.cancel();
    if (older?.action case final before?) action.replace(before);
    final retry = _Owed.kept(action, seq: nextSeq(), owner: own);
    _retries[action.key] = retry;
    await _write(retry);
  }

  @override
  Future<FirstTry> tryKept(KeptAction action) async {
    final retry = _retries[action.key];
    if (retry == null || !identical(retry.action, action)) {
      return _cameTo(action, never: false);
    }
    await _retry(action.key, fresh: true);
    // The line may have gone under the try.
    return _cameTo(
      action,
      never: retry.refused && (_onBox || _forAnotherKey(retry)),
    );
  }

  @override
  FirstTry refuse(KeptAction action) => _cameTo(action, never: true);

  FirstTry _cameTo(KeptAction action, {required bool never}) {
    final key = action.key;
    final holds = identical(_retries[key]?.action, action);
    if (never && !action.reached && !action.stood) {
      if (holds) drop(key);
      if (holds || action.replaced) {
        action.refused = true;
        return FirstTry.refused;
      }
    }
    // One whose place was taken before a frame left never went: nobody was told
    // of it, and it holds up no newer one.
    if (action.out || !action.replaced) action.stood = true;
    if (action.reached) return FirstTry.taken;
    // Replaced once a frame had left: the friend may have it, until the newer
    // one comes.
    return holds || (action.replaced && action.out)
        ? FirstTry.waits
        : FirstTry.gone;
  }

  /// Whether the box is there. A stand-in session without this link is.
  bool get _onBox => _box.firstContact?.boxReady ?? true;

  bool _holdsStill(String key, _Owed retry) => identical(_retries[key], retry);

  // ---------- The key it was made under ----------

  /// Whether [retry] is an edit made under another identity of the friend than
  /// the one pinned now. It carries the whole text of a past message, and a key
  /// the person took later gets nothing written before it (decision 156). An
  /// edit that does not name its identity is one: nobody can say it is the same.
  bool _forAnotherKey(_Owed retry) {
    final action = retry.action;
    if (action == null || !action.hasWords) return false;
    final now = _frames.identityOf(retry.peer);
    return now != null && now != action.identity;
  }

  /// Ends [retry] for the friend when it is [_forAnotherKey]. True = nothing
  /// of it is left to do. One that may have reached the friend under his old
  /// key stands, as after any answer that never came, and our own devices still
  /// get their copy.
  bool _endedByKey(String key, _Owed retry) {
    if (!_forAnotherKey(retry)) return false;
    final action = retry.action!;
    if (action.out) {
      action.reached = true;
      retry.peerDevices.clear();
      if (!retry.owesNothing) return false;
      drop(key);
      return true;
    }
    if (!action.stood) {
      // Whoever sends it waits for this try, and undoes it.
      retry.refused = true;
      return true;
    }
    drop(key);
    _onEnded?.call(action);
    return true;
  }

  @override
  void keyMoved(int friend) {
    for (final MapEntry(:key, :value) in _retries.entries.toList()) {
      if (value.peer != friend || !_forAnotherKey(value)) continue;
      if (value.running == null) {
        _endedByKey(key, value);
      } else {
        value.again = true;
      }
    }
  }

  /// [retry]'s kept action, as it stands now, onto the device.
  Future<void> _write(_Owed retry) async {
    final action = retry.action;
    if (action == null) return;
    action.peerDevices = {...retry.peerDevices};
    if (action.siblings != null) action.siblings = {...retry.siblings};
    await _kept?.put(
      retry.owner,
      action,
      () => retry.owner == _account.userId && _holdsStill(action.key, retry),
    );
  }

  /// The device is asked before a kept action goes again: another tab may have
  /// sent it or have a newer one, and its chat or its account may be gone.
  /// False = [retry] is not to be sent.
  Future<bool> _asOnDevice(String key, _Owed retry) async {
    final action = retry.action;
    final kept = _kept;
    if (action == null || kept == null || !action.onDevice) return true;
    final Map<String, KeptAction> held;
    try {
      held = await kept.all(retry.owner);
    } on Object {
      // Not to be read now, which is no "gone".
      return true;
    }
    if (!_holdsStill(key, retry)) return false;
    final now = held[action.name];
    if (now != null && now.at.isAtSameMomentAs(action.at)) return true;
    _retries.remove(key);
    if (now != null) {
      _retries[key] = _Owed.kept(now, seq: nextSeq(), owner: retry.owner);
      await _retry(key, fresh: true);
    }
    return false;
  }

  // ---------- The retries ----------

  @override
  void drop(String key) {
    final retry = _retries.remove(key);
    retry?.timer?.cancel();
    if (retry?.action case final action? when retry!.owner == _account.userId) {
      // Not to be read now: it goes again later, and changes nothing there.
      _kept?.drop(retry.owner, action).ignore();
    }
  }

  @override
  void dropChat(int conversationId) {
    for (final MapEntry(:key, :value) in _retries.entries.toList()) {
      if (value.action?.conversationId == conversationId) drop(key);
    }
  }

  @override
  void retryNow() {
    // Again each time: another tab may have left one since.
    _loaded = null;
    _goOn(line: true);
  }

  @override
  void kick() => _goOn(line: false);

  /// [line]: the box is there again; else something else a try waits for. The
  /// count of tries starts anew.
  void _goOn({required bool line}) {
    final here = _retries.keys.toList();
    for (final key in here) {
      final retry = _retries[key]!;
      if (!line && !retry.early) continue;
      retry.attempts = 0;
      if (retry.running == null) {
        _retry(key).ignore();
      } else {
        retry.again = true;
      }
    }
    loadKept().then((_) {
      for (final MapEntry(:key, :value) in _retries.entries.toList()) {
        // What the device had kept. A message's frames owed meanwhile wait
        // their first step.
        if (value.action == null || here.contains(key)) continue;
        _retry(key).ignore();
      }
    }).ignore();
  }

  @override
  void reset(SendReset kind) {
    switch (kind) {
      case SendReset.freshConnect:
        break;
      case SendReset.signOut:
      case SendReset.dispose:
        for (final retry in _retries.values) {
          retry.timer?.cancel();
        }
        _retries.clear();
        _loaded = null;
    }
  }

  /// Sends [key]'s owed frames again, to the devices that have not taken
  /// them — never to one taken already (E19l). Given up past 30 d, or when
  /// another account signed in. Without the box nothing is sealed, and the
  /// next box ready tries again ([retryNow]). [fresh]: a kept action written
  /// this moment, which nobody can have changed.
  Future<void> _retry(String key, {bool fresh = false}) {
    final retry = _retries[key];
    if (retry == null) return Future.value();
    return retry.running ??= _run(key, retry, fresh: fresh);
  }

  Future<void> _run(String key, _Owed retry, {required bool fresh}) async {
    try {
      await _try(key, retry, fresh: fresh);
      var left = false;
      while (retry.again && _holdsStill(key, retry)) {
        left = left || (!retry.early && !retry.refused);
        await _try(key, retry, fresh: false);
        // What went unanswered may have arrived: nothing after it refuses.
        if (left) retry.refused = false;
      }
    } finally {
      retry.running = null;
    }
  }

  Future<void> _try(String key, _Owed retry, {required bool fresh}) async {
    retry
      ..timer?.cancel()
      ..timer = null
      ..again = false;
    if (retry.owner != _account.userId) {
      // Its account's copy stays on the device for that account.
      _retries.remove(key);
      return;
    }
    if (retry.action?.isOver(clock.now()) ??
        clock.now().difference(retry.since) >= _retryLife) {
      e2eFlowLog('BOX_ACTION_RETRY_EXPIRED', {'seq': retry.seq});
      drop(key);
      return;
    }
    if (_endedByKey(key, retry)) return;
    if (!_onBox) return;
    try {
      if (!fresh && !await _asOnDevice(key, retry)) return;
      await _resend(key, retry);
    } on Object catch (e) {
      e2eFlowLog('BOX_ACTION_RETRY_FAILED', {'error': e.runtimeType});
    }
    // Superseded, or every retry dropped, while it ran.
    if (!_holdsStill(key, retry)) return;
    if (retry.owesNothing) {
      drop(key);
      return;
    }
    retry.attempts++;
    _schedule(key, retry);
    await _write(retry);
  }

  /// One pass of [retry]: this connect's route, narrowed to the devices
  /// still owed and still live (a device gone from the list is owed nothing
  /// more), sealed afresh from the SAME envelopes. A kept action no device of
  /// the friend has yet goes to every one of this route.
  Future<void> _resend(String key, _Owed retry) async {
    retry
      ..refused = false
      ..early = true;
    final outbox = _box.outbox;
    if (outbox == null) return;
    final route = await _frames.route(
      retry.peer,
      outbox,
      outbox.addressesFor(retry.peer),
    );
    if (route == null) return;
    final action = retry.action;
    // Dropped or replaced while the lists were looked up. A message's frames
    // are never taken back.
    bool gone() => action != null && !_holdsStill(key, retry);
    if (gone()) return;
    final toFriend = action != null && !action.reached;
    final toOurs = action != null && action.siblings == null;
    final targets = [
      for (final t in route.targets)
        if (toFriend || retry.peerDevices.contains(t.peerDeviceId)) t,
    ];
    final siblings = [
      for (final s in route.siblings)
        if (toOurs || retry.siblings.contains(s.peerDeviceId)) s,
    ];
    // Every device of the friend is full: it waits for one with room.
    if (toFriend && targets.isEmpty) {
      retry.early = false;
      return;
    }
    retry.peerDevices
      ..clear()
      ..addAll([for (final t in targets) t.peerDeviceId]);
    retry.siblings
      ..clear()
      ..addAll([for (final s in siblings) s.peerDeviceId]);
    if (toOurs) action.siblings = {...retry.siblings};
    if (retry.owesNothing) return;
    var left = action?.out ?? false;
    if (action != null && !action.out) {
      // Before the first frame: the app may end before the answer.
      action.out = true;
      await _write(retry);
      if (gone()) return;
    }
    try {
      await _handOver(
        retry,
        route,
        targets: targets,
        siblings: siblings,
        gone: gone,
        onLeft: () => left = true,
      );
    } finally {
      // Nothing was sealed (the gate was closed), or every answer was a clear
      // no: nobody can have it.
      action?.out = left;
    }
  }

  /// Seals and hands over what [_resend] found. [onLeft]: a device took a frame
  /// or may have.
  Future<void> _handOver(
    _Owed retry,
    BoxRoute route, {
    required List<ContactOutbound> targets,
    required List<ContactOutbound> siblings,
    required bool Function() gone,
    required void Function() onLeft,
  }) async {
    final action = retry.action;
    final left = <(bool, int)>{};
    final got = <(bool, int)>{};
    String envelope(String json) => action == null
        ? json
        : E2eEnvelope.withListInfo(json, route.senderListInfo.toJson());
    // Until an answer says otherwise; a seal that throws leaves it so.
    retry.refused = true;
    for (var n = 0; n < retry.jsons.length; n++) {
      // A newer one took its place under the first: never an older wish after.
      if (n > 0 && gone()) return;
      // In one step with the permit the seal takes. The next try ends it.
      if (targets.isNotEmpty && _forAnotherKey(retry)) {
        retry
          ..refused = false
          ..again = true;
        return;
      }
      final sealed = await _frames.seal(
        (
          outbox: route.outbox,
          targets: targets,
          siblings: siblings,
          conversationId: route.conversationId,
          senderListInfo: route.senderListInfo,
          addressed: route.addressed,
        ),
        peer: retry.peer,
        json: envelope(retry.jsons[n]),
        copyJson: envelope(retry.copyJsons[n]),
      );
      if (sealed.failure != null) {
        // The gate opens by itself, once the journal is read.
        if (sealed.failure == SealFailure.calmHeld) retry.refused = false;
        return;
      }
      // What came until now is in this try, but for another key.
      if (retry.early) retry.again = _forAnotherKey(retry);
      retry.early = false;
      final answers = await _frames.deliver(
        route.outbox,
        retry.peer,
        sealed.frames,
        peerFrames: targets.length,
        message: retry.message,
        permit: sealed.permit,
      );
      for (var i = 0; i < answers.length; i++) {
        // Taken, or full: a full queue is paused, never owed (E93a).
        (answers[i].takenOrFull ? got : left).add((
          i < targets.length,
          sealed.frames[i].$1.peerDeviceId,
        ));
        if (i < targets.length && answers[i] == BoxSendOutcome.taken) {
          action?.reached = true;
        }
      }
      if (answers.contains(BoxSendOutcome.taken) ||
          answers.contains(BoxSendOutcome.unknown)) {
        retry.refused = false;
        onLeft();
      }
      e2eFlowLog('BOX_ACTION_RETRY', {
        'frames': sealed.frames.length,
        'accepted': answers.where((a) => a == BoxSendOutcome.taken).length,
      });
    }
    for (final (friends, device) in got.difference(left)) {
      (friends ? retry.peerDevices : retry.siblings).remove(device);
    }
  }

  void _schedule(String key, _Owed retry) {
    final wait =
        _retryDelays[retry.attempts < _retryDelays.length
            ? retry.attempts
            : _retryDelays.length - 1];
    retry.timer?.cancel();
    retry.timer = Timer(wait, () => _retry(key).ignore());
  }
}

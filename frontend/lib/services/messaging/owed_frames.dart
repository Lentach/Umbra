import 'dart:async';

import 'package:clock/clock.dart';

import '../box/box_outbox.dart';
import 'account_scope.dart';
import 'box_link_slot.dart';
import 'flow_log.dart';
import 'frame_sender.dart';

/// The frames of box sends some device took and some did not (E19l; a box
/// message's too since E93a), sent again to the devices still owed them:
/// from 30 s, then 2, 10 and 30 min (the last repeats), given up past 30 d
/// or once another account signed in. RAM only (decision 19: no persisted
/// outbox). Also the ONE counter both the action and the message path
/// number their sends with.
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

  /// [key] owes nothing any more.
  void drop(String key);

  /// Every owed frame, sent again now: the box is ready again.
  void retryNow();

  /// A fresh connect keeps what is owed; a sign-out and the shell's dispose
  /// forget it (decision 19). The counter is never reset.
  void reset(SendReset kind);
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
    required this.json,
    required this.copyJson,
    required this.since,
  });

  /// The send it retries ([OwedFrames.nextSeq]).
  final int seq;
  final int owner;
  final int peer;

  /// A box message's frames ([boxFrameMode]: its peer copies may wake),
  /// not an action's.
  final bool message;
  final String json;
  final String copyJson;
  final DateTime since;
  final Set<int> peerDevices = {};
  final Set<int> siblings = {};
  int attempts = 0;
  Timer? timer;
  bool running = false;

  bool get owesNothing => peerDevices.isEmpty && siblings.isEmpty;
}

/// [OwedFrames] on [FrameSender]: it knows frames and devices, never rows.
final class OwedFrameLadder implements OwedFrames {
  OwedFrameLadder({
    required AccountView account,
    required BoxLinkSource box,
    required FrameSender frames,
  }) : _account = account,
       _box = box,
       _frames = frames;

  final AccountView _account;
  final BoxLinkSource _box;
  final FrameSender _frames;

  /// What is owed, by key (an action's per chat, type and target; a
  /// message's per wire id): the frames still owed, sent again until taken
  /// or 30 d.
  final Map<String, _Owed> _retries = {};
  int _seq = 0;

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
            json: json,
            copyJson: copyJson,
            since: clock.now(),
          )
          ..peerDevices.addAll(peerDevices)
          ..siblings.addAll(siblings);
    drop(key);
    _retries[key] = retry;
    _schedule(key, retry);
  }

  @override
  void drop(String key) => _retries.remove(key)?.timer?.cancel();

  @override
  void retryNow() {
    for (final key in _retries.keys.toList()) {
      _retry(key).ignore();
    }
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
    }
  }

  /// Sends [key]'s owed frames again, to the devices that have not taken
  /// them — never to one taken already (E19l). Given up past 30 d, or when
  /// another account signed in.
  Future<void> _retry(String key) async {
    final retry = _retries[key];
    if (retry == null || retry.running) return;
    retry.timer?.cancel();
    retry.timer = null;
    if (retry.owner != _account.userId ||
        clock.now().difference(retry.since) >= _retryLife) {
      e2eFlowLog('BOX_ACTION_RETRY_EXPIRED', {'seq': retry.seq});
      drop(key);
      return;
    }
    retry.running = true;
    try {
      await _resend(retry);
    } on Object catch (e) {
      e2eFlowLog('BOX_ACTION_RETRY_FAILED', {'error': e.runtimeType});
    } finally {
      retry.running = false;
    }
    // Superseded, or every retry dropped, while it ran.
    if (!identical(_retries[key], retry)) return;
    if (retry.owesNothing) {
      _retries.remove(key);
      return;
    }
    retry.attempts++;
    _schedule(key, retry);
  }

  /// One pass of [retry]: this connect's route, narrowed to the devices
  /// still owed and still live (a device gone from the list is owed nothing
  /// more), sealed afresh from the SAME envelopes.
  Future<void> _resend(_Owed retry) async {
    final outbox = _box.outbox;
    if (outbox == null) return;
    final route = await _frames.route(
      retry.peer,
      outbox,
      outbox.addressesFor(retry.peer),
    );
    if (route == null) return;
    final targets = [
      for (final t in route.targets)
        if (retry.peerDevices.contains(t.peerDeviceId)) t,
    ];
    final siblings = [
      for (final s in route.siblings)
        if (retry.siblings.contains(s.peerDeviceId)) s,
    ];
    retry.peerDevices.retainAll({for (final t in targets) t.peerDeviceId});
    retry.siblings.retainAll({for (final s in siblings) s.peerDeviceId});
    if (retry.owesNothing) return;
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
      json: retry.json,
      copyJson: retry.copyJson,
    );
    if (sealed.failure != null) return;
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
      if (answers[i] == BoxSendOutcome.failed) continue;
      final device = sealed.frames[i].$1.peerDeviceId;
      (i < targets.length ? retry.peerDevices : retry.siblings).remove(device);
    }
    e2eFlowLog('BOX_ACTION_RETRY', {
      'frames': sealed.frames.length,
      'accepted': answers.where((a) => a == BoxSendOutcome.taken).length,
    });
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

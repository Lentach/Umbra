import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../../utils/e2e_envelope.dart';
import '../box/box_friend_gate.dart';
import '../box/box_outbox.dart';
import '../contacts/contact_record.dart';
import '../encryption_service.dart' show WireKey;
import 'account_scope.dart';
import 'box_action_failure.dart';
import 'box_link_slot.dart';
import 'chat_directory.dart';
import 'flow_log.dart';
import 'frame_sender.dart';
import 'kept_actions.dart';
import 'owed_frames.dart';

/// What [ActionSender.send] came to (E19l, E19m, E19n, E19o).
enum ActionDelivery {
  /// A device of the chat's peer took a frame.
  peerTook,

  /// No device of the peer took one, yet the action stands: one of our own
  /// devices took its copy, or — not for a delete, E19o — a frame went out
  /// and its answer never came (F5), or there is no connection and it waits on
  /// the device (decision 170). The peer may still lack it.
  unconfirmed,

  /// A newer one has its place before a frame left, the person took it back,
  /// or its message is gone: the row is not its to settle any more.
  gone,

  /// It will not arrive: the caller undoes the action and reports it.
  failed;

  /// The action stands on the sender, and what a device did not take is
  /// owed by a retry.
  bool get stands => this != failed;
}

/// One box action's retry key (E19l): per chat, type and target, so a
/// later action of that type on that target supersedes what an earlier one
/// still owes.
String _actionKey(int conversationId, String type, WireKey target) =>
    '$conversationId|$type|${_nameOf(target)}';

/// A chat has one pin, whatever it names: the newest one takes the place of
/// every other.
String _pinKey(int conversationId) => '$conversationId|${E2eEnvelope.typePin}';

String _nameOf(WireKey target) => '${target.senderId}:${target.wireId}';

/// Reactions, pins, edits and deletes-for-everyone of a box message on
/// their way out (item 4, E19a-E19p): one action's frames to every live
/// device of the chat's peer and to our siblings, and the failures the chat
/// screen reports. What a device did not take is owed through [OwedFrames],
/// which holds the newest per type and target; the optimistic rows and their
/// reverts stay with the caller, which reports a failure after its revert.
final class ActionSender {
  ActionSender({
    required AccountView account,
    required BoxLinkSource box,
    required ChatDirectory chats,
    required FrameSender frames,
    required OwedFrames owed,
  }) : _account = account,
       _box = box,
       _chats = chats,
       _frames = frames,
       _owed = owed;

  final AccountView _account;
  final BoxLinkSource _box;
  final ChatDirectory _chats;
  final FrameSender _frames;
  final OwedFrames _owed;

  /// Box message actions NO device took (item 4, E19h/E19l), for the chat
  /// screen.
  final StreamController<BoxActionFailure> _failures =
      StreamController<BoxActionFailure>.broadcast();

  /// Sends one action on [target], a message of [conversationId], exactly
  /// as a box message travels (E19a): a Signal message per live peer device
  /// and a SENT COPY naming the peer per live sibling.
  ///
  /// [ActionDelivery.peerTook] when a device of the peer took its frame;
  /// [ActionDelivery.unconfirmed] when none did but one of our own devices took
  /// its copy (E19l), a frame went out and its answer never came (F5: a
  /// browser flushes a frame it held when the network returns), or there is no
  /// connection. Either way the action stands, and every device not known to
  /// hold it is owed the same envelopes. [ActionDelivery.failed] for a route
  /// that is gone, a key that waits for the person's yes, a missing session, a
  /// seal that threw, or a refusal everywhere; nothing ever goes to the server
  /// instead (decisions 25, 46).
  ///
  /// A pin, an edit and a reaction are kept on the device before their first
  /// frame, and go out by themselves until each device has them, also after the
  /// app was closed (decision 170, [OwedFrames.oweKept]). [failures] says that
  /// one waits. A delete for everyone is not kept ([_delete]).
  ///
  /// [was]: what the message had before (a reaction's emoji, an edit's words),
  /// for [takeBack]. [undo]: told, when the action fails, what the message has
  /// again; that is not [was] when an older one failed just before it. [endsAt]:
  /// when the message disappears.
  Future<ActionDelivery> send(
    int conversationId,
    String type,
    WireKey target, {
    required DateTime sentAt,
    String? emoji,
    bool? on,
    String content = '',
    Object? was,
    void Function(Object? was)? undo,
    DateTime? endsAt,
  }) async {
    if (type == E2eEnvelope.typeDelete) {
      return _delete(conversationId, target, sentAt: sentAt);
    }
    ActionDelivery failed(String why) {
      e2eFlowLog('BOX_ACTION_FAILED', {'t': type, 'why': why});
      return ActionDelivery.failed;
    }

    final own = _account.userId;
    final outbox = _box.outbox;
    final peer = own == null ? null : _chats.peerOf(conversationId, own: own);
    if (outbox == null || peer == null) return failed('no_box');
    final addresses = outbox.addressesFor(peer);
    if (addresses.isEmpty) return failed('no_route');
    final identity = _frames.identityOf(peer);
    await _owed.loadKept();
    if (own != _account.userId) return failed('signed_out');

    final pin = type == E2eEnvelope.typePin;
    final key = pin
        ? _pinKey(conversationId)
        : _actionKey(conversationId, type, target);
    // What waits already did not reach everybody: the friend may still have
    // what was before it.
    final before = _owed.waiting(key);
    final had = before == null ? was : before.note[_was];
    final may = {
      if (before == null) was else ...?(before.note[_may] as List<Object?>?),
      if (before != null && before.out) before.note[_now],
    };
    // Taken off: an `off` names the emoji it takes off, and the friend may
    // have another one than the row here, which showed what still waited.
    final emojis = type == E2eEnvelope.typeReact && on == false
        ? {...may.whereType<String>(), if (may.every((e) => e == null)) emoji}
        : {emoji};
    String build(String? emoji, {int? to}) => jsonEncode(
      E2eEnvelope.buildAction(
        type,
        targetSender: target.senderId,
        targetWire: target.wireId,
        sentAt: sentAt,
        emoji: emoji,
        on: on,
        content: content,
        sentTo: to,
      ),
    );
    final action = KeptAction(
      key: key,
      conversationId: conversationId,
      peer: peer,
      at: sentAt,
      ttl: endsAt == null
          ? null
          : max(1, (endsAt.difference(sentAt).inMilliseconds / 1000).ceil()),
      identity: identity,
      jsons: [for (final e in emojis) build(e)],
      copyJsons: [for (final e in emojis) build(e, to: peer)],
      note: {
        _was: had,
        if (type == E2eEnvelope.typeReact) ...{
          _may: may.toList(),
          _now: on! ? emoji : null,
        },
      },
      was: was,
    );
    // Kept before anything is asked: the lists of this connect may still be on
    // their way, and the app may end before they come.
    await _owed.oweKept(action);
    final never = await _frames.neverGoes(peer, outbox, addresses);
    // A frame that left meanwhile, at a box ready, says more than the look.
    switch (never == null || action.out
        ? await _owed.tryKept(action)
        : _owed.refuse(action)) {
      case FirstTry.taken:
        return ActionDelivery.peerTook;
      case FirstTry.gone:
        return ActionDelivery.gone;
      case FirstTry.waits:
        if (!action.replaced) {
          reportFailure(
            endsAt == null
                ? BoxActionFailure.waits
                : BoxActionFailure.waitsWhileThere,
          );
        }
        return ActionDelivery.unconfirmed;
      case FirstTry.refused:
        undo?.call(action.undone);
        return failed(never ?? 'refused');
    }
  }

  static const String _was = 'was';

  /// What the friend has instead of [action], which waited and never went: what
  /// the message had before the first one of its kind that waited.
  static Object? friendHas(KeptAction action) => action.note[_was];

  /// The reactions the friend may have beside the one it takes the place of.
  static const String _may = 'may';
  static const String _now = 'now';

  /// The person is back at what [target] had before the action of [type] that
  /// still waits ([same] looks at its `was`): that action goes, and nothing is
  /// sent. Answers what the message had. Null when there is none, when a frame
  /// may have left, or when a second device of ours is to hear of it, which
  /// may have changed it meanwhile: then the way back is an action like any
  /// other. Never for a pin: every device keeps the time of the newest pin or
  /// unpin, and two that differ could end with two different pins.
  Future<({Object? was})?> takeBack(
    int conversationId,
    String type,
    WireKey target,
    bool Function(Object? was) same,
  ) async {
    await _owed.loadKept();
    final key = _actionKey(conversationId, type, target);
    final waiting = _owed.waiting(key);
    if (waiting == null ||
        waiting.out ||
        (_box.outbox?.siblingAddresses().isNotEmpty ?? true) ||
        !same(waiting.note[_was])) {
      return null;
    }
    _owed.drop(key);
    return (was: waiting.note[_was]);
  }

  /// [target] is deleted on this device, or, null, its whole chat: no edit and
  /// no reaction of ours on it goes any more. A pin of it does: it took the
  /// place of the pin before it, which the friend would see for good.
  Future<void> forget(int conversationId, WireKey? target) async {
    if (target == null) return _owed.dropChat(conversationId);
    await _owed.loadKept();
    for (final type in [E2eEnvelope.typeEdit, E2eEnvelope.typeReact]) {
      _owed.drop(_actionKey(conversationId, type, target));
    }
  }

  /// The delete for everyone of [target]: all its frames are built before the
  /// first goes out, and only a device's word makes it stand
  /// ([ActionDelivery.peerTook], or [ActionDelivery.unconfirmed] for one of
  /// our own). No device took it, its answers lost or not (E19o), is
  /// [ActionDelivery.failed]: done here and lost on its way, it would leave
  /// the friend a message the sender can no longer delete; kept here, a frame
  /// flushed later leaves the sender one to delete again. What a device did
  /// not take is owed in RAM (decision 170 does not name a delete).
  Future<ActionDelivery> _delete(
    int conversationId,
    WireKey target, {
    required DateTime sentAt,
  }) async {
    const type = E2eEnvelope.typeDelete;
    void failed(String why, [Object? error]) =>
        e2eFlowLog('BOX_ACTION_FAILED', {
          't': type,
          'why': why,
          if (error != null) 'error': error.runtimeType.toString(),
        });
    final own = _account.userId;
    final outbox = _box.outbox;
    final peer = own == null ? null : _chats.peerOf(conversationId, own: own);
    if (outbox == null || peer == null) {
      failed('no_box');
      return ActionDelivery.failed;
    }
    final addresses = outbox.addressesFor(peer);
    if (addresses.isEmpty) {
      failed('no_route');
      return ActionDelivery.failed;
    }
    final BoxRoute? route;
    try {
      route = await _frames.route(peer, outbox, addresses);
    } on Object {
      failed('unverified');
      return ActionDelivery.failed;
    }
    if (route == null) {
      failed('no_route');
      return ActionDelivery.failed;
    }
    // Every peer device paused (E93a): nothing is sealed, as for a message.
    if (route.targets.isEmpty) {
      failed('peers_full');
      return ActionDelivery.failed;
    }
    String build({int? to}) => jsonEncode(
      E2eEnvelope.buildAction(
        type,
        targetSender: target.senderId,
        targetWire: target.wireId,
        sentAt: sentAt,
        sentTo: to,
        senderListInfo: route!.senderListInfo.toJson(),
      ),
    );
    final json = build();
    final copyJson = build(to: peer);
    final List<(ContactOutbound, Uint8List)> frames;
    final FriendPermit? permit;
    try {
      final sealed = await _frames.seal(
        route,
        peer: peer,
        json: json,
        copyJson: copyJson,
      );
      if (sealed.failure != null) {
        failed(sealed.failure!.name);
        return ActionDelivery.failed;
      }
      frames = sealed.frames;
      permit = sealed.permit;
    } on Object catch (e) {
      // An encrypt that threw: nothing went out, so it is reported like any
      // other that no device took.
      failed('seal_threw', e);
      return ActionDelivery.failed;
    }
    final answers = await _frames.deliver(
      route.outbox,
      peer,
      frames,
      peerFrames: route.targets.length,
      message: false,
      permit: permit,
    );
    e2eFlowLog('BOX_ACTION_SEND', {
      't': type,
      'frames': frames.length,
      'accepted': answers.where((a) => a == BoxSendOutcome.taken).length,
      'unanswered': answers.where((a) => a == BoxSendOutcome.unknown).length,
    });
    // `FrameSender.seal` builds the peer devices' frames first.
    final delivery =
        answers.take(route.targets.length).contains(BoxSendOutcome.taken)
        ? ActionDelivery.peerTook
        : answers.contains(BoxSendOutcome.taken)
        ? ActionDelivery.unconfirmed
        : ActionDelivery.failed;
    if (delivery == ActionDelivery.failed) return delivery;
    final key = _actionKey(conversationId, type, target);
    _owed.drop(key);
    final owedPeers = <int>{};
    final owedSiblings = <int>{};
    for (var i = 0; i < answers.length; i++) {
      if (answers[i].takenOrFull) continue;
      // `FrameSender.seal` builds the peer devices' frames first.
      (i < route.targets.length ? owedPeers : owedSiblings).add(
        frames[i].$1.peerDeviceId,
      );
    }
    if (owedPeers.isNotEmpty || owedSiblings.isNotEmpty) {
      _owed.owe(
        key,
        seq: _owed.nextSeq(),
        peer: peer,
        message: false,
        json: json,
        copyJson: copyJson,
        peerDevices: owedPeers,
        siblings: owedSiblings,
      );
    }
    return delivery;
  }

  /// Each pin, edit or delete-for-everyone NO device took (nor may have,
  /// F5 — a delete only on a device's word, E19o), once its optimistic
  /// state is undone.
  Stream<BoxActionFailure> get failures => _failures.stream;

  /// [failure] goes to [failures], unless the shell is gone.
  void reportFailure(BoxActionFailure failure) {
    if (!_failures.isClosed) _failures.add(failure);
  }

  /// The shell's dispose ends [failures]. A fresh connect and a sign-out change
  /// nothing here.
  void dispose() => _failures.close().ignore();
}

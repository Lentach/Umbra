import 'dart:async';
import 'dart:convert';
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
import 'owed_frames.dart';

/// What [ActionSender.send] came to (E19l, E19m, E19n, E19o).
enum ActionDelivery {
  /// A device of the chat's peer took a frame.
  peerTook,

  /// No device of the peer took one, yet the action stands: one of our own
  /// devices took its copy, or — not for a delete, E19o — a frame went out
  /// and its answer never came (F5). The peer may still lack it.
  unconfirmed,

  /// Nothing can have arrived: the caller undoes the action and reports it.
  failed;

  /// The action stands on the sender, and what a device did not take is
  /// owed by a retry.
  bool get stands => this != failed;
}

/// One box action's retry key (E19l): per chat, type and target, so a
/// later action of that type on that target supersedes what an earlier one
/// still owes.
String _actionKey(int conversationId, String type, WireKey target) =>
    '$conversationId|$type|${target.senderId}:${target.wireId}';

/// Reactions, pins, edits and deletes-for-everyone of a box message on
/// their way out (item 4, E19a-E19l): one action's frames to every live
/// device of the chat's peer and to our siblings, the newest send per type
/// and target, and the failures the chat screen reports. What a device did
/// not take is owed through [OwedFrames]; the optimistic rows and their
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

  /// The newest action send some device took — or may have, its answer
  /// lost (F5) — per [_actionKey]: an older send settling after it leaves
  /// no retry (E19l).
  final Map<String, int> _newestTaken = {};

  /// Sends one action on [target], a message of [conversationId], exactly
  /// as a box message travels (E19a): a Signal message per live peer device
  /// and a SENT COPY naming the peer per live sibling, all built before the
  /// first goes out. [ActionDelivery.peerTook] when a device of the peer
  /// took its frame; [ActionDelivery.unconfirmed] when none did but one of
  /// our own devices took its copy (E19l), or a frame went out and its
  /// answer never came (F5): that device may hold it — a browser flushes a
  /// frame it held when the network returns. Either way the action stands,
  /// and every device not known to hold it is owed the same envelopes by a
  /// retry. [ActionDelivery.failed] — nothing can have arrived — for a
  /// route that is gone or cannot be verified, a missing session, a seal
  /// that threw, or a refusal or no connection everywhere; nothing ever
  /// goes to the server instead (decisions 19, 25, 46). A delete for
  /// everyone no device took is [ActionDelivery.failed] too, its answers
  /// lost or not (E19o): done here and lost on its way, it would leave the
  /// friend a message the sender can no longer delete; kept here, a frame
  /// flushed later leaves the sender one to delete again.
  Future<ActionDelivery> send(
    int conversationId,
    String type,
    WireKey target, {
    required DateTime sentAt,
    String? emoji,
    bool? on,
    String content = '',
  }) async {
    void failed(String why, [Object? error]) =>
        e2eFlowLog('BOX_ACTION_FAILED', {
          't': type,
          'why': why,
          if (error != null) 'error': error.runtimeType.toString(),
        });
    final send = _owed.nextSeq();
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
        emoji: emoji,
        on: on,
        content: content,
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
      // An encrypt that threw: nothing went out, so the action is undone
      // and reported like any other that no device took.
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
    final unansweredStands =
        type != E2eEnvelope.typeDelete &&
        answers.contains(BoxSendOutcome.unknown);
    // `FrameSender.seal` builds the peer devices' frames first.
    final delivery =
        answers.take(route.targets.length).contains(BoxSendOutcome.taken)
        ? ActionDelivery.peerTook
        : answers.contains(BoxSendOutcome.taken) || unansweredStands
        ? ActionDelivery.unconfirmed
        : ActionDelivery.failed;
    if (delivery == ActionDelivery.failed) return delivery;
    final key = _actionKey(conversationId, type, target);
    // A newer action of this type on this target, taken already, owns
    // every device's state: this one is owed to nobody any more.
    if ((_newestTaken[key] ?? 0) > send) return delivery;
    _newestTaken[key] = send;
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
        seq: send,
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

  /// A sign-out forgets the newest sends; the shell's dispose also ends
  /// [failures]. A fresh connect keeps both.
  void reset(SendReset kind) {
    switch (kind) {
      case SendReset.freshConnect:
        break;
      case SendReset.signOut:
        _newestTaken.clear();
      case SendReset.dispose:
        _newestTaken.clear();
        _failures.close().ignore();
    }
  }
}

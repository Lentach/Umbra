import 'dart:typed_data';

import '../../models/message_model.dart';
import '../../utils/e2e_envelope.dart';
import '../../utils/e2e_persistent_diag.dart';
import '../box/box_frame.dart';
import '../box/box_outbox.dart';
import '../contacts/contact_record.dart';
import 'account_scope.dart';
import 'box_link_slot.dart';
import 'device_seals.dart';
import 'flow_log.dart';
import 'frame_sender.dart';
import 'read_chains.dart';
import 'signal_port.dart';

/// Multi-device while a linked device is offline (owner decision 101 A), the
/// forwarding half: a friend's box message needs an address for at least ONE
/// live device of ours that relays (`rl`), and every device of ours it was
/// addressed to forwards it — `t: 'relay'`, quiet, through the sibling's
/// self-queue — to each live sibling the friend could not address (the
/// envelope's `ad`). Only a frame just read HERE is forwarded; one that was
/// relayed to us never is again, nor is one whose read outlived its session
/// ([ReadChains.stale]): the siblings below are those of the account signed in
/// now. Best effort: nothing here fails a read, and nothing looks a list up or
/// builds a session.
abstract interface class SiblingRelay {
  /// An authenticated frame of friend [user]'s [device] said whether that
  /// device [relays] (`rl`, E101b): a message addressed to a relaying device
  /// covers its siblings. Kept on that device's address when it changes.
  void noteFriend(int user, int device, {required bool relays});

  /// [noteFriend] for a frame whose envelope is not parsed yet (a handoff on
  /// our request queue).
  void noteFriendIn(int user, int device, String plaintext);

  /// Friend [msg]'s message [plaintext] ([parsed]) was read here for the first
  /// time: on to each live sibling its `ad` does not name.
  void message(MessageModel msg, E2eEnvelopeFields parsed, String plaintext);

  /// Friend [msg]'s action, the same way, unless it was not the friend's to
  /// take: an edit or a delete of someone else's message (E19b).
  void action(MessageModel msg, E2eEnvelopeFields parsed, String plaintext);
}

/// [SiblingRelay] through the siblings' self-queues ([BoxLinkSource]): the own
/// list held ([SignalPort]) says who is live, a [DeviceSeals] seals, the
/// [FrameSender] hands over and knows who is paused, [ReadChains] whether the
/// read's session still runs. Holds no state.
final class BoxSiblingRelay implements SiblingRelay {
  BoxSiblingRelay({
    required AccountView account,
    required SignalPort signal,
    required BoxLinkSource box,
    required FrameSender frames,
    required DeviceSeals seals,
    required ReadChains chains,
  }) : _account = account,
       _signal = signal,
       _box = box,
       _frames = frames,
       _seals = seals,
       _chains = chains;

  final AccountView _account;
  final SignalPort _signal;
  final BoxLinkSource _box;
  final FrameSender _frames;
  final DeviceSeals _seals;
  final ReadChains _chains;

  @override
  void noteFriend(int user, int device, {required bool relays}) {
    final link = _box.friends;
    if (link == null) return;
    final held = link
        .contactOf(user)
        ?.outbound
        .where((o) => o.peerDeviceId == device)
        .firstOrNull;
    // A device with no address yet is still told, so the handoff that
    // brings one keeps the latest word.
    if (held != null && held.relays == relays) return;
    link.friendRelays(user, device, relays: relays).ignore();
  }

  @override
  void noteFriendIn(int user, int device, String plaintext) {
    final E2eEnvelopeFields parsed;
    try {
      parsed = E2eEnvelope.parse(plaintext);
    } on Object {
      return;
    }
    noteFriend(user, device, relays: parsed.relays);
  }

  @override
  void action(MessageModel msg, E2eEnvelopeFields parsed, String plaintext) {
    if (parsed.addressed == null) return;
    final action = E2eEnvelope.parseAction(plaintext);
    if (action == null) return;
    final senderOnly =
        action.type == E2eEnvelope.typeEdit ||
        action.type == E2eEnvelope.typeDelete;
    if (senderOnly && action.targetSender != msg.senderId) return;
    message(msg, parsed, plaintext);
  }

  @override
  void message(MessageModel msg, E2eEnvelopeFields parsed, String plaintext) {
    // Our callers awaited since the frame was opened.
    if (_chains.stale) return;
    final addressed = parsed.addressed;
    final own = _account.userId;
    final outbox = _box.outbox;
    if (addressed == null ||
        !_signal.isWired ||
        own == null ||
        outbox == null) {
      return;
    }
    final friend = msg.senderId;
    // The list held: a lookup timed by a box frame would tell the server
    // when this account reads (E50f).
    final ownList = _signal.cachedDeviceList(own);
    if (ownList == null) {
      e2eFlowLog('BOX_RELAY_SKIPPED', {'peer': friend, 'why': 'no_own_list'});
      return;
    }
    final selfQueues = outbox.siblingAddresses();
    final missing = [
      for (final d in ownList.liveDeviceIds)
        if (d != _signal.ownDeviceId && !addressed.contains(d)) d,
    ];
    final targets = [for (final d in missing) ?selfQueues[d]];
    if (targets.length != missing.length) {
      e2eFlowLog('BOX_RELAY_SKIPPED', {
        'peer': friend,
        'why': 'no_self_queue',
        'devices': missing.length - targets.length,
      });
    }
    final origin = msg.originDeviceId;
    if (targets.isEmpty || origin == null) return;
    final json = E2eEnvelope.buildRelay(
      user: friend,
      device: origin,
      envelope: plaintext,
    );
    _send(outbox, own, friend, targets, json).ignore();
  }

  /// Seals [json] for each sibling in [targets] and hands it to its
  /// self-queue, quiet (decision 91: a relay never wakes our closed
  /// device). Like a send, it never fetches a pre-key bundle (E38b) and
  /// never seals to a paused device (E93a): every seal moves that device's
  /// chain, and an offline sibling's full queue would otherwise take one
  /// step per friend message.
  Future<void> _send(
    BoxOutbox outbox,
    int own,
    int friend,
    List<ContactOutbound> targets,
    String json,
  ) async {
    void failed(int device, String why) =>
        E2ePersistentDiag.record('BOX_RELAY_FAILED', {
          'peer': friend,
          'device': device,
          'why': why,
        });
    try {
      final frames = <(ContactOutbound, Uint8List)>[];
      for (final to in targets) {
        final device = to.peerDeviceId;
        final usable = await _frames.sessionUsable(own, device);
        // The seal is made by the account signed in at that moment.
        if (_chains.stale) return;
        if (!usable) {
          failed(device, 'no_session');
          continue;
        }
        if (!_frames.admit(own, device)) {
          e2eFlowLog('BOX_RELAY_SKIPPED', {
            'peer': friend,
            'device': device,
            'why': 'paused',
          });
          continue;
        }
        // A seal that fails answers null, never a throw: the frames already
        // sealed still go. Each moved its device's chain, and the relay is
        // that sibling's only route.
        final frame = await _seals.own(device, json);
        if (frame == null) {
          failed(device, 'encrypt');
        } else if (frame.signal.length > BoxFrame.maxSignalBytes) {
          failed(device, 'too_long');
        } else {
          frames.add((to, frame.encode()));
        }
      }
      if (frames.isEmpty) return;
      final answers = await _frames.deliver(
        outbox,
        own,
        frames,
        peerFrames: 0,
        message: false,
      );
      for (var i = 0; i < answers.length; i++) {
        final device = frames[i].$1.peerDeviceId;
        e2eFlowLog('BOX_RELAY_SENT', {
          'peer': friend,
          'device': device,
          'outcome': answers[i].name,
        });
        if (!answers[i].takenOrFull) failed(device, 'deliver');
      }
    } on Object catch (e) {
      e2eFlowLog('BOX_RELAY_FAILED', {
        'peer': friend,
        'error': e.runtimeType.toString(),
      });
    }
  }
}

import '../../utils/e2e_envelope.dart';
import '../box/box_frame.dart';
import '../box/box_friend_gate.dart';
import '../contacts/contact_record.dart';
import 'account_scope.dart';
import 'box_link_slot.dart';
import 'device_lists.dart';
import 'flow_log.dart';
import 'frame_sender.dart';
import 'signal_port.dart';

/// Seals one frame for ONE device, building its session when there is none:
/// what the queue handoffs, their acks, the sibling copies and the frames of
/// first contact are made with. The senders of messages, receipts and typing
/// never do that (E38b): they seal through the frame sender.
abstract interface class DeviceSeals {
  /// Encrypts [json] for this account's own [device] and frames it as from
  /// THIS device. Null for every failure, never a throw — E2E not ready, no
  /// session could be built, Signal threw: the relay counts on it, whose frames
  /// sealed before must still go. Null, too, for any device the own VERIFIED
  /// list does not name live, this one included: the server's
  /// `ownRequestQueues` says which siblings exist, but it must never decide who
  /// is handed our self-queue — rotation (decision 27) depends on a revoked or
  /// phantom device never holding it.
  ///
  /// [fresh] (a re-key, decision 37): the session is REBUILT from the
  /// sibling's bundle first — `EncryptionProvider.ensureSession`'s rebuild,
  /// which builds over the record, so libsignal archives the current state
  /// and what the sibling already sent on it still reads — and the frame is
  /// a PreKey message.
  Future<BoxFrame?> own(int device, String json, {bool fresh = false});

  /// Encrypts [json] for friend [user]'s [device] and frames it as from THIS
  /// device, under [permit] (the box asks only for friends). Null when it
  /// cannot now: no permit, E2E not ready, a device the friend's VERIFIED
  /// list does not name live (a list says which devices exist, never who is
  /// handed our queue, E2), or no session could be built. [fresh] (a re-key)
  /// rebuilds the session from the device's bundle first, so the frame is a
  /// PreKey message. Runs at connect or in answer to an inbound frame, never
  /// timed by a send (decision 21).
  Future<BoxFrame?> friend(
    int user,
    int device,
    String json, {
    bool fresh = false,
    FriendPermit? permit,
  });

  /// [friend] with a permit for [device] at [to] taken here, BEFORE Signal
  /// seals [json] under it: a closed gate seals nothing and moves no ratchet.
  /// [exemptJournal] frees the account-delete goodbye of the journal clause.
  Future<({BoxFrame? frame, FriendPermit? permit})> friendAt(
    int user,
    int device,
    ContactOutbound to,
    String json, {
    bool exemptJournal = false,
  });
}

/// [DeviceSeals] on the account's Signal sessions ([DeviceListSource] builds
/// them), the live devices of [DeviceLists] and the friend gate of the
/// [FrameSender]. Holds no state.
final class SignalDeviceSeals implements DeviceSeals {
  SignalDeviceSeals({
    required AccountView account,
    required SignalPort signal,
    required DeviceListSource source,
    required BoxLinkSource box,
    required FrameSender frames,
    required DeviceLists lists,
  }) : _account = account,
       _signal = signal,
       _source = source,
       _box = box,
       _frames = frames,
       _lists = lists;

  final AccountView _account;
  final SignalPort _signal;
  final DeviceListSource _source;
  final BoxLinkSource _box;
  final FrameSender _frames;
  final DeviceLists _lists;

  @override
  Future<BoxFrame?> own(int device, String json, {bool fresh = false}) async {
    final own = _account.userId;
    if (own == null || !_signal.isE2EReady) return null;
    try {
      final verified =
          _signal.cachedDeviceList(own) ??
          await _source.getVerifiedDeviceList(own);
      if (device == _signal.ownDeviceId || !verified.isLiveDevice(device)) {
        e2eFlowLog('BOX_SIBLING_NOT_LIVE', {'device': device});
        return null;
      }
      if (fresh) _source.markSessionRebuild(own, deviceId: device);
      await _source.ensureSession(own, deviceId: device);
      return BoxFrame.fromSignalCiphertext(
        await _signal.encrypt(own, json, deviceId: device),
        senderDeviceId: _signal.ownDeviceId,
      );
    } on Object catch (e) {
      e2eFlowLog('BOX_SIBLING_ENCRYPT_FAILED', {
        'device': device,
        'error': e.runtimeType.toString(),
      });
      return null;
    }
  }

  @override
  Future<BoxFrame?> friend(
    int user,
    int device,
    String json, {
    bool fresh = false,
    FriendPermit? permit,
  }) async {
    if (!_signal.isE2EReady) return null;
    // Fails closed: the caller takes the permit BEFORE any await of its own
    // (the gate: a calm hold, an unjudged journal, a stale address all
    // refuse it) and carries it to the write. None taken seals nothing.
    if (permit == null) {
      e2eFlowLog('BOX_FRIEND_NO_PERMIT', {'peer': user, 'device': device});
      return null;
    }
    if (!await _lists.friendDeviceIsLive(user, device)) {
      e2eFlowLog('BOX_FRIEND_NOT_LIVE', {'peer': user, 'device': device});
      return null;
    }
    try {
      // A session built where there was NONE, or a re-key's fresh one, makes
      // this device the one that asked: that device's own PreKey answer may
      // replace it (two friends starting, or re-keying each other, at once)
      // and is read for a while. Without it for a re-key, two devices that
      // re-key each other at once refuse each other for good. Accepted
      // residual (owner, decision 49): a revoked device of the friend can
      // provoke our re-key and replace that device's session in the window.
      final started =
          fresh || !await _signal.hasSessionWith(user, deviceId: device);
      if (fresh) _source.markSessionRebuild(user, deviceId: device);
      await _source.ensureSession(user, deviceId: device);
      // A frame to a friend's device says whether this device relays
      // (decision 101 A, E101b).
      final frame = BoxFrame.fromSignalCiphertext(
        await _signal.encrypt(
          user,
          E2eEnvelope.toFriend(json, relays: _frames.vouchesRelay),
          deviceId: device,
          admit: permit.admitsSession,
        ),
        senderDeviceId: _signal.ownDeviceId,
      );
      if (started && frame != null) {
        _box.friends?.friendSessionStarted(user, device);
      }
      return frame;
    } on Object catch (e) {
      e2eFlowLog('BOX_FRIEND_ENCRYPT_FAILED', {
        'peer': user,
        'device': device,
        'error': e.runtimeType.toString(),
      });
      return null;
    }
  }

  @override
  Future<({BoxFrame? frame, FriendPermit? permit})> friendAt(
    int user,
    int device,
    ContactOutbound to,
    String json, {
    bool exemptJournal = false,
  }) async {
    final permit = _frames.permitFor(user, to: [to], goodbye: exemptJournal);
    if (permit == null) return (frame: null, permit: null);
    final frame = await friend(user, device, json, permit: permit);
    return (frame: frame, permit: permit);
  }
}

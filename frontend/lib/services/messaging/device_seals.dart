import '../box/box_frame.dart';
import '../box/box_friend_gate.dart';
import '../contacts/contact_record.dart';

/// Seals one frame for ONE device, building its session when there is none:
/// what the queue handoffs, their acks, the sibling copies and the frames of
/// first contact are made with. The senders of messages, receipts and typing
/// never do that (E38b): they seal through the frame sender.
abstract interface class DeviceSeals {
  /// Encrypts [json] for this account's own [device] and frames it as from
  /// THIS device. Null when it cannot now (E2E not ready, no session could be
  /// built) and for any device the own VERIFIED list does not name live, this
  /// one included: the server's `ownRequestQueues` says which siblings exist,
  /// but it must never decide who is handed our self-queue — rotation
  /// (decision 27) depends on a revoked or phantom device never holding it.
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

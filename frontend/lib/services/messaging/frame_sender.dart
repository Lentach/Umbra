import 'dart:typed_data';

import '../box/box_friend_gate.dart';
import '../box/box_outbox.dart';
import '../box/box_wire.dart';
import '../contacts/contact_record.dart';
import '../device_list/sender_list_info.dart';

/// A box send's plan (slice (c)): one address per live peer device that
/// has one, and — sibling queues part B — one self-queue per live other
/// device of ours. `addressed` names the peer devices addressed when some
/// live one was not (decision 101 A: the envelope's `ad`, so they relay it
/// to the rest); null when every live device was, and for receipts and
/// typing, which are never relayed.
typedef BoxRoute = ({
  BoxOutbox outbox,
  List<ContactOutbound> targets,
  List<ContactOutbound> siblings,
  int conversationId,
  SenderListInfo senderListInfo,
  List<int>? addressed,
});

/// Why a box send could not build its frames ([FrameSender.seal]).
enum SealFailure { noSession, tooLong, calmHeld }

/// Every frame of one box send, built before the first goes out, or why it
/// could not be built; `detail` names what failed, for the log; `permit` is
/// the friend gate's, taken before anything was sealed.
typedef Sealed = ({
  List<(ContactOutbound, Uint8List)> frames,
  SealFailure? failure,
  Map<String, Object> detail,
  FriendPermit? permit,
});

/// What a reset of the shell asks of the frame sender (plan §2 rule 3).
enum SendReset { freshConnect, signOut, dispose }

/// The bottom of the box send path (plan appendix C): where a frame goes
/// (route), how it is sealed (the friend gate first, every session checked
/// before anything is encrypted), how it is handed to the box (deliver), and
/// which devices are paused because their queue is full (E93a). It knows
/// devices and frames, not messages: no message id, no row, no notifier.
abstract interface class FrameSender {
  /// Where a message to [peer] goes over the box (slice (c), decision 16 as
  /// amended by 101 A): only when the peer is covered and every live OTHER
  /// device of ours has a self-queue address. Null = no route, and only on
  /// evidence; a device list this connect did not verify THROWS.
  /// [addresses] is [outbox]'s answer for the peer, taken by the caller
  /// without an await. [peerOnly] (receipts and typing): the peer half
  /// alone, naming no sibling.
  Future<BoxRoute?> route(
    int peer,
    BoxOutbox outbox,
    Map<int, ContactOutbound> addresses, {
    bool peerOnly = false,
  });

  /// A permit to seal for friend [friend] (optionally toward [to]), from the
  /// box's gate; null while it is closed (a calm hold included). A stand-in
  /// outbox that is not the box session gives an open permit.
  FriendPermit? permitFor(
    int friend, {
    Iterable<ContactOutbound> to = const [],
    bool goodbye = false,
  });

  /// Whether this device tells friends it relays (`rl`, decision 101 A).
  bool get vouchesRelay;

  /// Every frame of one send along [route], built before the first goes out:
  /// [json] per peer device, [copyJson] per sibling.
  Future<Sealed> seal(
    BoxRoute route, {
    required int peer,
    required String json,
    required String copyJson,
  });

  /// Hands [frames] — the first [peerFrames] to [peer]'s devices, the rest
  /// our own siblings' — to [outbox] all at once and applies the answers to
  /// the pause. The answers, in [frames]' order.
  Future<List<BoxSendOutcome>> deliver(
    BoxOutbox outbox,
    int peer,
    List<(ContactOutbound, Uint8List)> frames, {
    required int peerFrames,
    required bool message,
    FriendPermit? permit,
  });

  /// One sealed frame to its address, as [mode]: a friend's queue under
  /// [permit] when [outbox] is the box session.
  Future<BoxSendOutcome> deliverOne(
    BoxOutbox outbox,
    (ContactOutbound, Uint8List) frame, {
    required BoxSendMode? mode,
    required FriendPermit? permit,
  });

  /// What the box answered each of [frames], applied to the pause.
  void noteAnswers(
    int peer,
    List<(ContactOutbound, Uint8List)> frames,
    List<BoxSendOutcome> answers, {
    required int peerFrames,
  });

  /// What the box answered one frame sealed to [device] of [user], applied
  /// to the pause: a full queue pauses it, a frame taken ends its pause.
  void noteAnswer(int user, int device, BoxSendOutcome answer);

  /// Whether [device] of [user] is paused with its probe not yet due.
  bool isPaused(int user, int device);

  /// Whether a frame may be sealed to [device] of [user] now; spends a due
  /// probe.
  bool admit(int user, int device);

  /// Ends the pause of [device] of [user]; true when it was paused.
  bool resume(int user, int device);

  /// Whether a box frame may be encrypted to [device] of [user] as things
  /// stand: a session is held and no rebuild of it is pending. A box frame
  /// never builds one (E38b).
  Future<bool> sessionUsable(int user, int device);

  /// A sign-out and the shell's dispose forget the pause; a fresh connect
  /// keeps it.
  void reset(SendReset kind);
}

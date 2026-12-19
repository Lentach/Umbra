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

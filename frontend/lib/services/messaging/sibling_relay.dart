import '../../models/message_model.dart';
import '../../utils/e2e_envelope.dart';

/// Multi-device while a linked device is offline (owner decision 101 A), the
/// forwarding half: a friend's box message needs an address for at least ONE
/// live device of ours that relays (`rl`), and every device of ours it was
/// addressed to forwards it — `t: 'relay'`, quiet, through the sibling's
/// self-queue — to each live sibling the friend could not address (the
/// envelope's `ad`). Only a frame just read HERE is forwarded; one that was
/// relayed to us never is again. Best effort: nothing here fails a read, and
/// nothing looks a list up or builds a session.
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

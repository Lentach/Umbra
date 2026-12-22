import '../../models/message_model.dart';
import '../contacts/contact_record.dart';
import 'calm_holds.dart';
import 'shell_notice.dart';

/// Which reset of the shell reaches the holds ([ForeignHolds.reset]): each
/// forgets every hold and every held frame's mark (the journal offers the
/// frames again). A same-account reconnect, a disconnect and a dispose keep
/// them.
enum HoldReset { freshConnect, signOut }

/// Friend frames under a key other than the friend's pinned one, held UNREAD
/// until the person decides (plan B3, decision 143): the visible hold (the red
/// bar), or the calm one, a neutral line the person taps (decision 152, option
/// C). The one module that holds, ends or clears a calm hold; everyone else
/// reads [CalmHoldsView].
///
/// The journal row is the frame. A read answers false for one that is held, so
/// the row stays and is offered again; what is kept here is RAM only.
abstract interface class ForeignHolds {
  /// The shell must notify now: a calm line appeared, changed or went.
  ShellNotice get changed;

  /// PreKey frame [msg] is of the pinned key, or its friend has none pinned:
  /// its own mark goes, and so does a calm hold of the key it carries (what
  /// waited for that line may be sent). True when it had been held as a
  /// decision-88 re-mint: that judgement stands, since the accept dropped the
  /// list it was made on.
  bool settle(MessageModel msg);

  /// PreKey frame [msg] of [peer] is under a FOREIGN key and was never
  /// decrypted: held, calmly for an unverified friend with warnings off, else
  /// visibly, and the person is told once per frame (decision 161). [remint]:
  /// judged a decision-88 re-mint. False while it is held; true when it is
  /// finished: unparseable, or [peer] is no friend any more.
  Future<bool> hold(
    MessageModel msg,
    ContactRecord? peer, {
    required bool remint,
    required DateTime receivedAt,
  });

  /// [msg] could not be read, and [peer] has a frame held: it rides the session
  /// that frame would build, so it waits behind it. Answers as [hold] does.
  Future<bool> holdBehind(MessageModel msg, ContactRecord? peer);

  /// Message [id] was opened: its mark goes.
  void opened(int id);

  /// The friendship with [peer] ended, or its frame is refused for good: a calm
  /// hold goes, and what waited behind it becomes ordinary failed sends.
  void end(int peer);

  /// What the calm line of [peer] shows; null when none waits.
  CalmHoldState? stateOf(int peer);

  /// The person tapped [peer]'s calm line: the waiting key is confirmed from a
  /// fresh served bundle. One run at a time; a second tap does nothing.
  /// Confirmed: the held frames are read. Refused: the visible hold. No answer:
  /// the line stays and can be tapped again.
  Future<void> confirm(int peer);

  /// The shell's reset of [kind].
  void reset(HoldReset kind);
}

import '../../models/message_model.dart';
import '../../utils/e2e_envelope.dart';
import '../contacts/contact_record.dart' show BoxPin;
import '../encryption_service.dart' show WireKey;
import 'shell_notice.dart';

/// Which reset of the shell reaches the chat rows ([ChatRows.reset]): each
/// forgets which seen marks this session wrote. A same-account reconnect, a
/// disconnect and a dispose keep them.
enum RowsReset { freshConnect, signOut }

/// The box messages a chat holds on this device, as they are shown and
/// changed (release-4 design §3 "2.4-2"): a held message found by the name
/// every device shares for it, what a received action does to it (item 4,
/// decisions 45-46, E19a-E19k), its removal with every quote and pin of it,
/// the stored rows merged into the chat on screen, and what a chat being
/// SHOWN means for its messages: the countdown starts (decision 41), the
/// peer is told (E61d) and a restart does not count them as unread
/// (decision 73).
///
/// The one frame it sends is the read receipt. A person's own action goes
/// out through the shell's action wrappers, which settle their row here.
abstract interface class ChatRows {
  /// The shell must notify now: a row of a chat changed (plan §2 rule 4).
  ShellNotice get changed;

  /// The box message [wire] names in [conversationId]: the open chat's row,
  /// an unsaved one, a cached one, else rebuilt from its record. Only a LOCAL
  /// id counts (a server-id record of an older build is no target, decision
  /// 46), only in this chat (E19b), and never one deleted here.
  Future<MessageModel?> held(WireKey wire, int conversationId);

  /// Shows [updated], a held box row an action changed, wherever it is
  /// displayed; RAM only.
  void show(MessageModel updated);

  /// [show], then its record, the copy a restart reads (E19d). Neither, for a
  /// message deleted here meanwhile.
  Future<void> replace(MessageModel updated);

  /// Every reply of the open chat quotes its message as it is held now.
  void reEnrichQuotes();

  /// One received action (E19b). [actor] is the AUTHENTICATED sender (the
  /// peer whose session decrypted it, or our own account for a sibling's sent
  /// copy), [peer] the other party of [conversationId], the chat it arrived
  /// for; its target is resolved only there. Always finished: an action that
  /// is not the actor's to take is dropped, and a react, pin or edit whose
  /// target is not held YET is parked until it lands (E19k).
  Future<bool> takeAction(
    E2eEnvelopeFields parsed,
    String plaintext, {
    required int actor,
    required int peer,
    required int conversationId,
    required DateTime receivedAt,
  });

  /// Applies what was parked for [msg], a box message just PROVEN stored (a
  /// peer's or a sibling's sent copy), by the rules of live receipt, oldest
  /// first, then drops it (E19k).
  Future<void> applyParked(MessageModel msg);

  /// Sets [conversationId]'s E2E pin to [next] when it is newer than the one
  /// held (E19b, the rule in [BoxPin.supersedes]), showing [shown] for a pin.
  /// False when [next] lost.
  bool takePin(int conversationId, BoxPin next, {MessageModel? shown});

  /// Delete-for-everyone of [wire] in [conversationId] (E19c), on the
  /// sender's devices and every receiver alike: a tombstone first, so a copy
  /// arriving later is dropped; then the record, its box media copy and the
  /// row; every reply's quote words; and a pin naming it.
  Future<void> deleteForEveryone(int conversationId, WireKey wire);

  /// Message [messageId] of [conversationId] gone from this device alone:
  /// delete-for-me, or the local half of [deleteForEveryone].
  void deleteHere(int messageId, int conversationId);

  /// Queues [msg]'s box attachment for download, received at [receivedAt]
  /// (E17c); never awaited.
  void prefetch(MessageModel msg, DateTime receivedAt);

  /// [conversationId] was read: each of its messages starts its countdown,
  /// then the peer is told when the switch is on, then the seen mark moves.
  /// Nothing while the app is hidden, whatever chat is open: a hidden PWA
  /// with a mounted chat route used to mark every arriving message READ while
  /// the person was away (field bug, users 48/90, Aug 2026). With no chat
  /// list wired it counts as visible.
  void markRead(int conversationId);

  /// The read report alone, for the chat on screen, if any: its device lists
  /// became ready this connect, or the app is visible again.
  void reportShown();

  /// Starts the countdown of every received box message in [conversationId]
  /// that has a timer and has not started one (decision 41): the first time
  /// this device SHOWS it, the chat open and the app in the foreground.
  void startCountdowns(int conversationId);

  /// Adds [conversationId]'s stored box messages to the open chat once its
  /// first history page has landed, with the sends that did not go out
  /// (decision 104). What it holds is shown then: the peer is told, the seen
  /// mark moves, the countdowns start and the chat's pin finds its message,
  /// in THIS order (not the one of [markRead]). Nothing when another chat is
  /// on screen by the time the records are read.
  Future<void> mergeStored(int conversationId);

  /// The shell's reset of [kind].
  void reset(RowsReset kind);
}

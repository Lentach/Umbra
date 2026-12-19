import 'dart:math';

import '../../models/message_model.dart';
import '../../utils/e2e_envelope.dart';
import '../box/box_wire.dart';
import 'shell_notice.dart';

/// What a reset of the shell asks of the signal sender (plan §2 rule 3).
enum SignalReset { freshConnect, reconnect, disconnect, signOut, dispose }

/// The account's owed arrival confirmations (`boxowed_v1`, honest ticks), as
/// the signal sender reads and writes them.
abstract interface class OwedReceiptStore {
  /// Whether the encryption layer is wired yet; until it is, nothing is owed
  /// or sent.
  bool get isWired;

  /// Every confirmation account [own] owes: per peer, wire id → since when.
  Future<Map<int, Map<String, int>>> owedDelivered(int own);

  /// [own] owes [peer] the confirmation of [wire]; null (nothing written)
  /// while the encryption layer is not wired.
  Future<void>? oweDelivered(int own, int peer, String wire);

  /// [wires] are confirmed to (or read by) [peer]: [own] owes them no more.
  Future<void> dropOwedDelivered(int own, int peer, List<String> wires);
}

/// Receipts and typing of a box chat (metadata-privacy slice (g), decisions
/// 61-62, E61a-E61f; honest ticks, 0.2.113), the frames this device sends
/// and the peer's typing and voice indicator it shows: the arrival
/// confirmations it owes and their delay, the dedupe of the read reports the
/// shell's read scan sends, our typing and voice frames, and the indicator
/// state the chat screen reads ([indicatorsChanged]).
///
/// `rcpt d` ("arrived") is ALWAYS sent and honoured, whatever the switch
/// says. Only the read receipt `rcpt r` and typing follow the device-local
/// switch [receiptsAndTyping].
abstract interface class SignalSender {
  /// The device-local switch (E61c), read live at every check:
  /// `ConversationsScreen` wires `SettingsProvider.receiptsAndTyping`. OFF:
  /// no `rcpt r` and no `typ` is sent. `rcpt d` does not depend on it.
  bool Function() get receiptsAndTyping;
  set receiptsAndTyping(bool Function() on);

  /// Picks the wait before a drain's arrival confirmations go out (2 to
  /// 45 s); replaced in tests.
  Random get random;
  set random(Random random);

  /// Raised when the peer's typing or voice indicator changed; the shell
  /// notifies its listeners at once.
  ShellNotice get indicatorsChanged;

  /// The inbox read everything queued so far — the end of one drain: what
  /// this device took since the last drain end is confirmed to its senders
  /// after ONE random delay counted from now.
  void onReadsIdle();

  /// [msg], a peer's box message, is held here: owed to its sender as
  /// `rcpt d`. A sibling's sent copy is ours and owes nothing.
  void owe(MessageModel msg);

  /// Sends what is owed ([onlyPeer]: that friend alone) and past its delay
  /// ([includeWaiting]: and still inside it).
  Future<void> flushOwed({int? onlyPeer, bool includeWaiting = false});

  /// A state change that may let a refused confirmation through: what is
  /// owed and past its delay is tried again.
  void retryOwed({int? peer});

  /// The friendship with [friend] ended: what waits for him waits no more.
  void forgetPeer(int friend);

  /// [peer]'s message [wire] is named in a `rcpt r` now; false when it
  /// already was (in flight or taken).
  bool markReadReported(int peer, String wire);

  /// The `rcpt r` naming [peer]'s [wire] was taken by no device.
  void unmarkReadReported(int peer, String wire);

  /// The composer changed in [conversationId], a box chat with [peer].
  void typing(int peer, int conversationId);

  /// A voice recording to [peer] in [conversationId] started or stopped.
  void recordingVoice(
    int peer,
    int conversationId, {
    required bool isRecording,
  });

  /// Sends [envelope] once to every live device of [peer], kept as [mode].
  /// True when at least one device's box took its frame.
  Future<bool> send(int peer, Map<String, dynamic> envelope, BoxSendMode mode);

  /// The peer's [typing] in [conversationId] was taken.
  void showTyping(int conversationId, E2eTyping typing);

  /// A message of the peer in [conversationId] is shown: its typing and
  /// voice indicator end. Raises nothing: the shell notifies the arrival.
  void peerMessageArrived(int conversationId);

  /// Whether the peer of [conversationId] is typing now.
  bool isPeerTyping(int conversationId);

  /// Whether the peer of [conversationId] is recording a voice note now.
  bool isPeerRecordingVoice(int conversationId);

  /// The shell's [kind] of reset.
  void reset(SignalReset kind);
}

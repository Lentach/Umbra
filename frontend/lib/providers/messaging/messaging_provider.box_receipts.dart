part of '../messaging_provider.dart';

/// Receipts and typing of a box chat: the shell's entry points (metadata-
/// privacy slice (g), decisions 61–62, E61a–E61f; honest ticks, 0.2.113).
/// What is sent, owed and shown lives in the signal sender ([SignalSender]),
/// which also takes a peer's typing frame; the read report of the chat on
/// screen and a peer's receipt frame in [ChatRows].
///
/// `rcpt d` ("arrived") is ALWAYS sent and honoured, whatever the switch
/// says. Only the read receipt `rcpt r` and typing follow the device-local
/// switch [MessagingProvider.receiptsAndTyping]: off, neither is sent and
/// every one received is ignored.
extension MessagingBoxReceipts on MessagingProvider {
  /// The inbox read everything queued so far — the end of one drain: what
  /// this device took since the last drain end is confirmed to its senders
  /// after one random delay ([SignalSender.onReadsIdle]).
  void onBoxReadsIdle() => _signalSender.onReadsIdle();

  /// The composer changed in [conversationId], a box chat with [peer]
  /// ([SignalSender.typing]).
  void _sendBoxTyping(int peer, int conversationId) {
    if (!_outbox.inLine(peer)) _signalSender.typing(peer, conversationId);
  }

  /// A voice recording to [peer] in [conversationId] started or stopped
  /// ([SignalSender.recordingVoice]).
  void _sendBoxRecordingVoice(
    int peer,
    int conversationId, {
    required bool isRecording,
  }) => _signalSender.recordingVoice(
    peer,
    conversationId,
    isRecording: isRecording,
  );
}

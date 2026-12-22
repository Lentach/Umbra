part of '../messaging_provider.dart';

/// Receipts and typing of a box chat as the shell still holds them
/// (metadata-privacy slice (g), decisions 61–62, E61a–E61f; honest ticks,
/// 0.2.113): the receipt and typing frames taken from a peer. What is sent,
/// owed and shown lives in the signal sender ([SignalSender]), the read report
/// of the chat on screen in [ChatRows]; the inbound side moves with the reader
/// (plan step 2.4).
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
  void _sendBoxTyping(int peer, int conversationId) =>
      _signalSender.typing(peer, conversationId);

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

  /// A `rcpt` or `typ` from [msg]'s sender, the peer of [msg]'s chat.
  /// Always finished: a `rcpt d` is honoured whatever the switch says (the
  /// arrival tick is for everyone); with the switch off a `rcpt r` and a
  /// `typ` are ignored, and a malformed one is dropped whole.
  Future<bool> _takeBoxSignal(
    MessageModel msg,
    String type,
    String plaintext,
  ) async {
    void dropped(String why) =>
        e2eFlowLog('BOX_SIGNAL_DROPPED', {'t': type, 'why': why});
    final conversationId = msg.conversationId;
    if (type == E2eEnvelope.typeTyping) {
      if (!receiptsAndTyping()) {
        dropped('switch_off');
        return true;
      }
      final typing = E2eEnvelope.parseTyping(plaintext);
      if (typing == null) {
        dropped('unreadable');
        return true;
      }
      _signalSender.showTyping(conversationId, typing);
      return true;
    }
    final receipt = E2eEnvelope.parseReceipt(plaintext);
    final own = _account.userId;
    if (receipt == null || own == null) {
      dropped('unreadable');
      return true;
    }
    if (receipt.kind == E2eReceiptKind.read && !receiptsAndTyping()) {
      dropped('switch_off');
      return true;
    }
    await _takeBoxReceipt(conversationId, own, receipt);
    return true;
  }

  /// Moves each of OUR box messages [receipt] names in [conversationId]
  /// forward only — sent, delivered, read — kept in its record so a restart
  /// keeps it (E61f). One held only as a kept send that did not go out
  /// (decision 104) went out after all: it is promoted
  /// ([MessageOutbox.promoteConfirmed]). Anything else not held here is dropped,
  /// never parked.
  Future<void> _takeBoxReceipt(
    int conversationId,
    int own,
    E2eReceipt receipt,
  ) async {
    final to = switch (receipt.kind) {
      E2eReceiptKind.delivered => MessageDeliveryStatus.delivered,
      E2eReceiptKind.read => MessageDeliveryStatus.read,
    };
    Map<String, Map<String, dynamic>>? kept;
    for (final wireId in receipt.wireIds) {
      final target = await _chatRows.held((
        senderId: own,
        wireId: wireId,
      ), conversationId);
      if (target == null) {
        kept ??=
            await _encryptionProvider?.boxUnsent(own, conversationId) ??
            const {};
        await _outbox.promoteConfirmed(
          conversationId,
          own,
          wireId,
          to,
          kept: kept,
        );
        continue;
      }
      await _chatRows.change(
        target,
        (row) =>
            _deliveryStatusRank(row.deliveryStatus) >= _deliveryStatusRank(to)
            ? null
            : row.copyWith(deliveryStatus: to),
      );
    }
  }
}

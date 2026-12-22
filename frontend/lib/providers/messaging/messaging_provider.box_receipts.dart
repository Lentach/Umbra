part of '../messaging_provider.dart';

/// Receipts and typing of a box chat as the shell still holds them
/// (metadata-privacy slice (g), decisions 61–62, E61a–E61f; honest ticks,
/// 0.2.113): the read report of the chat on screen (which shown messages to
/// name, and their rows marked `read`) and the receipt and typing frames
/// taken from a peer. What is sent, owed and shown lives in the signal
/// sender ([SignalSender]); the inbound side moves with the reader (plan
/// step 2.4).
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

  /// This device shows [conversationId] and marks it read: one `rcpt r` to
  /// the peer naming its box messages shown here that this device has not
  /// reported read (E61d). Only for the chat on screen with the app in the
  /// foreground — the moments a box message's countdown starts (decision
  /// 41). A message is reported once a device took the receipt: its row is
  /// then `read`, kept in its record, so no later launch names it again;
  /// one no device took is named again the next time the chat is shown.
  ///
  /// With the switch OFF the shown messages are marked `read` here and
  /// nothing is sent: only a message read while the switch is on is ever
  /// reported (owner, Signal's rule), so turning it on later names none of
  /// them.
  void _sendBoxReadReceipt(int conversationId) {
    final own = _account.userId;
    if (own == null) return;
    final on = receiptsAndTyping();
    if (_conversationsProvider?.isClientVisible == false) return;
    final viewing =
        _effectiveActiveConversationId ?? _timeline.openConversationId;
    if (conversationId != viewing) return;
    final conversation = _conversationsProvider?.getConversationById(
      conversationId,
    );
    if (conversation == null) return;
    final peer = conv_helpers.getOtherUserId(conversation, own);
    final wires = <String>[];
    for (final m in _timeline.rows) {
      final wire = m.wireId;
      if (wire == null ||
          m.conversationId != conversationId ||
          m.senderId != peer ||
          !isLocalMessageId(m.id) ||
          m.deliveryStatus == MessageDeliveryStatus.read) {
        continue;
      }
      // In flight or reported: a second show before it settles names it
      // no second time, and the drain's `rcpt d` leaves it out.
      if (!on || _signalSender.markReadReported(peer, wire)) {
        wires.add(wire);
      }
    }
    unawaited(
      on
          ? _reportBoxRead(conversationId, peer, wires)
          : _markBoxRead(conversationId, peer, wires),
    );
  }

  /// [_sendBoxReadReceipt] for the chat on screen, if any: its lists became
  /// ready this connect, or the app is visible again.
  void _reportShownBoxChatRead() {
    _sendBoxReadReceipt(
      _effectiveActiveConversationId ?? _timeline.openConversationId,
    );
  }

  /// Sends [wires] as `rcpt r` to [peer]; each frame some device took marks
  /// its messages `read` in [conversationId] and in their records, and one
  /// no device took leaves them to the next show.
  Future<void> _reportBoxRead(
    int conversationId,
    int peer,
    List<String> wires,
  ) async {
    for (final chunk in receiptChunks(wires)) {
      final taken = await _signalSender.send(
        peer,
        E2eEnvelope.buildReceipt(E2eReceiptKind.read, chunk),
        BoxSendMode.quiet,
      );
      if (!taken) {
        for (final wire in chunk) {
          _signalSender.unmarkReadReported(peer, wire);
        }
        continue;
      }
      // Read says it arrived: the confirmation owed for them is moot.
      final own = _account.userId;
      if (own != null) {
        await _encryptionProvider?.dropBoxOwedDelivered(own, peer, chunk);
      }
      await _markBoxRead(conversationId, peer, chunk);
    }
  }

  /// [peer]'s box messages [wires] in [conversationId] become `read`, in RAM
  /// and in their records, so no later show or launch names them again.
  Future<void> _markBoxRead(
    int conversationId,
    int peer,
    List<String> wires,
  ) async {
    for (final wire in wires) {
      // The row as it is NOW: its countdown may have started meanwhile.
      final row = await _heldBoxTarget((
        senderId: peer,
        wireId: wire,
      ), conversationId);
      if (row == null || row.deliveryStatus == MessageDeliveryStatus.read) {
        continue;
      }
      await _replaceBoxRow(
        row.copyWith(deliveryStatus: MessageDeliveryStatus.read),
      );
    }
  }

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
      if (_deliveryStatusRank(target.deliveryStatus) >=
          _deliveryStatusRank(to)) {
        continue;
      }
      await _chatRows.replace(target.copyWith(deliveryStatus: to));
    }
  }
}

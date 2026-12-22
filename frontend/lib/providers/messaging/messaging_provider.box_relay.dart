part of '../messaging_provider.dart';

/// The reading half of the relay (owner decision 101 A): a friend's message or
/// action one of our other devices read and forwarded to us, because the friend
/// could not address this one. [SiblingRelay] is the forwarding half.
///
/// It is read as if from the friend: dedup by `(sender, wireId)` against a
/// direct copy, the sender rules of E19b with the friend as the authenticated
/// sender, E19k parking. A relayed frame is never relayed again.
extension MessagingBoxRelay on MessagingProvider {
  /// A friend's message or action sibling [msg]'s device read and relayed
  /// to us ([plaintext], the `relay` envelope; only from our self-queue,
  /// checked by the caller). Read as if it came from the friend `u` on its
  /// device `d`, serialized with that friend's own reads so a direct copy
  /// read at the same time dedups by `(u, wireId)`. Same finishing contract
  /// as [MessagingBox.consumeBoxEntry]: refused for good is finished; a
  /// friend whose chat this device has not linked yet is held while the box
  /// could still redeliver it, as a sent copy is.
  Future<bool> _takeRelayed(
    BoxSiblingLink link,
    MessageModel msg,
    String plaintext,
  ) async {
    // Queued below, the friend's part takes the epoch of THIS moment, and
    // `link` answers for the account signed in now. So a read that outlived
    // its session stops here, unfinished; no await may come between this
    // check and the queueing.
    if (_chains.stale) return false;
    void refused(String why, [int? peer]) => e2eFlowLog('BOX_RELAY_REFUSED', {
      'device': msg.originDeviceId,
      'peer': ?peer,
      'why': why,
    });
    final relay = E2eEnvelope.parseRelay(plaintext);
    if (relay == null) {
      refused('unreadable');
      return true;
    }
    final user = relay.user;
    if (user == msg.senderId) {
      refused('own_account', user);
      return true;
    }
    final peer = link.contactOf(user);
    if (peer == null || peer.state != ContactState.friend) {
      refused(peer?.state.name ?? 'no_contact', user);
      return true;
    }
    final E2eEnvelopeFields parsed;
    try {
      parsed = E2eEnvelope.parse(relay.envelope);
    } on Object {
      refused('unreadable', user);
      return true;
    }
    // A message or an action only; a relay inside a relay is never read.
    final action = E2eEnvelope.actionTypes.contains(parsed.type);
    if (!action && parsed.type != E2eEnvelope.typeMessage) {
      refused('type_${parsed.type}', user);
      return true;
    }
    final conversationId = MessagingFirstContact._boxChatOf(peer);
    if (conversationId == null) {
      if (DateTime.now().toUtc().difference(msg.createdAt) >
          kBoxRedeliveryWindow) {
        refused('expired', user);
        return true;
      }
      e2eFlowLog('BOX_RELAY_WAITING', {'peer': user});
      return false;
    }
    return _chains.run(
      user,
      () => _readRelayed(
        msg,
        parsed,
        relay.envelope,
        peer: peer,
        device: relay.device,
        conversationId: conversationId,
        action: action,
      ),
    );
  }

  /// [_takeRelayed]'s read, on the friend's decrypt chain: the paths a
  /// frame from [peer]'s [device] takes in [MessagingBox._readBox], under
  /// this delivery's local id ([msg]).
  Future<bool> _readRelayed(
    MessageModel msg,
    E2eEnvelopeFields parsed,
    String envelope, {
    required ContactRecord peer,
    required int device,
    required int conversationId,
    required bool action,
  }) async {
    final receivedAt = msg.createdAt;
    final user = peer.userId;
    // Read and shown earlier, its record never committed: only the store
    // is owed.
    final unsaved = _timeline.unsaved(msg.id);
    if (unsaved != null && unsaved.senderId == user) {
      return _storeBoxMessage(
        unsaved,
        alreadyShown: true,
        receivedAt: receivedAt,
      );
    }
    final enc = _encryptionProvider;
    if (enc == null) return false;
    if (await enc.recordExists(msg.id) == true) return true;
    if (action) {
      return _chatRows.takeAction(
        parsed,
        envelope,
        actor: user,
        peer: user,
        conversationId: conversationId,
        receivedAt: receivedAt,
      );
    }
    // Decision 13: the sender's clock, never past our own receive time.
    final sentAt = parsed.sentAt;
    final row = MessageModel(
      id: msg.id,
      content: '',
      senderId: user,
      senderUsername: peer.username,
      conversationId: conversationId,
      createdAt: sentAt == null || sentAt.isAfter(receivedAt)
          ? receivedAt
          : sentAt,
      encryptedContent: msg.encryptedContent,
      originDeviceId: device,
      deliveryStatus: MessageDeliveryStatus.delivered,
    );
    return _consumeBoxMessage(
      await _withBoxExtras(_withEnvelope(row, parsed), parsed),
      receivedAt: receivedAt,
    );
  }
}

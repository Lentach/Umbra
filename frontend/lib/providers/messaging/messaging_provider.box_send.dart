part of '../messaging_provider.dart';

/// The box send, out of [MessagingBox]: [FrameSender.route] decides whether
/// a message goes over the box at all, [_sendOverBox] sends it — sessions
/// pre-built, every frame sealed before the first goes out.
extension MessagingBoxSend on MessagingProvider {
  /// Whether [peerUserId] is a friend made over the box (owner decision
  /// 52): the server does not know the pair, so no request naming it
  /// (`requestSessionRebuild`) is ever made for it.
  bool _boxOnlyPeer(int peerUserId) =>
      _boxLinks.friends?.contactOf(peerUserId)?.boxOrigin != null ||
      _conversationsProvider?.getConversationById(
            localConversationIdFor(peerUserId),
          ) !=
          null;

  /// The session pre-build for [user] (decision 38, E38a), run by the box
  /// list refresh right after it verified [user]'s list — at a connect, a
  /// list change or a backoff retry, never at a send: every box-covered
  /// live device on that list with no usable session gets
  /// [EncryptionProvider.ensureSession], which fetches its pre-key bundle.
  /// Box-covered means a peer device the contact record holds an address
  /// for or, for our own account, a sibling with a self-queue address; this
  /// device is never one. One device at a time; every device is tried, then
  /// the first failure is rethrown so the refresh retries on its backoff.
  Future<void> _prebuildBoxSessions(int user) async {
    final enc = _encryptionProvider;
    final outbox = _boxLinks.outbox;
    final own = _account.userId;
    if (enc == null || outbox == null || own == null) return;
    final list = enc.cachedDeviceList(user);
    // Dropped since the lookup: the invalidation started the next pass.
    if (list == null) throw StateError('device list dropped');
    final addressed = user == own
        ? outbox.siblingAddresses()
        : outbox.addressesFor(user);
    (Object, StackTrace)? failure;
    for (final device in list.liveDeviceIds) {
      if (user == own && device == enc.ownDeviceId) continue;
      if (!addressed.containsKey(device)) continue;
      if (await _frames.sessionUsable(user, device)) continue;
      e2eFlowLog('BOX_SESSION_PREBUILD', {'userId': user, 'device': device});
      try {
        await enc.ensureSession(user, deviceId: device);
      } on Object catch (e, st) {
        e2eFlowLog('BOX_SESSION_PREBUILD_FAILED', {
          'userId': user,
          'device': device,
          'error': e.runtimeType.toString(),
        });
        failure ??= (e, st);
      }
    }
    if (failure != null) Error.throwWithStackTrace(failure.$1, failure.$2);
  }

  /// The quote a box reply carries (E18a), from the reply's preview: the
  /// quoted message's wire id and sender, its type, and — for a text — the
  /// preview's words as the snippet (`E2eEnvelope.build` cuts it to 256
  /// bytes). No words of a message that itself disappears: the reply would
  /// keep them for its own lifetime. Null when there is no preview, or it
  /// names no sender (a server snapshot's): the box could not name what it
  /// quotes.
  E2eReplyQuote? _boxQuoteOf(ReplyToPreview? replyTo) {
    final senderId = replyTo?.senderId;
    if (replyTo == null || senderId == null) return null;
    final words =
        replyTo.messageType == MessageType.text &&
        !replyTo.quotedDisappears &&
        !isEncryptedPreviewContent(
          replyTo.content,
          encryptedMessageLabel: kReplyPreviewLabels.encryptedMessageLabel,
        );
    return (
      wireId: replyTo.wireId,
      senderId: senderId,
      type: replyTo.messageType.name.toUpperCase(),
      snippet: words ? replyTo.content : '',
    );
  }

  /// Sends [content] along [route]: one Signal message per peer device, each
  /// sealed into that device's queue, and a SENT COPY — the same message
  /// naming the peer inside E2E (E5) — per sibling, sealed into its
  /// self-queue. Both carry the message's type, its own timer [ttl] and the
  /// quote of a reply's [replyTo] (item 3). The row is SENT once at least
  /// one PEER device's box took its frame (decision 93, E93a): our sent
  /// copies never decide it, and neither does a friend device that refused
  /// while another took it. A device whose answer was no answer or another
  /// transient refusal is owed the same frames by the in-RAM retry (E19l's,
  /// [_oweBoxFrames]); a device whose queue is full is paused instead
  /// ([BoxDevicePause]) and misses this one. No peer device taking it fails
  /// the row for a retry (decision 19), which re-seals under the same wire
  /// id, so a device that already holds the message drops the copy
  /// (`wireHeldByOther`). Every frame is built before the first goes out, so
  /// a seal that fails sends nothing at all. A device with no usable session
  /// fails the row before anything is encrypted, and nothing here fetches a
  /// pre-key bundle: a fetch timed by the send would name the sender at the
  /// moment of the box frame (decision 38, E38b); the refresh's next pass
  /// builds it.
  ///
  /// While it runs, the tempId is in [_boxInFlight]: an account-socket error
  /// cannot fail the row under it and a retry cannot start a second attempt
  /// (each would take its own local id and store a second copy). It joins
  /// [_boxTempIds] only just before the first frame goes out — the first
  /// moment a device may hold the message.
  ///
  /// An attachment (item 3 / media wiring) is already uploaded: [mediaUrl]
  /// is its `box:<id>`, and the frames carry the id with its key and
  /// metadata — the SAME id in the peer frames and every sent copy
  /// (decision 44).
  Future<bool> _sendOverBox(
    BoxRoute route, {
    required int recipientId,
    required String content,
    required String tempId,
    required String sendToken,
    required int seq,
    Map<String, String?>? linkPreview,
    String messageType = 'TEXT',
    int? ttl,
    ReplyToPreview? replyTo,
    String? mediaUrl,
    String? mediaKey,
    String? mediaIv,
    int? mediaDuration,
    int? mediaWidth,
    int? mediaHeight,
    String? mediaThumbHash,
  }) async {
    _boxInFlight.add(tempId);
    try {
      if (_peersAllPaused(route, recipientId, tempId)) return false;
      final enc = _encryptionProvider!;
      // Whole ms: the envelope's `ts` and the stored `createdAt` must agree.
      final sentAt = DateTime.fromMillisecondsSinceEpoch(
        DateTime.now().millisecondsSinceEpoch,
        isUtc: true,
      );
      final quote = _boxQuoteOf(replyTo);
      final envelope = boxEnvelope(
        content,
        linkPreview: linkPreview,
        messageType: messageType,
        ttl: ttl,
        replyQuote: quote,
        senderListInfo: route.senderListInfo.toJson(),
        msgId: sendToken,
        sentAt: sentAt,
        sentTo: recipientId,
        boxMedia: mediaUrl?.substring(kBoxMediaUrlPrefix.length),
        mediaKey: mediaKey,
        mediaIv: mediaIv,
        mediaDuration: mediaDuration,
        mediaWidth: mediaWidth,
        mediaHeight: mediaHeight,
        mediaThumbHash: mediaThumbHash,
      );
      final ownUserId = _account.userId!;
      final sealed = await _frames.seal(
        route,
        peer: recipientId,
        json: envelope.json,
        copyJson: envelope.copyJson,
      );
      switch (sealed.failure) {
        case SealFailure.noSession:
          e2eFlowLog('BOX_SEND_NO_SESSION', {
            'tempId': tempId,
            ...sealed.detail,
          });
          _markMessageFailed(tempId, 'Could not send. Try again.');
          return false;
        case SealFailure.calmHeld:
          await _holdForGate(recipientId, tempId);
          return false;
        case SealFailure.tooLong:
          _sendNeverGoes.add(tempId);
          e2eFlowLog('BOX_SEND_TOO_LONG', {
            'tempId': tempId,
            ...sealed.detail,
          });
          _markMessageFailed(tempId, 'Message is too long to send.');
          return false;
        case null:
          break;
      }
      final frames = sealed.frames;
      // The identity this message is sealed for: the one the permit stood
      // under (the session's, on a first pin), read now, before any await.
      final sealedFor =
          sealed.permit?.identity ?? enc.accountAnchorSync(recipientId);
      final localId = await route.outbox.nextLocalId();
      if (localId == null) {
        e2eFlowLog('BOX_SEND_NO_LOCAL_ID', {'tempId': tempId});
        _markMessageFailed(tempId, 'Could not send. Try again.');
        return false;
      }
      _boxTempIds.add(tempId);
      final peerFrames = route.targets.length;
      final answers = await _frames.deliver(
        route.outbox,
        recipientId,
        frames,
        peerFrames: peerFrames,
        message: true,
        permit: sealed.permit,
      );
      final owedPeers = <int>{};
      final owedSiblings = <int>{};
      var peerTaken = 0;
      for (var i = 0; i < answers.length; i++) {
        final peerFrame = i < peerFrames;
        if (answers[i] == BoxSendOutcome.taken && peerFrame) peerTaken++;
        if (answers[i] != BoxSendOutcome.failed) continue;
        (peerFrame ? owedPeers : owedSiblings).add(frames[i].$1.peerDeviceId);
      }
      e2eFlowLog('BOX_SEND', {
        'tempId': tempId,
        'frames': frames.length,
        'accepted': answers.where((a) => a == BoxSendOutcome.taken).length,
        'peerTaken': peerTaken,
        'full': answers.where((a) => a == BoxSendOutcome.full).length,
      });
      if (peerTaken == 0) {
        _markMessageFailed(tempId, 'Could not send. Try again.');
        return false;
      }
      // Signed out, or switched to another account, while the frames were in
      // flight: local ids restart at the same base per account, so nothing of
      // this send may land in the next session's rows, cache or retries.
      if (_account.userId != ownUserId) return true;
      _boxSentSeq[sendToken] = seq;
      // The confirmations owed to this friend ride in the same moment
      // (honest ticks): one burst from this device to him, not two.
      unawaited(
        _signalSender.flushOwed(onlyPeer: recipientId, includeWaiting: true),
      );
      if (owedPeers.isNotEmpty || owedSiblings.isNotEmpty) {
        _oweBoxFrames(
          'msg|${route.conversationId}|$sendToken',
          seq: ++_boxActionSendSeq,
          peer: recipientId,
          message: true,
          json: envelope.json,
          copyJson: envelope.copyJson,
          peerDevices: owedPeers,
          siblings: owedSiblings,
        );
      }
      final preview = envelope.linkPreview;
      // Status is the model's default, `sent`: a peer device took it.
      final sent = MessageModel(
        id: localId,
        content: content,
        senderId: ownUserId,
        senderUsername: '',
        conversationId: route.conversationId,
        createdAt: sentAt,
        messageType: _parseMessageTypeString(messageType) ?? MessageType.text,
        mediaUrl: mediaUrl,
        mediaKey: mediaKey,
        mediaIv: mediaIv,
        mediaDuration: mediaDuration,
        mediaWidth: mediaWidth,
        mediaHeight: mediaHeight,
        mediaThumbHash: mediaThumbHash,
        // Decision 41: the sender's copy counts from the send.
        disappearAfterSeconds: ttl,
        expiresAt: ttl == null ? null : sentAt.add(Duration(seconds: ttl)),
        tempId: tempId,
        wireId: sendToken,
        // The quote the wire carried (E18a): no words of a message that
        // itself disappears, in RAM or in the record.
        replyTo: replyTo != null && replyTo.quotedDisappears
            ? ReplyToPreview(
                id: replyTo.id,
                content: '',
                senderUsername: replyTo.senderUsername,
                messageType: replyTo.messageType,
                wireId: replyTo.wireId,
                senderId: replyTo.senderId,
                quotedDisappears: true,
              )
            : replyTo,
        linkPreviewUrl: preview?['url'],
        linkPreviewTitle: preview?['title'],
        linkPreviewImage: preview?['img'],
      );
      enc.cacheDecryption(localId, sent);
      await _persistDecryptedContent(
        sent,
        writtenHere: true,
        sealedFor: sealedFor,
      );
      if (await enc.recordExists(localId) == true) {
        // A peer device took it and our copy is stored: no longer a message
        // that did not go out (decision 104).
        _boxUnsentTempIds.remove(tempId);
        await enc.dropBoxUnsent(ownUserId, tempId);
      } else {
        // Shown from RAM this session. The kept copy stays, so after a
        // restart it comes back red; its retry reuses the wire id and the
        // peer drops the repeat (decision 104).
        E2ePersistentDiag.record('BOX_SENT_STORE_UNPROVEN', {'msgId': localId});
      }
      // Another account signed in while the record was being stored.
      if (_account.userId != ownUserId) return true;
      _addMessageToState(sent);
      // As a received message does ([_showBoxMessage]): a warm cache of the
      // chat on screen takes the sent row, or a resume (`loadCachedMessages`)
      // would drop the bubble until the records are read again, and close
      // the fullscreen player of a clip just sent.
      final viewing =
          _effectiveActiveConversationId ?? _timeline.openConversationId;
      if (sent.conversationId == viewing) {
        _updateCacheIfWarm(sent.conversationId);
      }
      return true;
    } finally {
      _boxInFlight.remove(tempId);
    }
  }

  /// Whether [route] names no device of [peer]: every one is paused with
  /// its probe not yet due (E93a). Then [tempId] fails for a retry with
  /// nothing sealed — the box would refuse it, and the seal alone moves each
  /// device's chain — and never takes the old path (decision 15). A retry
  /// once a probe is due goes to that device.
  bool _peersAllPaused(BoxRoute route, int peer, String tempId) {
    if (route.targets.isNotEmpty) return false;
    e2eFlowLog('BOX_SEND_PEERS_FULL', {'tempId': tempId, 'peer': peer});
    _markMessageFailed(tempId, 'Could not send. Try again.');
    return true;
  }
}

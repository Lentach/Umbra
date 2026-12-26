part of '../messaging_provider.dart';

// These extension methods live in MessagingProvider's own library and operate on
// its private state, so calling the ChangeNotifier's `notifyListeners()` here is
// legitimate; the analyzer's protected / visible-for-testing checks (which assume
// the call sits in a ChangeNotifier subclass body, not an extension) don't apply.
// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

Future<MediaPreviewMetadata?> _extractMediaPreviewMetadata(
  Uint8List bytes,
) async {
  try {
    return await MediaPreviewMetadata.fromEncodedBytes(bytes);
  } catch (_) {
    return null;
  }
}

/// Optimistic send, send-retry and the typing signals — every send goes over
/// the box.
extension MessagingSend on MessagingProvider {
  /// [behind]: the picture these words were written under (its tempId). They go
  /// after it, and never without it.
  void sendMessage(
    String text, {
    int? expiresIn,
    int? replyToMessageId,
    String? behind,
  }) {
    // Our own text is data as well: a label's literal text must not become
    // the fake "unreadable" row on this device (A3-UTL-03).
    final content = neutralizeSentinelText(text);
    final activeConversationId = _conversationsProvider?.activeConversationId;
    if (activeConversationId == null || _account.userId == null) return;

    final conversations = _conversationsProvider!.conversations;
    // firstOrNull, NOT firstWhere: a stale active id (e.g. a notification for
    // a deleted conversation) must not throw before the optimistic add — the
    // old StateError here ate typed messages silently.
    final conv = conversations
        .where((c) => c.id == activeConversationId)
        .firstOrNull;
    if (conv == null) return;
    final recipientId = conv_helpers.getOtherUserId(conv, _account.userId);

    // Use conversation disappearing timer if expiresIn not provided
    final effectiveExpiresIn =
        expiresIn ?? _conversationsProvider!.conversationDisappearingTimer;
    final effectiveReplyToId =
        replyToMessageId ?? _replyTargetIn(activeConversationId)?.id;
    final replyPreview = _buildReplyPreviewFromReplyingTo(activeConversationId);

    // Generate unique tempId for optimistic message matching
    final tempId = _newTempId();

    // Create optimistic message with SENDING status
    final tempMessage = MessageModel(
      id: _timeline.nextRowId(), // Monotonic temporary negative ID
      content: content,
      senderId: _account.userId!,
      senderUsername: '', // Will be replaced when server confirms
      conversationId: activeConversationId,
      createdAt: DateTime.now(),
      deliveryStatus: MessageDeliveryStatus.sending,
      disappearAfterSeconds: effectiveExpiresIn,
      expiresAt: null,
      tempId: tempId,
      replyToMessageId: effectiveReplyToId,
      replyTo: replyPreview,
    );

    _timeline.addRow(tempMessage);
    if (_replyingToMessage != null) {
      _replyingToMessage = null;
    }
    notifyListeners();

    // Encrypt and send asynchronously
    _outbox.send(
      recipientId: recipientId,
      content: content,
      tempId: tempId,
      effectiveExpiresIn: effectiveExpiresIn,
      effectiveReplyToId: effectiveReplyToId,
      behind: behind,
    );
  }

  void sendPing(int recipientId) {
    final activeConversationId = _conversationsProvider?.activeConversationId;
    if (activeConversationId == null || _account.userId == null) return;

    final effectiveExpiresIn =
        _conversationsProvider!.conversationDisappearingTimer;
    final tempId = _newTempId();

    final tempMessage = MessageModel(
      id: _timeline.nextRowId(),
      content: '',
      senderId: _account.userId!,
      senderUsername: '',
      conversationId: activeConversationId,
      createdAt: DateTime.now(),
      deliveryStatus: MessageDeliveryStatus.sending,
      messageType: MessageType.ping,
      disappearAfterSeconds: effectiveExpiresIn,
      expiresAt: null,
      tempId: tempId,
    );

    _timeline.addRow(tempMessage);
    _alerts.showPing();
    notifyListeners();

    _outbox.send(
      recipientId: recipientId,
      content: '',
      tempId: tempId,
      effectiveExpiresIn: effectiveExpiresIn,
      messageType: 'PING',
    );
  }

  /// Sends a picture, with its [caption] under it as a message of its own: both
  /// stand in the chat, and in the line, from the tap on (spec §3 ordering
  /// contract). The words go after the picture and never without it: they turn
  /// red with it.
  ///
  /// The answer, as of every attachment: true once the friend's box took it,
  /// false when it is red, null as soon as it has to wait. It goes by itself
  /// then, and its row says that it waits.
  Future<bool?> sendImageMessage(
    XFile imageFile,
    int recipientId, {
    String caption = '',
  }) async {
    final activeConversationId = _conversationsProvider?.activeConversationId;
    if (activeConversationId == null || _account.userId == null) return false;

    final effectiveExpiresIn =
        _conversationsProvider!.conversationDisappearingTimer;
    final tempId = _newTempId();
    final effectiveReplyToId = _replyTargetIn(activeConversationId)?.id;

    _timeline.addRow(
      _buildOptimisticMediaMessage(
        tempId: tempId,
        conversationId: activeConversationId,
        messageType: MessageType.image,
        content: '',
        effectiveExpiresIn: effectiveExpiresIn,
        effectiveReplyToId: effectiveReplyToId,
      ),
    );
    _clearReplyingToAfterSendStart();
    notifyListeners();
    // Its place in the line, before the first await (bytes read, a GIF
    // download): a chat purged meanwhile must find this send (#380).
    _outbox.sendStarted(tempId, activeConversationId);
    if (caption.isNotEmpty) sendMessage(caption, behind: tempId);

    try {
      final rawBytes = await imageFile.readAsBytes();
      if (rawBytes.length > MediaCryptoService.maxBytes) {
        _outbox.fail(tempId, 'Image too large (max 20 MB)');
        return false;
      }
      // Camera metadata (GPS, time, device, thumbnail) never leaves the
      // device (plan A2); the orientation stays.
      final image = scrubImageMetadata(rawBytes);
      e2eFlowLog('MEDIA_METADATA_SCRUBBED', {
        'type': 'IMAGE',
        'bytes': image.scrubbed,
      });
      final preview = await _extractMediaPreviewMetadata(image.bytes);
      _showPicked(tempId, image.bytes, preview);
      return await _outbox.sendMedia(
        recipientId: recipientId,
        tempId: tempId,
        messageType: 'IMAGE',
        bytes: image.bytes,
        effectiveExpiresIn: effectiveExpiresIn,
        effectiveReplyToId: effectiveReplyToId,
        mediaWidth: preview?.width,
        mediaHeight: preview?.height,
        mediaThumbHash: preview?.thumbHash,
      );
    } catch (e) {
      debugPrint('[MessagingProvider] Image send failed: $e');
      _outbox.fail(tempId, 'Image send failed: ${e.toString()}');
      return false;
    } finally {
      _outbox.sendEnded(tempId);
    }
  }

  /// The row of [tempId] shows the picture itself, [bytes], in its size.
  void _showPicked(
    String tempId,
    Uint8List bytes,
    MediaPreviewMetadata? preview,
  ) => _outbox.changeRow(
    tempId,
    (m) => m.copyWith(
      unsentImage: bytes,
      mediaWidth: preview?.width,
      mediaHeight: preview?.height,
      mediaThumbHash: preview?.thumbHash,
    ),
  );

  Future<void> sendVoiceMessage({
    required int recipientId,
    required int duration,
    int? conversationId,
    String? localAudioPath,
    List<int>? localAudioBytes,
  }) async {
    if (localAudioPath == null && localAudioBytes == null) {
      throw Exception('Either localAudioPath or localAudioBytes required');
    }
    if (_account.userId == null) {
      throw StateError('Cannot send voice message: not authenticated');
    }

    // Use provided conversationId or active one
    final effectiveConvId =
        conversationId ?? _conversationsProvider?.activeConversationId;
    if (effectiveConvId == null) {
      throw StateError('Cannot send voice message: no active conversation');
    }

    final tempId = _newTempId();
    final effectiveReplyToId = _replyTargetIn(effectiveConvId)?.id;
    // Get disappearing timer from conversation (null-safe: stale conv id must
    // not throw mid-send, same reasoning as sendMessage).
    final conversations = _conversationsProvider!.conversations;
    final conv = conversations
        .where((c) => c.id == effectiveConvId)
        .firstOrNull;
    final effectiveExpiresIn = conv?.disappearingTimer;

    final optimisticMessage = _buildOptimisticMediaMessage(
      tempId: tempId,
      conversationId: effectiveConvId,
      messageType: MessageType.voice,
      content: '',
      effectiveExpiresIn: effectiveExpiresIn,
      effectiveReplyToId: effectiveReplyToId,
      mediaUrl: localAudioPath ?? '',
      mediaDuration: duration,
    );

    _timeline.addRow(optimisticMessage);
    _conversationsProvider?.updateLastMessage(
      effectiveConvId,
      optimisticMessage,
    );
    _clearReplyingToAfterSendStart();
    notifyListeners();
    // Its place in the line, before the first await (bytes read, a GIF
    // download): a chat purged meanwhile must find this send (#380).
    _outbox.sendStarted(tempId, effectiveConvId);

    try {
      final List<int> rawBytes;
      if (localAudioBytes != null) {
        rawBytes = localAudioBytes;
      } else if (localAudioPath != null) {
        rawBytes = await file_utils.readFileBytes(localAudioPath);
      } else {
        throw Exception('Either localAudioPath or localAudioBytes required');
      }
      if (rawBytes.length > MediaCryptoService.maxBytes) {
        throw Exception('Voice file too large');
      }

      await _outbox.sendMedia(
        recipientId: recipientId,
        tempId: tempId,
        messageType: 'VOICE',
        bytes: Uint8List.fromList(rawBytes),
        recording: localAudioPath,
        effectiveExpiresIn: effectiveExpiresIn,
        effectiveReplyToId: effectiveReplyToId,
        mediaDuration: duration,
      );
    } catch (e) {
      debugPrint('[MessagingProvider] Voice send failed: $e');
      _outbox.fail(tempId, 'Failed to send voice message');
    } finally {
      _outbox.sendEnded(tempId);
    }
  }

  /// Send a video message. Mirrors [sendVoiceMessage]/[sendFileMessage]:
  /// optimistic bubble, then the box path ([MessageOutbox.sendMedia]).
  ///
  /// [duration], [width], [height] and [thumbHash] come from the composer's
  /// single `probeVideoPreview` pass — the provider deliberately does NOT
  /// re-probe, because loading a multi-megabyte clip into a decoder twice
  /// costs seconds on a phone. Each is omitted when the platform could not
  /// read it; [width]/[height] drive the receiving bubble's aspect ratio and
  /// [thumbHash] its placeholder, exactly as for images and GIFs.
  ///
  /// The answer is that of [sendImageMessage].
  Future<bool?> sendVideoMessage(
    List<int> videoBytes,
    int recipientId, {
    int? duration,
    int? width,
    int? height,
    String? thumbHash,
  }) async {
    final activeConversationId = _conversationsProvider?.activeConversationId;
    if (activeConversationId == null || _account.userId == null) return false;

    final effectiveExpiresIn =
        _conversationsProvider!.conversationDisappearingTimer;
    final tempId = _newTempId();
    final effectiveReplyToId = _replyTargetIn(activeConversationId)?.id;

    _timeline.addRow(
      _buildOptimisticMediaMessage(
        tempId: tempId,
        conversationId: activeConversationId,
        messageType: MessageType.video,
        content: '',
        effectiveExpiresIn: effectiveExpiresIn,
        effectiveReplyToId: effectiveReplyToId,
        mediaDuration: duration,
        mediaWidth: width,
        mediaHeight: height,
        mediaThumbHash: thumbHash,
      ),
    );
    _clearReplyingToAfterSendStart();
    notifyListeners();
    // Its place in the line, before the first await (bytes read, a GIF
    // download): a chat purged meanwhile must find this send (#380).
    _outbox.sendStarted(tempId, activeConversationId);

    try {
      if (videoBytes.length > MediaCryptoService.maxBytes) {
        _outbox.fail(tempId, 'Video too large (max 20 MB)');
        return false;
      }
      // Client policy: MediaCryptoService.maxVideoDurationSeconds. The
      // composer already rejects with a toast when it knows the duration;
      // this is the defensive backstop for programmatic callers.
      if (duration != null &&
          duration > MediaCryptoService.maxVideoDurationSeconds) {
        _outbox.fail(
          tempId,
          'Video too long (max '
          '${MediaCryptoService.maxVideoDurationSeconds} seconds)',
        );
        return false;
      }

      final video = Uint8List.fromList(videoBytes);
      e2eFlowLog('MEDIA_METADATA_SCRUBBED', {
        'type': 'VIDEO',
        'bytes': scrubVideoMetadataInPlace(video),
      });
      return await _outbox.sendMedia(
        recipientId: recipientId,
        tempId: tempId,
        messageType: 'VIDEO',
        bytes: video,
        effectiveExpiresIn: effectiveExpiresIn,
        effectiveReplyToId: effectiveReplyToId,
        mediaDuration: duration,
        mediaWidth: width,
        mediaHeight: height,
        mediaThumbHash: thumbHash,
      );
    } catch (e, st) {
      debugPrint('[MessagingProvider] Video send failed: $e\n$st');
      _outbox.fail(tempId, 'Video send failed: ${e.toString()}');
      return false;
    } finally {
      _outbox.sendEnded(tempId);
    }
  }

  /// Send a GIF message. Downloads from Giphy, then the box path
  /// ([MessageOutbox.sendMedia]).
  Future<void> sendGif(String gifUrl, int recipientId) async {
    final activeConversationId = _conversationsProvider?.activeConversationId;
    if (activeConversationId == null || _account.userId == null) return;

    final effectiveExpiresIn =
        _conversationsProvider!.conversationDisappearingTimer;
    final tempId = _newTempId();
    final effectiveReplyToId = _replyTargetIn(activeConversationId)?.id;
    // 1. Optimistic message
    _timeline.addRow(
      _buildOptimisticMediaMessage(
        tempId: tempId,
        conversationId: activeConversationId,
        messageType: MessageType.gif,
        content: '',
        effectiveExpiresIn: effectiveExpiresIn,
        effectiveReplyToId: effectiveReplyToId,
      ),
    );
    _clearReplyingToAfterSendStart();
    notifyListeners();
    // Its place in the line, before the first await (bytes read, a GIF
    // download): a chat purged meanwhile must find this send (#380).
    _outbox.sendStarted(tempId, activeConversationId);

    try {
      // 2. Download GIF bytes from Giphy. Without a timeout a stalled fetch
      // never reaches the catch below, so the row is never failed, the
      // bubble sits on SENDING forever and retryFailedMessage refuses it
      // because the status is not `failed`.
      final response = await http
          .get(Uri.parse(gifUrl))
          .timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        throw Exception('Failed to download GIF');
      }
      final gifBytes = response.bodyBytes;

      // 3. Size guard
      if (gifBytes.length > 5 * 1024 * 1024) {
        throw Exception('GIF too large (max 5 MB)');
      }
      final preview = await _extractMediaPreviewMetadata(gifBytes);
      _showPicked(tempId, gifBytes, preview);

      await _outbox.sendMedia(
        recipientId: recipientId,
        tempId: tempId,
        messageType: 'GIF',
        bytes: Uint8List.fromList(gifBytes),
        effectiveExpiresIn: effectiveExpiresIn,
        effectiveReplyToId: effectiveReplyToId,
        mediaWidth: preview?.width,
        mediaHeight: preview?.height,
        mediaThumbHash: preview?.thumbHash,
      );
    } catch (e) {
      debugPrint('[MessagingProvider] GIF send failed: $e');
      _outbox.fail(tempId, 'GIF send failed: ${e.toString()}');
    } finally {
      _outbox.sendEnded(tempId);
    }
  }

  /// Send a file (document) message over the box ([MessageOutbox.sendMedia]); the
  /// file name rides in the envelope. The answer is that of [sendImageMessage].
  Future<bool?> sendFileMessage(
    List<int> fileBytes,
    String fileName,
    String fileMimeType,
    int recipientId,
  ) async {
    final activeConversationId = _conversationsProvider?.activeConversationId;
    if (activeConversationId == null || _account.userId == null) return false;

    final effectiveExpiresIn =
        _conversationsProvider!.conversationDisappearingTimer;
    final tempId = _newTempId();
    final effectiveReplyToId = _replyTargetIn(activeConversationId)?.id;
    _timeline.addRow(
      _buildOptimisticMediaMessage(
        tempId: tempId,
        conversationId: activeConversationId,
        messageType: MessageType.file,
        content: fileName,
        effectiveExpiresIn: effectiveExpiresIn,
        effectiveReplyToId: effectiveReplyToId,
      ),
    );
    _clearReplyingToAfterSendStart();
    notifyListeners();
    // Its place in the line, before the first await (bytes read, a GIF
    // download): a chat purged meanwhile must find this send (#380).
    _outbox.sendStarted(tempId, activeConversationId);

    try {
      if (fileBytes.length > MediaCryptoService.maxBytes) {
        _outbox.fail(tempId, 'File too large (max 20 MB)');
        return false;
      }

      return await _outbox.sendMedia(
        recipientId: recipientId,
        tempId: tempId,
        messageType: 'FILE',
        bytes: Uint8List.fromList(fileBytes),
        content: fileName,
        effectiveExpiresIn: effectiveExpiresIn,
        effectiveReplyToId: effectiveReplyToId,
      );
    } catch (e) {
      debugPrint('[MessagingProvider] File send failed: $e');
      _outbox.fail(tempId, 'File send failed: ${e.toString()}');
      return false;
    } finally {
      _outbox.sendEnded(tempId);
    }
  }

  /// Anti-Quantum Note: encrypt client-side, POST to server, send URL as text message.
  ///
  /// [conversationId] is the chat the note was written in. The note goes out
  /// through [sendMessage], which sends into the ACTIVE chat: if that is
  /// another chat by the time the upload returns, this throws and sends
  /// nothing (the uploaded note then just expires unread). It sends nothing
  /// either, and says nothing, once its account has signed out.
  Future<void> sendAntiQuantumNote({
    required String content,
    required int expiresInSeconds,
    required int conversationId,
  }) async {
    final token = _account.token;
    final own = _account.userId;
    if (token == null || own == null) return;

    // AES-256-GCM client-side encryption via WebCrypto / BoringSSL
    final keyBytes = Uint8List(32);
    fillRandomBytes(keyBytes);
    final ivBytes = Uint8List(12);
    fillRandomBytes(ivBytes);

    final aesKey = await AesGcmSecretKey.importRawKey(keyBytes);
    final plainBytes = Uint8List.fromList(utf8.encode(content));
    final ciphertextWithTag = await aesKey.encryptBytes(plainBytes, ivBytes);

    // Format: base64(iv):base64(ciphertext+tag)
    final ciphertextEncoded =
        '${base64.encode(ivBytes)}:${base64.encode(Uint8List.fromList(ciphertextWithTag))}';

    // POST /notes with ciphertext (server never sees key)
    final noteToken = await _api.createSecretNote(
      token,
      ciphertextEncoded,
      expiresInSeconds,
    );
    // Its account signed out during the upload: nobody may send it. The chat
    // compared below does not tell, the chat with the same friend has the same
    // id in every account.
    if (!_account.isLive(own)) return;

    // Key encoded as base64url for URL fragment (#KEY). The fragment also
    // carries c=<convId> (reveal page's "Open Umbra" deep link back into
    // this chat) and e=<expiry epoch ms> (in-chat self-destruct countdown).
    // Fragments never travel in HTTP requests — the server sees none of it.
    final keyBase64Url = base64Url.encode(keyBytes);
    if (_conversationsProvider?.activeConversationId != conversationId) {
      throw StateError('the chat changed while the note was uploading');
    }
    final expiresAtMs = DateTime.now()
        .add(Duration(seconds: expiresInSeconds))
        .millisecondsSinceEpoch;
    final fragmentParams = '&c=$conversationId&e=$expiresAtMs';
    final noteUrl =
        '${AppConfig.baseUrl}/note/$noteToken#$keyBase64Url$fragmentParams';

    // Send URL as a text message. Notes ignore the conversation's disappearing
    // timer: the carrying message expires with the NOTE's TTL instead, so the
    // banner leaves chat history in step with the note's own destruction.
    sendMessage(noteUrl, expiresIn: expiresInSeconds);
  }

  /// Typing goes over the box inside E2E (slice (g), E61e) and nowhere else:
  /// the account socket never names the pair at the moment of typing
  /// (decision 33). A peer with no box coverage simply gets nothing.
  void sendTypingIndicator(int recipientId, int conversationId) =>
      _sendBoxTyping(recipientId, conversationId);

  /// The voice-recording indicator: the same box signal as typing (decision
  /// 33, E61e).
  void sendRecordingVoiceIndicator(
    int recipientId,
    int conversationId, {
    required bool isRecording,
  }) => _sendBoxRecordingVoice(
    recipientId,
    conversationId,
    isRecording: isRecording,
  );

  /// Emit typing for the active conversation.
  void emitTyping() {
    final activeConversationId = _conversationsProvider?.activeConversationId;
    if (activeConversationId == null || _account.userId == null) return;
    final conversations = _conversationsProvider!.conversations;
    final conv = conversations
        .where((c) => c.id == activeConversationId)
        .firstOrNull;
    if (conv == null) return;
    final recipientId = conv_helpers.getOtherUserId(conv, _account.userId);
    sendTypingIndicator(recipientId, activeConversationId);
  }

  /// Retry sending a failed message (any type). A waiting row only kicks the
  /// pump; a red one joins the end of its friend's line.
  Future<void> retryFailedMessage(String tempId) => _outbox.retry(tempId);

  /// A state change that may open the gate for [friend]: its pump looks
  /// again. Synchronous and cheap; a kick while the pump runs makes it look
  /// once more when it is done. [addressChangedDevice]: that device of the
  /// friend had an address stored again under his UNCHANGED pinned identity
  /// (a handoff stored): the pump then also re-sends to that device what it
  /// never confirmed, once; no other kick does. An edit that waits ends here
  /// when he has another identity now than the one it was made under.
  void kickSendPump(int friend, {int? addressChangedDevice}) {
    _owed.keyMoved(friend);
    _outbox.kick(friend, addressChangedDevice: addressChangedDevice);
  }

  /// A state change that concerns every friend (E2E ready, the journal
  /// judged, conversations loaded, a finished list refresh): kicks each
  /// friend that has a waiting message or an owed timer, and the actions that
  /// wait (decision 170).
  void kickSendPumps() {
    _outbox.kickAll();
    _owed.kick();
  }

  /// Whether the file of the own unsent row [tempId] goes up now.
  bool goesUp(String? tempId) => _outbox.goesUp(tempId);

  /// Why [row] waits now (read live: the calm line may be tapped meanwhile).
  /// The red key-change bar is never a reason: it holds nothing.
  SendWaitReason sendWaitReason(MessageModel row) {
    final own = _account.userId;
    if (own == null) return SendWaitReason.other;
    if (row.ranOut) return SendWaitReason.timeRanOut;
    final friend = _friendOfConversation(row.conversationId, own);
    if (friend != null && hasCalmHold(friend)) {
      return SendWaitReason.calmLineUntapped;
    }
    return _outbox.waitsInMemory(row.tempId)
        ? SendWaitReason.onlyWhileOpen
        : SendWaitReason.other;
  }

  int? _friendOfConversation(int conversationId, int own) {
    final conv = _conversationsProvider?.conversations
        .where((c) => c.id == conversationId)
        .firstOrNull;
    return conv == null ? null : conv_helpers.getOtherUserId(conv, own);
  }

  @visibleForTesting
  Future<void> encryptAndSendForTest({
    required int recipientId,
    required String content,
    required String tempId,
    int? effectiveExpiresIn,
    int? effectiveReplyToId,
    String messageType = 'TEXT',
  }) => _outbox.send(
    recipientId: recipientId,
    content: content,
    tempId: tempId,
    effectiveExpiresIn: effectiveExpiresIn,
    effectiveReplyToId: effectiveReplyToId,
    messageType: messageType,
  );
}

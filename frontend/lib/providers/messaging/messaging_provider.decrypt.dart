part of '../messaging_provider.dart';

// These extension methods live in MessagingProvider's own library and operate on
// its private state, so calling the ChangeNotifier's `notifyListeners()` here is
// legitimate; the analyzer's protected / visible-for-testing checks (which assume
// the call sits in a ChangeNotifier subclass body, not an extension) don't apply.
// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

/// Decrypt-failure policy, the row a decrypted box envelope makes, and the
/// requests that a peer re-key.
extension MessagingDecrypt on MessagingProvider {
  bool _isDuplicateDecryptError(Object e) =>
      e.toString().contains('DuplicateMessageException');

  // Bad Mac = message encrypted for a different/old session key.
  // Session itself is valid — treat as terminal like DuplicateMessageException.
  bool _isBadMacDecryptError(Object e) => e.toString().contains('Bad Mac');

  bool _isNoSessionDecryptError(Object e) =>
      e.toString().contains('NoSessionException');

  /// Classify a raw decrypt exception (string-matched). Precedence:
  /// duplicate → badMac → noSession → unknown. Identity-reset is orthogonal and
  /// applied by [decideDecryptionFailure], not here.
  DecryptionFailureKind _classifyDecryptError(Object e) {
    if (_isDuplicateDecryptError(e)) return DecryptionFailureKind.duplicate;
    if (_isBadMacDecryptError(e)) return DecryptionFailureKind.badMac;
    if (_isNoSessionDecryptError(e)) return DecryptionFailureKind.noSession;
    return DecryptionFailureKind.unknown;
  }

  /// Emit the same diagnostic the original if-chain did, per fired rule.
  void _logDecryptionFailure(
    DecryptionFailureRule rule,
    MessageModel msg,
    Object e,
  ) {
    switch (rule) {
      case DecryptionFailureRule.duplicate:
        // Ratchet already consumed this key (live-decrypted earlier); session valid.
        e2eFlowLog('DECRYPT_DUPLICATE', {'msgId': msg.id});
        break;
      case DecryptionFailureRule.badMac:
        // MAC mismatch: encrypted for a different/old session key; session valid.
        e2eFlowLog('DECRYPT_BAD_MAC', {'msgId': msg.id});
        break;
      case DecryptionFailureRule.identityReset:
        // Identity regenerated (reinstall / storage loss) — old messages unrecoverable.
        e2eFlowLog('DECRYPT_IDENTITY_RESET', {'msgId': msg.id});
        break;
      case DecryptionFailureRule.noSession:
        e2eFlowLog('DECRYPT_SKIP', {'msgId': msg.id, 'reason': e.toString()});
        break;
      case DecryptionFailureRule.unknown:
        debugPrint('[E2E] Decrypt failed for msg ${msg.id}: $e');
        e2eFlowLog('DECRYPT_FAIL', {'msgId': msg.id, 'error': e.toString()});
        break;
    }
  }

  /// [msg] carrying the decrypted [parsed] box envelope. Also evaluates the
  /// sender's `senderListInfo` claim (§5.2 layer 2): every decrypt path that
  /// reads an envelope must, or a stale-list signal is silently lost.
  ///
  /// An attachment is named by `boxMedia` alone (item 3 / media wiring,
  /// E17a) — its `box:<id>`, only with its key and IV, never an envelope
  /// `mediaUrl`. Without a usable id a media type keeps no url: today's
  /// broken-media bubble, never a dropped message.
  MessageModel _withEnvelope(MessageModel msg, E2eEnvelopeFields parsed) {
    // A bare claim NEVER alarms and NEVER changes trust (I7) — it can only
    // make us answer.
    _lists.heardClaim(
      msg.senderId,
      parsed.senderListInfo,
      boxDevice: msg.originDeviceId ?? 1,
    );
    return msg.copyWith(
      content: neutralizeSentinelText(parsed.content),
      messageType: messageTypeOfWire(parsed.messageType),
      mediaUrl: _boxMediaUrlOf(parsed),
      mediaDuration: parsed.mediaDuration,
      mediaKey: parsed.mediaKey,
      mediaIv: parsed.mediaIv,
      mediaWidth: parsed.mediaWidth,
      mediaHeight: parsed.mediaHeight,
      mediaThumbHash: parsed.mediaThumbHash,
      linkPreviewUrl: parsed.linkPreviewUrl,
      linkPreviewTitle: parsed.linkPreviewTitle,
      // The sender's thumbnail (C1): peer data, so an invalid one drops
      // only the image. A legacy `imageUrl` is never read.
      linkPreviewImage: LinkPreviewThumb.validated(parsed.linkPreviewImage),
      // The sender's wire id (PR2.1). A row that already has one keeps
      // it: an edit re-decrypts through here with a peer-built envelope.
      wireId: msg.wireId ?? parsed.msgId,
    );
  }

  String? _boxMediaUrlOf(E2eEnvelopeFields parsed) {
    final id = parsed.boxMedia;
    if (id == null || parsed.mediaKey == null || parsed.mediaIv == null) {
      return null;
    }
    final type = messageTypeOfWire(parsed.messageType);
    if (type == null || type == MessageType.text || type == MessageType.ping) {
      return null;
    }
    return boxMediaUrl(id);
  }

  void _requestSessionRebuildForPeer(int peerId, {required String trigger}) {
    // A friendship made over the box (owner decision 52): the server does
    // not know the pair, and `requestSessionRebuild` would name it.
    if (_lists.isBoxOnly(peerId)) {
      e2eFlowLog('SESSION_RESET_SKIPPED', {
        'peerId': peerId,
        'trigger': trigger,
        'reason': 'boxOnly',
      });
      return;
    }
    // Once per peer until a decrypt from them succeeds: every emit forces the
    // peer to re-key on their next send (OTP burn; on pre-fix clients a
    // lossful local delete), so the old per-pass dedupe re-spammed it on
    // every reconnect/history pass — the SESSION_RESET{historyRetry} loop.
    if (!_rebuildRequestedPeers.add(peerId)) {
      e2eFlowLog('SESSION_RESET_SKIPPED', {
        'peerId': peerId,
        'trigger': trigger,
        'reason': 'alreadyRequested',
      });
      return;
    }
    // NOTE: deliberately NO markSessionRebuild here. This request asks the
    // PEER to re-key; our own outbound session stays untouched — it either
    // still works, or the peer sends US sessionRebuildNeeded (the one
    // legitimate setter of the force-rebuild flag). The old mark made our
    // next send rebuild a perfectly valid session, and with the pre-fix
    // delete-on-rebuild that destroyed the archived ratchet states the
    // peer's in-flight messages needed (msg 8489 Bad-MAC class).
    _emit?.call('requestSessionRebuild', {'recipientId': peerId});
    E2ePersistentDiag.record('SESSION_RESET', {
      'peerId': peerId,
      'trigger': trigger,
    });
  }

  /// The peer side of a [DecryptionFailureDecision]: asks [senderId] to re-key
  /// on its next send when the decision says so. Shared by the box and the
  /// sibling decrypt paths so both heal a stale session the same way.
  void _askPeerToRekey(DecryptionFailureDecision decision, int senderId) {
    if (!decision.notifyPeerRebuild) return;
    if (decision.rule == DecryptionFailureRule.identityReset) {
      if (!_lists.isBoxOnly(senderId) &&
          _identityResetRebuildNotified.add(senderId)) {
        // Identity reset: tell the peer to re-key on their next send. No
        // local state is touched (there is none to protect — the old
        // identity is gone); without this the peer keeps sending
        // undecryptable messages until we happen to reply.
        _emit?.call('requestSessionRebuild', {'recipientId': senderId});
        e2eFlowLog('IDENTITY_RESET_REBUILD_REQUESTED', {'peerId': senderId});
      }
    } else if (decision.rule == DecryptionFailureRule.badMac) {
      // The failed row is unrecoverable, but a Bad MAC on a fresh type-2
      // message is evidence the peer is encrypting from a stale sender
      // ratchet. Ask them to build over their session on the next send.
      _requestSessionRebuildForPeer(senderId, trigger: 'badMac');
    }
  }
}

/// [FailedReads] over the functions and the two sets the shell still holds.
final class _ShellFailedReads implements FailedReads {
  _ShellFailedReads(this._shell);

  final MessagingProvider _shell;

  @override
  DecryptionFailureKind classify(Object error) =>
      _shell._classifyDecryptError(error);

  @override
  bool ofFriend(MessageModel msg, Object error) =>
      _shell._boxDecryptFailed(msg, error);

  @override
  DecryptionFailureDecision ofSibling(MessageModel msg, Object error) =>
      _shell._siblingDecryptFailed(msg, error);

  @override
  void readWorked(int sender) => _shell._rebuildRequestedPeers.remove(sender);

  @override
  void reset() {
    _shell._identityResetRebuildNotified.clear();
    _shell._rebuildRequestedPeers.clear();
  }
}

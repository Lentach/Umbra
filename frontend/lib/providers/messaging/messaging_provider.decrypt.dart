part of '../messaging_provider.dart';

// These extension methods live in MessagingProvider's own library and operate on
// its private state, so calling the ChangeNotifier's `notifyListeners()` here is
// legitimate; the analyzer's protected / visible-for-testing checks (which assume
// the call sits in a ChangeNotifier subclass body, not an extension) don't apply.
// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

/// Decrypt-failure policy, the accept gate, the sender's device-list claim and
/// the persisted-plaintext record of a box message.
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

  /// Is the device that PRODUCED this ciphertext still live in the sender's
  /// verified device list (spec §12 amendments (e)/(xxvii))?
  ///
  /// Fail-closed, but only on VERIFIED data, and never with a terminal verdict:
  /// a refused row is never stamped `[Decryption failed]`. Nothing failed
  /// here — we either refused a revoked sender or do not yet know.
  ///
  /// Never times a lookup of a list it holds: a box frame must not name the
  /// pair to the server at the moment it is read (E50f). A list held by NO
  /// verified copy is asked once; a failed lookup refuses device ≥ 2 and
  /// accepts device 1 (§5.5 refuses to revoke a primary at all).
  Future<OriginVerdict> _judgeOrigin(MessageModel m) async {
    final enc = _encryptionProvider;
    if (enc == null) return OriginVerdict.undecided;
    final originDeviceId = m.originDeviceId ?? 1;
    // A list naming the device REVOKED is a verdict; an absent device is
    // only not known yet.
    OriginVerdict refused(VerifiedDeviceList list) {
      e2eFlowLog('DECRYPT_REFUSED_REVOKED_ORIGIN', {
        'msgId': m.id,
        'senderId': m.senderId,
        'originDeviceId': originDeviceId,
        'listVersion': list.version,
      });
      final revoked =
          enc
              .cachedDeviceList(m.senderId)
              ?.devices
              .any(
                (d) => d.deviceId == originDeviceId && d.revokedAtMs != null,
              ) ??
          false;
      return revoked ? OriginVerdict.revoked : OriginVerdict.undecided;
    }

    final cached = enc.cachedDeviceList(m.senderId);
    if (cached != null) {
      return cached.isLiveDevice(originDeviceId)
          ? OriginVerdict.live
          : refused(cached);
    }
    // No verified list held for this sender yet: one lookup rather than
    // deferring the row. A box peer's list is kept, so this runs only for a
    // list never kept (the first start after upgrading) or dropped since — a
    // named residual of E50f, since nothing re-offers a held box frame once
    // the connect refresh lands.
    try {
      final fetched = await enc.getVerifiedDeviceList(m.senderId);
      return fetched.isLiveDevice(originDeviceId)
          ? OriginVerdict.live
          : refused(fetched);
    } on Object catch (e) {
      // The lookup itself failed (timeout, no TOFU identity, bad chain — the
      // fail-closed contract of `getVerifiedDeviceList`). Device 1 keeps its
      // pre-multi-device behaviour and is read: refusing it would let one
      // broken lookup silence every chat of a single-device account.
      // `originDeviceId >= 2` exists only under multi-device, so a row we
      // cannot verify is withheld.
      if (originDeviceId == 1) {
        e2eFlowLog('ACCEPT_GATE_LIST_UNAVAILABLE_DEVICE1', {
          'msgId': m.id,
          'senderId': m.senderId,
          'error': e.toString(),
        });
        return OriginVerdict.live;
      }
      e2eFlowLog('DECRYPT_WITHHELD_NO_LIST', {
        'msgId': m.id,
        'senderId': m.senderId,
        'originDeviceId': originDeviceId,
        'error': e.toString(),
      });
      return OriginVerdict.undecided;
    }
  }

  /// Reacts to the claim a box frame from [boxDevice] of [senderId] makes
  /// about the device lists it was addressed from (spec §12 (xv)/(xvi), E50f).
  ///
  /// Deliberately modest: a view of OUR list older than ours is answered with
  /// our list into that device's queue, and a durable diagnostic is kept when
  /// our OWN verified data confirms the sender is frozen. A claim by itself
  /// never changes trust, never blocks a send, never raises the identity
  /// surface (I7), and never times a lookup: a lookup timed by a box frame
  /// would name the pair; the sender's own announcements carry its list
  /// (decision 51).
  void _evaluateSenderListInfo(
    int senderId,
    Object? rawClaim, {
    required int boxDevice,
  }) {
    final enc = _encryptionProvider;
    final me = _account.userId;
    if (enc == null || me == null || senderId == me) return;
    final claim = SenderListInfo.fromJson(rawClaim);
    if (claim == null) return;
    _answerStaleView(senderId, boxDevice, claim.peerVersion);

    final ourPeerView = enc.cachedDeviceList(senderId);
    final ourOwnView = enc.cachedDeviceList(me);
    final outcome = SenderListInfoChecker.evaluate(
      claim: claim,
      ourVersionOfPeer: ourPeerView?.version,
      ourHashOfPeer: ourPeerView?.listHash,
      ourOwnVersion: ourOwnView?.version,
      ourOwnHash: ourOwnView?.listHash,
    );

    switch (outcome) {
      case SenderListInfoOutcome.consistent:
      case SenderListInfoOutcome.ownDevicesSyncing:
        break;
      case SenderListInfoOutcome.refreshPeerList:
        e2eFlowLog('SENDER_LIST_INFO_NEWER_ON_BOX', {
          'senderId': senderId,
          'claimedVersion': claim.ownVersion,
        });
      case SenderListInfoOutcome.peerListFrozen:
        // Our OWN verified data disagrees with what the sender claims about its
        // own list. That is a real inconsistency between two signed views — but
        // the claimed version and hash are peer-controlled and NOT DAK-signed,
        // so the durable record is DEDUPED per sender. The ring holds 80 entries
        // and evicts oldest-first, so recording one row per message would let a
        // peer forging a mismatch on every message evict every other piece of
        // forensic evidence (`CONTENT_KEY_LOST`, `OWN_IDENTITY_REPLACED`, …).
        // One surviving row per peer is all an operator needs; the flow log
        // (ring-only, not durable) keeps the per-message detail.
        E2ePersistentDiag.recordDeduped(
          'SENDER_LIST_INFO_FROZEN',
          {
            'senderId': senderId,
            'claimedVersion': claim.ownVersion,
            'ourVersion': ourPeerView?.version,
          },
          matchAll: ['senderId: $senderId,'],
        );
        e2eFlowLog('SENDER_LIST_INFO_FROZEN', {
          'senderId': senderId,
          'claimedVersion': claim.ownVersion,
          'ourVersion': ourPeerView?.version,
        });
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

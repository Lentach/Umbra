part of '../messaging_provider.dart';

/// Box deliveries (metadata-privacy PR3.1 slice (b)): the ONE dispatcher. A
/// journaled delivery is decrypted here, NOW — unlike a server row, nothing
/// can serve its ciphertext again — and routed on the envelope's `t`.
///
/// The send side lives in [MessageOutbox], the hold of a friend frame under a
/// foreign key (plan B3) in [ForeignHolds].
extension MessagingBox on MessagingProvider {
  /// Reads one journaled delivery from [peer]. True when finished with it —
  /// stored and shown, a duplicate, or refused for good; false to be offered
  /// again (`BoxInbox.drain`) because it cannot be read YET.
  ///
  /// The entry's [BoxInboxEntry.localId] is the message id (decision 14) and
  /// the key of Signal's replay cache, so an offer repeated after the
  /// ratchet already advanced reads the cached plaintext instead of failing.
  Future<bool> consumeBoxEntry(BoxInboxEntry entry, ContactRecord? peer) {
    final signal = entry.signal;
    if (signal == null) return Future.value(true);
    // A device that sends to us reads its own queues again (E93a). Only on
    // a queue whose sid that device was handed: our sibling's on a
    // self-queue, a friend's on its contact queue. Anyone may write to the
    // public request queue and claim any account and device there.
    final own = _account.userId;
    final fromItsQueue = entry.peerUserId == own
        ? entry.viaSelfQueue
        : !entry.viaRequestQueue;
    if (fromItsQueue &&
        _frames.resume(entry.peerUserId, entry.senderDeviceId)) {
      e2eFlowLog('BOX_DEVICE_RESUMED', {
        'user': entry.peerUserId,
        'device': entry.senderDeviceId,
        'by': 'heard',
      });
    }
    // One of this account's OWN devices (PR3.1 sibling queues): read before
    // the contact-record refusals — the own account has no contact record.
    if (own != null && entry.peerUserId == own) {
      return _chains.run(
        own,
        () => _consumeSiblingBox(entry, signal),
      );
    }
    // A friend's queue handoff from our public REQUEST queue (item 5), or a
    // first contact's request (slice (f)): the only things read from it,
    // under their own checks.
    if (entry.viaRequestQueue) {
      return _chains.run(
        entry.peerUserId,
        () => _consumeFriendRequest(entry, signal, peer),
      );
    }
    // A friendship made over the box keys its chat by its local id, which a
    // restored contact backup (no `legacy`) must still find.
    final conversationId = peer?.boxChatId;
    // The chat list still hangs off server conversation ids (release N).
    // A contact this account blocked gets nothing read; a friend without a
    // conversation yet gets only its queue handoff and ack read (item 5: a
    // friendship moves onto the box before anyone writes in it).
    final refusal = switch (peer) {
      null => 'no_contact',
      ContactRecord(state: ContactState.blocked) => 'blocked',
      _ => null,
    };
    if (refusal != null) {
      e2eFlowLog('BOX_DROPPED', {
        'peer': entry.peerUserId,
        'reason': refusal,
      });
      _holds.end(entry.peerUserId);
      return Future.value(true);
    }
    final msg = MessageModel(
      id: entry.localId,
      content: '',
      senderId: entry.peerUserId,
      senderUsername: peer!.username,
      conversationId: conversationId ?? 0,
      createdAt: entry.receivedAt,
      encryptedContent: signal,
      originDeviceId: entry.senderDeviceId,
      deliveryStatus: MessageDeliveryStatus.delivered,
    );
    return _chains.run(
      entry.peerUserId,
      () => _consumeBox(
        msg,
        entry.receivedAt,
        controlOnly: conversationId == null,
        peer: peer,
      ),
    );
  }

  /// The end of the read of delivery [localId]. One it is [finished] with —
  /// stored, a duplicate, an unknown type, empty, refused for good — is never
  /// offered again, so its raw replay row (plaintext, keyed by the local id)
  /// goes with it, whatever the exit.
  ///
  /// A read that outlived its session ([ReadChains.stale]) finishes nothing,
  /// whatever it answered: local ids restart per account, so that row can be
  /// the only copy of another message of the account signed in now, and the
  /// answer may be that account's verdict (program §10 row 27).
  Future<bool> _endRead(int localId, {required bool finished}) async {
    if (!finished || _chains.stale) return false;
    await _encryptionProvider?.removeRawReplay(localId);
    return true;
  }

  /// Reads [msg], to its end ([_endRead]). [controlOnly]: the chat has no
  /// conversation, so only a queue handoff or its ack is taken.
  Future<bool> _consumeBox(
    MessageModel msg,
    DateTime receivedAt, {
    bool controlOnly = false,
    ContactRecord? peer,
  }) async => _endRead(
    msg.id,
    finished: await _readBox(
      msg,
      receivedAt,
      controlOnly: controlOnly,
      peer: peer,
    ),
  );

  Future<bool> _readBox(
    MessageModel msg,
    DateTime receivedAt, {
    bool controlOnly = false,
    ContactRecord? peer,
  }) async {
    // Read and shown earlier, but its plaintext record never committed: only
    // the store is owed, never a second decrypt or a second display.
    final unsaved = _timeline.unsaved(msg.id);
    if (unsaved != null &&
        unsaved.senderId == msg.senderId &&
        unsaved.conversationId == msg.conversationId) {
      return _arrived.store(
        unsaved,
        alreadyShown: true,
        receivedAt: receivedAt,
      );
    }
    final enc = _encryptionProvider;
    if (enc == null) return false;
    // Stored by an earlier offer whose journal update did not land: done.
    if (await enc.recordExists(msg.id) == true) return true;
    // Not ready: hand it back at once. The E2E-ready drain offers it again,
    // and waiting here would hold every read queued behind it.
    if (!enc.isE2EReady) return false;
    // Accept-side revocation (spec §12 (e)/(xxvii)), as for a server row —
    // against the list HELD: a lookup timed by a box frame would name the
    // pair at that moment (E50f). A device the list does not name yet is
    // announced by its own handoff (decision 50) before it can write here.
    // Never held for good, as a sibling's (E8): a revoked, possibly stolen,
    // device keeps our old queue's sid for 30 d (E50e) and claims any device
    // id. A list naming it REVOKED is a verdict, finished at once; an absent
    // or undecided one waits only while the box could still redeliver it.
    // Under a FOREIGN key it is held for the person instead, as one from a
    // named device is below: somebody who lost every device and started the
    // account over has a new key AND a new number, and the list that names it
    // is signed by that key. Waiting for it would be waiting for ever.
    final preKey = msg.encryptedContent!.startsWith(
      '${BoxFrameKind.preKey.byte}:',
    );
    switch (await _lists.judgeOrigin(msg)) {
      case OriginVerdict.live:
        break;
      case OriginVerdict.revoked:
        e2eFlowLog('BOX_REVOKED_ORIGIN', {
          'peer': msg.senderId,
          'device': msg.originDeviceId ?? 1,
        });
        return true;
      case OriginVerdict.undecided:
        // Not one below a number that list names: numbers only go up, so its
        // key is from before the list, and nobody can confirm it any more.
        final device = msg.originDeviceId ?? 1;
        final named = enc.cachedDeviceList(msg.senderId)?.devices ?? const [];
        if (preKey &&
            named.every((d) => d.deviceId < device) &&
            await enc.friendFrameIdentity(
                  msg.senderId,
                  msg.encryptedContent!,
                ) ==
                FriendFrameIdentity.foreign) {
          return _holds.hold(
            msg,
            peer,
            remint: false,
            receivedAt: receivedAt,
          );
        }
        return DateTime.now().toUtc().difference(receivedAt) >
            kBoxRedeliveryWindow;
    }

    // A friend's device that lost its storage re-minted its identity and
    // hands us its new queue in a PreKey message (decision 88). Judged
    // BEFORE the decrypt, which moves the session and erases the evidence.
    // Only for a friend the held list says is NOT enrolled: single-device
    // by construction, so no revoked device of it exists to mint a key of
    // its own, and its identity changes only by that re-mint. An enrolled
    // account never re-mints on a login (it gates).
    var newIdentity =
        preKey &&
        enc.cachedDeviceList(msg.senderId)?.enrolled == false &&
        await enc.preKeyFromNewIdentity(
          msg.senderId,
          msg.originDeviceId ?? 1,
          msg.encryptedContent!,
        );
    // B3 (decision 143): a PreKey frame under an identity other than the
    // friend's pinned one is NEVER decrypted before its key is confirmed.
    // Decision 152 (option C): for an unverified friend with warnings OFF it
    // waits CALMLY (a neutral line, no network) until the user taps; anything
    // else is the visible hold at once. Anyone who holds the friend's queue
    // address (a hostile server, a revoked device) can seal one.
    if (preKey) {
      switch (await enc.friendFrameIdentity(
        msg.senderId,
        msg.encryptedContent!,
      )) {
        case FriendFrameIdentity.matches || FriendFrameIdentity.noAnchor:
          // Accepted earlier as a re-mint: that judgement stands (the accept
          // dropped the list it reads).
          final heldAsRemint = _holds.settle(msg);
          newIdentity = newIdentity || heldAsRemint;
        case FriendFrameIdentity.foreign:
          return _holds.hold(
            msg,
            peer,
            remint: newIdentity,
            receivedAt: receivedAt,
          );
      }
    }
    final String plaintext;
    String? sessionIdentity;
    switch (await _chains.step(
      () => enc.decrypt(
        msg.senderId,
        msg.encryptedContent!,
        messageId: msg.id,
        deviceId: msg.originDeviceId ?? 1,
        onIdentity: (identity) => sessionIdentity = identity,
      ),
    )) {
      case ReadOutlived():
        return false;
      case StepFailed(:final error):
        // A whisper of a friend with a frame held rides the session that frame
        // would build: it cannot read yet, and must neither be finished, nor
        // ask the friend to re-key, nor repair anything. Held in arrival
        // order behind it. (One that DOES read — the friend's real session,
        // while the held frame is a forgery — proceeds below.)
        if (!preKey &&
            enc.peersWithHeldMessages.contains(msg.senderId) &&
            _failed.classify(error) != DecryptionFailureKind.duplicate) {
          return _holds.holdBehind(msg, peer);
        }
        return _failed.ofFriend(msg, error);
      case StepDone(:final value):
        plaintext = value;
    }
    _holds.opened(msg.id);
    _failed.readWorked(msg.senderId);
    // A friend device that writes to us may have lost our handoff (item 5).
    _boxLinks.friends?.friendHeard(msg.senderId, msg.originDeviceId ?? 1);

    final E2eEnvelopeFields parsed;
    try {
      parsed = E2eEnvelope.parse(plaintext);
    } on Object {
      e2eFlowLog('BOX_ENVELOPE_UNREADABLE', {'msgId': msg.id});
      return true;
    }
    // Whether that device relays to the siblings a sender cannot address
    // (101 A, E101b): every frame says it, so a missing `rl` takes it back.
    final origin = msg.originDeviceId;
    if (origin != null) {
      _relay.noteFriend(msg.senderId, origin, relays: parsed.relays);
    }
    final link = _boxLinks.friends;
    switch (parsed.type) {
      // The friend's device handed us its queue — a hand-back over our own
      // queue for it (item 5, E20d) — or acknowledged ours. A hand-back rides
      // the session the handoff built, so it is a whisper message; one that
      // came in a PreKey message is taken only when this device asked for
      // that session (it started or re-keyed it): a revoked device of the
      // friend still holds this queue's sid and the account identity, and
      // would otherwise move a live device's address to its own queue. A
      // non-enrolled friend's device under an identity new to this session
      // is not that device: it lost its storage, and the queue we gave it is
      // the only place it can reach us from (decision 88).
      case E2eEnvelope.typeQueueHandoff when link != null:
        final device = msg.originDeviceId ?? 1;
        // An account we asked over the box answers from the session our
        // request built: its accept counts as asked (slice (f), E15f).
        if (preKey &&
            !newIdentity &&
            !link.awaitingFriendRekeyFrom(msg.senderId, device) &&
            !(link
                    .contactOf(msg.senderId)
                    ?.isBoxRequest(ContactState.pendingOut) ??
                false)) {
          e2eFlowLog('BOX_FRIEND_HANDOFF_REFUSED', {
            'peer': msg.senderId,
            'device': device,
            'why': 'prekey_unasked',
          });
          return true;
        }
        if (newIdentity) {
          e2eFlowLog('BOX_FRIEND_HANDOFF_NEW_IDENTITY', {
            'peer': msg.senderId,
            'device': device,
          });
        }
        link.friendRekeyAnswered(msg.senderId, device);
        return _takeFriendHandoff(
          link,
          msg.senderId,
          device,
          plaintext,
          learnedUnder: _frameIdentity(msg.encryptedContent!, sessionIdentity),
        );
      case E2eEnvelope.typeQueueHandoffAck when link != null:
        final sid = E2eEnvelope.parseQueueHandoffAck(plaintext);
        if (sid == null) {
          e2eFlowLog('BOX_ENVELOPE_UNREADABLE', {'msgId': msg.id});
          return true;
        }
        return switch (await link.friendAcked(
          msg.senderId,
          msg.originDeviceId ?? 1,
          sid,
          learnedUnder: _frameIdentity(msg.encryptedContent!, sessionIdentity),
        )) {
          FriendWrite.retryLater => false,
          FriendWrite.stored || FriendWrite.refused => true,
        };
      // The friend's device list, from one of its live devices (slice (e):
      // a revoke announced by a survivor, E50d, or its answer to our stale
      // view, E50f). Adopted only under the DAK the server served (E50a);
      // a revoke rotates our queue away from that device (E50e).
      case E2eEnvelope.typeListUpdate:
        final auth = E2eEnvelope.carriedDeviceList(plaintext);
        if (auth == null) {
          e2eFlowLog('BOX_ENVELOPE_UNREADABLE', {'msgId': msg.id});
          return true;
        }
        if (await _lists.adoptCarried(msg.senderId, auth)) {
          link?.friendDevicesChanged(msg.senderId);
        }
        return true;
      // A friend made over the box ended the friendship (E15j), or set the
      // chat's timer (E15k). A friendship the server knows keeps the
      // server's events for both.
      case E2eEnvelope.typeGoodbye:
        return _friendshipEnd.takeGoodbye(msg.senderId, block: false);
      case E2eEnvelope.typeTimer:
        return _friendshipNews.takeTimer(msg.senderId, plaintext, receivedAt);
      // A friend's new photo (decision 138): its reference, taken only from
      // a friend and only when newer than the one held. Needs no chat.
      case E2eEnvelope.typeProfile:
        return _profile.takeFriend(msg.senderId, plaintext);
      // The peer's receipt or typing (slice (g), E61b): shown in its chat,
      // never held for a chat this device has not linked yet.
      case E2eEnvelope.typeReceipt || E2eEnvelope.typeTyping:
        if (controlOnly) return true;
        return parsed.type == E2eEnvelope.typeTyping
            ? _signalSender.takeTyping(msg.conversationId, plaintext)
            : _chatRows.takeReceipt(msg.conversationId, plaintext);
      case _ when controlOnly:
        // No conversation to show it in yet (release N's chat list hangs off
        // server conversation ids). A friend always has one on the server,
        // so this device's link to it is only late (found in the item-5
        // drive: the first box message after a friendship made elsewhere):
        // held for a later offer — the plaintext waits in the replay cache —
        // never dropped. Anyone else's is dropped, as before.
        final friend =
            link?.contactOf(msg.senderId)?.state == ContactState.friend;
        e2eFlowLog(friend ? 'BOX_HELD' : 'BOX_DROPPED', {
          'peer': msg.senderId,
          'reason': 'no_conversation',
        });
        return !friend;
      case E2eEnvelope.typeMessage:
        // Decision 13: the sender's clock, never past our own receive time.
        final sentAt = parsed.sentAt;
        final createdAt = sentAt == null || sentAt.isAfter(receivedAt)
            ? receivedAt
            : sentAt;
        return _arrived.consume(
          await _arrived.withExtras(
            _arrived.fromEnvelope(msg, parsed).copyWith(createdAt: createdAt),
            parsed,
          ),
          receivedAt: receivedAt,
          // Read here first: on to the siblings the friend could not
          // address (decision 101 A).
          relay: () => _relay.message(msg, parsed, plaintext),
        );
      case E2eEnvelope.typeReact ||
          E2eEnvelope.typePin ||
          E2eEnvelope.typeEdit ||
          E2eEnvelope.typeDelete:
        // The peer's action on a message of this chat (item 4, E19b).
        final taken = await _chatRows.takeAction(
          parsed,
          plaintext,
          actor: msg.senderId,
          peer: msg.senderId,
          conversationId: msg.conversationId,
          receivedAt: receivedAt,
        );
        _relay.action(msg, parsed, plaintext);
        return taken;
      default:
        // A type a newer peer speaks: nothing here can show it.
        e2eFlowLog('BOX_UNKNOWN_TYPE', {'msgId': msg.id, 't': parsed.type});
        return true;
    }
  }

  /// What a calm hold of [peerId] shows, or null when none waits.
  CalmHoldState? calmHoldState(int peerId) => _holds.stateOf(peerId);

  /// The tap on [peerId]'s calm line ([ForeignHolds.confirm]).
  Future<void> confirmCalmHold(int peerId) => _holds.confirm(peerId);

  /// [peerId] stops being a friend (unfriend, block, their goodbye): a calm
  /// line goes with it, and what waited to be sent becomes ordinary failed
  /// rows ([conversationIds] names chats already taken off the list).
  void onFriendshipEnded(
    int peerId, {
    Iterable<int> conversationIds = const [],
  }) {
    _holds.end(peerId);
    unawaited(_outbox.endFriend(peerId, conversationIds));
  }
}

part of '../messaging_provider.dart';

// Extension methods on MessagingProvider's own state: notifyListeners() is legitimate here.
// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

/// The friend side of the box read, out of [MessagingBox]: a friend's
/// `queue_handoff` on our public request queue, and the names under which
/// the box session asks [DeviceLists] and [DeviceSeals] about a friend.
extension MessagingBoxFriendRead on MessagingProvider {
  /// Reads a friend's frame from our public request queue (item 5, E20c):
  /// only its `queue_handoff` is taken. Same end as any read
  /// ([MessagingBox._endRead]); everything refused here is FINISHED, because
  /// anyone can fill a request queue and a real friend hands off again on its
  /// next connect.
  Future<bool> _consumeFriendRequest(
    BoxInboxEntry entry,
    String signal,
    ContactRecord? peer,
  ) async => _endRead(
    entry.localId,
    finished: await _readFriendRequest(entry, signal, peer),
  );

  Future<bool> _readFriendRequest(
    BoxInboxEntry entry,
    String signal,
    ContactRecord? peer,
  ) async {
    // A first contact's request carries its claim outside Signal (E15c).
    if (entry.carriedClaim != null) {
      return _readFirstContact(entry, signal, peer);
    }
    final enc = _encryptionProvider;
    final link = _boxLinks.friends;
    if (enc == null || link == null || !enc.isE2EReady) return false;
    final user = entry.peerUserId;
    final device = entry.senderDeviceId;
    void refused(String why) => e2eFlowLog('BOX_FRIEND_HANDOFF_REFUSED', {
      'peer': user,
      'device': device,
      'why': why,
    });
    // An account we asked over the box hands its queues to our other
    // devices here: that is the accept of our request (E15d/E15e).
    if (peer?.state != ContactState.friend &&
        !MessagingFirstContact._boxPending(peer, ContactState.pendingOut)) {
      refused('not_friend');
      return true;
    }
    // A newly linked device of the friend announces itself (decision 50):
    // its frame carries the account's DAK-signed list OUTSIDE Signal,
    // judged here before anything below — the liveness check then reads
    // the adopted list. Under a DAK the server never served, the one
    // lookup of E50a decides instead.
    final revokedSome = await _lists.adoptCarried(user, entry.carriedList);
    try {
      return await _readFriendHandoff(link, enc, entry, signal, refused);
    } finally {
      // After the read, whatever became of it: a revoke the frame carried
      // stands even when the handoff itself is refused (E50e), and a pass
      // started earlier could hand this very device our queue beside the
      // hand-back.
      if (revokedSome) link.friendDevicesChanged(user);
    }
  }

  Future<bool> _readFriendHandoff(
    BoxFriendLink link,
    EncryptionProvider enc,
    BoxInboxEntry entry,
    String signal,
    void Function(String why) refused,
  ) async {
    final user = entry.peerUserId;
    final device = entry.senderDeviceId;
    // A request queue is public: anyone can seal a frame naming a friend's
    // account. A PreKey message must carry that friend's pinned identity,
    // checked BEFORE Signal sees it — decrypting a stranger's would replace
    // the real session. With no identity pinned yet, nothing here can judge
    // it: our own handoff to that friend builds the session from the
    // server's bundle (the old path's trust), and the friend's next one is
    // read under it.
    switch (await enc.friendFrameIdentity(user, signal)) {
      case FriendFrameIdentity.matches:
        break;
      case FriendFrameIdentity.noAnchor:
        refused('no_anchor');
        link.handOffTo(user);
        return true;
      case FriendFrameIdentity.foreign:
        refused('foreign_identity');
        return true;
    }
    // Only a device the friend's VERIFIED list names live is ever given an
    // answer (E2); a list that cannot be verified now refuses too.
    if (!await _lists.friendDeviceIsLive(user, device)) {
      refused('not_live');
      return true;
    }
    // A revoked device of the friend still holds its account identity, so a
    // PreKey message that would replace our session with that device is read
    // only when this device asked for it — it started that session to hand
    // off, or re-keyed it; otherwise it is answered by our re-key, built from
    // that device's real bundle (decision 37's rule). An account this
    // account asked over the box counts as asked: our request built the
    // session its accept may replace (slice (f), E15f).
    if (!link.awaitingFriendRekeyFrom(user, device) &&
        !MessagingFirstContact._boxPending(
          link.contactOf(user),
          ContactState.pendingOut,
        ) &&
        await enc.preKeyWouldReplaceSession(user, device, signal)) {
      refused('would_replace');
      await link.rekeyFriend(user, device);
      return true;
    }
    final String plaintext;
    String? sessionIdentity;
    switch (await _chains.step(
      () => enc.decrypt(
        user,
        signal,
        messageId: entry.localId,
        deviceId: device,
        onIdentity: (identity) => sessionIdentity = identity,
      ),
    )) {
      case ReadOutlived():
        return false;
      case StepFailed(:final error):
        refused('decrypt_${error.runtimeType}');
        return true;
      case StepDone(:final value):
        plaintext = value;
    }
    link.friendRekeyAnswered(user, device);
    _relay.noteFriendIn(user, device, plaintext);
    return _takeFriendHandoff(
      link,
      user,
      device,
      plaintext,
      learnedUnder: _frameIdentity(signal, sessionIdentity),
    );
  }

  /// Stores friend [userId]'s [device] address from its handoff
  /// ([BoxFriendLink.takeFriendHandoff]: store, ack, hand ours back). Once
  /// stored, the friend may be covered now: this connect's lookup of its
  /// list runs (traps: a peer covered mid-session fails every box send until
  /// the next connect otherwise), and the composer notice is re-read.
  Future<bool> _takeFriendHandoff(
    BoxFriendLink link,
    int userId,
    int device,
    String plaintext, {
    required String? learnedUnder,
  }) async {
    final address = E2eEnvelope.parseQueueHandoff(plaintext);
    if (address == null) {
      e2eFlowLog('BOX_FRIEND_HANDOFF_REFUSED', {
        'peer': userId,
        'device': device,
        'why': 'not_a_handoff',
      });
      return true;
    }
    // The first handoff of an account we asked over the box is its accept:
    // the record becomes a friend before the handoff is taken (E15d/E15e).
    // A handoff learned under a foreign identity is refused BEFORE it can
    // befriend a pendingOut request (the store refuses it again, with the
    // same rule, once the record is a friend).
    final anchor = _encryptionProvider?.accountAnchorSync(userId);
    if (learnedUnder != null && anchor != null && learnedUnder != anchor) {
      e2eFlowLog('BOX_FRIEND_HANDOFF_REFUSED', {
        'peer': userId,
        'device': device,
        'why': 'learned_under_other_identity',
      });
      return true;
    }
    if (!await _befriendOnHandoff(userId, plaintext)) return false;
    switch (await link.takeFriendHandoff(
      userId,
      device,
      sid: address.sid,
      sealPub: address.sealPub,
      learnedUnder: learnedUnder,
    )) {
      case FriendWrite.retryLater:
        return false;
      case FriendWrite.refused:
        e2eFlowLog('BOX_FRIEND_HANDOFF_REFUSED', {
          'peer': userId,
          'device': device,
          'why': 'store',
        });
        return true;
      case FriendWrite.stored:
        refreshBoxDeviceLists();
        notifyListeners();
        // The address changed or was re-tagged: the gate may be open now,
        // and what that device never confirmed goes to it again.
        kickSendPump(userId, addressChangedDevice: device);
        return true;
    }
  }

  /// The account identity (base64) that authenticated a friend frame
  /// [signal]: a PreKey message carries it, a whisper's is the remote
  /// identity of the session it was decrypted on, handed back by the decrypt
  /// itself in its serialized step ([sessionIdentity]). Null when neither
  /// can say; the handoff is then stored untagged, never refused.
  String? _frameIdentity(String signal, String? sessionIdentity) =>
      preKeyIdentityOf(signal) ?? sessionIdentity;

  /// [DeviceSeals.friend], as the box's friend handoff asks it.
  Future<BoxFrame?> encryptForFriend(
    int userId,
    int deviceId,
    String json, {
    bool fresh = false,
    FriendPermit? permit,
  }) => _seals.friend(userId, deviceId, json, fresh: fresh, permit: permit);

  /// [FrameSender.permitFor] for a test that calls [encryptForFriend]
  /// itself.
  @visibleForTesting
  FriendPermit? friendPermitForTest(int userId) => _frames.permitFor(userId);

  /// [BoxOutbox.deliver] for a friend's queue, under [permit] when the outbox
  /// is the box session (a stand-in outbox has no gate).
  Future<BoxSendOutcome> _deliverFriend(
    BoxOutbox outbox,
    ContactOutbound to,
    Uint8List body, {
    BoxSendMode? mode,
    FriendPermit? permit,
  }) {
    if (outbox case final BoxFriendGateOutbox gate) {
      return gate.deliverFriend(to, body, mode: mode, permit: permit);
    }
    return outbox.deliver(to, body, mode: mode);
  }

  /// [DeviceLists.friendLive], as the box's friend handoff asks it.
  Future<Set<int>?> friendLiveDevices(int userId) => _lists.friendLive(userId);

  /// [DeviceLists.cachedFriendLive], as the upgrade's quiet pass asks it.
  Future<Set<int>?> cachedFriendLiveDevices(int userId) =>
      _lists.cachedFriendLive(userId);

  /// [DeviceLists.friendSessionUsable], as the box's friend handoff asks it.
  Future<bool> friendSessionUsable(int userId, int deviceId) =>
      _lists.friendSessionUsable(userId, deviceId);

  /// [DeviceLists.friendRevoked], as the box's handoff pass asks it.
  Future<Set<int>?> friendRevokedDevices(int userId) =>
      _lists.friendRevoked(userId);

  /// [DeviceLists.ownList], as a request-queue handoff carries it.
  Future<Map<String, dynamic>?> ownDeviceList() => _lists.ownList();

  /// Whether the chat with [peerUserId] shows the "older app" notice
  /// ([DeviceLists.friendPending]).
  bool boxFriendPending(int peerUserId) => _lists.friendPending(peerUserId);

  /// This device is on the box now (its request queue was published): the
  /// decision-48 notice may show in a chat already on screen, and an
  /// absence that just ended asks a sibling to catch up (decision 102).
  void onBoxReady() {
    notifyListeners();
    kickSendPumps();
    unawaited(_catchUp.tick());
    // Decision 138: the migration and the weekly upload need a box that
    // takes an upload.
    unawaited(syncOwnPhoto());
  }
}

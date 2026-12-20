part of '../messaging_provider.dart';

/// PR 2.3-2, commit 1 (program §2 step 1): [MessageOutbox] over the send
/// code and the fields that still live in this class. Every member is a
/// plain call of the old code, never `async` around it; [reset] is the old
/// lines of each reset site, verbatim on the old fields. Deleted in commit 3,
/// when the code moves into the module.
final class _OutboxAdapter implements MessageOutbox {
  _OutboxAdapter(this._mp);

  final MessagingProvider _mp;

  @override
  final ShellNotice changed = ShellNotice();

  @override
  Future<bool> send({
    required int recipientId,
    required String content,
    required String tempId,
    int? effectiveExpiresIn,
    int? effectiveReplyToId,
    String messageType = 'TEXT',
    String? mediaUrl,
    int? mediaDuration,
    String? mediaKey,
    String? mediaIv,
    int? mediaWidth,
    int? mediaHeight,
    String? mediaThumbHash,
  }) => _mp._encryptAndSend(
    recipientId: recipientId,
    content: content,
    tempId: tempId,
    effectiveExpiresIn: effectiveExpiresIn,
    effectiveReplyToId: effectiveReplyToId,
    messageType: messageType,
    mediaUrl: mediaUrl,
    mediaDuration: mediaDuration,
    mediaKey: mediaKey,
    mediaIv: mediaIv,
    mediaWidth: mediaWidth,
    mediaHeight: mediaHeight,
    mediaThumbHash: mediaThumbHash,
  );

  @override
  Future<bool> sendMedia({
    required int recipientId,
    required String tempId,
    required String messageType,
    Uint8List? bytes,
    String? recording,
    String content = '',
    int? effectiveExpiresIn,
    int? effectiveReplyToId,
    int? mediaDuration,
    int? mediaWidth,
    int? mediaHeight,
    String? mediaThumbHash,
  }) => _mp._sendMediaOverBox(
    recipientId: recipientId,
    tempId: tempId,
    messageType: messageType,
    bytes: bytes,
    recording: recording,
    content: content,
    effectiveExpiresIn: effectiveExpiresIn,
    effectiveReplyToId: effectiveReplyToId,
    mediaDuration: mediaDuration,
    mediaWidth: mediaWidth,
    mediaHeight: mediaHeight,
    mediaThumbHash: mediaThumbHash,
  );

  @override
  void fail(String tempId, String reason) =>
      _mp._markMessageFailed(tempId, reason);

  @override
  Future<void> retry(String tempId) => _mp._retryFailed(tempId);

  @override
  bool withdraw(int messageId) => _mp._withdrawUnsent(messageId);

  @override
  void kick(int friend, {int? addressChangedDevice}) =>
      _mp._kickSendPump(friend, addressChangedDevice: addressChangedDevice);

  @override
  void kickAll() => unawaited(_mp._kickAllPumps());

  @override
  void oweTimer(int own, int friend) => _mp._timerOwed.add((own, friend));

  @override
  Future<void> endFriend(int friend, Iterable<int> conversationIds) =>
      _mp._endWaitingOfFriend(friend, conversationIds);

  @override
  Future<void> promoteConfirmed(
    int conversationId,
    int own,
    String wireId,
    MessageDeliveryStatus status, {
    required Map<String, Map<String, dynamic>> kept,
  }) => _mp._promoteConfirmedUnsent(
    conversationId,
    own,
    wireId,
    status,
    kept: kept,
  );

  @override
  Future<List<MessageModel>> unsentRows(int conversationId) =>
      _mp._unsentBoxRows(conversationId);

  @override
  List<MessageModel> settleUnsent(
    List<MessageModel> unsent, {
    required Set<String> sentWires,
    required Set<String> heldTempIds,
  }) => _mp._settleUnsent(
    unsent,
    sentWires: sentWires,
    heldTempIds: heldTempIds,
  );

  @override
  bool refusedForIdentity(String? tempId) =>
      tempId != null && _mp._identityRefusedSendTempIds.contains(tempId);

  @override
  void reset(OutboxReset kind) {
    switch (kind) {
      case OutboxReset.freshConnect:
        _mp._emittedSendTempIds.clear();
        _mp._identityRefusedSendTempIds.clear();
        // The rows and the held attachment bytes are gone with this clear; a
        // pump running for the same account goes on (it reads the records).
        _mp._ramWaiting.clear();
        _mp._sendNeverGoes.clear();
        _mp._sendTokenByTempId.clear();
        _mp._boxTempIds.clear();
        _mp._boxUnsentTempIds.clear();
        _mp._boxMediaBodies.clear();
        _mp._cancelDelayedRetryIfAny();
      case OutboxReset.reconnect:
        _mp._emittedSendTempIds.clear();
        _mp._identityRefusedSendTempIds.clear();
        // A box send's retry must reuse its wire id, or a device the failed
        // attempt reached shows the message twice.
        _mp._sendTokenByTempId.removeWhere(
          (tempId, _) => !_mp._boxTempIds.contains(tempId),
        );
        _mp._cancelDelayedRetryIfAny();
      case OutboxReset.disconnect:
        _mp._cancelDelayedRetryIfAny();
      case OutboxReset.signOut:
        _mp._emittedSendTempIds.clear();
        _mp._identityRefusedSendTempIds.clear();
        _mp._pumping.clear();
        _mp._pumpAgain.clear();
        _mp._pumpOwned.clear();
        _mp._ramWaiting.clear();
        _mp._sendNeverGoes.clear();
        _mp._userDeletedTempIds.clear();
        _mp._timerOwed.clear();
        _mp._boxResendDue.clear();
        _mp._boxSentSeq.clear();
        _mp._sendTokenByTempId.clear();
        _mp._boxTempIds.clear();
        _mp._boxUnsentTempIds.clear();
        // A message nobody sent must not wait on this device for the next
        // sign-in (decision 104).
        final signedOut = _mp._account.userId;
        if (signedOut != null) {
          _mp._encryptionProvider?.clearBoxUnsent(signedOut).ignore();
        }
        _mp._boxMediaBodies.clear();
        _mp._cancelDelayedRetryIfAny();
    }
  }

  @override
  MediaCryptoService get mediaCrypto => _mp._mediaCrypto;

  @override
  set mediaCrypto(MediaCryptoService crypto) => _mp._mediaCrypto = crypto;

  @override
  void markRefusedForIdentityForTest(String tempId) =>
      _mp._identityRefusedSendTempIds.add(tempId);

  @override
  void retryInPlaceForTest(String tempId) => _mp._retrySendInPlace(tempId);

  @override
  Map<String, Object?> stateForTest() => {
    'emitted': {..._mp._emittedSendTempIds},
    'refused': {..._mp._identityRefusedSendTempIds},
    'pumping': {..._mp._pumping},
    'pumpAgain': {..._mp._pumpAgain},
    'pumpOwned': {..._mp._pumpOwned},
    'ramWaiting': {..._mp._ramWaiting.keys},
    'neverGoes': {..._mp._sendNeverGoes},
    'timerOwed': {..._mp._timerOwed},
    'userDeleted': {..._mp._userDeletedTempIds},
    'resendDue': {..._mp._boxResendDue.keys},
    'sendSeq': _mp._boxSendSeq,
    'sentSeq': {..._mp._boxSentSeq.keys},
    'wireIds': {..._mp._sendTokenByTempId.keys},
    'boxTempIds': {..._mp._boxTempIds},
    'inFlight': {..._mp._boxInFlight},
    'kept': {..._mp._boxUnsentTempIds},
    'mediaBodies': {..._mp._boxMediaBodies.keys},
    'retrySlot': _mp._delayedRetryTempId,
  };

  @override
  void fillForTest({
    required int own,
    required int friend,
    required String tempId,
  }) {
    final unboxed = '$tempId-unboxed';
    _mp._emittedSendTempIds.add(tempId);
    _mp._identityRefusedSendTempIds.add(tempId);
    _mp._pumping.add((own, friend));
    _mp._pumpAgain.add((own, friend));
    _mp._pumpOwned.add(tempId);
    _mp._ramWaiting[tempId] = (conversationId: 0, at: 0);
    _mp._sendNeverGoes.add(tempId);
    _mp._timerOwed.add((own, friend));
    _mp._userDeletedTempIds.add(tempId);
    _mp._boxResendDue[friend] = {1: 0};
    _mp._boxSendSeq = 7;
    _mp._boxSentSeq['wire-$tempId'] = 7;
    _mp._sendTokenByTempId[tempId] = 'wire-$tempId';
    _mp._sendTokenByTempId[unboxed] = 'wire-$unboxed';
    _mp._boxTempIds.add(tempId);
    _mp._boxInFlight.add(tempId);
    _mp._boxUnsentTempIds.add(tempId);
    _mp._boxMediaBodies[tempId] = (
      ciphertext: Uint8List(0),
      key: 'key',
      iv: 'iv',
      recording: null,
    );
    _mp._scheduleDelayedRetry(tempId);
  }
}

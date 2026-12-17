part of '../messaging_provider.dart';

/// PR 2.1-3, commit 1 (program §2 step 1): [FrameSender] over the code that
/// still lives in this class. Every member is a plain call of the old
/// function that returns its `Future`, never `async` around it. Deleted in
/// commit 3, when the code moves into the module.
final class _FrameSenderAdapter implements FrameSender {
  _FrameSenderAdapter(this._mp);

  final MessagingProvider _mp;

  @override
  Future<BoxRoute?> route(
    int peer,
    BoxOutbox outbox,
    Map<int, ContactOutbound> addresses, {
    bool peerOnly = false,
  }) => _mp._boxRoute(peer, outbox, addresses, peerOnly: peerOnly);

  @override
  FriendPermit? permitFor(
    int friend, {
    Iterable<ContactOutbound> to = const [],
    bool goodbye = false,
  }) => _mp._friendPermit(friend, to: to, goodbye: goodbye);

  @override
  bool get vouchesRelay => _mp._vouchesRelay;

  @override
  Future<Sealed> seal(
    BoxRoute route, {
    required int peer,
    required String json,
    required String copyJson,
  }) => _mp._sealBoxFrames(
    route,
    recipientId: peer,
    json: json,
    copyJson: copyJson,
  );

  @override
  Future<List<BoxSendOutcome>> deliver(
    BoxOutbox outbox,
    int peer,
    List<(ContactOutbound, Uint8List)> frames, {
    required int peerFrames,
    required bool message,
    FriendPermit? permit,
  }) => _mp._deliverBoxFrames(
    outbox,
    peer,
    frames,
    peerFrames: peerFrames,
    message: message,
    permit: permit,
  );

  @override
  Future<BoxSendOutcome> deliverOne(
    BoxOutbox outbox,
    (ContactOutbound, Uint8List) frame, {
    required BoxSendMode? mode,
    required FriendPermit? permit,
  }) => _mp._deliverBoxFrame(outbox, frame, mode: mode, permit: permit);

  @override
  void noteAnswers(
    int peer,
    List<(ContactOutbound, Uint8List)> frames,
    List<BoxSendOutcome> answers, {
    required int peerFrames,
  }) => _mp._noteBoxAnswers(peer, frames, answers, peerFrames: peerFrames);

  @override
  void noteAnswer(int user, int device, BoxSendOutcome answer) =>
      _mp._noteBoxAnswer(user, device, answer);

  @override
  bool isPaused(int user, int device) => _mp._boxPaused.isPaused(user, device);

  @override
  bool admit(int user, int device) => _mp._boxPaused.admit(user, device);

  @override
  bool resume(int user, int device) => _mp._boxPaused.resume(user, device);

  @override
  Future<bool> sessionUsable(int user, int device) =>
      _mp._hasUsableBoxSession(_mp._encryptionProvider!, user, device);

  @override
  void reset(SendReset kind) {
    switch (kind) {
      case SendReset.freshConnect:
        break;
      case SendReset.signOut:
      case SendReset.dispose:
        _mp._boxPaused.clear();
    }
  }
}

/// PR 2.1-3, commit 1: [AccountView] over the user id and the disposed flag
/// that still live in this class. Deleted in commit 3, when [AccountScope]
/// holds both.
final class _AccountViewAdapter implements AccountView {
  _AccountViewAdapter(this._mp);

  final MessagingProvider _mp;

  @override
  int? get userId => _mp._account.userId;

  @override
  bool isLive(int own) => !_mp._isDisposed && _mp._account.userId == own;
}

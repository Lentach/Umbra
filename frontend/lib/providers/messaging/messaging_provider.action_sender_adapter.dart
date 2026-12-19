part of '../messaging_provider.dart';

/// PR 2.2-2, commit 1 (program §2 step 1): [OwedFrames] over the retry
/// ladder and the fields that still live in this class. Every member is a
/// plain call of the old code, never `async` around it; [reset] is the
/// ladder half of the old `_dropBoxActionRetries`, verbatim on the old
/// fields. Deleted in commit 3, when the code moves into the module.
final class _OwedFramesAdapter implements OwedFrames {
  _OwedFramesAdapter(this._mp);

  final MessagingProvider _mp;

  @override
  int nextSeq() => ++_mp._boxActionSendSeq;

  @override
  void owe(
    String key, {
    required int seq,
    required int peer,
    required bool message,
    required String json,
    required String copyJson,
    required Set<int> peerDevices,
    required Set<int> siblings,
  }) => _mp._oweBoxFrames(
    key,
    seq: seq,
    peer: peer,
    message: message,
    json: json,
    copyJson: copyJson,
    peerDevices: peerDevices,
    siblings: siblings,
  );

  @override
  void drop(String key) => _mp._dropBoxActionRetry(key);

  @override
  void retryNow() => _mp._retryBoxActionsNow();

  @override
  void reset(SendReset kind) {
    switch (kind) {
      case SendReset.freshConnect:
        break;
      case SendReset.signOut:
      case SendReset.dispose:
        for (final retry in _mp._boxActionRetries.values) {
          retry.timer?.cancel();
        }
        _mp._boxActionRetries.clear();
    }
  }
}

/// PR 2.2-2, commit 1: [ActionSender] over `_sendBoxAction` and the fields
/// that still live in this class, as [_OwedFramesAdapter]; [reset] is the
/// action half of the old `_dropBoxActionRetries` and the dispose's close,
/// verbatim. Deleted in commit 3.
final class _ActionSenderAdapter implements ActionSender {
  _ActionSenderAdapter(this._mp);

  final MessagingProvider _mp;

  @override
  Future<bool> send(
    int conversationId,
    String type,
    WireKey target, {
    required DateTime sentAt,
    String? emoji,
    bool? on,
    String content = '',
  }) => _mp._sendBoxAction(
    conversationId,
    type,
    target,
    sentAt: sentAt,
    emoji: emoji,
    on: on,
    content: content,
  );

  @override
  Stream<BoxActionFailure> get failures => _mp._boxActionFailures.stream;

  @override
  void reportFailure(BoxActionFailure failure) => _mp._boxActionFailed(failure);

  @override
  void reset(SendReset kind) {
    switch (kind) {
      case SendReset.freshConnect:
        break;
      case SendReset.signOut:
        _mp._boxActionSends.clear();
      case SendReset.dispose:
        _mp._boxActionSends.clear();
        _mp._boxActionFailures.close().ignore();
    }
  }
}

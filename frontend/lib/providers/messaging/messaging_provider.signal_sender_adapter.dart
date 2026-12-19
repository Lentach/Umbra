part of '../messaging_provider.dart';

/// PR 2.2-1, commit 1 (program §2 step 1): [SignalSender] over the code and
/// the fields that still live in this class. Every member is a plain call of
/// the old code that returns its `Future`, never `async` around it; the two
/// members with no old function ([peerMessageArrived], [reset]) are the old
/// lines verbatim, on the old fields. Deleted in commit 3, when the code
/// moves into the module.
final class _SignalSenderAdapter implements SignalSender {
  _SignalSenderAdapter(this._mp);

  final MessagingProvider _mp;

  @override
  final ShellNotice indicatorsChanged = ShellNotice();

  @override
  bool Function() get receiptsAndTyping => _mp.receiptsAndTyping;

  @override
  set receiptsAndTyping(bool Function() on) => _mp.receiptsAndTyping = on;

  @override
  Random get random => _mp.boxOwedRandom;

  @override
  set random(Random random) => _mp.boxOwedRandom = random;

  @override
  void onReadsIdle() => _mp.onBoxReadsIdle();

  @override
  void owe(MessageModel msg) => _mp._owedBoxDelivered(msg);

  @override
  Future<void> flushOwed({int? onlyPeer, bool includeWaiting = false}) =>
      _mp._flushOwedBoxDelivered(
        onlyPeer: onlyPeer,
        includeWaiting: includeWaiting,
      );

  @override
  void retryOwed({int? peer}) => _mp._attemptOwedBoxDelivered(peer: peer);

  @override
  void forgetPeer(int friend) {
    _mp._boxOwedDue.removeWhere((k, _) => k.startsWith('$friend|'));
    _mp._armBoxOwedTimer();
  }

  @override
  bool markReadReported(int peer, String wire) =>
      _mp._boxReadReported.add(_boxWireKey(peer, wire));

  @override
  void unmarkReadReported(int peer, String wire) =>
      _mp._boxReadReported.remove(_boxWireKey(peer, wire));

  @override
  void typing(int peer, int conversationId) =>
      _mp._sendBoxTyping(peer, conversationId);

  @override
  void recordingVoice(
    int peer,
    int conversationId, {
    required bool isRecording,
  }) => _mp._sendBoxRecordingVoice(
    peer,
    conversationId,
    isRecording: isRecording,
  );

  @override
  Future<bool> send(
    int peer,
    Map<String, dynamic> envelope,
    BoxSendMode mode,
  ) => _mp._sendBoxSignal(peer, envelope, mode);

  @override
  void showTyping(int conversationId, E2eTyping typing) =>
      _mp._showBoxTyping(conversationId, typing);

  @override
  void peerMessageArrived(int conversationId) {
    if (_mp._typingStatus[conversationId] == true) {
      _mp._typingTimers[conversationId]?.cancel();
      _mp._typingTimers.remove(conversationId);
      _mp._typingStatus[conversationId] = false;
    }
    _mp._partnerRecordingVoice.remove(conversationId);
    _mp._boxVoiceTimers.remove(conversationId)?.cancel();
  }

  @override
  bool isPeerTyping(int conversationId) =>
      _mp._typingStatus[conversationId] ?? false;

  @override
  bool isPeerRecordingVoice(int conversationId) =>
      _mp._partnerRecordingVoice[conversationId] ?? false;

  @override
  void reset(SignalReset kind) {
    switch (kind) {
      case SignalReset.freshConnect:
      case SignalReset.signOut:
        _mp._typingStatus.clear();
        for (final t in _mp._typingTimers.values) {
          t.cancel();
        }
        _mp._typingTimers.clear();
        _mp._cancelBoxVoiceTimers();
        _mp._partnerRecordingVoice.clear();
        _mp._cancelBoxOwedTimer();
        _mp._boxReadReported.clear();
        _mp._boxTypingSentAt.clear();
      case SignalReset.reconnect:
        _mp._typingStatus.clear();
        for (final t in _mp._typingTimers.values) {
          t.cancel();
        }
        _mp._typingTimers.clear();
        _mp._cancelBoxVoiceTimers();
        _mp._partnerRecordingVoice.clear();
      case SignalReset.disconnect:
        // The typing status and the peer's voice stay until a connect, as
        // they always did: only the timers stop.
        for (final t in _mp._typingTimers.values) {
          t.cancel();
        }
        _mp._typingTimers.clear();
        _mp._cancelBoxVoiceTimers();
      case SignalReset.dispose:
        _mp._cancelBoxOwedTimer();
    }
  }
}

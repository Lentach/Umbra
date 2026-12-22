part of '../messaging_provider.dart';

/// PR 2.4-2, commit 1 (program §2 step 1): [ChatRows] over the functions and
/// the field the shell still holds. Every member forwards without `async`: no
/// extra turn of the event loop. The old code notifies by itself, so
/// [changed] is not raised here. Deleted in commit 3.
final class _ShellChatRows implements ChatRows {
  _ShellChatRows(this._shell);

  final MessagingProvider _shell;

  @override
  final ShellNotice changed = ShellNotice();

  @override
  Future<MessageModel?> held(WireKey wire, int conversationId) =>
      _shell._heldBoxTarget(wire, conversationId);

  @override
  void show(MessageModel updated) => _shell._showBoxRow(updated);

  @override
  Future<void> replace(MessageModel updated) => _shell._replaceBoxRow(updated);

  @override
  void reEnrichQuotes() => _shell._reEnrichAllReplyQuotes();

  @override
  Future<bool> takeAction(
    E2eEnvelopeFields parsed,
    String plaintext, {
    required int actor,
    required int peer,
    required int conversationId,
    required DateTime receivedAt,
  }) => _shell._takeBoxAction(
    parsed,
    plaintext,
    actor: actor,
    peer: peer,
    conversationId: conversationId,
    receivedAt: receivedAt,
  );

  @override
  Future<void> applyParked(MessageModel msg) =>
      _shell._applyParkedBoxActions(msg);

  @override
  bool takePin(int conversationId, BoxPin next, {MessageModel? shown}) =>
      _shell._takeBoxPin(conversationId, next, shown: shown);

  @override
  Future<void> deleteForEveryone(int conversationId, WireKey wire) =>
      _shell._applyBoxDelete(conversationId, wire);

  @override
  void deleteHere(int messageId, int conversationId) =>
      _shell._deleteMessageLocally(messageId, conversationId);

  @override
  void prefetch(MessageModel msg, DateTime receivedAt) =>
      _shell._prefetchBoxMedia(msg, receivedAt);

  @override
  void markRead(int conversationId) =>
      _shell._markConversationRead(conversationId);

  @override
  void reportShown() => _shell._reportShownBoxChatRead();

  @override
  void startCountdowns(int conversationId) =>
      _shell._startBoxCountdowns(conversationId);

  @override
  Future<void> mergeStored(int conversationId) =>
      _shell._mergeLocalBoxRows(conversationId);

  @override
  void reset(RowsReset kind) {
    switch (kind) {
      case RowsReset.freshConnect:
      case RowsReset.signOut:
        _shell._boxSeenMarked.clear();
    }
  }
}

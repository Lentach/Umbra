part of '../messaging_provider.dart';

/// PR 2.3-1, commit 1 (program §2 step 1): [StoredRecords] over the old
/// record code of this class (`_persistDecryptedContent`,
/// `_restoreFromPersistedPayload`, `_wireKey`, `_boxRowFrom`,
/// `_localBoxRows`). Every member is a plain call of the old code, never
/// `async` around it. Deleted in commit 3, when the code moves into the
/// module.
final class _StoredRecordsAdapter implements StoredRecords {
  _StoredRecordsAdapter(this._p);

  final MessagingProvider _p;

  @override
  Future<void> persist(
    MessageModel decrypted, {
    bool writtenHere = false,
    String? sealedFor,
  }) => _p._persistDecryptedContent(
    decrypted,
    writtenHere: writtenHere,
    sealedFor: sealedFor,
  );

  @override
  MessageModel restore(MessageModel msg, Map<String, dynamic> payload) =>
      _p._restoreFromPersistedPayload(msg, payload);

  @override
  WireKey? wireKeyOf(int senderId, String? wireId) =>
      _p._wireKey(senderId, wireId);

  @override
  MessageModel? rowOf(
    int id,
    int conversationId,
    Map<String, dynamic> record,
    ConversationModel? conversation,
  ) => _p._boxRowFrom(id, conversationId, record, conversation);

  @override
  Future<List<MessageModel>> rowsOf(int conversationId) =>
      _p._localBoxRows(conversationId);
}

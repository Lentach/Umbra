part of '../messaging_provider.dart';

/// What the chat list takes from this device's own store at the first E2E
/// ready: each chat's last box message and its unread ones. The stored rows of
/// the chat on screen are [ChatRows.mergeStored]'s.
extension MessagingBoxLocalRows on MessagingProvider {
  /// Hands the chat list what no `conversationsList` can name (decision
  /// 14): each chat's newest box message this device stores, and the
  /// peer's box messages this device has not shown yet (decision 73).
  /// Without the first, a chat moved onto the box shows its last SERVER row
  /// after a launch, and sorts by it, and a chat made over the box shows
  /// none; without the second, an unopened box message loses its badge at
  /// every restart. Never a message deleted for everyone here (its
  /// tombstone, should its record outlive the delete) or on this device,
  /// nor an expired one. The list keeps whichever last message is newer
  /// ([ConversationsProvider.applyNewerLastMessages]); unread is a peer
  /// row sent after its chat's seen mark ([EncryptionService.boxSeenMarks]).
  ///
  /// Run at E2E ready, but reads the records ONCE per session (the first
  /// E2E ready after a launch or a sign-in,
  /// [ConversationsProvider.claimStoredBoxPass]): a reconnect keeps the
  /// list's state, which live messages maintain, and on web every record
  /// read is an unseal.
  Future<void> applyStoredBoxLastMessages() async {
    final enc = _encryptionProvider;
    final user = _account.userId;
    final convs = _conversationsProvider;
    if (enc == null || user == null || convs == null) return;
    if (!convs.claimStoredBoxPass()) return;
    // First, even with nothing stored: this install's first pass fixes
    // what a chat never shown here counts from.
    final seen = await enc.boxSeenMarks();
    final records = await enc.allLocalMessageRecords();
    if (records.isEmpty) return;
    final tombstoned = await enc.boxTombstoneSnapshot();
    if (_account.disposed ||
        convs != _conversationsProvider ||
        user != _account.userId) {
      return;
    }
    final now = DateTime.now();
    final newest = <int, MessageModel>{};
    final unread = <int, Set<int>>{};
    for (final MapEntry(key: id, value: record) in records.entries) {
      // Only a box message: an old-path record a launch left on disk is
      // never shown (decision 99), only swept by the retention pass.
      if (!isLocalMessageId(id)) continue;
      final conversationId = record[PlaintextRecordCodec.conversationIdKey];
      if (conversationId is! int || _timeline.isDeleted(id)) continue;
      final row = _records.rowOf(
        id,
        conversationId,
        record,
        convs.getConversationById(conversationId),
      );
      if (row == null || isMessageExpired(row, now)) continue;
      final wire = _records.wireKeyOf(row.senderId, row.wireId);
      if (wire != null && tombstoned(wire)) continue;
      final held = newest[conversationId];
      if (held == null || row.createdAt.isAfter(held.createdAt)) {
        newest[conversationId] = row;
      }
      if (seen != null &&
          row.senderId != user &&
          row.createdAt.millisecondsSinceEpoch >
              (seen.chats[conversationId] ?? seen.base)) {
        (unread[conversationId] ??= {}).add(id);
      }
    }
    convs
      ..applyNewerLastMessages(newest)
      ..seedBoxUnread(unread);
  }
}

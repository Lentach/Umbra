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
  /// row sent after its chat's seen mark ([EncryptionService.boxSeenMarks]),
  /// and a frame that waits for a friend's new key and was not seen
  /// ([ConversationsProvider.seedHeldUnread]).
  ///
  /// Run at E2E ready, but reads the records ONCE per session (the first
  /// E2E ready after a launch or a sign-in,
  /// [ConversationsProvider.claimStoredBoxPass]): a reconnect keeps the
  /// list's state, which live messages maintain, and on web every record
  /// read is an unseal. [again]: a history file brought rows since. Read in
  /// before that first pass (a start without a network), it leaves them to it:
  /// the records open with this install's keys, so a pass now would find
  /// nothing, and be the only one of the session. A pass while messages with a
  /// timer wait ([MessageRows.timersWait]) comes before that first one and
  /// takes nothing from it.
  Future<void> applyStoredBoxLastMessages({bool again = false}) async {
    final enc = _encryptionProvider;
    final user = _account.userId;
    final convs = _conversationsProvider;
    if (enc == null || user == null || convs == null) return;
    final early = _signal.timersWait;
    if (!early &&
        (again ? !convs.storedBoxPassClaimed : !convs.claimStoredBoxPass())) {
      return;
    }
    await _records.reading((latest) async {
      // First, even with nothing stored: this install's first pass fixes
      // what a chat never shown here counts from.
      final seen = await enc.boxSeenMarks();
      final records = await enc.allLocalMessageRecords();
      final tombstoned = await enc.boxTombstoneSnapshot();
      if (_account.disposed ||
          convs != _conversationsProvider ||
          user != _account.userId) {
        return;
      }
      final (:rows, :waiting) = _chatRows.showable(
        records,
        DateTime.now(),
        tombstoned,
        latest,
      );
      // The held frames last, in the turn of the count: one read meanwhile is
      // no longer in the journal.
      convs
        ..applyNewerLastMessages(newestPerChat(rows))
        ..lastMessagesWait(waiting)
        ..seedUnread([
          for (final row in rows)
            if (seen != null &&
                row.senderId != user &&
                row.createdAt.millisecondsSinceEpoch >
                    (seen.chats[row.conversationId] ?? seen.base))
              row,
        ])
        ..seedHeldUnread();
      if (!early) convs.unreadIsCounted();
    });
  }
}

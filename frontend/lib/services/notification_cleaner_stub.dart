/// Off the web there is no card of a chat to close: a phone shows ONE card,
/// which names no chat and goes with the last unread message
/// (`BoxHiddenNotifier.closeCard`).
class NotificationCleaner {
  Future<void> closeNotificationForConversation(
    int conversationId, {
    required int newUnreadTotal,
  }) async {}

  Future<void> sweepNotificationsKeepUnread(
    Set<int> unreadConversationIds,
    int unreadTotal,
  ) async {}
}

NotificationCleaner createNotificationCleaner() => NotificationCleaner();

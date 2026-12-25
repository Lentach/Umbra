part of '../messaging_provider.dart';

// These extension methods live in MessagingProvider's own library and operate on
// its private state, so calling the ChangeNotifier's `notifyListeners()` here is
// legitimate; the analyzer's protected / visible-for-testing checks (which assume
// the call sits in a ChangeNotifier subclass body, not an extension) don't apply.
// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

/// The local removal of chats from this device ([ChatRows.deleteHere] removes
/// one message).
extension MessagingEvents on MessagingProvider {
  /// This device's copy of [conversationId] is gone: its stored plaintext,
  /// its rows and its last-message preview.
  void _clearChatLocally(int conversationId) {
    _chatRows.purge([conversationId]);
    // The permanent accepted-key-change lines are part of this chat.
    final conversation = _conversationsProvider?.getConversationById(
      conversationId,
    );
    if (conversation != null) {
      _encryptionProvider
          ?.forgetKeyChangeLog(
            peerId: _conversationsProvider?.getOtherUserId(conversation),
          )
          .ignore();
    }

    _timeline.removeWhere((m) => m.conversationId == conversationId);
    // An edit on its way would write its message back if no device took it.
    _pendingEdits.removeWhere((_, row) => row.conversationId == conversationId);
    // An open reply target of this chat quotes a row that is gone now.
    if (_replyingToMessage?.conversationId == conversationId) {
      _replyingToMessage = null;
    }
    _conversationsProvider
      ?..updateLastMessage(conversationId, null)
      ..dropStoredUnread(conversationId)
      ..dropTypedText(conversationId);

    notifyListeners();
    _timeline.dropCache(conversationId);
  }

  /// The chats [conversationIds] leave the list (deleted here, or the
  /// friendship ended on either side): destroy their local plaintext and drop
  /// their rows.
  ///
  /// Removing a contact must not leave their decrypted history in memory or
  /// on disk indefinitely. One of them that is open is closed with it: the
  /// wide layout takes its screen away without a word, and what comes in it
  /// next would be read, and a disappearing message destroyed, unseen.
  void onConversationsRemovedForUser(Iterable<int> conversationIds) {
    final targets = conversationIds.toSet();
    if (targets.isEmpty) return;
    _chatRows.purge(targets);
    if (targets.contains(_timeline.openConversationId)) {
      _timeline.reset(TimelineReset.chatClosed);
    }
    _timeline.removeWhere((m) => targets.contains(m.conversationId));
    // As in [_clearChatLocally].
    _pendingEdits.removeWhere(
      (_, row) => targets.contains(row.conversationId),
    );
    targets.forEach(_timeline.dropCache);
    notifyListeners();
  }
}

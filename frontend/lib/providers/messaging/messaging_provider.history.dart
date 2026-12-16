part of '../messaging_provider.dart';

// These extension methods live in MessagingProvider's own library and operate on
// its private state, so calling the ChangeNotifier's `notifyListeners()` here is
// legitimate; the analyzer's protected / visible-for-testing checks (which assume
// the call sits in a ChangeNotifier subclass body, not an extension) don't apply.
// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

/// The timeline ([Timeline]): the rows, the RAM cache, and what a chat shows
/// when it opens. Every message a chat holds is a box message (or an optimistic row
/// of this session): its words are read from this device's records, never
/// fetched (decision 99).
extension MessagingHistory on MessagingProvider {
  /// Whether a warm message cache exists for [conversationId].
  bool hasCachedMessages(int conversationId) =>
      _timeline.hasCache(conversationId);

  /// Read-only snapshot of the RAM cache for [conversationId] (empty when
  /// cold). Unlike [loadCachedMessages] this NEVER touches the open rows, so
  /// passive consumers (user-card shared media) can't disturb the active chat.
  List<MessageModel> cachedMessagesFor(int conversationId) =>
      _timeline.cached(conversationId);

  /// Immediately shows the RAM cache of [conversationId], if any, and calls notifyListeners().
  /// Returns true if cache was used — caller can then skip expensive initial scroll setup.
  /// Always follow this with getMessages() to pick up what the records hold.
  bool loadCachedMessages(int conversationId) {
    if (!_timeline.showCached(conversationId, DateTime.now())) return false;
    notifyListeners();
    return true;
  }

  /// Snapshots the open rows of [conversationId] into its cache
  /// ([Timeline.cacheChat]).
  void _updateCache(int conversationId) =>
      _timeline.cacheChat(conversationId, DateTime.now());

  /// [_updateCache], only when the cache of [conversationId] is warm.
  void _updateCacheIfWarm(int conversationId) =>
      _timeline.refreshCacheIfWarm(conversationId, DateTime.now());

  /// Opens [conversationId]: the open rows keep this chat's rows alone, then
  /// the messages this device stores for it are read from their records
  /// ([_mergeLocalBoxRows]), with the sends that did not go out. Nothing is
  /// asked of the server: an old-path message is never shown (decision 99),
  /// whatever plaintext of it is still on disk.
  void getMessages(int conversationId) {
    _installChat(conversationId, _timeline.rows);
    final active = _effectiveActiveConversationId;
    if (active != null) markConversationRead(active);
    unawaited(_mergeLocalBoxRows(conversationId));
  }

  /// E2E is ready (every connect): the chat on screen reads its stored
  /// messages again. A launch with no network opens its chat while the
  /// record store has no signed-in user, which answers "none stored"
  /// ([EncryptionService.localMessageRecords]); the first connect's
  /// initialize sets the user, and without this only a resume read the chat
  /// again. The narrow merge ([_mergeLocalBoxRows], as a history import
  /// does): rows the chat holds stay, scroll and the open chat's state are
  /// not reset, and the read receipt, seen mark and countdowns go once as on
  /// entry. Nothing when no chat is open.
  Future<void> rereadOpenChat() async {
    final open = _effectiveActiveConversationId;
    if (open == null) return;
    await _mergeLocalBoxRows(open);
  }

  /// Makes [rows] — those of [conversationId] — the open chat's rows, oldest
  /// first, without the ones deleted here or expired. A reply or edit target
  /// picked in another chat is dropped: the composer is shared across chats
  /// on the desktop split view and must not show, quote or edit it here.
  void _installChat(int conversationId, Iterable<MessageModel> rows) {
    if (_replyingToMessage?.conversationId != conversationId) {
      _replyingToMessage = null;
    }
    if (_editingMessage?.conversationId != conversationId) {
      _editingMessage = null;
    }
    _timeline.openChat(conversationId, rows, DateTime.now());
    _reEnrichAllReplyQuotes();
    notifyListeners();
    _updateCache(conversationId);
  }

  /// Test-only: [rows] of [conversationId] stand as that chat opened, as the
  /// records read by [getMessages] would leave them.
  @visibleForTesting
  void seedMessagesForTest(int conversationId, List<MessageModel> rows) =>
      _installChat(conversationId, rows);

  void _addMessageToState(MessageModel msg) {
    final activeConversationId = _effectiveActiveConversationId;

    // Our own message shown by its send replaces the optimistic row of that
    // tempId (a sibling's sent copy never matches one); in the open chat it
    // is added or updated (the active id may lag the opened chat briefly).
    _timeline.putRow(
      msg,
      viewing: activeConversationId ?? _timeline.openConversationId,
      ownUserId: _account.userId,
    );

    _conversationsProvider?.updateLastMessage(msg.conversationId, msg);
    if (msg.senderId != _account.userId) {
      if (msg.conversationId != activeConversationId) {
        _conversationsProvider?.incrementUnreadCount(
          msg.conversationId,
          boxId: isLocalMessageId(msg.id) ? msg.id : null,
        );
      }
      if (msg.conversationId == activeConversationId) {
        markConversationRead(msg.conversationId);
      }
    }
    // Clear typing and recording indicators when message arrives
    if (_typingStatus[msg.conversationId] == true) {
      _typingTimers[msg.conversationId]?.cancel();
      _typingTimers.remove(msg.conversationId);
      _typingStatus[msg.conversationId] = false;
    }
    _partnerRecordingVoice.remove(msg.conversationId);
    _boxVoiceTimers.remove(msg.conversationId)?.cancel();
    notifyListeners();
  }
}

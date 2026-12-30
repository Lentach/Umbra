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
  /// ([ChatRows.mergeStored]), with the sends that did not go out. Nothing is
  /// asked of the server: an old-path message is never shown (decision 99),
  /// whatever plaintext of it is still on disk.
  void getMessages(int conversationId) {
    _installChat(conversationId, _timeline.rows);
    final active = _effectiveActiveConversationId;
    if (active != null) markConversationRead(active);
    unawaited(_chatRows.mergeStored(conversationId));
  }

  /// Whether what this device keeps for [conversationId] was read
  /// ([ChatRows.storedRead]).
  bool storedRead(int conversationId) =>
      _chatRows.storedRead(conversationId);

  /// Whether this device's records can be read now
  /// ([MessageRows.recordsOpen]).
  bool get recordsOpen => _signal.recordsOpen;

  /// Whether messages with a timer in [conversationId] wait for the encryption
  /// ([ChatRows.timersWaitIn]).
  bool timersWaitIn(int conversationId) =>
      _chatRows.timersWaitIn(conversationId);

  /// The records opened before any server answered (#456): the chat list and
  /// the chat on screen read them, all but what has a timer
  /// ([MessageRows.timersWait]). Nothing is sealed or sent for it. When E2E is
  /// ready later, both read them again, whole.
  void recordsOpenedEarly() {
    _signal.openedEarly = true;
    notifyListeners();
    unawaited(applyStoredBoxLastMessages());
    unawaited(rereadOpenChat());
  }

  /// The account goes, or the stores are taken away: what opened early is
  /// open no more.
  void recordsClosed() => _signal.openedEarly = false;

  /// E2E is ready (every connect): the chat on screen reads its stored
  /// messages again. A launch with no network opens its chat while the
  /// record store has no signed-in user, which answers "none stored"
  /// ([EncryptionService.localMessageRecords]); the first connect's
  /// initialize sets the user, and without this only a resume read the chat
  /// again. The narrow merge ([ChatRows.mergeStored], as a history import
  /// does): rows the chat holds stay, scroll and the open chat's state are
  /// not reset, and the read receipt, seen mark and countdowns go once as on
  /// entry. Nothing when no chat is open.
  Future<void> rereadOpenChat() async {
    final open = _effectiveActiveConversationId;
    if (open == null) return;
    await _chatRows.mergeStored(open);
  }

  /// Makes [rows] — those of [conversationId] — the open chat's rows, oldest
  /// first, without the ones deleted here or expired. A reply target picked in
  /// another chat is dropped: the composer is shared across chats on the
  /// desktop split view and must not show or quote it here.
  void _installChat(int conversationId, Iterable<MessageModel> rows) {
    if (_replyingToMessage?.conversationId != conversationId) {
      _replyingToMessage = null;
    }
    _timeline.openChat(conversationId, rows, DateTime.now());
    _chatRows.reEnrichQuotes();
    notifyListeners();
    _updateCache(conversationId);
  }

  /// Test-only: [rows] of [conversationId] stand as that chat opened, as the
  /// records read by [getMessages] would leave them.
  @visibleForTesting
  void seedMessagesForTest(int conversationId, List<MessageModel> rows) =>
      _installChat(conversationId, rows);
}

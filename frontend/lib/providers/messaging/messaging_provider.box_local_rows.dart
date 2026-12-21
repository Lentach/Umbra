part of '../messaging_provider.dart';

// Extension methods on MessagingProvider's own state: notifyListeners() is legitimate here.
// ignore_for_file: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member

/// A box chat's rows as this device's own store holds them, out of
/// [MessagingBox]: stored messages merged into the open chat, sends kept
/// until they go out, the chat list's last messages and the seen mark.
extension MessagingBoxLocalRows on MessagingProvider {
  /// Adds [conversationId]'s stored box messages to the open chat once its
  /// first history page has landed, with the ones that did not go out
  /// (decision 104). A separate step on purpose: the page's own merge stays
  /// the single synchronous install it is on a warm entry.
  Future<void> _mergeLocalBoxRows(int conversationId) async {
    final rows = await _records.rowsOf(conversationId);
    final unsent = await _outbox.unsentRows(conversationId);
    if ((rows.isEmpty && unsent.isEmpty) || _account.disposed) return;
    final viewing =
        _effectiveActiveConversationId ?? _timeline.openConversationId;
    if (viewing != conversationId) return;
    final held = {for (final m in _timeline.rows) m.id};
    final heldTempIds = {for (final m in _timeline.rows) ?m.tempId};
    final user = _account.userId;
    // The app died between storing a sent record and dropping its kept copy
    // (decision 104): the stored message wins, and the copy goes, or a retry
    // would store it twice here.
    final sentWires = {
      for (final row in rows)
        if (row.senderId == user) ?row.wireId,
    };
    final stillUnsent = _outbox.settleUnsent(
      unsent,
      sentWires: sentWires,
      heldTempIds: heldTempIds,
    );
    final now = DateTime.now();
    final live = [
      for (final row in rows)
        if (!_timeline.isDeleted(row.id) && !isMessageExpired(row, now)) row,
    ];
    // An attachment whose download never finished (the app closed first)
    // is fetched again (E17c); its copy's presence is checked, not read.
    final media = _boxLinks.media;
    if (user != null && media != null) {
      for (final row in live) {
        final id = boxMediaIdOf(row.mediaUrl);
        if (id == null) continue;
        unawaited(media.prefetchIfMissing(user, id, receivedAt: row.createdAt));
      }
    }
    final missing = [
      for (final row in live)
        if (!held.contains(row.id)) row,
      for (final row in stillUnsent)
        if (!heldTempIds.contains(row.tempId)) row,
    ];
    if (missing.isNotEmpty) {
      _timeline.merge(missing);
      _updateCacheIfWarm(conversationId);
      _reEnrichAllReplyQuotes();
      notifyListeners();
    }
    if (rows.isEmpty) return;
    // Shown now: what it holds of the peer's is read (slice (g), E61d), and
    // seen here across a restart (decision 73).
    _sendBoxReadReceipt(conversationId);
    _markBoxChatSeen(conversationId);
    // Shown now: a disappearing one not started yet starts (decision 41).
    _startBoxCountdowns(conversationId);
    // The chat's E2E pin names one of these (item 4, E19f).
    await _resolveBoxPin(conversationId);
  }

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

  /// [conversationId] is on screen with the app in the foreground: the send
  /// time of the newest peer box message it shows becomes this device's
  /// seen mark for it, so a restart counts only what was sent later
  /// (decision 73, E73a). Never `tick: read`: that is receipt state, set
  /// only once a peer took our `rcpt r` (E61d). Written when it moves on.
  void _markBoxChatSeen(int conversationId) {
    final own = _account.userId;
    if (own == null || _conversationsProvider?.isClientVisible == false) {
      return;
    }
    final viewing =
        _effectiveActiveConversationId ?? _timeline.openConversationId;
    if (conversationId != viewing) return;
    DateTime? upTo;
    for (final m in _timeline.rows) {
      if (m.conversationId != conversationId ||
          !isLocalMessageId(m.id) ||
          m.senderId == own) {
        continue;
      }
      if (upTo == null || m.createdAt.isAfter(upTo)) upTo = m.createdAt;
    }
    if (upTo == null) return;
    final ms = upTo.millisecondsSinceEpoch;
    if ((_boxSeenMarked[conversationId] ?? -1) >= ms) return;
    _boxSeenMarked[conversationId] = ms;
    unawaited(_encryptionProvider?.markBoxChatSeen(conversationId, upTo));
  }
}

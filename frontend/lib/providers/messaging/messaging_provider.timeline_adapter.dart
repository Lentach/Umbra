part of '../messaging_provider.dart';

/// PR 2.1-1 commit 1 (program §2, owner decision Q4): [Timeline] over the
/// provider's OLD fields, so the call sites switch first and the tests of
/// commit 2 run against the old state. Deleted in commit 3, when the fields
/// move into `OpenChatTimeline`.
final class _TimelineAdapter implements Timeline {
  _TimelineAdapter(this._p);

  final MessagingProvider _p;

  static int _byTimeThenId(MessageModel a, MessageModel b) {
    final byTime = a.createdAt.compareTo(b.createdAt);
    return byTime != 0 ? byTime : a.id.compareTo(b.id);
  }

  // ---------- TimelineRead ----------

  @override
  List<MessageModel> get rows => _p._messages;

  @override
  int get openConversationId => _p._openConversationId;

  @override
  MessageModel? rowById(int id) {
    for (final m in _p._messages) {
      if (m.id == id) return m;
    }
    return null;
  }

  @override
  MessageModel? rowWhere(bool Function(MessageModel) where) =>
      _p._messages.where(where).firstOrNull;

  @override
  bool hasCache(int conversationId) =>
      _p._conversationCache.containsKey(conversationId);

  @override
  List<MessageModel> cached(int conversationId) =>
      List.unmodifiable(_p._conversationCache[conversationId] ?? const []);

  @override
  bool cacheAny(int conversationId, bool Function(MessageModel) where) =>
      _p._conversationCache[conversationId]?.any(where) ?? false;

  @override
  bool isDeleted(int id) => _p._deletedMessageIds.contains(id);

  @override
  MessageModel? unsaved(int id) => _p._boxUnsaved[id];

  @override
  MessageModel? heldWhere(
    int conversationId,
    bool Function(MessageModel) where,
  ) {
    for (final rows in [
      _p._messages,
      _p._boxUnsaved.values,
      ?_p._conversationCache[conversationId],
    ]) {
      for (final m in rows) {
        if (where(m)) return m;
      }
    }
    return null;
  }

  // ---------- Rows ----------

  @override
  void openChat(
    int conversationId,
    Iterable<MessageModel> rows,
    DateTime now,
  ) {
    _p._openConversationId = conversationId;
    _p._messages = [
      for (final m in rows)
        if (m.conversationId == conversationId &&
            !_p._deletedMessageIds.contains(m.id) &&
            !isMessageExpired(m, now))
          m,
    ]..sort(_byTimeThenId);
  }

  @override
  bool showCached(int conversationId, DateTime now) {
    final cached = _p._conversationCache[conversationId];
    if (cached == null || cached.isEmpty) return false;
    _p._messages = List.from(cached.where((m) => !isMessageExpired(m, now)));
    return true;
  }

  @override
  void merge(Iterable<MessageModel> missing) {
    _p._messages = [..._p._messages, ...missing]..sort(_byTimeThenId);
  }

  @override
  void addRow(MessageModel row) => _p._messages.add(row);

  @override
  void putRow(
    MessageModel msg, {
    required int? viewing,
    required int? ownUserId,
  }) {
    if (msg.senderId == ownUserId && msg.tempId != null) {
      _p._messages.removeWhere((m) => m.tempId == msg.tempId);
    }
    if (msg.conversationId != viewing) return;
    final existingById = _p._messages.indexWhere(
      (m) => m.id == msg.id && msg.id > 0,
    );
    if (existingById != -1) {
      _p._messages[existingById] = msg;
    } else {
      _p._messages.add(msg);
    }
  }

  @override
  void replaceAt(int index, MessageModel row) => _p._messages[index] = row;

  @override
  bool replaceFirst(
    bool Function(MessageModel) where,
    MessageModel Function(MessageModel) update,
  ) {
    final i = _p._messages.indexWhere(where);
    if (i == -1) return false;
    _p._messages[i] = update(_p._messages[i]);
    return true;
  }

  @override
  void updateEach(MessageModel Function(MessageModel) update) {
    final rows = _p._messages;
    for (var i = 0; i < rows.length; i++) {
      final updated = update(rows[i]);
      if (updated != rows[i]) rows[i] = updated;
    }
  }

  @override
  bool removeRow(MessageModel row) => _p._messages.remove(row);

  @override
  int removeWhere(bool Function(MessageModel) where) {
    final before = _p._messages.length;
    _p._messages.removeWhere(where);
    return before - _p._messages.length;
  }

  @override
  void replaceEverywhere(MessageModel updated) {
    final i = _p._messages.indexWhere((m) => m.id == updated.id);
    if (i != -1) _p._messages[i] = updated;
    patchCached(updated.conversationId, updated.id, (_) => updated);
    if (_p._boxUnsaved.containsKey(updated.id)) {
      _p._boxUnsaved[updated.id] = updated;
    }
  }

  @override
  void promote(String tempId, MessageModel sent) {
    final shown = _p._messages.indexWhere((m) => m.tempId == tempId);
    if (shown != -1) _p._messages[shown] = sent;
    final cached = _p._conversationCache[sent.conversationId];
    if (cached != null) {
      final at = cached.indexWhere((m) => m.tempId == tempId);
      if (at != -1) cached[at] = sent;
    }
  }

  @override
  Map<int, MessageModel> patchWhere(
    int conversationId,
    bool Function(MessageModel) where,
    MessageModel Function(MessageModel) update,
  ) {
    final shown = <int, MessageModel>{};
    final rows = _p._messages;
    for (var i = 0; i < rows.length; i++) {
      final m = rows[i];
      if (m.conversationId != conversationId || !where(m)) continue;
      shown[m.id] = rows[i] = update(m);
    }
    final cached = _p._conversationCache[conversationId];
    if (cached != null) {
      for (var i = 0; i < cached.length; i++) {
        if (where(cached[i])) cached[i] = update(cached[i]);
      }
    }
    for (final MapEntry(key: id, value: m) in _p._boxUnsaved.entries.toList()) {
      if (m.conversationId == conversationId && where(m)) {
        _p._boxUnsaved[id] = update(m);
      }
    }
    return shown;
  }

  // ---------- Caches ----------

  @override
  void cacheChat(int conversationId, DateTime now) {
    final filtered = List<MessageModel>.from(
      _p._messages.where(
        (m) => m.conversationId == conversationId && !isMessageExpired(m, now),
      ),
    );
    if (filtered.isEmpty) {
      _p._conversationCache.remove(conversationId);
    } else {
      _p._conversationCache[conversationId] = filtered;
    }
  }

  @override
  void refreshCacheIfWarm(int conversationId, DateTime now) {
    if (_p._conversationCache.containsKey(conversationId)) {
      cacheChat(conversationId, now);
    }
  }

  @override
  void dropCache(int conversationId) =>
      _p._conversationCache.remove(conversationId);

  @override
  void patchCached(
    int conversationId,
    int messageId,
    MessageModel Function(MessageModel) patch,
  ) {
    final cache = _p._conversationCache[conversationId];
    if (cache == null) return;
    final idx = cache.indexWhere((m) => m.id == messageId);
    if (idx == -1) return;
    cache[idx] = patch(cache[idx]);
  }

  @override
  bool expire(DateTime now) {
    final hadExpiredInList = _p._messages.any((m) => isMessageExpired(m, now));
    var hadExpiredInCache = false;
    final caches = _p._conversationCache;
    for (final cid in caches.keys.toList()) {
      final list = caches[cid];
      if (list == null) continue;
      final before = list.length;
      list.removeWhere((m) => isMessageExpired(m, now));
      if (list.length != before) hadExpiredInCache = true;
      if (list.isEmpty) caches.remove(cid);
    }
    if (!hadExpiredInList && !hadExpiredInCache) return false;
    _p._messages.removeWhere((m) => isMessageExpired(m, now));
    return true;
  }

  @override
  void seedCache(int conversationId, List<MessageModel> rows) {
    _p._conversationCache[conversationId] = List.from(rows);
  }

  // ---------- Deleted and unsaved ----------

  @override
  void markDeleted(int id) => _p._deletedMessageIds.add(id);

  @override
  void holdUnsaved(MessageModel row) => _p._boxUnsaved[row.id] = row;

  @override
  void releaseUnsaved(int id) => _p._boxUnsaved.remove(id);

  @override
  void patchUnsaved(MessageModel row) {
    if (_p._boxUnsaved.containsKey(row.id)) _p._boxUnsaved[row.id] = row;
  }

  // ---------- Resets ----------

  @override
  void reset(TimelineReset scope) {
    switch (scope) {
      case TimelineReset.freshConnect:
        _p._messages = [];
        _p._deletedMessageIds.clear();
        _p._boxUnsaved.clear();
      case TimelineReset.signOut:
        _p._messages = [];
        _p._conversationCache.clear();
        _p._deletedMessageIds.clear();
        _p._boxUnsaved.clear();
      case TimelineReset.chatClosed:
        _p._messages = [];
        _p._openConversationId = -1;
      case TimelineReset.historyWiped:
        _p._messages = [];
        _p._conversationCache.clear();
    }
  }
}

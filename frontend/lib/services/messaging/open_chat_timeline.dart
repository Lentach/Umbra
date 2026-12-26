import '../../models/message_model.dart';
import '../../utils/message_expiry.dart';
import 'timeline.dart';

/// The timeline in RAM ([Timeline]): the rows of the chat on screen, the warm
/// per-chat caches, the ids deleted here and the rows whose record is not
/// proven stored yet. No dependency, no Flutter, no notification: the shell
/// notifies after a write, where it always did.
final class OpenChatTimeline implements Timeline {
  List<MessageModel> _rows = [];
  int _openConversationId = -1;
  bool _storedRead = false;

  /// Per chat; survives leaving a chat and a reconnect, not a sign-out.
  final Map<int, List<MessageModel>> _cache = {};
  final Set<int> _deleted = {};

  /// By local id: the only copy until the journal's next offer stores it.
  final Map<int, MessageModel> _unsaved = {};

  /// The last id [nextRowId] handed out, as a positive count. One counter
  /// for every row it mints: two would hand out the same negative id.
  int _rowIds = 0;

  static int _byTimeThenId(MessageModel a, MessageModel b) {
    final byTime = a.createdAt.compareTo(b.createdAt);
    return byTime != 0 ? byTime : a.id.compareTo(b.id);
  }

  // ---------- TimelineRead ----------

  @override
  List<MessageModel> get rows => _rows;

  @override
  int get openConversationId => _openConversationId;

  @override
  bool get storedRead => _storedRead;

  @override
  bool noteStoredRead(int conversationId) {
    if (_storedRead || conversationId != _openConversationId) return false;
    return _storedRead = true;
  }

  @override
  MessageModel? rowById(int id) {
    for (final m in _rows) {
      if (m.id == id) return m;
    }
    return null;
  }

  @override
  MessageModel? rowWhere(bool Function(MessageModel) where) =>
      _rows.where(where).firstOrNull;

  @override
  bool hasCache(int conversationId) => _cache.containsKey(conversationId);

  @override
  List<MessageModel> cached(int conversationId) =>
      List.unmodifiable(_cache[conversationId] ?? const []);

  @override
  bool cacheAny(int conversationId, bool Function(MessageModel) where) =>
      _cache[conversationId]?.any(where) ?? false;

  @override
  bool isDeleted(int id) => _deleted.contains(id);

  @override
  MessageModel? unsaved(int id) => _unsaved[id];

  @override
  MessageModel? heldWhere(
    int conversationId,
    bool Function(MessageModel) where,
  ) {
    for (final rows in [_rows, _unsaved.values, ?_cache[conversationId]]) {
      for (final m in rows) {
        if (where(m)) return m;
      }
    }
    return null;
  }

  // ---------- Rows ----------

  @override
  int nextRowId() => -++_rowIds;

  @override
  void openChat(
    int conversationId,
    Iterable<MessageModel> rows,
    DateTime now,
  ) {
    if (conversationId != _openConversationId) _storedRead = false;
    _openConversationId = conversationId;
    _rows = [
      for (final m in rows)
        if (m.conversationId == conversationId &&
            !_deleted.contains(m.id) &&
            !isMessageExpired(m, now))
          m,
    ]..sort(_byTimeThenId);
  }

  @override
  bool showCached(int conversationId, DateTime now) {
    final cached = _cache[conversationId];
    if (cached == null || cached.isEmpty) return false;
    _rows = List.from(cached.where((m) => !isMessageExpired(m, now)));
    return true;
  }

  @override
  void merge(Iterable<MessageModel> missing) {
    _rows = [..._rows, ...missing]..sort(_byTimeThenId);
  }

  @override
  void addRow(MessageModel row) => _rows.add(row);

  @override
  void putRow(
    MessageModel msg, {
    required int? viewing,
    required int? ownUserId,
  }) {
    if (msg.senderId == ownUserId && msg.tempId != null) {
      _rows.removeWhere((m) => m.tempId == msg.tempId);
    }
    if (msg.conversationId != viewing) return;
    final existingById = _rows.indexWhere((m) => m.id == msg.id && msg.id > 0);
    if (existingById != -1) {
      _rows[existingById] = msg;
    } else {
      _rows.add(msg);
    }
  }

  @override
  void replaceAt(int index, MessageModel row) => _rows[index] = row;

  @override
  bool replaceFirst(
    bool Function(MessageModel) where,
    MessageModel Function(MessageModel) update,
  ) {
    final i = _rows.indexWhere(where);
    if (i == -1) return false;
    _rows[i] = update(_rows[i]);
    return true;
  }

  @override
  void updateEach(MessageModel Function(MessageModel) update) {
    for (var i = 0; i < _rows.length; i++) {
      final updated = update(_rows[i]);
      if (updated != _rows[i]) _rows[i] = updated;
    }
  }

  @override
  bool removeRow(MessageModel row) => _rows.remove(row);

  @override
  int removeWhere(bool Function(MessageModel) where) {
    final before = _rows.length;
    _rows.removeWhere(where);
    return before - _rows.length;
  }

  @override
  void replaceEverywhere(MessageModel updated) {
    final i = _rows.indexWhere((m) => m.id == updated.id);
    if (i != -1) _rows[i] = updated;
    _patchCached(updated.conversationId, updated.id, (_) => updated);
    if (_unsaved.containsKey(updated.id)) {
      _unsaved[updated.id] = updated;
    }
  }

  @override
  void promote(String tempId, MessageModel sent) {
    final shown = _rows.indexWhere((m) => m.tempId == tempId);
    if (shown != -1) _rows[shown] = sent;
    final cached = _cache[sent.conversationId];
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
    for (var i = 0; i < _rows.length; i++) {
      final m = _rows[i];
      if (m.conversationId != conversationId || !where(m)) continue;
      shown[m.id] = _rows[i] = update(m);
    }
    final cached = _cache[conversationId];
    if (cached != null) {
      for (var i = 0; i < cached.length; i++) {
        if (where(cached[i])) cached[i] = update(cached[i]);
      }
    }
    for (final MapEntry(key: id, value: m) in _unsaved.entries.toList()) {
      if (m.conversationId == conversationId && where(m)) {
        _unsaved[id] = update(m);
      }
    }
    return shown;
  }

  // ---------- Caches ----------

  @override
  void cacheChat(int conversationId, DateTime now) {
    final filtered = List<MessageModel>.from(
      _rows.where(
        (m) => m.conversationId == conversationId && !isMessageExpired(m, now),
      ),
    );
    if (filtered.isEmpty) {
      _cache.remove(conversationId);
    } else {
      _cache[conversationId] = filtered;
    }
  }

  @override
  void refreshCacheIfWarm(int conversationId, DateTime now) {
    if (_cache.containsKey(conversationId)) cacheChat(conversationId, now);
  }

  @override
  void dropCache(int conversationId) => _cache.remove(conversationId);

  void _patchCached(
    int conversationId,
    int messageId,
    MessageModel Function(MessageModel) patch,
  ) {
    final cache = _cache[conversationId];
    if (cache == null) return;
    final idx = cache.indexWhere((m) => m.id == messageId);
    if (idx == -1) return;
    cache[idx] = patch(cache[idx]);
  }

  @override
  bool expire(DateTime now) {
    final hadExpiredInList = _rows.any((m) => isMessageExpired(m, now));
    var hadExpiredInCache = false;
    for (final cid in _cache.keys.toList()) {
      final list = _cache[cid];
      if (list == null) continue;
      final before = list.length;
      list.removeWhere((m) => isMessageExpired(m, now));
      if (list.length != before) hadExpiredInCache = true;
      if (list.isEmpty) _cache.remove(cid);
    }
    if (!hadExpiredInList && !hadExpiredInCache) return false;
    _rows.removeWhere((m) => isMessageExpired(m, now));
    return true;
  }

  /// Test-only (`MessagingProvider.seedCacheForTest`): the warm cache of
  /// [conversationId] is a copy of [rows].
  void seedCache(int conversationId, List<MessageModel> rows) {
    _cache[conversationId] = List.from(rows);
  }

  // ---------- Deleted and unsaved ----------

  @override
  void markDeleted(int id) => _deleted.add(id);

  @override
  void holdUnsaved(MessageModel row) => _unsaved[row.id] = row;

  @override
  void releaseUnsaved(int id) => _unsaved.remove(id);

  @override
  void patchUnsaved(MessageModel row) {
    if (_unsaved.containsKey(row.id)) _unsaved[row.id] = row;
  }

  // ---------- Resets ----------

  @override
  void reset(TimelineReset scope) {
    switch (scope) {
      case TimelineReset.freshConnect:
        _rows = [];
        _deleted.clear();
        _storedRead = false;
        _unsaved.clear();
      case TimelineReset.signOut:
        _rows = [];
        _cache.clear();
        _storedRead = false;
        _deleted.clear();
        _unsaved.clear();
      case TimelineReset.chatClosed:
        _rows = [];
        _openConversationId = -1;
        _storedRead = false;
      case TimelineReset.historyWiped:
        _rows = [];
        _cache.clear();
    }
  }
}

import '../../models/message_model.dart';
import '../../utils/message_expiry.dart';
import '../../utils/message_ids.dart';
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

  /// The one order of a chat: what went or came, by time (a red row by the
  /// moment it turned red); below it our own still on their way, in the order
  /// they will go.
  static int _byPlace(MessageModel a, MessageModel b) {
    final onItsWay = a.isOnItsWay;
    if (onItsWay != b.isOnItsWay) return onItsWay ? 1 : -1;
    final byTime = a.place.compareTo(b.place);
    if (byTime != 0) return byTime;
    return onItsWay
        ? compareTempIds(a.tempId!, b.tempId!)
        : a.id.compareTo(b.id);
  }

  /// The end of what went or came in [rows]: ours on their way stand below it.
  static int _endOfSettled(List<MessageModel> rows) {
    var i = rows.length;
    while (i > 0 && rows[i - 1].isOnItsWay) {
      i--;
    }
    return i;
  }

  /// [row] joins [rows] while the chat is on screen. One that went or came goes
  /// to the end of those, whatever its clock says: a slow one would put an
  /// answer above the question. Ours on its way takes its place in the line.
  static void _join(List<MessageModel> rows, MessageModel row) {
    if (!row.isOnItsWay) {
      rows.insert(_endOfSettled(rows), row);
      return;
    }
    var i = rows.length;
    while (i > 0 && rows[i - 1].isOnItsWay && _byPlace(rows[i - 1], row) > 0) {
      i--;
    }
    rows.insert(i, row);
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
    ]..sort(_byPlace);
  }

  @override
  bool showCached(int conversationId, DateTime now) {
    final cached = _cache[conversationId];
    if (cached == null || cached.isEmpty) return false;
    _rows = List.from(cached.where((m) => !_isOver(conversationId, m, now)));
    return true;
  }

  /// Whether the warm cache of [conversationId] ends [m]. An unsent one stays on
  /// screen after its time, a resume included, and is not there when its chat is
  /// opened again.
  bool _isOver(int conversationId, MessageModel m, DateTime now) =>
      isMessageExpired(m, now) ||
      conversationId != _openConversationId && isUnsentOver(m, now);

  @override
  void merge(Iterable<MessageModel> missing) {
    _rows = [..._rows, ...missing]..sort(_byPlace);
  }

  @override
  void addRow(MessageModel row) => _join(_rows, row);

  @override
  void putRow(
    MessageModel msg, {
    required int? viewing,
    required int? ownUserId,
  }) {
    if (msg.senderId == ownUserId && msg.tempId != null) {
      _rows.removeWhere((m) => m.tempId == msg.tempId);
      if (msg.conversationId != viewing) {
        // The chat was left meanwhile: its cache still holds the unsent row.
        final cached = _cache[msg.conversationId];
        final at = cached?.indexWhere((m) => m.tempId == msg.tempId) ?? -1;
        if (at != -1) {
          cached!.removeAt(at);
          _join(cached, msg);
        }
      }
    }
    if (msg.conversationId != viewing) return;
    final existingById = _rows.indexWhere((m) => m.id == msg.id && msg.id > 0);
    if (existingById != -1) {
      _rows[existingById] = msg;
    } else {
      _join(_rows, msg);
    }
  }

  @override
  bool changeUnsent(
    String tempId,
    MessageModel Function(MessageModel) update,
  ) {
    var held = false;
    for (final rows in [_rows, ..._cache.values]) {
      final at = rows.indexWhere((m) => m.tempId == tempId && m.id < 0);
      if (at == -1) continue;
      held = true;
      final was = rows[at];
      final now = update(was);
      if (was.isOnItsWay == now.isOnItsWay && was.place == now.place) {
        rows[at] = now;
      } else {
        rows.removeAt(at);
        _join(rows, now);
      }
    }
    return held;
  }

  @override
  bool removeUnsent(String tempId) {
    var held = false;
    for (final rows in [_rows, ..._cache.values]) {
      final before = rows.length;
      rows.removeWhere((m) => m.tempId == tempId && m.id < 0);
      held |= rows.length != before;
    }
    return held;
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
    for (final rows in [_rows, ?_cache[sent.conversationId]]) {
      final at = rows.indexWhere((m) => m.tempId == tempId);
      if (at == -1) continue;
      rows.removeAt(at);
      // Read from the records already, while the unsent row still stood here.
      if (rows.any((m) => m.id == sent.id)) continue;
      // Its time tells its place among what the other one wrote. Ours stand as
      // the person saw them: none passes another by itself.
      final settled = _endOfSettled(rows);
      bool ours(int i) => rows[i].senderId == sent.senderId;
      var above = at < settled ? at : settled;
      var below = above;
      while (above > 0 && !ours(above - 1)) {
        above--;
      }
      while (below < settled && !ours(below)) {
        below++;
      }
      var to = below;
      while (to > above && _byPlace(rows[to - 1], sent) > 0) {
        to--;
      }
      rows.insert(to, sent);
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
      list.removeWhere((m) => _isOver(cid, m, now));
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
      case TimelineReset.historyWiped:
        _rows = [];
        _cache.clear();
    }
  }
}

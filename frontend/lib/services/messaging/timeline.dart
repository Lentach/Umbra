import '../../models/message_model.dart';

/// What a reset of the shell forgets of the timeline ([Timeline.reset]).
/// A same-account reconnect is none of these: it keeps all of it.
enum TimelineReset {
  /// A fresh connect or a switch of account: the rows, the ids deleted here
  /// and the unsaved rows go; the warm caches and the open chat stay.
  freshConnect,

  /// Sign-out, account deletion and a new device life (`clearAll`): the rows,
  /// the warm caches, the deleted ids and the unsaved rows go; the id of the
  /// open chat stays.
  signOut,

  /// The open chat was left (`clearMessages`): its rows go and no chat is open.
  chatClosed,

  /// Every stored message was destroyed here: the rows and the warm caches go.
  historyWiped,
}

/// What the timeline answers. Reads never change it.
abstract interface class TimelineRead {
  /// The rows of the open chat, oldest first: the LIVE list, which the UI hands
  /// to its list view. Written only through [Timeline].
  List<MessageModel> get rows;

  /// The chat last opened (-1 = none): where a message is shown while the
  /// conversation list names no active chat yet.
  int get openConversationId;

  /// Whether the open chat's stored rows were read since it was opened
  /// ([Timeline.noteStoredRead]). Until then a chat without a row is not known to be an
  /// empty one (#456). Opening another chat, leaving this one and every reset
  /// that drops the rows unread forgets it; opening the open chat again (a
  /// resume) keeps it.
  bool get storedRead;

  /// The first row of the open chat with [id].
  MessageModel? rowById(int id);

  /// The first row of the open chat that [where] names.
  MessageModel? rowWhere(bool Function(MessageModel) where);

  /// Whether a warm cache of [conversationId] exists.
  bool hasCache(int conversationId);

  /// The warm cache of [conversationId] as an unmodifiable copy (empty when
  /// cold).
  List<MessageModel> cached(int conversationId);

  /// Whether a row of the warm cache of [conversationId] is one [where] names.
  bool cacheAny(int conversationId, bool Function(MessageModel) where);

  /// Whether [id] was deleted on this device in this session.
  bool isDeleted(int id);

  /// The shown row of local id [id] whose record is not proven stored yet.
  MessageModel? unsaved(int id);

  /// The first row [where] names among the open rows, then the unsaved rows,
  /// then the warm cache of [conversationId].
  MessageModel? heldWhere(
    int conversationId,
    bool Function(MessageModel) where,
  );
}

/// The RAM rows of the chat on screen, the warm per-chat caches, the ids
/// deleted here and the rows not yet proven stored, with the one rule each
/// write follows. It never notifies and never awaits: the shell notifies
/// after a write, exactly where it did before.
abstract interface class Timeline implements TimelineRead {
  /// A new id for a row shown before it has a local id (an optimistic send,
  /// a kept send restored): negative, never the same twice in this timeline,
  /// whatever reset ran.
  int nextRowId();

  /// The stored rows of [conversationId] were read. True when that is news of
  /// the open chat.
  bool noteStoredRead(int conversationId);

  /// Opens [conversationId] with [rows]: a NEW list of those of that chat that
  /// are neither deleted here nor expired at [now], in the chat's order: what
  /// went or came by time, below it our own still on their way
  /// ([MessageModel.isOnItsWay]) in the order they will go.
  void openChat(
    int conversationId,
    Iterable<MessageModel> rows,
    DateTime now,
  );

  /// The rows become a NEW list of the warm cache of [conversationId] without
  /// what expired at [now], and in a chat that was not open without an unsent
  /// message whose own time is over (`isUnsentOver`). False, and nothing
  /// changes, when the cache is cold or empty.
  bool showCached(int conversationId, DateTime now);

  /// The rows become a NEW list: the rows held and [missing], in the order of
  /// [openChat].
  void merge(Iterable<MessageModel> missing);

  /// [row] joins the rows (the same list): ours on its way in its place in the
  /// line, any other at the end of those that went or came.
  void addRow(MessageModel row);

  /// [msg] is shown: our own message with a `tempId` replaces the optimistic
  /// row of that `tempId`, in the warm cache too when its chat is not being
  /// [viewing]; in the chat being [viewing] it replaces the row of its id (a
  /// real id) or joins as [addRow] says.
  void putRow(
    MessageModel msg, {
    required int? viewing,
    required int? ownUserId,
  });

  /// The unsent row of [tempId] becomes `update(row)` wherever it is held, the
  /// open rows and every warm cache: its chat may have been left. One that
  /// starts or ends being on its way, or gets another place, moves there
  /// ([addRow]). False when it is held nowhere.
  bool changeUnsent(
    String tempId,
    MessageModel Function(MessageModel) update,
  );

  /// The unsent row of [tempId] leaves the open rows and every warm cache;
  /// false when it was held nowhere.
  bool removeUnsent(String tempId);

  /// The row at [index] becomes [row] (the same list).
  void replaceAt(int index, MessageModel row);

  /// The FIRST row [where] names becomes `update(row)`; false when none does.
  bool replaceFirst(
    bool Function(MessageModel) where,
    MessageModel Function(MessageModel) update,
  );

  /// Each row, in order, becomes `update(row)` where that differs. [update]
  /// may read [rows] as they stand.
  void updateEach(MessageModel Function(MessageModel) update);

  /// The first row equal to [row] leaves the rows; false when none is.
  bool removeRow(MessageModel row);

  /// Every row [where] names leaves the rows; returns how many left.
  int removeWhere(bool Function(MessageModel) where);

  /// [updated] takes the place of the row of its id wherever it is held: the
  /// open rows (the first), the warm cache of its chat (the first) and the
  /// unsaved rows (if held there).
  void replaceEverywhere(MessageModel updated);

  /// [sent] replaces the row of [tempId] in the open rows and in the warm cache
  /// of its chat (the first of each), standing where its time belongs, but never
  /// past another one of ours; once, where it stands already.
  void promote(String tempId, MessageModel sent);

  /// In [conversationId], every row [where] names becomes `update(row)`: open
  /// rows of that chat, its warm cache and its unsaved rows. Returns the open
  /// rows changed, by id.
  Map<int, MessageModel> patchWhere(
    int conversationId,
    bool Function(MessageModel) where,
    MessageModel Function(MessageModel) update,
  );

  /// The warm cache of [conversationId] becomes a copy of its open rows not
  /// expired at [now]; no such row removes the cache.
  void cacheChat(int conversationId, DateTime now);

  /// [cacheChat], only when the cache of [conversationId] is warm.
  void refreshCacheIfWarm(int conversationId, DateTime now);

  /// The warm cache of [conversationId] goes.
  void dropCache(int conversationId);

  /// What expired at [now] leaves the warm caches (an emptied cache goes) and
  /// the open rows, those not open what [showCached] would not show. False, and
  /// nothing changes, when nothing had expired.
  bool expire(DateTime now);

  /// [id] was deleted here: a later read of its record must not show it.
  void markDeleted(int id);

  /// [row] is shown and its record is not proven stored yet.
  void holdUnsaved(MessageModel row);

  /// The record of [id] is stored, or the message is gone.
  void releaseUnsaved(int id);

  /// [row] replaces the unsaved row of its id, if one is held.
  void patchUnsaved(MessageModel row);

  /// What [scope] forgets (see [TimelineReset]).
  void reset(TimelineReset scope);
}

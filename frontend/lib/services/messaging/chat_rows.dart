import 'dart:async';

import '../../models/message_labels.dart';
import '../../models/message_model.dart';
import '../../utils/e2e_envelope.dart';
import '../../utils/e2e_persistent_diag.dart';
import '../../utils/message_edit_eligibility.dart';
import '../../utils/message_expiry.dart';
import '../../utils/message_ids.dart';
import '../../utils/message_length.dart';
import '../box/box_media_url.dart';
import '../box/box_wire.dart';
import '../contacts/contact_record.dart' show BoxPin;
import '../encryption_service.dart' show WireKey;
import '../plaintext_record_codec.dart';
import 'account_scope.dart';
import 'box_link_slot.dart';
import 'chat_directory.dart';
import 'flow_log.dart';
import 'message_outbox.dart';
import 'read_chains.dart';
import 'shell_notice.dart';
import 'signal_port.dart';
import 'signal_sender.dart';
import 'stored_records.dart';
import 'timeline.dart';

/// What becomes of a held row, given the row as it is in the turn it is
/// written; null leaves it.
typedef RowUpdate = MessageModel? Function(MessageModel row);

int _deliveryStatusRank(MessageDeliveryStatus status) {
  switch (status) {
    case MessageDeliveryStatus.sending:
    case MessageDeliveryStatus.failed:
      return 0;
    case MessageDeliveryStatus.sent:
      return 1;
    case MessageDeliveryStatus.delivered:
      return 2;
    case MessageDeliveryStatus.read:
      return 3;
  }
}

/// Which reset of the shell reaches the chat rows ([ChatRows.reset]): each
/// forgets which seen marks this session wrote, and which chats still wait for
/// messages. A same-account reconnect, a disconnect and a dispose keep both.
enum RowsReset { freshConnect, signOut, historyWiped }

/// The box messages a chat holds on this device, as they are shown and
/// changed (release-4 design §3 "2.4-2"): a held message found by the name
/// every device shares for it, what a received action does to it (item 4,
/// decisions 45-46, E19a-E19k), its removal with every quote and pin of it,
/// the stored rows merged into the chat on screen, and what a chat being
/// SHOWN means for its messages: the countdown starts (decision 41), the
/// peer is told (E61d) and a restart does not count them as unread
/// (decision 73).
///
/// The one frame it sends is the read receipt. A person's own action goes
/// out through the shell's action wrappers, which settle their row here.
abstract interface class ChatRows {
  /// The shell must notify now: a row of a chat changed (plan §2 rule 4).
  ShellNotice get changed;

  /// The box message [wire] names in [conversationId]: the open chat's row,
  /// an unsaved one, a cached one, else rebuilt from its record. Only a LOCAL
  /// id counts (a server-id record of an older build is no target, decision
  /// 46), only in this chat (E19b), and never one deleted here.
  Future<MessageModel?> held(WireKey wire, int conversationId);

  /// Shows [found], a held box row, as [to] changes it, wherever it is
  /// displayed; RAM only. While the row is in RAM, [found] only says which one:
  /// the caller looked it up before an `await`, and a countdown, an edit or a
  /// tick can have changed it since (program §10 row 23). A row held in its
  /// record alone is changed as it was found.
  void show(MessageModel found, RowUpdate to);

  /// [show], then its record, the copy a restart reads (E19d). Neither, for a
  /// message deleted here meanwhile.
  Future<void> update(MessageModel found, RowUpdate to);

  /// The `rcpt` frame [plaintext] of the peer of [conversationId]. Always
  /// finished: a `rcpt d` is honoured whatever the switch says (the arrival
  /// tick is for everyone); with the switch off a `rcpt r` is ignored, and a
  /// malformed one is dropped whole.
  Future<bool> takeReceipt(
    int conversationId,
    String plaintext, {
    int? device,
  });

  /// Every reply of the open chat quotes its message as it is held now.
  void reEnrichQuotes();

  /// One received action (E19b). [actor] is the AUTHENTICATED sender (the
  /// peer whose session decrypted it, or our own account for a sibling's sent
  /// copy), [peer] the other party of [conversationId], the chat it arrived
  /// for; its target is resolved only there. Always finished: an action that
  /// is not the actor's to take is dropped, and a react, pin or edit whose
  /// target is not held YET is parked until it lands (E19k).
  Future<bool> takeAction(
    E2eEnvelopeFields parsed,
    String plaintext, {
    required int actor,
    required int peer,
    required int conversationId,
    required DateTime receivedAt,
  });

  /// Applies what was parked for [msg], a box message just PROVEN stored (a
  /// peer's or a sibling's sent copy), by the rules of live receipt, oldest
  /// first, then drops it (E19k).
  Future<void> applyParked(MessageModel msg);

  /// Sets [conversationId]'s E2E pin to [next] when it is newer than the one
  /// held (E19b, the rule in [BoxPin.supersedes]), showing [shown] for a pin.
  /// False when [next] lost, or while no chat list is wired.
  bool takePin(int conversationId, BoxPin next, {MessageModel? shown});

  /// Delete-for-everyone of [wire] in [conversationId] (E19c), on the
  /// sender's devices and every receiver alike: a tombstone first, so a copy
  /// arriving later is dropped; then the record, its box media copy and the
  /// row; every reply's quote words; and a pin naming it.
  Future<void> deleteForEveryone(int conversationId, WireKey wire);

  /// Message [messageId] of [conversationId] gone from this device alone:
  /// delete-for-me, or the local half of [deleteForEveryone].
  void deleteHere(int messageId, int conversationId);

  /// The chat list lost the last message of each of [chats] (deleted, or run
  /// out): the newest one left on this device takes its place, from the open
  /// chat's rows or else from the store, read once for all of them. A message
  /// that arrives meanwhile wins.
  void showLastLeft(Iterable<int> chats);

  /// The rows of [records], every chat's box records, that the chat list may
  /// show or count at [now], here and at a launch: not deleted here, nor for
  /// everyone ([tombstoned], should a record outlive that), nor run out. Each
  /// as it stands by now ([latest], of [StoredRecords.reading]). While messages
  /// with a timer wait ([MessageRows.timersWait]), none of a chat that has one,
  /// for its last words and its count would be wrong until they come: only when
  /// its newest one was sent, in `waiting`. Nothing at all while the records
  /// are being opened ([MessageRows.recordsOpening]).
  ({List<MessageModel> rows, Map<int, DateTime> waiting}) showable(
    Map<int, Map<String, dynamic>> records,
    DateTime now,
    bool Function(WireKey wire) tombstoned,
    MessageModel Function(MessageModel row) latest,
  );

  /// Destroys what this device holds of [chats] on disk: the sends kept for
  /// them, then every stored message, those this session never loaded included.
  ///
  /// The records come from a scan of the store, keyed on the `_cid` stamped
  /// into each, NOT from the open rows: up to 2000 persist across sessions, so
  /// purging only the loaded rows would strand the rest permanently — a cleared
  /// or unfriended message has no expiry, so no later sweep would find it
  /// either.
  ///
  /// [showLastLeft] does not read them before that is over. The one read of a
  /// launch does not ask (program §10 row 45).
  void purge(Iterable<int> chats);

  /// Queues [msg]'s box attachment for download, received at [receivedAt]
  /// (E17c); never awaited.
  void prefetch(MessageModel msg, DateTime receivedAt);

  /// [conversationId] was read: each received message with a timer starts its
  /// countdown, then the peer is told when the switch is on, then the seen
  /// mark moves. Only for the chat on screen, and nothing while the app is
  /// hidden, whatever chat is open: a hidden PWA with a mounted chat route
  /// used to mark every arriving message READ while the person was away (field
  /// bug, users A/B, Aug 2026). With no chat list wired it counts as
  /// visible.
  void markRead(int conversationId);

  /// The read report alone, for the chat on screen, if any: its device lists
  /// became ready this connect.
  void reportShown();

  /// The app is visible again: the chat on screen, if any, is read now
  /// ([markRead]), with all that came into it while nobody looked.
  void shownAgain();

  /// Starts the countdown of every received box message in [conversationId]
  /// that has a timer and has not started one (decision 41): the first time
  /// this device SHOWS it, the chat open and the app in the foreground.
  void startCountdowns(int conversationId);

  /// Adds [conversationId]'s stored box messages to the open chat once its
  /// first history page has landed, with the sends that did not go out
  /// (decision 104); one of those that is stored after all loses its kept
  /// copy, and an attachment that never arrived is asked for again (E17c).
  /// What the chat holds is shown then: the peer is told, the seen mark moves,
  /// the countdowns start and the chat's pin finds its message, in THIS order
  /// (not the one of [markRead]). Nothing when another chat is on screen, or
  /// the shell is gone, by the time the records are read.
  Future<void> mergeStored(int conversationId);

  /// Whether the messages this device keeps for [conversationId] were read
  /// ([mergeStored]) since it was opened; until then a chat without a row is
  /// not known to be an empty one (#456).
  bool storedRead(int conversationId);

  /// Whether the last [mergeStored] of [conversationId] left messages out that
  /// wait for the encryption, because they have a timer
  /// ([MessageRows.timersWait]).
  bool timersWaitIn(int conversationId);

  /// The shell's reset of [kind].
  void reset(RowsReset kind);
}

/// [reactions] with [reactor]'s one reaction set to [emoji], or taken off
/// every emoji when [emoji] is null: one reaction per user (E19e).
Map<String, List<int>> reactorSet(
  Map<String, List<int>> reactions,
  int reactor,
  String? emoji,
) {
  final next = <String, List<int>>{};
  for (final MapEntry(:key, :value) in reactions.entries) {
    final users = [
      for (final u in value)
        if (u != reactor) u,
    ];
    if (users.isNotEmpty) next[key] = users;
  }
  if (emoji != null) next[emoji] = [...?next[emoji], reactor];
  return next;
}

/// [row] after a tap [at] of [reactor], by their own clock: [on] puts [emoji]
/// on in place of any other, else it takes their reaction off. Null when that
/// changes nothing, or a newer tap of theirs is on it already: two devices of
/// one person send each by itself, and what waited for a connection comes late
/// (E19p).
///
/// A tap that takes off names what its device showed. The newest wish is "none"
/// whatever another device put on before it, so it counts for that one too; on
/// a row that knows no time yet it takes off only what it names.
MessageModel? reacted(
  MessageModel row,
  int reactor, {
  required String emoji,
  required bool on,
  required DateTime at,
}) {
  final last = row.reactionTimes[reactor];
  final time = at.millisecondsSinceEpoch;
  if (last != null && time < last) return null;
  final before = reactionOf(row.reactions, reactor);
  final off = before == emoji || (last != null && time > last);
  final after = on ? emoji : (off ? null : before);
  if (after == before && time == last) return null;
  return row.copyWith(
    reactions: reactorSet(row.reactions, reactor, after),
    reactionTimes: {...row.reactionTimes, reactor: time},
  );
}

/// The emoji [reactor] reacted with, if any.
String? reactionOf(Map<String, List<int>> reactions, int reactor) {
  for (final MapEntry(:key, :value) in reactions.entries) {
    if (value.contains(reactor)) return key;
  }
  return null;
}

/// The newest of [rows] in each chat, by the order a chat shows them in: the
/// time, then the id.
Map<int, MessageModel> newestPerChat(Iterable<MessageModel> rows) {
  final newest = <int, MessageModel>{};
  for (final row in rows) {
    final held = newest[row.conversationId];
    final later = held == null ? 1 : row.createdAt.compareTo(held.createdAt);
    if (later > 0 || (later == 0 && row.id > held!.id)) {
      newest[row.conversationId] = row;
    }
  }
  return newest;
}

/// Now, in whole ms: an action's `ts` and the state it leaves here must
/// agree with what every other device reads from the envelope, and a
/// countdown's stored start with its row's deadline.
DateTime wholeMsNow() => DateTime.fromMillisecondsSinceEpoch(
  DateTime.now().millisecondsSinceEpoch,
  isUtc: true,
);

/// Starts [purge] without awaiting it: these run from synchronous handlers, so
/// there is nobody to await them. A failure is noted, and goes no further.
/// Correctness does not depend on this completing: the durable purge backlog is
/// written before any store is touched, so whatever fails is retried on the
/// next `socketReady`.
void firePurge(Future<void> purge) {
  unawaited(
    // Never `catchError`: some purges answer a value behind this type, and its
    // handler would then have to answer one too, or throw (program §10 row 24).
    purge.then<void>(
      (_) {},
      onError: (Object error) {
        E2ePersistentDiag.record('PLAINTEXT_PURGE_THREW', {'error': '$error'});
      },
    ),
  );
}

/// A received react, pin or edit, as live receipt and the park both apply it
/// (E19b, E19k): the AUTHENTICATED `actor`, the clamped `at`, and per type
/// the reaction's `emoji` and `on`, a pin's `on`, an edit's `content`.
typedef _ActionTake = ({
  int actor,
  String type,
  DateTime at,
  String? emoji,
  bool? on,
  String content,
});

/// [take] as the park keeps it ([MessageRows.parkBoxAction]).
Map<String, Object?> _parkedJson(_ActionTake take) => {
  'a': take.actor,
  't': take.type,
  'ts': take.at.millisecondsSinceEpoch,
  'e': ?take.emoji,
  'on': ?take.on,
  if (take.type == E2eEnvelope.typeEdit) 'c': take.content,
};

/// A parked action read back; null for one that is not sound.
_ActionTake? _parkedFrom(Map<String, dynamic> json) {
  final actor = json['a'];
  final type = json['t'];
  final ts = json['ts'];
  final emoji = json['e'];
  final on = json['on'];
  final content = json['c'];
  if (actor is! int || type is! String || ts is! int) return null;
  final sound = switch (type) {
    E2eEnvelope.typeReact => emoji is String && on is bool,
    E2eEnvelope.typePin => on == true,
    E2eEnvelope.typeEdit => content is String,
    _ => false,
  };
  if (!sound) return null;
  return (
    actor: actor,
    type: type,
    at: DateTime.fromMillisecondsSinceEpoch(ts, isUtc: true),
    emoji: emoji is String ? emoji : null,
    on: on is bool ? on : null,
    content: content is String ? content : '',
  );
}

/// [ChatRows] over the open chat's rows and caches ([Timeline]), the
/// account's records ([StoredRecords], [MessageRows]) and the chat list
/// ([ChatDirectory]: the pin register, the last messages, which chat is on
/// screen). The sends a chat still waits for come from the outbox, and the
/// read receipt goes through the signal sender.
final class BoxChatRows implements ChatRows {
  BoxChatRows({
    required AccountView account,
    required MessageRows rows,
    required OwedReceiptStore owed,
    required BoxLinkSource box,
    required ChatDirectory chats,
    required Timeline timeline,
    required StoredRecords records,
    required SignalSender signals,
    required ReadChains chains,
    required MessageOutbox outbox,
    void Function(int conversationId, WireKey? wire)? onDeleted,
  }) : _onDeleted = onDeleted,
       _account = account,
       _rows = rows,
       _owed = owed,
       _box = box,
       _chats = chats,
       _timeline = timeline,
       _records = records,
       _signals = signals,
       _chains = chains,
       _outbox = outbox {
    _outbox.withdrawn = _unsentGone;
    _outbox.confirmedAgain = (conversationId, own, wireId, to, by) =>
        unawaited(
          _confirm(
            conversationId,
            own,
            wireId,
            to,
            kept: () => _keptSends(own, conversationId),
            by: by,
          ),
        );
  }

  final AccountView _account;
  final MessageRows _rows;
  final OwedReceiptStore _owed;
  final BoxLinkSource _box;
  final ChatDirectory _chats;
  final Timeline _timeline;
  final StoredRecords _records;
  final SignalSender _signals;
  final ReadChains _chains;
  final MessageOutbox _outbox;

  @override
  final ShellNotice changed = ShellNotice();

  /// A message is deleted here: what of ours still waits to go out on it goes
  /// too (`ActionSender.forget`).
  final void Function(int conversationId, WireKey? wire)? _onDeleted;

  /// Per chat, the seen mark this session last wrote (decision 73, E73a): a
  /// show that moves nothing writes nothing.
  final Map<int, int> _seenMarked = {};

  /// Per chat cleared this session, the end of its [purge].
  final Map<int, Future<void>> _cleared = {};

  /// The chats of [timersWaitIn], as long as anything waits: each with the time
  /// of the friend's first message among them that was never shown here (its
  /// countdown has not begun), null without one. Kept until the chat is read
  /// whole.
  final Map<int, DateTime?> _leftOut = {};

  /// The chat on screen: the one the chat list names, else the one last
  /// opened (the list may lag it briefly).
  int get _viewing =>
      _chats.activeConversationId ?? _timeline.openConversationId;

  // ---------- A held row ----------

  @override
  Future<MessageModel?> held(WireKey wire, int conversationId) async {
    bool names(MessageModel m) =>
        m.conversationId == conversationId &&
        m.senderId == wire.senderId &&
        m.wireId == wire.wireId &&
        isLocalMessageId(m.id) &&
        !_timeline.isDeleted(m.id);
    final shown = _timeline.heldWhere(conversationId, names);
    if (shown != null) return shown;
    if (!_rows.isWired) return null;
    return _records.reading((latest) async {
      final id = await _rows.wireHolder(wire);
      if (id == null) return null;
      final record = await _rows.getDecryptedContent(id);
      if (record == null ||
          record[PlaintextRecordCodec.conversationIdKey] != conversationId) {
        return null;
      }
      final row = _records.rowOf(
        id,
        conversationId,
        record,
        _chats.chat(conversationId),
      );
      // What the caller does next (an edit, a delete) cannot be undone, and
      // local ids restart per account. Over a sign-in between the two looks
      // this is another message's record; over one after the second, a row of
      // the account that left (program §10 row 27).
      if (row == null || _chains.stale || !names(row)) return null;
      return latest(row);
    });
  }

  /// Row [id] of [conversationId] as this device holds it in RAM at this
  /// moment.
  MessageModel? _inRam(int id, int conversationId) =>
      _timeline.heldWhere(conversationId, (m) => m.id == id);

  @override
  void show(MessageModel found, RowUpdate to) => _show(found, to);

  /// [show]; the row it left, null when [to] left it alone.
  MessageModel? _show(MessageModel found, RowUpdate to) {
    final updated = to(_inRam(found.id, found.conversationId) ?? found);
    if (updated == null) return null;
    _timeline.replaceEverywhere(updated);
    // An action kept from before finds a message that waits too: the words of
    // that one must not come up in a quote of it.
    if (!_waits(updated)) _rows.cacheDecryption(updated.id, updated);
    if (_chats.lastMessage(updated.conversationId)?.id == updated.id) {
      _chats.updateLastMessage(updated.conversationId, updated);
    }
    reEnrichQuotes();
    changed.raise();
    return updated;
  }

  @override
  Future<void> update(MessageModel found, RowUpdate to) async {
    // A3-SVC-C-2: [found] may come from a record read before an await, and
    // a removal of this message can land in that gap (its purge already took
    // its snapshot of pending saves). Saving now would rewrite the WHOLE
    // record of a deleted message, so the removal wins.
    if (_timeline.isDeleted(found.id)) return;
    final updated = _show(found, to);
    if (updated != null) await _records.persist(updated);
  }

  @override
  Future<bool> takeReceipt(
    int conversationId,
    String plaintext, {
    int? device,
  }) async {
    void dropped(String why) => e2eFlowLog('BOX_SIGNAL_DROPPED', {
      't': E2eEnvelope.typeReceipt,
      'why': why,
    });
    final receipt = E2eEnvelope.parseReceipt(plaintext);
    final own = _account.userId;
    if (receipt == null || own == null) {
      dropped('unreadable');
      return true;
    }
    if (receipt.kind == E2eReceiptKind.read && !_signals.receiptsAndTyping()) {
      dropped('switch_off');
      return true;
    }
    await _moveForward(conversationId, own, receipt, device);
    return true;
  }

  /// Moves each of OUR box messages [receipt] names in [conversationId]
  /// forward only — sent, delivered, read — kept in its record so a restart
  /// keeps it (E61f). One held only as a kept send that did not go out
  /// (decision 104) went out after all: it is promoted
  /// ([MessageOutbox.promoteConfirmed]). Anything else not held here is dropped,
  /// never parked.
  Future<void> _moveForward(
    int conversationId,
    int own,
    E2eReceipt receipt,
    int? device,
  ) async {
    final to = switch (receipt.kind) {
      E2eReceiptKind.delivered => MessageDeliveryStatus.delivered,
      E2eReceiptKind.read => MessageDeliveryStatus.read,
    };
    // Read once, and only when a wire id is not held here.
    late final kept = _keptSends(own, conversationId);
    for (final wireId in receipt.wireIds) {
      await _confirm(
        conversationId,
        own,
        wireId,
        to,
        kept: () => kept,
        by: {?device},
      );
    }
  }

  Future<Map<String, Map<String, dynamic>>> _keptSends(
    int own,
    int conversationId,
  ) async => await _rows.boxUnsent(own, conversationId) ?? const {};

  /// [_moveForward] for the one message [wireId].
  Future<void> _confirm(
    int conversationId,
    int own,
    String wireId,
    MessageDeliveryStatus to, {
    required Future<Map<String, Map<String, dynamic>>> Function() kept,
    required Set<int> by,
  }) async {
    // Its own answer first, also when its record is there already: the row that
    // is filed right now would be shown over this tick.
    if (_outbox.confirmedWhileRunning(
      conversationId,
      own,
      wireId,
      to,
      by: by,
    )) {
      return;
    }
    final target = await held((
      senderId: own,
      wireId: wireId,
    ), conversationId);
    if (target == null) {
      await _outbox.promoteConfirmed(
        conversationId,
        own,
        wireId,
        to,
        kept: await kept(),
        by: by,
      );
      return;
    }
    await update(
      target,
      (row) =>
          _deliveryStatusRank(row.deliveryStatus) >= _deliveryStatusRank(to)
          ? null
          : row.copyWith(deliveryStatus: to),
    );
  }

  @override
  void reEnrichQuotes() => _timeline.updateEach(
    (row) => _rows.withQuoteAsHeld(row, _timeline.rows),
  );

  // ---------- Received actions and their park ----------

  @override
  Future<bool> takeAction(
    E2eEnvelopeFields parsed,
    String plaintext, {
    required int actor,
    required int peer,
    required int conversationId,
    required DateTime receivedAt,
  }) async {
    final action = E2eEnvelope.parseAction(plaintext);
    if (action == null) {
      e2eFlowLog('BOX_ACTION_UNREADABLE', {'t': parsed.type});
      return true;
    }
    // Decision 13: the sender's clock, never past our receive time.
    final sentAt = parsed.sentAt;
    final at = sentAt == null || sentAt.isAfter(receivedAt)
        ? receivedAt
        : sentAt;
    final wire = (senderId: action.targetSender, wireId: action.targetWire);
    void dropped(String why) =>
        e2eFlowLog('BOX_ACTION_DROPPED', {'t': action.type, 'why': why});
    final type = action.type;
    if ((type == E2eEnvelope.typeDelete || type == E2eEnvelope.typeEdit) &&
        actor != wire.senderId) {
      dropped('not_sender');
      return true;
    }
    if (type == E2eEnvelope.typeDelete) {
      await deleteForEveryone(conversationId, wire);
      return true;
    }
    if (type == E2eEnvelope.typePin && action.on == false) {
      // An unpin applies whatever it names (E19f).
      if (!takePin(conversationId, BoxPin(at: at))) dropped('stale');
      return true;
    }
    final take = (
      actor: actor,
      type: type,
      at: at,
      emoji: action.emoji,
      on: action.on,
      content: neutralizeSentinelText(parsed.content),
    );
    final target = await held(wire, conversationId);
    if (target != null) {
      await _apply(take, target, wire);
      return true;
    }
    await _park(
      take,
      wire,
      conversationId: conversationId,
      peer: peer,
      receivedAt: receivedAt,
    );
    return true;
  }

  /// Applies a react, pin or edit [take] to [target], the held box message
  /// [wire] names, at receipt or from the park, by the same rules (E19b,
  /// E19c, E19e): an edit TEXT only, from its sender (checked before),
  /// within 15 min of the send, within decision 18, last writer wins on
  /// `ts`; one reaction per reactor; a pin into the register.
  Future<void> _apply(
    _ActionTake take,
    MessageModel target,
    WireKey wire,
  ) async {
    void dropped(String why) =>
        e2eFlowLog('BOX_ACTION_DROPPED', {'t': take.type, 'why': why});
    final at = take.at;
    switch (take.type) {
      case E2eEnvelope.typeEdit:
        final content = take.content;
        await update(target, (row) {
          final lastEdit = row.editedAt;
          if (row.messageType != MessageType.text) {
            dropped('not_text');
          } else if (content.trim().isEmpty ||
              !isMessageWithinByteLimit(content)) {
            dropped('content');
          } else if (!at.isBefore(row.createdAt.add(kMessageEditWindow))) {
            dropped('window');
          } else if (lastEdit != null && !at.isAfter(lastEdit)) {
            dropped('stale');
          } else {
            return row.copyWith(content: content, editedAt: at);
          }
          return null;
        });
      case E2eEnvelope.typeReact:
        await update(
          target,
          (row) => reacted(
            row,
            take.actor,
            emoji: take.emoji!,
            on: take.on!,
            at: at,
          ),
        );
      case E2eEnvelope.typePin:
        final applied = takePin(
          target.conversationId,
          BoxPin(at: at, senderId: wire.senderId, wireId: wire.wireId),
          shown: _waits(target) ? null : target,
        );
        if (!applied) dropped('stale');
    }
  }

  /// Parks [take] until its target [wire] is stored in [conversationId]
  /// (E19k), unless it can never land here: its sender is neither party of
  /// the chat, or [wire] is known already, yet not as a box message of this
  /// chat (a server row, decision 46, another chat's, one deleted here) or
  /// was deleted for everyone.
  Future<void> _park(
    _ActionTake take,
    WireKey wire, {
    required int conversationId,
    required int peer,
    required DateTime receivedAt,
  }) async {
    if (!_rows.isWired) return;
    bool names(MessageModel m) =>
        m.senderId == wire.senderId && m.wireId == wire.wireId;
    if ((wire.senderId != peer && wire.senderId != _account.userId) ||
        _timeline.rows.any(names) ||
        _timeline.cacheAny(conversationId, names) ||
        await _rows.wireHolder(wire) != null ||
        await _rows.boxTombstoned(wire) == true) {
      e2eFlowLog('BOX_ACTION_DROPPED', {'t': take.type, 'why': 'no_target'});
      return;
    }
    // Its words wait in the store of the account they were sent to, or nowhere.
    if (_chains.stale) return;
    await _rows.parkBoxAction(
      conversationId,
      wire,
      _parkedJson(take),
      receivedAt: receivedAt,
    );
    e2eFlowLog('BOX_ACTION_PARKED', {'t': take.type});
    // Stored while this was parked, after its own store read the park:
    // applied here instead (twice is harmless: each rule is idempotent).
    final target = await held(wire, conversationId);
    if (target != null) await _apply(take, target, wire);
  }

  @override
  Future<void> applyParked(MessageModel msg) async {
    final wire = _records.wireKeyOf(msg.senderId, msg.wireId);
    if (!_rows.isWired || wire == null || !isLocalMessageId(msg.id)) return;
    final conversationId = msg.conversationId;
    final parked = await _rows.parkedBoxActions(conversationId, wire);
    if (parked == null || parked.isEmpty) return;
    final takes = [for (final json in parked) ?_parkedFrom(json)]
      ..sort((a, b) => a.at.compareTo(b.at));
    for (final take in takes) {
      // Looked for anew: outside RAM only the record has what the one before
      // left.
      final target = await held(wire, conversationId);
      if (target == null) break;
      await _apply(take, target, wire);
    }
    await _rows.dropParkedBoxActions(conversationId, wire);
  }

  // ---------- The chat's pin ----------

  @override
  bool takePin(int conversationId, BoxPin next, {MessageModel? shown}) {
    if (!_chats.isWired || !next.supersedes(_chats.boxPinOf(conversationId))) {
      return false;
    }
    _chats.applyBoxPin(conversationId, next, shown: shown);
    return true;
  }

  /// Shows [conversationId]'s E2E pin once its chat opens: the pin is kept
  /// by `(s, w)` on the contact record, and the message it names is found
  /// here, on this device (E19f).
  Future<void> _resolvePin(int conversationId) async {
    final pin = _chats.boxPinOf(conversationId);
    final wire = pin?.wire;
    if (pin == null || wire == null) return;
    final shownId = _chats.chat(conversationId)?.pinnedMessageId;
    if (shownId != null && isLocalMessageId(shownId)) return;
    final target = await held(wire, conversationId);
    // Pinned anew or unpinned meanwhile: that one stands (E19b), and so does
    // what the chat of an account signed in since has.
    final current = _chats.boxPinOf(conversationId);
    final same = current?.at == pin.at && current?.wire == wire;
    if (target == null || !same || _waits(target)) return;
    _chats.applyBoxPin(conversationId, pin, shown: target);
  }

  // ---------- Deletes ----------

  @override
  Future<void> deleteForEveryone(int conversationId, WireKey wire) async {
    _onDeleted?.call(conversationId, wire);
    await _rows.addBoxTombstone(wire);
    // One of ours may still stand here unsent, or be on its way.
    await _outbox.withdrawWire(conversationId, wire);
    final target = await held(wire, conversationId);
    if (target != null) {
      _timeline.releaseUnsaved(target.id);
      // The local path of delete-for-me: purge (media copy included via
      // `onBoxMediaDestroyed`) and drop the row.
      deleteHere(target.id, conversationId);
    }
    await _clearQuotes(conversationId, wire);
    final pin = _chats.boxPinOf(conversationId);
    if (pin != null && pin.names(wire)) {
      // Unpinned AT the pin's own time: a copy of that pin arriving again
      // ties, and a tie keeps it unpinned.
      _chats.applyBoxPin(conversationId, BoxPin(at: pin.at));
    }
  }

  /// An unsent message of ours is gone: as with one that was sent
  /// ([deleteHere]), its words leave the replies to it, and the chat list.
  void _unsentGone(Withdrawn gone) {
    if (gone.wire case final wire?) {
      firePurge(_clearQuotes(gone.conversationId, wire));
    }
    if (_chats.lastMessage(gone.conversationId)?.tempId == gone.tempId) {
      showLastLeft([gone.conversationId]);
    }
  }

  /// Takes the words of the quote [wire] out of every reply to it in
  /// [conversationId], in RAM and in the records, so a snippet never
  /// outlives a message deleted for everyone (E19c, the item-3 residual).
  Future<void> _clearQuotes(int conversationId, WireKey wire) async {
    bool quotes(ReplyToPreview? r) =>
        r != null &&
        r.senderId == wire.senderId &&
        r.wireId == wire.wireId &&
        (r.id != 0 || r.content.isNotEmpty);
    MessageModel cleared(MessageModel m) =>
        m.copyWith(replyTo: m.replyTo!.withoutWords);

    _outbox.quoteGone(conversationId, wire);

    final shown = _timeline.patchWhere(
      conversationId,
      (m) => quotes(m.replyTo),
      cleared,
    );
    if (shown.isNotEmpty) changed.raise();
    await _records.reading((latest) async {
      final records = await _rows.localMessageRecords(conversationId);
      if (records == null) return;
      final conversation = _chats.chat(conversationId);
      for (final MapEntry(key: id, value: record) in records.entries) {
        final raw = record['replyTo'];
        if (raw is! Map<String, dynamic> ||
            !quotes(ReplyToPreview.fromJson(raw))) {
          continue;
        }
        // As in [update]: the snapshot above and every earlier persist are
        // awaits a removal or a change of this reply can land in (a purge
        // already took its own snapshot), and a write now would rewrite the
        // WHOLE record of a deleted message, or an older state of the row.
        // Asked here, with no await before the write.
        if (_timeline.isDeleted(id)) continue;
        final stored = _records.rowOf(id, conversationId, record, conversation);
        final row =
            _inRam(id, conversationId) ??
            (stored == null ? null : latest(stored));
        if (row == null || row.replyTo == null) continue;
        await _records.persist(
          quotes(row.replyTo) ? cleared(row) : row,
        );
      }
    });
  }

  /// The stored record is destroyed (the only copy of the message's words
  /// and, for a box message, its attachment's key) and the row leaves the
  /// chat, the cache and the chat list.
  @override
  void deleteHere(int messageId, int conversationId) {
    _timeline.markDeleted(messageId);

    // Replies quoting this message must not keep its words (F10): the same
    // local effect as delete-for-everyone, on this device only.
    final row = _timeline.rowById(messageId);
    final wire = row == null
        ? null
        : _records.wireKeyOf(row.senderId, row.wireId);
    if (wire != null) {
      _onDeleted?.call(conversationId, wire);
      firePurge(_clearQuotes(conversationId, wire));
    }

    // Fire-and-forget is safe only because purgeLocalPlaintext writes a
    // durable backlog entry first; an interrupted purge is retried on the next
    // `socketReady` instead of leaving plaintext nothing will ever look at
    // again.
    final purge = _rows.purgeLocalPlaintext([messageId]);
    if (purge != null) firePurge(purge);

    _timeline.removeWhere((m) => m.id == messageId);
    _chats.messageGone(messageId);

    if (_chats.lastMessage(conversationId)?.id == messageId) {
      showLastLeft([conversationId]);
    }

    changed.raise();
    // Reflect deletion in a warm cache; an emptied chat loses its entry
    // ([Timeline.cacheChat]).
    _timeline.refreshCacheIfWarm(conversationId, DateTime.now());
  }

  @override
  void showLastLeft(Iterable<int> chats) {
    final questions = <int, Object>{};
    late final open = newestPerChat(_timeline.rows);
    for (final chat in chats) {
      final left = open[chat];
      if (left != null) {
        _chats.updateLastMessage(chat, left);
      } else if (_chats.seekLastMessage(chat) case final question?) {
        // Not open: its rows are in the store alone (program §10 row 25).
        if (_cleared[chat] case final over?) {
          // Its records can be read until the purge is over.
          unawaited(over.then((_) => _answerFromStore({chat: question})));
        } else {
          questions[chat] = question;
        }
      }
    }
    if (questions.isNotEmpty) unawaited(_answerFromStore(questions));
  }

  Future<void> _answerFromStore(Map<int, Object> questions) =>
      _records.reading((latest) => _answerWith(questions, latest));

  Future<void> _answerWith(
    Map<int, Object> questions,
    MessageModel Function(MessageModel row) latest,
  ) async {
    final records = await _rows.allLocalMessageRecords();
    final tombstoned = await _rows.boxTombstoneSnapshot();
    // No store to ask: the rows stay where they are, without a line.
    if (records == null || tombstoned == null) return;
    // The rows of the other chats would be built for nothing.
    records.removeWhere(
      (_, r) =>
          !questions.containsKey(r[PlaintextRecordCodec.conversationIdKey]),
    );
    final left = newestPerChat(
      showable(records, DateTime.now(), tombstoned, latest).rows,
    );
    for (final MapEntry(key: chat, value: question) in questions.entries) {
      _chats.offerLastMessage(question, chat, left[chat]);
    }
  }

  @override
  ({List<MessageModel> rows, Map<int, DateTime> waiting}) showable(
    Map<int, Map<String, dynamic>> records,
    DateTime now,
    bool Function(WireKey wire) tombstoned,
    MessageModel Function(MessageModel row) latest,
  ) {
    if (_rows.recordsOpening) return (rows: const [], waiting: const {});
    bool lives(MessageModel row) {
      if (_timeline.isDeleted(row.id) || isMessageExpired(row, now)) {
        return false;
      }
      final wire = _records.wireKeyOf(row.senderId, row.wireId);
      return wire == null || !tombstoned(wire);
    }

    final rows = <MessageModel>[];
    for (final MapEntry(key: id, value: record) in records.entries) {
      final chat = record[PlaintextRecordCodec.conversationIdKey];
      if (chat is! int) continue;
      final stored = _records.rowOf(id, chat, record, _chats.chat(chat));
      if (stored == null) continue;
      final row = latest(stored);
      if (lives(row)) rows.add(row);
    }
    final waits = {
      for (final row in rows)
        if (_waits(row)) row.conversationId,
    };
    if (waits.isEmpty) return (rows: rows, waiting: const {});
    final newest = newestPerChat(rows);
    return (
      rows: rows..removeWhere((row) => waits.contains(row.conversationId)),
      waiting: {for (final chat in waits) chat: newest[chat]!.createdAt},
    );
  }

  /// Whether [row] is not to be shown yet ([MessageRows.timersWait]).
  bool _waits(MessageModel row) =>
      _rows.timersWait && messageExpiryDeadline(row) != null;

  @override
  void purge(Iterable<int> chats) {
    final targets = chats.toSet();
    if (targets.isEmpty) return;
    // The sends kept for these chats are part of them (decision 104): a chat
    // made again must not open on a message the person discarded. Not in
    // the crash-safe purge backlog below: a kill mid-drop can leave a copy.
    firePurge(_outbox.dropKeptOfChats(targets));
    for (final chat in targets) {
      _leftOut.remove(chat);
      // All that is kept of it goes: what it shows then is all there is.
      if (_rows.recordsOpen) _timeline.noteStoredRead(chat);
      _onDeleted?.call(chat, null);
    }
    // Safe to fire and forget: it writes a durable backlog entry before it
    // touches anything, so an interrupted purge is retried on the next launch.
    final removal = _rows.purgeConversations(targets);
    if (removal == null) return;
    firePurge(removal);
    // Its failure is [firePurge]'s to note: what it left behind a launch
    // finds too, until the backlog takes it.
    final over = removal.then<void>((_) {}, onError: (Object _) {});
    for (final chat in targets) {
      _cleared[chat] = over;
    }
  }

  @override
  void prefetch(MessageModel msg, DateTime receivedAt) {
    final id = boxMediaIdOf(msg.mediaUrl);
    final user = _account.userId;
    if (id == null || user == null) return;
    _box.media?.prefetch(user, id, receivedAt: receivedAt);
  }

  // ---------- A chat being shown ----------

  @override
  void markRead(int conversationId) {
    if (_chats.isClientVisible == false) return;
    startCountdowns(conversationId);
    _report(conversationId);
    _markSeen(conversationId);
  }

  @override
  void reportShown() => _report(_viewing);

  /// The active chat alone, not [_viewing]: the rows can still be those of a
  /// chat that left the screen another way (program §10 row 51), and reading
  /// it would destroy a disappearing message nobody saw.
  @override
  void shownAgain() {
    final open = _chats.activeConversationId;
    if (open != null) markRead(open);
  }

  /// This device shows [conversationId] and marks it read: one `rcpt r` to
  /// the peer naming its box messages shown here that this device has not
  /// reported read (E61d). Only for the chat on screen with the app in the
  /// foreground, the moments a box message's countdown starts (decision 41).
  /// A message is reported once a device took the receipt: its row is then
  /// `read`, kept in its record, so no later launch names it again; one no
  /// device took is named again the next time the chat is shown.
  ///
  /// With the switch OFF the shown messages are marked `read` here and
  /// nothing is sent: only a message read while the switch is on is ever
  /// reported (owner, Signal's rule), so turning it on later names none of
  /// them.
  void _report(int conversationId) {
    final own = _account.userId;
    if (own == null) return;
    final on = _signals.receiptsAndTyping();
    if (_chats.isClientVisible == false) return;
    if (conversationId != _viewing) return;
    final peer = _chats.peerOf(conversationId, own: own);
    if (peer == null) return;
    final wires = <String>[];
    for (final m in _timeline.rows) {
      final wire = m.wireId;
      if (wire == null ||
          m.conversationId != conversationId ||
          m.senderId != peer ||
          !isLocalMessageId(m.id) ||
          m.deliveryStatus == MessageDeliveryStatus.read) {
        continue;
      }
      // In flight or reported: a second show before it settles names it
      // no second time, and the drain's `rcpt d` leaves it out.
      if (!on || _signals.markReadReported(peer, wire)) {
        wires.add(wire);
      }
    }
    unawaited(
      on
          ? _sendReport(conversationId, peer, wires)
          : _rowsRead(conversationId, peer, wires),
    );
  }

  /// Sends [wires] as `rcpt r` to [peer]; each frame some device took marks
  /// its messages `read` in [conversationId] and in their records, and one
  /// no device took leaves them to the next show.
  Future<void> _sendReport(
    int conversationId,
    int peer,
    List<String> wires,
  ) async {
    for (final chunk in receiptChunks(wires)) {
      final taken = await _signals.send(
        peer,
        E2eEnvelope.buildReceipt(E2eReceiptKind.read, chunk),
        BoxSendMode.quiet,
      );
      if (!taken) {
        for (final wire in chunk) {
          _signals.unmarkReadReported(peer, wire);
        }
        continue;
      }
      // Read says it arrived: the confirmation owed for them is moot.
      final own = _account.userId;
      if (own != null && _owed.isWired) {
        await _owed.dropOwedDelivered(own, peer, chunk);
      }
      await _rowsRead(conversationId, peer, chunk);
    }
  }

  /// [peer]'s box messages [wires] in [conversationId] become `read`, in RAM
  /// and in their records, so no later show or launch names them again.
  Future<void> _rowsRead(
    int conversationId,
    int peer,
    List<String> wires,
  ) async {
    for (final wire in wires) {
      final found = await held((senderId: peer, wireId: wire), conversationId);
      if (found == null) continue;
      await update(
        found,
        (row) => row.deliveryStatus == MessageDeliveryStatus.read
            ? null
            : row.copyWith(deliveryStatus: MessageDeliveryStatus.read),
      );
    }
  }

  /// The row goes at now + its timer, and its record is re-stamped with that
  /// deadline and when it started, so a restart keeps counting.
  @override
  void startCountdowns(int conversationId) {
    if (_chats.isClientVisible == false) return;
    if (conversationId != _viewing) return;
    final own = _account.userId;
    final now = wholeMsNow();
    final lastId = _chats.lastMessage(conversationId)?.id;
    MessageModel? last;
    var started = false;
    for (var i = 0; i < _timeline.rows.length; i++) {
      final m = _timeline.rows[i];
      final ttl = m.disappearAfterSeconds;
      if (m.conversationId != conversationId ||
          !isLocalMessageId(m.id) ||
          m.senderId == own ||
          ttl == null ||
          m.expiresAt != null ||
          isMessageExpired(m, now)) {
        continue;
      }
      final shown = m.copyWith(expiresAt: now.add(Duration(seconds: ttl)));
      _timeline.replaceAt(i, shown);
      started = true;
      if (shown.id == lastId) last = shown;
      _rows.cacheDecryption(shown.id, shown);
      // An unsaved row's next store must not undo the start.
      _timeline.patchUnsaved(shown);
      unawaited(_records.persist(shown));
    }
    if (!started) return;
    // The chat list has a copy of its own, which must run out as well.
    if (last != null) _chats.updateLastMessage(conversationId, last);
    _timeline.refreshCacheIfWarm(conversationId, DateTime.now());
    changed.raise();
  }

  /// [conversationId] is on screen with the app in the foreground: the send
  /// time of the newest peer box message it shows becomes this device's
  /// seen mark for it, so a restart counts only what was sent later
  /// (decision 73, E73a). Never `tick: read`: that is receipt state, set
  /// only once a peer took our `rcpt r` (E61d). Written when it moves on.
  /// A frame held for this chat has no send time and carries a mark of its
  /// own ([ChatDirectory.markHeldSeen]). Not past the first message that waits
  /// to be shown ([_leftOut]): it would count as seen, and nobody saw it.
  void _markSeen(int conversationId) {
    final own = _account.userId;
    if (own == null || _chats.isClientVisible == false) return;
    if (conversationId != _viewing) return;
    _chats.markHeldSeen(conversationId);
    final end = _leftOut[conversationId];
    DateTime? upTo;
    for (final m in _timeline.rows) {
      if (m.conversationId != conversationId ||
          !isLocalMessageId(m.id) ||
          m.senderId == own) {
        continue;
      }
      if (end != null && !m.createdAt.isBefore(end)) continue;
      if (upTo == null || m.createdAt.isAfter(upTo)) upTo = m.createdAt;
    }
    if (upTo == null) return;
    final ms = upTo.millisecondsSinceEpoch;
    if ((_seenMarked[conversationId] ?? -1) >= ms) return;
    _seenMarked[conversationId] = ms;
    unawaited(_rows.markBoxChatSeen(conversationId, upTo));
  }

  // ---------- The stored rows of the chat on screen ----------

  @override
  bool storedRead(int conversationId) =>
      _timeline.openConversationId == conversationId && _timeline.storedRead;

  @override
  bool timersWaitIn(int conversationId) =>
      _rows.timersWait && _leftOut.containsKey(conversationId);

  /// [waiting] of [conversationId] is left out of the chat for now. Whether
  /// that is news; only an [open] read can say that nothing waits.
  bool _leaveOut(
    int conversationId,
    Iterable<MessageModel> waiting, {
    required bool open,
  }) {
    final before = _leftOut.containsKey(conversationId);
    if (waiting.isNotEmpty) {
      _leftOut[conversationId] = waiting
          .where((m) => m.senderId != _account.userId && m.expiresAt == null)
          .map((m) => m.createdAt)
          .fold(null, (first, at) => first?.isBefore(at) ?? false ? first : at);
    } else if (open) {
      _leftOut.remove(conversationId);
    }
    return before != _leftOut.containsKey(conversationId);
  }

  /// A separate step on purpose: the page's own merge stays the single
  /// synchronous install it is on a warm entry.
  @override
  Future<void> mergeStored(int conversationId) =>
      _records.reading((latest) => _mergeStored(conversationId, latest));

  Future<void> _mergeStored(
    int conversationId,
    MessageModel Function(MessageModel row) latest,
  ) async {
    final open = _rows.recordsOpen;
    final reader = _account.userId;
    // Once they are open the chat is read again.
    final rows = _rows.recordsOpening
        ? const <MessageModel>[]
        : await _records.rowsOf(conversationId);
    final unsent = await _outbox.unsentRows(conversationId);
    if (_account.disposed) return;
    final now = DateTime.now();
    final lives = [
      for (final row in rows.map(latest))
        if (!_timeline.isDeleted(row.id) && !isMessageExpired(row, now)) row,
    ];
    final live = [
      for (final row in lives)
        if (!_waits(row)) row,
    ];
    final waitMoved = _leaveOut(
      conversationId,
      lives.where(_waits),
      open: open,
    );
    // The records open with the encryption: a read begun before found none,
    // whatever they hold. One of the account signed in before says nothing,
    // nor does one that left messages out.
    final known =
        open && _account.userId == reader && live.length == lives.length;
    if (rows.isEmpty && unsent.isEmpty) {
      final read = known && _timeline.noteStoredRead(conversationId);
      if (read || waitMoved) changed.raise();
      return;
    }
    if (_viewing != conversationId) return;
    final heldIds = {for (final m in _timeline.rows) m.id};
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
    // An attachment whose download never finished (the app closed first)
    // is fetched again (E17c); its copy's presence is checked, not read.
    final media = _box.media;
    if (user != null && media != null) {
      for (final row in live) {
        final id = boxMediaIdOf(row.mediaUrl);
        if (id == null) continue;
        unawaited(media.prefetchIfMissing(user, id, receivedAt: row.createdAt));
      }
    }
    final missing = [
      for (final row in live)
        if (!heldIds.contains(row.id)) row,
      for (final row in stillUnsent)
        if (!heldTempIds.contains(row.tempId)) row,
    ];
    final read = known && _timeline.noteStoredRead(conversationId);
    if (missing.isNotEmpty) {
      _timeline
        ..merge(missing)
        ..refreshCacheIfWarm(conversationId, DateTime.now());
      reEnrichQuotes();
    }
    if (missing.isNotEmpty || read || waitMoved) changed.raise();
    if (rows.isEmpty) return;
    // Shown now: what it holds of the peer's is read (slice (g), E61d), and
    // seen here across a restart (decision 73).
    _report(conversationId);
    _markSeen(conversationId);
    // Shown now: a disappearing one not started yet starts (decision 41).
    startCountdowns(conversationId);
    // The chat's E2E pin names one of these (item 4, E19f).
    await _resolvePin(conversationId);
  }

  @override
  void reset(RowsReset kind) {
    _seenMarked.clear();
    _leftOut.clear();
    // The open chat holds nothing any more, and that is known.
    if (kind == RowsReset.historyWiped && _rows.recordsOpen) {
      _timeline.noteStoredRead(_timeline.openConversationId);
    }
  }
}

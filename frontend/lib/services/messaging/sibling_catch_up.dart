import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';

import '../../models/message_model.dart';
import '../../utils/e2e_envelope.dart';
import '../../utils/e2e_persistent_diag.dart';
import '../../utils/message_expiry.dart';
import '../../utils/message_ids.dart';
import '../box/box_catch_up.dart';
import '../box/box_media_frame.dart';
import '../box/box_outbox.dart';
import '../box/box_wire.dart';
import '../contacts/contact_record.dart';
import '../encryption/content_kv.dart';
import '../encryption_service.dart' show WireKey;
import '../plaintext_record_codec.dart';
import 'account_scope.dart';
import 'box_link_slot.dart';
import 'chat_directory.dart';
import 'chat_rows.dart';
import 'device_lists.dart';
import 'device_seals.dart';
import 'flow_log.dart';
import 'frame_sender.dart';
import 'read_chains.dart';
import 'sibling_alive.dart';
import 'signal_port.dart';
import 'stored_records.dart';
import 'timeline.dart';

/// Decision 102: catch-up sync between this account's own devices. No
/// queue is where history waits (the cap stays 128): a device that comes
/// back after an absence asks ONE live sibling, quietly through that
/// sibling's self-queue, for the box messages since it was last on the box;
/// the sibling answers with one encrypted box media blob of its records,
/// imported here deduped by `(sender, wire id)`.
abstract interface class SiblingCatchUp {
  /// This device's catch-up state (presence stamp, heartbeat, the blob's
  /// crypto); replaced in tests.
  BoxCatchUp get state;
  set state(BoxCatchUp state);

  /// One presence tick: while this device is on the box it stamps that it
  /// is ([BoxCatchUp.load]/[BoxCatchUp.save]), and the first tick after a
  /// gap longer than [kCatchUpAbsence] owes a catch-up from the last stamp
  /// ([catchUpSince]). An owed catch-up stays owed — persisted, so a
  /// restart keeps it — until one sibling's box took the request, or this
  /// device has no live sibling to ask. Run at box ready, at every list
  /// refresh and by the heartbeat; never more than one at a time, and at
  /// most one request per absence. A tick whose content store does not open
  /// or does not take the stamp ends there and asks nobody: a stamp that
  /// did not stick would have every later tick find the same absence and
  /// ask again.
  Future<void> tick();

  /// Sibling [device]'s `sync_req`, read from our self-queue (the reader
  /// checked the device live): answered off the reader's chain — reading
  /// every record and uploading the blob would stall every chat — once per
  /// sibling per [kCatchUpAbsence]. Always finished: the requester asks
  /// again after its next absence.
  bool takeRequest(int device, String plaintext);

  /// Sibling [device]'s `sync_resp`, read from our self-queue: the blob is
  /// downloaded, opened and imported ON the reader's chain (at most
  /// [kCatchUpMaxBytes]), so no box message stored meanwhile can race the
  /// wire-id dedup. Kept for the next offer only when it may still work
  /// (no answer from the box, the store could not say what it holds or
  /// hand out ids); a blob that is gone, damaged or not ours is finished.
  Future<bool> takeResponse(int device, String plaintext);

  /// Logout or teardown ([BoxCatchUp.reset]).
  void reset();
}

/// [SiblingCatchUp] through the siblings' self-queues ([BoxLinkSource]): the
/// own list ([DeviceLists]) and who was heard last ([SiblingAlive]) say whom
/// to ask, a [DeviceSeals] seals, the [FrameSender] knows who is paused, and
/// what is imported is stored and shown as a box message is ([StoredRecords],
/// [ChatRows], [ChatDirectory]). The stamp is a row of the content store
/// `stamps` opens. Building it starts nothing.
final class BoxSiblingCatchUp implements SiblingCatchUp {
  BoxSiblingCatchUp({
    required AccountView account,
    required SignalPort signal,
    required MessageRows rows,
    required BoxLinkSource box,
    required DeviceLists lists,
    required SiblingAlive alive,
    required FrameSender frames,
    required DeviceSeals seals,
    required ReadChains chains,
    required StoredRecords records,
    required ChatRows chatRows,
    required ChatDirectory chats,
    required TimelineRead timeline,
    required Future<ContentKv> Function() stamps,
  }) : _account = account,
       _signal = signal,
       _rows = rows,
       _box = box,
       _lists = lists,
       _alive = alive,
       _frames = frames,
       _seals = seals,
       _chains = chains,
       _records = records,
       _chatRows = chatRows,
       _chats = chats,
       _timeline = timeline,
       _stamps = stamps;

  final AccountView _account;
  final SignalPort _signal;
  final MessageRows _rows;
  final BoxLinkSource _box;
  final DeviceLists _lists;
  final SiblingAlive _alive;
  final FrameSender _frames;
  final DeviceSeals _seals;
  final ReadChains _chains;
  final StoredRecords _records;
  final ChatRows _chatRows;
  final ChatDirectory _chats;
  final TimelineRead _timeline;
  final Future<ContentKv> Function() _stamps;

  @override
  BoxCatchUp state = BoxCatchUp();

  @override
  void reset() => state.reset();

  @override
  Future<void> tick() async {
    final user = _account.userId;
    if (user == null || _account.disposed) return;
    if (!(_box.friends?.onBox ?? false)) return;
    final catchUp = state;
    if (!catchUp.claimTick()) return;
    try {
      catchUp.keepBeating(() => unawaited(tick()));
      final now = clock.now().toUtc();
      final mark = await catchUp.load(_stamps, user);
      final since = catchUpSince(lastOnline: mark.at, now: now);
      final owed = switch ((mark.owed, since)) {
        (final held?, final fresh?) => fresh.isBefore(held) ? fresh : held,
        (final held, final fresh) => held ?? fresh,
      };
      if (user != _account.userId) return;
      if (!await catchUp.save(_stamps, user, (at: now, owed: owed))) {
        e2eFlowLog('BOX_SYNC_STAMP_REFUSED', const {});
        return;
      }
      if (owed == null) return;
      if (await _askSiblingToCatchUp(user, catchUpFloor(owed, now)) &&
          user == _account.userId) {
        await catchUp.save(_stamps, user, (at: now, owed: null));
      }
    } on Object catch (e) {
      e2eFlowLog('BOX_SYNC_TICK_FAILED', {'error': e.runtimeType.toString()});
    } finally {
      catchUp.endTick();
    }
  }

  /// Sends one `sync_req {since}` to the first sibling in
  /// [catchUpResponders]' order whose box takes it: true when one did, or
  /// when there is no live sibling to ask (nothing will ever answer); false
  /// when it should be tried again (E2E or the own list not ready, no
  /// sibling with a self-queue address and a usable session yet, a send
  /// that failed, every sibling's queue full). A sibling whose queue is full
  /// has not read it for a while: the next one is asked, and a paused one
  /// (E93a) is not sealed to until it reads its queue again.
  Future<bool> _askSiblingToCatchUp(int user, DateTime since) async {
    final outbox = _box.outbox;
    if (outbox == null || !_signal.isE2EReady) return false;
    // This connect's own lookup, when the refresh runs one: never a second.
    try {
      await _lists.readyFor(user);
    } on Object {
      // Looked up below, or the ask waits for the next tick.
    }
    final mine = await _lists.ownLive();
    if (mine == null || _account.disposed) return false;
    final siblings = [
      for (final d in mine.live)
        if (d != mine.self) d,
    ];
    if (siblings.isEmpty) {
      e2eFlowLog('BOX_SYNC_NO_SIBLING', const {});
      return true;
    }
    final addresses = outbox.siblingAddresses();
    final order = catchUpResponders(
      siblings: siblings,
      addressed: addresses.keys.toSet(),
      lastHeard: _alive.lastHeard,
    );
    final json = jsonEncode(BoxCatchUpEnvelope.request(since));
    var anyFull = false;
    for (final device in order) {
      // A paused sibling (E93a) does not read its queue: asking it would
      // move its chain for an answer that is not coming.
      if (_frames.isPaused(user, device)) {
        anyFull = true;
        continue;
      }
      if (!await _frames.sessionUsable(user, device)) continue;
      final outcome = await _sendCatchUpFrame(device, addresses[device]!, json);
      _frames.noteAnswer(user, device, outcome);
      switch (outcome) {
        case BoxSendOutcome.taken:
          e2eFlowLog('BOX_SYNC_ASKED', {
            'device': device,
            'since': since.millisecondsSinceEpoch,
          });
          return true;
        case BoxSendOutcome.full:
          anyFull = true;
        case BoxSendOutcome.failed:
        case BoxSendOutcome.unknown:
          return false;
      }
    }
    // None asked (no address or session yet, every queue full or paused):
    // still owed. A paused sibling costs the next ticks nothing, and the
    // first tick after its pause ends asks it.
    e2eFlowLog('BOX_SYNC_NOT_ASKED', {
      'siblings': siblings.length,
      'asked': order.length,
      'full': anyFull,
    });
    return false;
  }

  /// [json] to own sibling [device] through its self-queue [to], quiet: it
  /// never wakes the sibling (decision 91).
  Future<BoxSendOutcome> _sendCatchUpFrame(
    int device,
    ContactOutbound to,
    String json,
  ) async {
    final outbox = _box.outbox;
    if (outbox == null) return BoxSendOutcome.failed;
    try {
      final frame = await _seals.own(device, json);
      if (frame == null) return BoxSendOutcome.failed;
      return await outbox.deliver(
        to,
        frame.encode(),
        mode: BoxSendMode.quiet,
      );
    } on Object catch (e) {
      e2eFlowLog('BOX_SYNC_SEND_FAILED', {
        'device': device,
        'error': e.runtimeType.toString(),
      });
      return BoxSendOutcome.failed;
    }
  }

  @override
  bool takeRequest(int device, String plaintext) {
    final since = BoxCatchUpEnvelope.parseRequest(plaintext);
    if (since == null) {
      e2eFlowLog('BOX_SIBLING_UNREADABLE', {
        'device': device,
        't': E2eEnvelope.typeSyncRequest,
      });
      return true;
    }
    final now = clock.now().toUtc();
    if (!state.mayAnswer(device, now)) {
      e2eFlowLog('BOX_SYNC_REQUEST_REPEATED', {'device': device});
      return true;
    }
    unawaited(_answerCatchUp(device, catchUpFloor(since, now)));
    return true;
  }

  /// Seals every box message record held here since [since] (both
  /// directions, every box chat; [catchUpRecords]) into one blob under a
  /// fresh AES-256-GCM key, uploads it framed on its rung against sibling
  /// [device]'s self-queue (whose budget pays; 14-d TTL, D8), and sends it
  /// the pointer, key and IV as a quiet `sync_resp`. Nothing to send sends
  /// nothing: the requester expects no answer. An answer that FAILED (no
  /// route or session, a refused or unknown upload, a pointer the box could
  /// not take, a throw) is un-recorded ([BoxCatchUp.forgetAnswer]), so the
  /// requester's repeat request is answered rather than dropped (BOX-15). A
  /// pointer the box answered queue-full is NOT un-recorded: a repeat would
  /// re-seal and re-upload a blob into a queue just reported full.
  Future<void> _answerCatchUp(int device, DateTime since) async {
    final outbox = _box.outbox;
    final user = _account.userId;
    final to = outbox?.siblingAddresses()[device];
    if (outbox == null || !_rows.isWired || user == null || to == null) {
      e2eFlowLog('BOX_SYNC_NO_ROUTE', {'device': device});
      state.forgetAnswer(device);
      return;
    }
    try {
      // No session, no answer (E38b: a box frame never builds one); checked
      // before the upload, which would otherwise be paid for nothing.
      if (!await _frames.sessionUsable(user, device)) {
        e2eFlowLog('BOX_SYNC_NO_SESSION', {'device': device});
        state.forgetAnswer(device);
        return;
      }
      final now = clock.now().toUtc();
      final records = catchUpRecords(
        userId: user,
        // Wired, as checked above: the port answers null only while not.
        records: (await _rows.allLocalMessageRecords())!,
        since: since,
        now: now,
        tombstoned: (await _rows.boxTombstoneSnapshot())!,
        usable: (id, record) => _catchUpRow(id, record, now) != null,
      );
      if (records.isEmpty || user != _account.userId) {
        e2eFlowLog('BOX_SYNC_NOTHING', {'device': device});
        return;
      }
      final sealed = await state.seal(
        encodeCatchUpPayload(user, records),
      );
      final Uint8List id;
      switch (await outbox.uploadMedia(
        to,
        frameMediaToRung(sealed.ciphertext),
      )) {
        case BoxOk(:final value):
          id = value.id;
        case BoxRefused(:final code):
          e2eFlowLog('BOX_SYNC_UPLOAD_REFUSED', {
            'device': device,
            'code': code.wire,
          });
          state.forgetAnswer(device);
          return;
        case BoxUnknown(:final reason):
          e2eFlowLog('BOX_SYNC_UPLOAD_UNKNOWN', {
            'device': device,
            'reason': reason.name,
          });
          state.forgetAnswer(device);
          return;
      }
      final json = jsonEncode(
        BoxCatchUpEnvelope.response(
          media: boxB64(id),
          key: sealed.keyBase64,
          iv: sealed.ivBase64,
          since: since,
          count: records.length,
        ),
      );
      final outcome = await _sendCatchUpFrame(device, to, json);
      _frames.noteAnswer(user, device, outcome);
      // `full` keeps the record: the queue would answer a repeat the same.
      if (!outcome.takenOrFull) state.forgetAnswer(device);
      e2eFlowLog('BOX_SYNC_ANSWERED', {
        'device': device,
        'count': records.length,
        'outcome': outcome.name,
      });
    } on Object catch (e) {
      E2ePersistentDiag.record('BOX_SYNC_ANSWER_FAILED', {
        'device': device,
        'error': e.runtimeType.toString(),
      });
      state.forgetAnswer(device);
    }
  }

  @override
  Future<bool> takeResponse(int device, String plaintext) async {
    final response = BoxCatchUpEnvelope.parseResponse(plaintext);
    final id = response == null
        ? null
        : boxB64Decode(response.media, kBoxMediaIdBytes);
    if (response == null || id == null) {
      e2eFlowLog('BOX_SIBLING_UNREADABLE', {
        'device': device,
        't': E2eEnvelope.typeSyncResponse,
      });
      return true;
    }
    final outbox = _box.outbox;
    final user = _account.userId;
    if (outbox == null || user == null) return false;
    if (state.imported(response.media)) {
      e2eFlowLog('BOX_SYNC_REPEATED', {'device': device});
      return true;
    }
    final Uint8List framed;
    switch (await outbox.downloadMedia(id)) {
      case BoxOk(:final value):
        framed = value;
      case BoxRefused(code: BoxCode.rateLimited) || BoxUnknown():
        return false;
      case BoxRefused(:final code):
        e2eFlowLog('BOX_SYNC_GONE', {'device': device, 'code': code.wire});
        return true;
    }
    final body = unframeMedia(framed);
    final List<BoxCatchUpRecord>? records;
    try {
      records = body == null
          ? null
          : decodeCatchUpPayload(
              user,
              await state.crypto.decrypt(
                Uint8List.fromList(body),
                response.key,
                response.iv,
              ),
            );
    } on Object {
      e2eFlowLog('BOX_SYNC_UNREADABLE', {'device': device});
      return true;
    }
    if (records == null) {
      e2eFlowLog('BOX_SYNC_UNREADABLE', {'device': device});
      return true;
    }
    final stored = await _importCatchUp(user, records);
    if (stored == null) return false;
    state.markImported(response.media);
    e2eFlowLog('BOX_SYNC_IMPORTED', {
      'device': device,
      'offered': records.length,
      'stored': stored,
    });
    return true;
  }

  /// [records] stored as this device's own box messages: each one this
  /// device does not hold by its wire id, has not deleted for everyone
  /// (E19g), and whose plaintext is usable and not expired, under a FRESH
  /// local id from the box's allocator (one block, E64f) — through the
  /// store path a box message takes (`StoredRecords.persist`, proven by
  /// read-back), then its attachment prefetch and parked actions (E19k).
  /// History, so nothing rings: no card, no sound, no delivered receipt;
  /// the chat list takes each chat's newest and the badge what this device
  /// has not seen (decision 73), and the chat on screen merges its rows.
  /// Null when it cannot tell what it holds or get ids: nothing written. Null
  /// too when its session ended meanwhile: the rest waits for the next offer.
  Future<int?> _importCatchUp(int user, List<BoxCatchUpRecord> records) async {
    if (!_rows.isWired || !_chats.isWired) return null;
    final now = clock.now().toUtc();
    final tombstoned = await _rows.boxTombstoneSnapshot();
    if (tombstoned == null) return null;
    final fresh = <BoxCatchUpRecord>[];
    final seen = <WireKey>{};
    for (final entry in records) {
      final wire = entry.wire;
      // Never rebuilt under the RESPONDER's id here: that id may name another
      // record on this device. Usability is judged under the fresh id below.
      if (!seen.add(wire) ||
          entry.record['senderId'] != wire.senderId ||
          tombstoned(wire) ||
          _catchUpDead(entry.record, now)) {
        continue;
      }
      // Id 0 names no record: any holder at all is one.
      final held = await _rows.wireHeldByOther(wire, 0);
      if (held == null) return null;
      if (!held) fresh.add(entry);
    }
    if (fresh.isEmpty) return 0;
    final first = await _chats.allocateLocalIds(fresh.length);
    if (first == null || user != _account.userId) {
      e2eFlowLog('BOX_SYNC_NO_IDS', {'count': fresh.length});
      return null;
    }
    final moved = {
      for (final (i, entry) in fresh.indexed) entry.id: first + i,
    };
    final stored = <MessageModel>[];
    for (final entry in fresh) {
      final id = moved[entry.id]!;
      final rebuilt = _catchUpRow(id, entry.record, now);
      if (rebuilt == null) continue;
      final row = rebuilt.copyWith(
        replyTo: await _catchUpQuote(rebuilt.replyTo, moved),
      );
      // The store may be another account's by now, and the ids are ours: a
      // record there under one of them would be lost (program §10 row 27).
      if (_chains.stale) return null;
      _rows.cacheDecryption(id, row);
      await _records.persist(row);
      if (await _rows.recordExists(id) != true) {
        E2ePersistentDiag.record('BOX_SYNC_STORE_UNPROVEN', {'msgId': id});
        continue;
      }
      stored.add(row);
      _chatRows.prefetch(row, now);
      try {
        await _chatRows.applyParked(row);
      } on Object catch (e) {
        e2eFlowLog('BOX_PARKED_APPLY_FAILED', {'error': e.runtimeType});
      }
    }
    if (_chains.stale) return null;
    if (stored.isNotEmpty && !_account.disposed && _chats.isWired) {
      await _showCatchUp(user, stored);
    }
    return stored.length;
  }

  /// [stored] shown quietly: each known chat's newest becomes its last
  /// message when newer, the peer's rows this device has not seen add to
  /// its badge (decision 73's rule), and the chat on screen merges its
  /// stored rows (countdowns, seen mark and read receipt as on entry).
  Future<void> _showCatchUp(int user, List<MessageModel> stored) async {
    final marks = await _rows.boxSeenMarks();
    final newest = <int, MessageModel>{};
    final unread = <MessageModel>[];
    for (final row in stored) {
      final chat = row.conversationId;
      if (_chats.chat(chat) == null) continue;
      final held = newest[chat];
      if (held == null || row.createdAt.isAfter(held.createdAt)) {
        newest[chat] = row;
      }
      if (marks != null &&
          row.senderId != user &&
          row.createdAt.millisecondsSinceEpoch >
              (marks.chats[chat] ?? marks.base)) {
        unread.add(row);
      }
    }
    _chats
      ..applyNewerLastMessages(newest)
      ..seedUnread(unread);
    final viewing = _chats.activeConversationId ?? _timeline.openConversationId;
    if (newest.containsKey(viewing)) await _chatRows.mergeStored(viewing);
  }

  /// An imported reply's quote, re-pointed at this device's copy: the
  /// quoted message imported with it, else the one held here by its wire
  /// id, else none (id 0, the snippet shows). A server id is the same
  /// everywhere and stays.
  Future<ReplyToPreview?> _catchUpQuote(
    ReplyToPreview? quote,
    Map<int, int> moved,
  ) async {
    if (quote == null || !isLocalMessageId(quote.id)) return quote;
    var id = moved[quote.id];
    final wireId = quote.wireId;
    final senderId = quote.senderId;
    if (id == null && wireId != null && senderId != null) {
      id = await _rows.wireHolder((
        senderId: senderId,
        wireId: wireId,
      ));
    }
    return ReplyToPreview(
      id: id ?? 0,
      content: quote.content,
      senderUsername: quote.senderUsername,
      messageType: quote.messageType,
      wireId: wireId,
      senderId: senderId,
      quotedDisappears: quote.quotedDisappears,
    );
  }

  /// A box message record as the row [id] it would show as, or null when
  /// it has no chat, no usable plaintext, or is expired at [now].
  MessageModel? _catchUpRow(
    int id,
    Map<String, dynamic> record,
    DateTime now,
  ) {
    final chat = record[PlaintextRecordCodec.conversationIdKey];
    if (chat is! int || _catchUpDead(record, now)) return null;
    final row = _records.rowOf(
      id,
      chat,
      record,
      _chats.chat(chat),
    );
    return row == null || isMessageExpired(row, now) ? null : row;
  }

  /// Whether [record]'s destruction stamp (its countdown's deadline,
  /// decision 41) has passed at [now]. One received by a version up to
  /// 0.2.159 and not opened has a stamp too: 1 day after its send.
  bool _catchUpDead(Map<String, dynamic> record, DateTime now) {
    final deadline = record[PlaintextRecordCodec.expiresAtKey];
    return deadline is int && deadline <= now.millisecondsSinceEpoch;
  }
}

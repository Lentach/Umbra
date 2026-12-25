import '../../models/message_labels.dart';
import '../../models/message_model.dart';
import '../../utils/e2e_envelope.dart';
import '../../utils/e2e_persistent_diag.dart';
import '../box/box_media_url.dart';
import '../encryption_service.dart' show BoxTombstone;
import '../link_preview_thumb.dart';
import '../plaintext_record_codec.dart';
import 'account_scope.dart';
import 'arrival_alerts.dart';
import 'chat_directory.dart';
import 'chat_rows.dart';
import 'device_lists.dart';
import 'flow_log.dart';
import 'message_type_wire.dart';
import 'read_chains.dart';
import 'shell_notice.dart';
import 'signal_port.dart';
import 'signal_sender.dart';
import 'stored_records.dart';
import 'timeline.dart';

/// What a box frame that was read becomes: the row its envelope makes, the
/// copy already held or destroyed here, the record proven on disk, the row
/// shown and what showing it starts.
final class ArrivedMessages {
  ArrivedMessages({
    required AccountView account,
    required MessageRows rows,
    required StoredRecords records,
    required ChatDirectory chats,
    required Timeline timeline,
    required ReadChains chains,
    required DeviceLists lists,
    required SignalSender signals,
    required ChatRows chatRows,
    required ArrivalAlerts alerts,
  }) : _account = account,
       _rows = rows,
       _records = records,
       _chats = chats,
       _timeline = timeline,
       _chains = chains,
       _lists = lists,
       _signals = signals,
       _chatRows = chatRows,
       _alerts = alerts;

  final AccountView _account;
  final MessageRows _rows;
  final StoredRecords _records;
  final ChatDirectory _chats;
  final Timeline _timeline;
  final ReadChains _chains;
  final DeviceLists _lists;
  final SignalSender _signals;
  final ChatRows _chatRows;
  final ArrivalAlerts _alerts;

  /// A row was shown: the shell notifies.
  final ShellNotice changed = ShellNotice();

  /// [msg] carrying the decrypted [parsed] box envelope. Also evaluates the
  /// sender's `senderListInfo` claim (§5.2 layer 2): every decrypt path that
  /// reads an envelope must, or a stale-list signal is silently lost.
  ///
  /// An attachment is named by `boxMedia` alone (item 3 / media wiring,
  /// E17a) — its `box:<id>`, only with its key and IV, never an envelope
  /// `mediaUrl`. Without a usable id a media type keeps no url: today's
  /// broken-media bubble, never a dropped message.
  MessageModel fromEnvelope(MessageModel msg, E2eEnvelopeFields parsed) {
    // A bare claim NEVER alarms and NEVER changes trust (I7) — it can only
    // make us answer.
    _lists.heardClaim(
      msg.senderId,
      parsed.senderListInfo,
      boxDevice: msg.originDeviceId ?? 1,
    );
    return msg.copyWith(
      content: neutralizeSentinelText(parsed.content),
      messageType: messageTypeOfWire(parsed.messageType),
      mediaUrl: _mediaUrlOf(parsed),
      mediaDuration: parsed.mediaDuration,
      mediaKey: parsed.mediaKey,
      mediaIv: parsed.mediaIv,
      mediaWidth: parsed.mediaWidth,
      mediaHeight: parsed.mediaHeight,
      mediaThumbHash: parsed.mediaThumbHash,
      linkPreviewUrl: parsed.linkPreviewUrl,
      linkPreviewTitle: parsed.linkPreviewTitle,
      // The sender's thumbnail (C1): peer data, so an invalid one drops
      // only the image. A legacy `imageUrl` is never read.
      linkPreviewImage: LinkPreviewThumb.validated(parsed.linkPreviewImage),
      // The sender's wire id (PR2.1). A row that already has one keeps
      // it: an edit re-decrypts through here with a peer-built envelope.
      wireId: msg.wireId ?? parsed.msgId,
    );
  }

  String? _mediaUrlOf(E2eEnvelopeFields parsed) {
    final id = parsed.boxMedia;
    if (id == null || parsed.mediaKey == null || parsed.mediaIv == null) {
      return null;
    }
    final type = messageTypeOfWire(parsed.messageType);
    if (type == null || type == MessageType.text || type == MessageType.ping) {
      return null;
    }
    return boxMediaUrl(id);
  }

  /// What only a box message carries (item 3), on [row]: its own timer and
  /// a reply's quote. Never read for a server row, whose timer and quote the
  /// server holds.
  ///
  /// Decision 41: our own copy — a sibling's sent copy — counts from the
  /// send, like the sender's; a received one only from the first time this
  /// device shows it ([ChatRows.startCountdowns]), with the 1-day unread cap
  /// until then.
  Future<MessageModel> withExtras(
    MessageModel row,
    E2eEnvelopeFields parsed,
  ) async {
    final ttl = parsed.ttl;
    final quote = parsed.replyQuote;
    return row.copyWith(
      disappearAfterSeconds: ttl,
      expiresAt: ttl != null && row.senderId == _account.userId
          ? row.createdAt.add(Duration(seconds: ttl))
          : null,
      replyTo: quote == null ? null : await _replyTo(quote, row.conversationId),
    );
  }

  /// A box reply's [quote] as the row's preview (E18a). When this device
  /// holds the quoted message from that sender under that wire id in this
  /// chat, the preview is OUR copy — its id, type and words (none for a
  /// message that disappears or is not a text) — and the peer's snippet is
  /// never read, so a forged one shows only for a message we never had;
  /// otherwise it points at no row (id 0), and the snippet shows.
  Future<ReplyToPreview> _replyTo(
    E2eReplyQuote quote,
    int conversationId,
  ) async {
    final conversation = _chats.all
        .where((c) => c.id == conversationId)
        .firstOrNull;
    final sender = [
      ?conversation?.userOne,
      ?conversation?.userTwo,
    ].where((u) => u.id == quote.senderId).firstOrNull;
    final held = await _heldQuote(quote, conversationId);
    if (held == null) {
      return ReplyToPreview(
        id: 0,
        content: quote.snippet,
        senderUsername: sender?.username ?? '',
        messageType: messageTypeOfWire(quote.type) ?? MessageType.text,
        wireId: quote.wireId,
        senderId: quote.senderId,
      );
    }
    final disappears =
        held.disappearAfterSeconds != null || held.expiresAt != null;
    return ReplyToPreview(
      id: held.id,
      content: disappears || held.messageType != MessageType.text
          ? ''
          : _rows.replyPreviewOf(held),
      senderUsername: sender?.username ?? '',
      messageType: held.messageType,
      wireId: quote.wireId,
      senderId: quote.senderId,
      quotedDisappears: disappears,
    );
  }

  /// The message [quote] names, held in [conversationId] — in the open
  /// chat, else rebuilt from its record: by sender AND wire id, since a
  /// wire id is unique per sender only. Null when there is no wire id, or
  /// no such message here.
  Future<MessageModel?> _heldQuote(
    E2eReplyQuote quote,
    int conversationId,
  ) async {
    final wireId = quote.wireId;
    if (wireId == null) return null;
    for (final m in _timeline.rows) {
      if (m.conversationId == conversationId &&
          m.senderId == quote.senderId &&
          m.wireId == wireId) {
        return m;
      }
    }
    final id = await _rows.wireHolder((
      senderId: quote.senderId,
      wireId: wireId,
    ));
    if (id == null) return null;
    final record = await _rows.getDecryptedContent(id);
    // Another chat's message is never this one's quote.
    if (record == null ||
        record[PlaintextRecordCodec.conversationIdKey] != conversationId) {
      return null;
    }
    final createdAtMs = record[PlaintextRecordCodec.createdAtKey];
    final ttl = record[PlaintextRecordCodec.disappearAfterKey];
    final expiresAtMs = record[PlaintextRecordCodec.expiresAtKey];
    return _records.restore(
      MessageModel(
        id: id,
        content: '',
        senderId: quote.senderId,
        senderUsername: '',
        conversationId: conversationId,
        createdAt: createdAtMs is int
            ? DateTime.fromMillisecondsSinceEpoch(createdAtMs, isUtc: true)
            : DateTime.now().toUtc(),
        disappearAfterSeconds: ttl is int ? ttl : null,
        expiresAt: expiresAtMs is int
            ? DateTime.fromMillisecondsSinceEpoch(expiresAtMs, isUtc: true)
            : null,
      ),
      record,
    );
  }

  /// Stores and shows [decrypted] unless it is a copy already held, deleted
  /// for everyone, or empty. [relay] runs once it is shown here for the
  /// first time — never for a duplicate — whether or not its store is
  /// proven yet (a re-store is never re-read): a friend's message goes on
  /// to the siblings it could not reach (decision 101 A).
  Future<bool> consume(
    MessageModel decrypted, {
    required DateTime receivedAt,
    void Function()? relay,
  }) async {
    final wire = _records.wireKeyOf(decrypted.senderId, decrypted.wireId);
    if (wire != null) {
      // Destroyed here before this copy came: deleted for everyone (item 4,
      // E19c/E19g), or by this device alone (deleted for me, a cleared chat,
      // its timer, retention). Either way the copy is dropped.
      final tombstone = await _rows.boxTombstoneOf(wire);
      final held = tombstone == null
          ? await _rows.wireHeldByOther(wire, decrypted.id)
          : null;
      // A confirmation owed below is owed by the account signed in now.
      if (_chains.stale) return false;
      if (tombstone != null) {
        e2eFlowLog('BOX_TOMBSTONED', {
          'msgId': decrypted.id,
          'local': tombstone == BoxTombstone.local,
        });
        // A copy this device destroyed DID arrive: its sender is still owed
        // the confirmation, or it would show "sent" for ever and be re-sent
        // at every new address. A message deleted for everyone owes nothing.
        if (tombstone == BoxTombstone.local) _signals.owe(decrypted);
        return true;
      }
      if (held == null) return false;
      if (held) {
        e2eFlowLog('BOX_DUPLICATE', {'msgId': decrypted.id});
        // The sender may never have got our first confirmation (lost or
        // refused): a peer's copy owes it again. A sibling's sent copy owes
        // nothing, nor does a message deleted for everyone (above).
        _signals.owe(decrypted);
        return true;
      }
    }
    if (decrypted.content.isEmpty &&
        decrypted.mediaUrl == null &&
        decrypted.messageType == MessageType.text) {
      return true;
    }
    final stored = await store(
      decrypted,
      alreadyShown: false,
      receivedAt: receivedAt,
    );
    relay?.call();
    return stored;
  }

  /// Stores [msg]'s plaintext and shows it. True only once the record is
  /// PROVEN on disk (read back from the store, not the write's word — the
  /// save path swallows a refused commit): the entry leaves the journal only
  /// then, because its ciphertext's ratchet key is already spent. Until
  /// then the message is shown from RAM and the next offer retries the
  /// store alone.
  ///
  /// Once stored, its attachment starts downloading ([receivedAt]: when the
  /// box delivered it), off the read chain (E17c, decision 40), and the
  /// actions read before it land on it (item 4, E19k).
  Future<bool> store(
    MessageModel msg, {
    required bool alreadyShown,
    required DateTime receivedAt,
  }) async {
    if (_chains.stale) return false;
    _rows.cacheDecryption(msg.id, msg);
    await _records.persist(msg);
    final stored = await _rows.recordExists(msg.id) == true;
    // Signed out (or another account signed in) while it was stored: shown
    // nowhere, and not finished, so the old account's next offer re-reads it.
    if (_chains.stale) return false;
    // Held BEFORE it is shown: showing starts its countdown
    // ([ChatRows.startCountdowns]), which updates the held row, so the next
    // store keeps the start instead of resetting it to the unread cap.
    if (!stored) _timeline.holdUnsaved(msg);
    if (!alreadyShown) {
      show(msg);
      // H1 (decision R81, ER81b): the NATIVE app's card, posted only off
      // web (on web the page's card in [show] is the only one). Shown for
      // the first time, only here — a re-store (`alreadyShown`) is the same
      // message. A sibling's sent copy is ours, and a muted chat stays
      // silent exactly as it was on the old path.
      final muted = _chats.isMuted(msg.conversationId);
      if (msg.senderId != _account.userId && !muted) {
        _alerts.nativeCard();
      }
    }
    if (stored) {
      _timeline.releaseUnsaved(msg.id);
      _signals.owe(msg);
      _chatRows.prefetch(msg, receivedAt);
      try {
        await _chatRows.applyParked(msg);
      } on Object catch (e) {
        // Stored all the same: the message is finished, its actions lost.
        e2eFlowLog('BOX_PARKED_APPLY_FAILED', {'error': e.runtimeType});
      }
      return true;
    }
    E2ePersistentDiag.record('BOX_STORE_UNPROVEN', {'msgId': msg.id});
    return false;
  }

  /// Shows [msg] in its chat: the row, the chat list, what tells the person.
  void show(MessageModel msg) {
    final viewing = _chats.activeConversationId ?? _timeline.openConversationId;
    final inView = msg.conversationId == viewing;
    // A chat that was deleted here comes back with its next message
    // (owner decision 52).
    _chats.revealChat(msg.conversationId);
    // A sibling's sent ping is ours: nothing arrived.
    if (inView &&
        msg.messageType == MessageType.ping &&
        msg.senderId != _account.userId) {
      _alerts.pingArrived(msg.id);
    }
    _addToState(msg);
    // A peer's message that reached a HIDDEN page (owner decision 76): its
    // socket was alive, so the box sent no push; the page asks for the card
    // itself. Not a sibling's sent copy, which is ours.
    if (msg.senderId != _account.userId) {
      _chats.postHiddenArrivalCard(msg.conversationId);
    }
    // Shown: a disappearing one starts counting now (decision 41).
    if (inView) _chatRows.startCountdowns(msg.conversationId);
    if (inView) {
      _timeline.refreshCacheIfWarm(msg.conversationId, DateTime.now());
    }
    // Owner decision 11: a sound only for the chat on screen; any other
    // chat gets its badge and nothing else. A sibling's sent copy is ours:
    // nothing arrived.
    if (inView &&
        msg.messageType != MessageType.ping &&
        msg.senderId != _account.userId) {
      _alerts.sound();
    }
  }

  void _addToState(MessageModel msg) {
    final activeConversationId = _chats.activeConversationId;

    // Our own message shown by its send replaces the optimistic row of that
    // tempId (a sibling's sent copy never matches one); in the open chat it
    // is added or updated (the active id may lag the opened chat briefly).
    _timeline.putRow(
      msg,
      viewing: activeConversationId ?? _timeline.openConversationId,
      ownUserId: _account.userId,
    );

    _chats.updateLastMessage(msg.conversationId, msg);
    if (msg.senderId != _account.userId) {
      if (msg.conversationId != activeConversationId) {
        _chats.countUnread(msg);
      }
      if (msg.conversationId == activeConversationId) {
        _chatRows.markRead(msg.conversationId);
      }
    }
    // Clear typing and recording indicators when message arrives
    _signals.messageShown(msg.conversationId);
    changed.raise();
  }
}

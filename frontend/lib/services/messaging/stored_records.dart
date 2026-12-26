import 'package:flutter/foundation.dart' show kIsWeb;

import '../../models/conversation_model.dart';
import '../../models/message_labels.dart';
import '../../models/message_model.dart';
import '../../utils/message_expiry.dart';
import '../../utils/message_ids.dart';
import '../encryption_service.dart' show WireKey;
import '../link_preview_thumb.dart';
import '../plaintext_record_codec.dart';
import 'account_scope.dart';
import 'chat_directory.dart';
import 'message_type_wire.dart';
import 'signal_port.dart';

/// The payload key of a box message's record holding its tick (slice (g)):
/// OUR message's `delivered` or `read`, as a peer's receipt moved it (E61f;
/// absent = sent); a PEER's `read` once this device's read receipt was
/// taken (E61d; absent = delivered).
const String kBoxTickKey = 'tick';

/// The payload key of a box message's record holding when its countdown
/// started, whole ms (item 3, decision 41): the send for our own copies,
/// the first time this device showed it for a received one. Absent = not
/// started, so only the 1-day unread cap runs.
const String _boxCountdownFromKey = 'ttlFrom';

/// The records of the box messages this device stores (decision 14: no
/// server row will ever name one): a message written as its record, and a
/// record read back as the row it stands for. Holds nothing between calls but
/// what is being written.
abstract interface class StoredRecords {
  /// Stores [decrypted] as its record. [writtenHere]: this device just SENT
  /// it (own box message), so the record names this device as the writer,
  /// which is what lets the re-send of unconfirmed rows tell it from a
  /// sibling's sent copy. [sealedFor]: the friend's pinned identity it was
  /// sealed for (re-send invariant). Nothing is stored for a row holding the
  /// decryption-failed or encryption-not-initialized label instead of a
  /// message, nor for an empty text; a failed write is dropped, never thrown.
  Future<void> persist(
    MessageModel decrypted, {
    bool writtenHere = false,
    String? sealedFor,
  });

  /// Runs [read], which reads stored rows and then shows them or writes them
  /// back. That takes a while, and a row may be written meanwhile, by
  /// whomever: so each row goes through `latest` in the very step that uses it,
  /// which answers what was written of it since [read] began, or was being
  /// written then, else the row itself. Nothing waits for it.
  Future<T> reading<T>(
    Future<T> Function(MessageModel Function(MessageModel row) latest) read,
  );

  /// Row [id] as it is being written at this moment, else null.
  MessageModel? beingWritten(int id);

  /// [msg] rebuilt from a stored record's [payload]: its words, type,
  /// attachment, link preview (thumbnail re-validated), wire id, quote,
  /// reactions and edit time.
  MessageModel restore(MessageModel msg, Map<String, dynamic> payload);

  /// [wireId] scoped to the account that sent it (PR2.1; see [WireKey]);
  /// null without one. [senderId] must be authenticated: our own account
  /// for our own sends, or the sender whose pairwise session decrypted the
  /// frame.
  WireKey? wireKeyOf(int senderId, String? wireId);

  /// The row box message [id] of [conversationId] stands for, rebuilt from
  /// its [record]; [conversation] (when this device holds the chat) names
  /// the sender. Null when the record names no sender or time, or holds
  /// nothing that can be shown.
  MessageModel? rowOf(
    int id,
    int conversationId,
    Map<String, dynamic> record,
    ConversationModel? conversation,
  );

  /// Every box message this device stores for [conversationId], as the rows
  /// [rowOf] makes of them.
  Future<List<MessageModel>> rowsOf(int conversationId);
}

/// [StoredRecords] over the account's records ([MessageRows]), the signed-in
/// account (whose messages are ours), this device's id (the writer of what
/// it sent) and the chat list (the sender's name).
final class BoxStoredRecords implements StoredRecords {
  BoxStoredRecords({
    required AccountView account,
    required SignalPort signal,
    required MessageRows rows,
    required ChatDirectory chats,
  }) : _account = account,
       _signal = signal,
       _rows = rows,
       _chats = chats;

  final AccountView _account;
  final SignalPort _signal;
  final MessageRows _rows;
  final ChatDirectory _chats;

  /// The rows being written now. By account as well: every account counts its
  /// ids from the same one.
  final Map<(int?, int), MessageModel> _writing = {};

  /// For each [reading] that runs, what was written since it began.
  final Set<Map<(int?, int), MessageModel>> _readings = Set.identity();

  @override
  Future<T> reading<T>(
    Future<T> Function(MessageModel Function(MessageModel row) latest) read,
  ) async {
    final own = _account.userId;
    final written = {..._writing};
    _readings.add(written);
    try {
      return await read((row) => written[(own, row.id)] ?? row);
    } finally {
      _readings.remove(written);
    }
  }

  @override
  MessageModel? beingWritten(int id) => _writing[(_account.userId, id)];

  @override
  WireKey? wireKeyOf(int senderId, String? wireId) =>
      wireId == null ? null : (senderId: senderId, wireId: wireId);

  @override
  Future<void> persist(
    MessageModel decrypted, {
    bool writtenHere = false,
    String? sealedFor,
  }) async {
    if (decrypted.content == kDecryptionFailedLabel ||
        decrypted.content == kEncryptionNotInitializedLabel) {
      return;
    }
    final hasText = decrypted.content.isNotEmpty;
    final hasMedia = decrypted.mediaUrl != null;
    if (!hasText && !hasMedia && decrypted.messageType == MessageType.text) {
      return;
    }
    final ttl = decrypted.disappearAfterSeconds;
    final expiresAt = decrypted.expiresAt;
    final data = <String, dynamic>{
      'content': decrypted.content,
      // A box message has no server row to name its sender on the next
      // launch (decision 14): the record is the only place it survives.
      'senderId': decrypted.senderId,
      if (writtenHere && _signal.isWired)
        PlaintextRecordCodec.writtenHereKey: _signal.ownDeviceId,
      if (writtenHere && sealedFor != null)
        PlaintextRecordCodec.sealedForKey: sealedFor,
      // Nor its quote (E18a).
      if (decrypted.replyTo != null) 'replyTo': decrypted.replyTo!.toJson(),
      // Nor its reactions: plain emoji, kept only here (item 4, E19d).
      if (decrypted.reactions.isNotEmpty) 'reactions': decrypted.reactions,
      if (decrypted.reactionTimes.isNotEmpty)
        'reactedAt': {
          for (final MapEntry(:key, :value) in decrypted.reactionTimes.entries)
            '$key': value,
        },
      // When its countdown started (decision 41): a restart restores the
      // deadline of a started one, and leaves an unstarted one to the
      // 1-day cap.
      if (ttl != null && expiresAt != null)
        _boxCountdownFromKey:
            expiresAt.toUtc().millisecondsSinceEpoch - ttl * 1000,
      // How far a peer's receipt moved OUR box message, and whether this
      // device reported a PEER's box message read (slice (g), E61d/E61f).
      if (decrypted.deliveryStatus == MessageDeliveryStatus.read ||
          (decrypted.senderId == _account.userId &&
              decrypted.deliveryStatus == MessageDeliveryStatus.delivered))
        kBoxTickKey: decrypted.deliveryStatus.name,
      if (decrypted.editedAt != null)
        'editedAt': decrypted.editedAt!.toIso8601String(),
      if (decrypted.messageType != MessageType.text)
        'messageType': decrypted.messageType.name.toUpperCase(),
      if (decrypted.mediaUrl != null) 'mediaUrl': decrypted.mediaUrl!,
      if (decrypted.mediaDuration != null)
        'mediaDuration': decrypted.mediaDuration!,
      if (decrypted.mediaKey != null) 'mediaKey': decrypted.mediaKey!,
      if (decrypted.mediaIv != null) 'mediaIv': decrypted.mediaIv!,
      if (decrypted.mediaWidth != null) 'mediaWidth': decrypted.mediaWidth!,
      if (decrypted.mediaHeight != null) 'mediaHeight': decrypted.mediaHeight!,
      if (decrypted.mediaThumbHash != null)
        'mediaThumbHash': decrypted.mediaThumbHash!,
      if (decrypted.linkPreviewUrl != null)
        'linkPreviewUrl': decrypted.linkPreviewUrl!,
      if (decrypted.linkPreviewTitle != null)
        'linkPreviewTitle': decrypted.linkPreviewTitle!,
    };
    // Web keeps its records in localStorage (~5 MB, shared with the Signal
    // sessions): a ~11-15K-char thumbnail per record would exhaust it and
    // break session writes. On web the thumbnail lives in memory only.
    final thumb = kIsWeb
        ? null
        : LinkPreviewThumb.validated(decrypted.linkPreviewImage);
    if (thumb != null) data['linkPreviewImage'] = thumb;
    final key = (_account.userId, decrypted.id);
    _writing[key] = decrypted;
    for (final written in _readings) {
      written[key] = decrypted;
    }
    try {
      await _rows.saveDecryptedContent(
        decrypted.id,
        data,
        conversationId: decrypted.conversationId,
        createdAt: decrypted.createdAt,
        expiresAt: _boxRecordExpiry(decrypted),
        disappearAfterSeconds: decrypted.disappearAfterSeconds,
        // A NEW pair is only ever stamped from an authenticated sender: a
        // wire id first reaches a row from an envelope that decrypted under
        // the pairwise session KEYED by `senderId`, or from our own minted
        // token. The store keeps an existing pair (first write wins) and
        // never lets a later write fill in a missing sender.
        wire: wireKeyOf(decrypted.senderId, decrypted.wireId),
      );
    } catch (_) {
    } finally {
      if (identical(_writing[key], decrypted)) _writing.remove(key);
    }
  }

  /// The destruction stamp of box message [msg]'s record (decision 41): its
  /// deadline once its countdown runs, else — a received one not shown yet
  /// — 1 day after the send, the unread cap. The stamp is what the
  /// destruction gate honours (`EncryptionService._recordExpiryDeadlineMs`).
  DateTime? _boxRecordExpiry(MessageModel msg) {
    if (msg.expiresAt != null || msg.disappearAfterSeconds == null) {
      return msg.expiresAt;
    }
    return msg.createdAt.add(
      const Duration(seconds: kNeverReadRetentionSeconds),
    );
  }

  /// True when [msg] has displayable plaintext (or decrypted media), not an
  /// E2E placeholder.
  bool _hasUsableDecryptedContent(MessageModel msg) {
    if (msg.content == kDecryptionFailedLabel ||
        msg.content == kEncryptionNotInitializedLabel) {
      return false;
    }
    // Decrypted E2E media is usable once it has its one-shot keys + URL, even if
    // the text content is still the "[encrypted]" placeholder — voice/image rows
    // carry no text, so their decrypted content is legitimately empty.
    if (msg.mediaKey != null &&
        msg.mediaIv != null &&
        msg.mediaUrl != null &&
        msg.messageType != MessageType.text) {
      return true;
    }
    return msg.content != kEncryptedPlaceholderLabel &&
        !msg.displayAsEncryptedPlaceholder;
  }

  /// The link-preview thumbnail is re-validated so a payload cannot
  /// introduce bytes the receive path would have refused. A legacy
  /// `linkPreviewImageUrl` key is never read. `copyWith` is
  /// null-preserving, so a failed check falls back to `msg.linkPreviewImage`.
  @override
  MessageModel restore(MessageModel msg, Map<String, dynamic> payload) {
    final content = payload['content'] as String? ?? '';
    final restoredType = messageTypeOfWire(
      payload['messageType'] as String?,
    );
    final quote = payload['replyTo'];
    final editedAtRaw = payload['editedAt'];
    return msg.copyWith(
      // A PING carries no plaintext, so its persisted content is legitimately
      // empty. Falling back to msg.content ('[encrypted]') would keep
      // displayAsEncryptedPlaceholder true. Restore it as genuinely decrypted
      // (empty content).
      content: restoredType == MessageType.ping
          ? ''
          : (content.isNotEmpty ? content : msg.content),
      messageType: restoredType,
      mediaUrl: payload['mediaUrl'] as String?,
      mediaDuration: payload['mediaDuration'] as int?,
      mediaKey: payload['mediaKey'] as String?,
      mediaIv: payload['mediaIv'] as String?,
      mediaWidth: payload['mediaWidth'] as int?,
      mediaHeight: payload['mediaHeight'] as int?,
      mediaThumbHash: payload['mediaThumbHash'] as String?,
      linkPreviewUrl: payload['linkPreviewUrl'] as String?,
      linkPreviewTitle: payload['linkPreviewTitle'] as String?,
      linkPreviewImage: LinkPreviewThumb.validated(
        payload['linkPreviewImage'] as String?,
      ),
      wireId: payload[PlaintextRecordCodec.wireIdKey] as String?,
      replyTo: quote is Map<String, dynamic>
          ? ReplyToPreview.fromJson(quote)
          : null,
      reactions: _recordReactions(payload['reactions']),
      reactionTimes: switch (payload['reactedAt']) {
        final Map<String, dynamic> times => {
          for (final MapEntry(:key, :value) in times.entries)
            if ((int.tryParse(key), value) case (final int user, final int at))
              user: at,
        },
        _ => null,
      },
      editedAt: editedAtRaw is String ? DateTime.tryParse(editedAtRaw) : null,
    );
  }

  /// A box record's reactions (item 4, E19d): emoji → user ids; anything
  /// else in the record is none.
  Map<String, List<int>>? _recordReactions(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    return {
      for (final MapEntry(:key, :value) in raw.entries)
        if (value is List && value.every((u) => u is int) && value.isNotEmpty)
          key: value.cast<int>(),
    };
  }

  /// No server page will ever name one (decision 14), so the first page of
  /// a history load brings them in; without this a box message would vanish
  /// from its chat at the next launch.
  @override
  Future<List<MessageModel>> rowsOf(int conversationId) async {
    final records = await _rows.localMessageRecords(conversationId);
    if (records == null || records.isEmpty) return const [];
    final conversation = _chats.chat(conversationId);
    return [
      for (final MapEntry(key: id, value: record) in records.entries)
        if (isLocalMessageId(id))
          ?rowOf(id, conversationId, record, conversation),
    ];
  }

  @override
  MessageModel? rowOf(
    int id,
    int conversationId,
    Map<String, dynamic> record,
    ConversationModel? conversation,
  ) {
    final senderId = record['senderId'];
    final createdAtMs = record[PlaintextRecordCodec.createdAtKey];
    if (senderId is! int || createdAtMs is! int) return null;
    final sender = conversation == null
        ? null
        : conversation.userOne.id == senderId
        ? conversation.userOne
        : conversation.userTwo;
    // Its own timer (item 3), and its deadline once the countdown started;
    // an unstarted one runs on the 1-day cap until shown (decision 41).
    final storedTtl = record[PlaintextRecordCodec.disappearAfterKey];
    final ttl =
        storedTtl is int &&
            storedTtl >= kDisappearingMinSeconds &&
            storedTtl <= kDisappearingMaxSeconds
        ? storedTtl
        : null;
    final countdownFrom = record[_boxCountdownFromKey];
    final row = restore(
      MessageModel(
        id: id,
        content: '',
        senderId: senderId,
        senderUsername: sender?.id == senderId ? sender!.username : '',
        conversationId: conversationId,
        createdAt: DateTime.fromMillisecondsSinceEpoch(
          createdAtMs,
          isUtc: true,
        ),
        // Ours went out when the box took every frame (decision 20), and
        // is as far on as a peer's receipt moved it (slice (g), E61f); the
        // peer's is `read` once this device's read receipt was taken (E61d).
        deliveryStatus: switch ((
          senderId == _account.userId,
          record[kBoxTickKey],
        )) {
          (true, 'delivered') => MessageDeliveryStatus.delivered,
          (_, 'read') => MessageDeliveryStatus.read,
          (true, _) => MessageDeliveryStatus.sent,
          (false, _) => MessageDeliveryStatus.delivered,
        },
        disappearAfterSeconds: ttl,
        expiresAt: ttl != null && countdownFrom is int
            ? DateTime.fromMillisecondsSinceEpoch(
                countdownFrom + ttl * 1000,
                isUtc: true,
              )
            : null,
      ),
      record,
    );
    return _hasUsableDecryptedContent(row) ? row : null;
  }
}

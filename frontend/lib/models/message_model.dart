import 'dart:typed_data';

enum MessageDeliveryStatus { sending, sent, delivered, read, failed }

enum MessageType { text, ping, image, voice, gif, file, video }

/// Preview of a message being replied to (sent in payload).
class ReplyToPreview {
  final int id;
  final String content;
  final String senderUsername;
  final MessageType messageType;

  /// The quoted message's wire id and sender (metadata-privacy item 3,
  /// E18a): what a box reply names it by — a wire id is unique per sender
  /// only, and a box message's local [id] differs on every device. Null on
  /// a server snapshot and when the quoted message predates PR2.1.
  final String? wireId;
  final int? senderId;

  /// The quoted message itself disappears (it had a timer when quoted): a
  /// box reply then sends no snippet of it (E18a), or the reply would keep
  /// its words for the reply's own lifetime.
  final bool quotedDisappears;

  const ReplyToPreview({
    required this.id,
    required this.content,
    required this.senderUsername,
    required this.messageType,
    this.wireId,
    this.senderId,
    this.quotedDisappears = false,
  });

  factory ReplyToPreview.fromJson(Map<String, dynamic> json) {
    final id = json['id'] as int;
    return ReplyToPreview(
      // The id of a row that had not gone out counts from -1 again at every
      // start: stored, it would name another message.
      id: id < 0 ? 0 : id,
      content: json['content'] as String? ?? '',
      senderUsername: json['senderUsername'] as String? ?? '',
      messageType: MessageModel._parseMessageType(
        json['messageType'] as String?,
      ),
      wireId: json['wireId'] as String?,
      senderId: json['senderId'] as int?,
      quotedDisappears: json['quotedDisappears'] == true,
    );
  }

  /// The shape [ReplyToPreview.fromJson] reads: how a box message's quote is
  /// kept in its plaintext record (it has no server row to carry it).
  Map<String, dynamic> toJson() => {
    'id': id,
    'content': content,
    'senderUsername': senderUsername,
    'messageType': messageType.name.toUpperCase(),
    'wireId': ?wireId,
    'senderId': ?senderId,
    if (quotedDisappears) 'quotedDisappears': true,
  };

  /// This quote once the quoted message is deleted: who and what kind it was,
  /// no words, and no row to jump to.
  ReplyToPreview get withoutWords => ReplyToPreview(
    id: 0,
    content: '',
    senderUsername: senderUsername,
    messageType: messageType,
    wireId: wireId,
    senderId: senderId,
    quotedDisappears: quotedDisappears,
  );
}

class MessageModel {
  final int id;
  final String content;
  final int senderId;
  final String senderUsername;
  final int conversationId;
  final DateTime createdAt;
  final MessageDeliveryStatus deliveryStatus;
  final DateTime? expiresAt;

  /// TTL frozen at send; countdown starts when recipient reads.
  final int? disappearAfterSeconds;
  final MessageType messageType;
  final String? mediaUrl;
  final int? mediaDuration;

  /// Intrinsic encrypted media geometry from the E2E envelope — client-only.
  final int? mediaWidth;

  /// Intrinsic encrypted media geometry from the E2E envelope — client-only.
  final int? mediaHeight;

  /// Compact encrypted visual placeholder from the E2E envelope — client-only.
  final String? mediaThumbHash;
  final String? tempId; // For optimistic message matching
  final Map<String, List<int>> reactions; // emoji -> [userId]

  /// When each user last put a reaction on or took it off, by their own clock,
  /// in ms: an older one that comes later changes nothing.
  final Map<int, int> reactionTimes;
  final int? replyToMessageId;
  final ReplyToPreview? replyTo;
  final String? linkPreviewUrl;
  final String? linkPreviewTitle;
  /// The sender-made JPEG thumbnail, base64 (C1); never a URL.
  final String? linkPreviewImage;
  final String? encryptedContent;

  /// Which of the SENDER's devices produced this row (spec §5.4). Null on
  /// pre-migration rows and legacy-client sends, which means device 1.
  ///
  /// Load-bearing on receive: the pairwise session is keyed by the address that
  /// produced the ciphertext, so decrypting an envelope from a peer's device 2
  /// against device 1's session is a Bad MAC.
  final int? originDeviceId;

  /// Why the server served no ciphertext for THIS device (spec §5.3 + §12
  /// amendment (viii)). `none_for_device` = the row predates this device's
  /// link, so render the honest placeholder, never a decrypt failure.
  /// `own_origin` = this device sent it, so no envelope exists for it by
  /// design and the plaintext lives in the local store. Null whenever a
  /// ciphertext WAS served.
  final String? envelopeStatus;

  /// The row's own send token, echoed only to the device that ORIGINATED it
  /// (spec §12 amendment (ix)) — the lost-ack reconcile key, since such a row
  /// carries no ciphertext this device could match on.
  final String? sendToken;

  /// The message's WIRE id (metadata-privacy PR2.1): the sender's `sendToken`
  /// for this send, which names the message independently of the server's
  /// row id. Never read from the server: an own row gets it from our echoed
  /// token only on the origin-scoped ack / lost-ack paths, every other row
  /// from `E2eEnvelope.msgId` at decrypt (Signal-authenticated), and any row
  /// from the persisted record's `_wid` stamp. Null for rows sent by a client
  /// that predates it. Nothing reads it yet.
  final String? wireId;

  /// True when the server explicitly said this device has no ciphertext for
  /// this row. Such a row must never enter the decrypt pass.
  bool get hasNoEnvelopeForThisDevice => envelopeStatus != null;

  /// AES-256-GCM key (base64), from E2E envelope — client-only, not from REST.
  final String? mediaKey;

  /// AES-256-GCM IV (base64), from E2E envelope — client-only.
  final String? mediaIv;

  /// Server-stamped time of the last edit; null = never edited. From REST/WS payload.
  final DateTime? editedAt;

  /// An own message the friend write gate refused: it waits, persisted, and
  /// goes out by itself when the gate opens (never a timer). Its
  /// [deliveryStatus] stays `failed`, so delete works as for any failed row.
  /// The reason it waits is `MessagingProvider.sendWaitReason`.
  final bool waitingToSend;

  /// Where an own unsent row stands in the chat when that is not its
  /// [createdAt]: its new place in the line after a Retry, or the moment it
  /// turned red.
  final DateTime? standsAt;

  /// When the frames of an own unsent message went out first without an answer
  /// from the box: the friend may already have it, with this time.
  final DateTime? triedAt;

  /// An own message that waited until its own timer ran out: it is never sent,
  /// its row says so where it stood then, and is gone when its chat is opened
  /// again.
  final bool ranOut;

  /// The picture of an own unsent row, as it was picked: the row shows it until
  /// the message is out. In memory only, and gone with the row, or with its time
  /// ([ranOut]).
  final Uint8List? unsentImage;

  /// The time this row is sorted by.
  DateTime get place => standsAt ?? createdAt;

  /// Ours and still on its way: shown with the clock, or waiting to be sent.
  bool get isOnItsWay =>
      id < 0 &&
      tempId != null &&
      !ranOut &&
      (waitingToSend || deliveryStatus == MessageDeliveryStatus.sending);

  /// True when this row is a SELF-SYNC copy: our own account sent it, but a
  /// DIFFERENT one of our devices produced it (spec §5.4 + §12 amendment (xi)).
  ///
  /// Such a row is an ordinary inbound message — a pairwise session between two
  /// of our own devices, which libsignal supports as a normal address pair —
  /// and it MUST decrypt. The two cases that are NOT self-sync, and must never
  /// be handed to the ratchet, are:
  ///  * `envelopeStatus == 'own_origin'` — the server says THIS device sent it,
  ///    so no envelope exists for us by design and the plaintext is local;
  ///  * `(originDeviceId ?? 1) == ownDeviceId` — the same case in legacy shape,
  ///    where an own row is served its own ciphertext with no marker.
  /// A Signal sender cannot decrypt its own output, so attempting either would
  /// render `[Decryption failed]` over the only plaintext copy we will ever have.
  ///
  /// [ownDeviceId] must be null unless the server has CONFIRMED which device
  /// this is (amendment (xii)); an unconfirmed value defaults to 1 and would
  /// mis-scope a real device 2. Null therefore answers false — the row keeps
  /// today's behaviour and is retried once `socketReady` lands.
  bool isSelfSyncRow(int? currentUserId, int? ownDeviceId) =>
      currentUserId != null &&
      ownDeviceId != null &&
      senderId == currentUserId &&
      envelopeStatus == null &&
      (originDeviceId ?? 1) != ownDeviceId;

  /// True if this message has E2E encrypted content that this device must
  /// decrypt: either another user sent it, or it is a self-sync copy of our own
  /// send produced by another of our devices ([isSelfSyncRow]).
  ///
  /// THE master gate: it feeds every decrypt entry point, live and historical,
  /// so a row it rejects is never decrypted anywhere. Pass [ownDeviceId] only
  /// when the server has confirmed it.
  bool needsDecryption(int? currentUserId, {int? ownDeviceId}) =>
      encryptedContent != null &&
      encryptedContent!.isNotEmpty &&
      (senderId != currentUserId || isSelfSyncRow(currentUserId, ownDeviceId));

  /// True if this message should show "Encrypted message" placeholder in list.
  bool get displayAsEncryptedPlaceholder =>
      encryptedContent != null &&
      encryptedContent!.isNotEmpty &&
      content == '[encrypted]';

  /// True when this is a TEXT message whose [content] is real plaintext —
  /// i.e. safe to offer "Copy" in the context menu. The bracket labels are
  /// the E2E placeholder / terminal states (same literals used by
  /// ChatMessageBubble._displayContent and reply_preview_helper.dart).
  bool get hasCopyablePlaintext =>
      messageType == MessageType.text &&
      content.isNotEmpty &&
      content != '[encrypted]' &&
      content != '[Decryption failed]' &&
      content != '[Encryption not initialized]' &&
      content != '[Message no longer stored on this device]' &&
      content != '[Sent before this device was linked]';

  MessageModel({
    required this.id,
    required this.content,
    required this.senderId,
    required this.senderUsername,
    required this.conversationId,
    required this.createdAt,
    this.deliveryStatus = MessageDeliveryStatus.sent,
    this.expiresAt,
    this.disappearAfterSeconds,
    this.messageType = MessageType.text,
    this.mediaUrl,
    this.mediaDuration,
    this.mediaWidth,
    this.mediaHeight,
    this.mediaThumbHash,
    this.tempId,
    this.reactions = const {},
    this.reactionTimes = const {},
    this.replyToMessageId,
    this.replyTo,
    this.linkPreviewUrl,
    this.linkPreviewTitle,
    this.linkPreviewImage,
    this.encryptedContent,
    this.envelopeStatus,
    this.originDeviceId,
    this.sendToken,
    this.wireId,
    this.mediaKey,
    this.mediaIv,
    this.editedAt,
    this.waitingToSend = false,
    this.standsAt,
    this.triedAt,
    this.ranOut = false,
    this.unsentImage,
  });

  factory MessageModel.fromJson(Map<String, dynamic> json) {
    return MessageModel(
      id: json['id'] as int,
      content: json['content'] as String? ?? '',
      senderId: json['senderId'] as int,
      senderUsername: json['senderUsername'] as String? ?? '',
      conversationId: json['conversationId'] as int,
      createdAt: DateTime.parse(json['createdAt'] as String),
      deliveryStatus: parseDeliveryStatus(json['deliveryStatus'] as String?),
      expiresAt: json['expiresAt'] != null
          ? DateTime.parse(json['expiresAt'] as String)
          : null,
      disappearAfterSeconds: json['disappearAfterSeconds'] != null
          ? (json['disappearAfterSeconds'] as num).toInt()
          : null,
      messageType: _parseMessageType(json['messageType'] as String?),
      mediaUrl: json['mediaUrl'] as String?,
      mediaDuration: json['mediaDuration'] != null
          ? (json['mediaDuration'] as num).round()
          : null,
      tempId: json['tempId'] as String?,
      reactions: _parseReactions(json['reactions']),
      replyToMessageId: json['replyToMessageId'] != null
          ? (json['replyToMessageId'] as num).toInt()
          : null,
      replyTo: json['replyTo'] != null
          ? ReplyToPreview.fromJson(json['replyTo'] as Map<String, dynamic>)
          : null,
      linkPreviewUrl: json['linkPreviewUrl'] as String?,
      linkPreviewTitle: json['linkPreviewTitle'] as String?,
      linkPreviewImage: json['linkPreviewImage'] as String?,
      encryptedContent: json['encryptedContent'] as String?,
      // Additive per-device fields (spec §12 (viii)/(ix)); absent on an older
      // server, and `fromJson` simply reads null.
      envelopeStatus: json['envelopeStatus'] as String?,
      originDeviceId: json['originDeviceId'] as int?,
      sendToken: json['sendToken'] as String?,
      editedAt: json['editedAt'] != null
          ? DateTime.parse(json['editedAt'] as String)
          : null,
    );
  }

  static Map<String, List<int>> _parseReactions(dynamic raw) {
    if (raw == null || raw is! Map) return {};
    return raw.map(
      (k, v) =>
          MapEntry(k as String, (v as List).map((e) => e as int).toList()),
    );
  }

  // Public method for parsing delivery status from other files
  static MessageDeliveryStatus parseDeliveryStatus(String? status) {
    switch (status?.toUpperCase()) {
      case 'SENDING':
        return MessageDeliveryStatus.sending;
      case 'SENT':
        return MessageDeliveryStatus.sent;
      case 'DELIVERED':
        return MessageDeliveryStatus.delivered;
      case 'READ':
        return MessageDeliveryStatus.read;
      case 'FAILED':
        return MessageDeliveryStatus.failed;
      default:
        return MessageDeliveryStatus.sent;
    }
  }

  static MessageType _parseMessageType(String? type) {
    switch (type?.toUpperCase()) {
      case 'PING':
        return MessageType.ping;
      case 'IMAGE':
        return MessageType.image;
      case 'VOICE':
        return MessageType.voice;
      case 'GIF':
        return MessageType.gif;
      case 'FILE':
        return MessageType.file;
      case 'VIDEO':
        return MessageType.video;
      default:
        return MessageType.text;
    }
  }

  MessageModel copyWith({
    MessageType? messageType,
    String? content,
    MessageDeliveryStatus? deliveryStatus,
    DateTime? expiresAt,
    int? disappearAfterSeconds,
    String? mediaUrl,
    int? mediaDuration,
    int? mediaWidth,
    int? mediaHeight,
    String? mediaThumbHash,
    Map<String, List<int>>? reactions,
    Map<int, int>? reactionTimes,
    int? replyToMessageId,
    ReplyToPreview? replyTo,
    String? linkPreviewUrl,
    String? linkPreviewTitle,
    String? linkPreviewImage,
    String? encryptedContent,
    String? envelopeStatus,
    int? originDeviceId,
    String? sendToken,
    String? wireId,
    String? mediaKey,
    String? mediaIv,
    DateTime? editedAt,
    bool clearEditedAt = false,
    bool? waitingToSend,
    DateTime? standsAt,
    DateTime? triedAt,
    bool clearTriedAt = false,
    bool? ranOut,
    Uint8List? unsentImage,
    DateTime? createdAt,
  }) {
    return MessageModel(
      id: id,
      content: content ?? this.content,
      senderId: senderId,
      senderUsername: senderUsername,
      conversationId: conversationId,
      createdAt: createdAt ?? this.createdAt,
      deliveryStatus: deliveryStatus ?? this.deliveryStatus,
      expiresAt: expiresAt ?? this.expiresAt,
      disappearAfterSeconds:
          disappearAfterSeconds ?? this.disappearAfterSeconds,
      messageType: messageType ?? this.messageType,
      mediaUrl: mediaUrl ?? this.mediaUrl,
      mediaDuration: mediaDuration ?? this.mediaDuration,
      mediaWidth: mediaWidth ?? this.mediaWidth,
      mediaHeight: mediaHeight ?? this.mediaHeight,
      mediaThumbHash: mediaThumbHash ?? this.mediaThumbHash,
      tempId: tempId,
      reactions: reactions ?? this.reactions,
      reactionTimes: reactionTimes ?? this.reactionTimes,
      replyToMessageId: replyToMessageId ?? this.replyToMessageId,
      replyTo: replyTo ?? this.replyTo,
      linkPreviewUrl: linkPreviewUrl ?? this.linkPreviewUrl,
      linkPreviewTitle: linkPreviewTitle ?? this.linkPreviewTitle,
      linkPreviewImage: linkPreviewImage ?? this.linkPreviewImage,
      encryptedContent: encryptedContent ?? this.encryptedContent,
      // Per-device facts of the row, preserved across every merge: dropping
      // them would resurrect a decrypt attempt on a row that has no ciphertext
      // for this device, or lose the origin device's reconcile key.
      envelopeStatus: envelopeStatus ?? this.envelopeStatus,
      originDeviceId: originDeviceId ?? this.originDeviceId,
      sendToken: sendToken ?? this.sendToken,
      wireId: wireId ?? this.wireId,
      mediaKey: mediaKey ?? this.mediaKey,
      mediaIv: mediaIv ?? this.mediaIv,
      editedAt: clearEditedAt ? null : editedAt ?? this.editedAt,
      waitingToSend: waitingToSend ?? this.waitingToSend,
      standsAt: standsAt ?? this.standsAt,
      triedAt: clearTriedAt ? null : triedAt ?? this.triedAt,
      ranOut: ranOut ?? this.ranOut,
      unsentImage: ranOut ?? this.ranOut
          ? null
          : unsentImage ?? this.unsentImage,
    );
  }
}

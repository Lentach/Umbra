import 'dart:convert';

import '../models/profile_photo.dart';
import 'message_expiry.dart';

/// One parsed [E2eEnvelope].
typedef E2eEnvelopeFields = ({
  String content,
  String messageType,
  String? mediaUrl,
  int? mediaDuration,
  String? mediaKey,
  String? mediaIv,
  int? mediaWidth,
  int? mediaHeight,
  String? mediaThumbHash,
  String? linkPreviewUrl,
  String? linkPreviewTitle,
  String? linkPreviewImage,
  Object? senderListInfo,
  String? msgId,
  String type,
  DateTime? sentAt,
  int? sentTo,
  int? ttl,
  E2eReplyQuote? replyQuote,
  String? boxMedia,
  bool relays,
  List<int>? addressed,
});

/// A box reply's quote (metadata-privacy item 3, E18a): the quoted
/// message's wire id and sender — a wire id is unique per sender only — its
/// message type, and the snippet a device that does not hold it shows.
typedef E2eReplyQuote = ({
  String? wireId,
  int senderId,
  String type,
  String snippet,
});

/// A box message action (metadata-privacy item 4, E19a/E19e): its type,
/// the target message — named by its sender and wire id, since a wire id is
/// unique per sender only — and, per type, the reaction's emoji and whether
/// a reaction or pin is put on (true) or taken off (false).
typedef E2eBoxAction = ({
  String type,
  int targetSender,
  String targetWire,
  String? emoji,
  bool? on,
});

/// A profile carried inside E2E (metadata-privacy slice (f), decision 55):
/// the sender's name and tag and its photo. Authenticated by the Signal
/// session, still only the sender's own word. `avatar` is decision 138's
/// end-to-end photo reference (`av`).
typedef E2eProfile = ({
  String username,
  String tag,
  ProfilePhotoRef? avatar,
});

/// What a box receipt reports (metadata-privacy slice (g), E61b): the
/// messages reached this device, or were shown on it.
enum E2eReceiptKind {
  delivered('d'),
  read('r');

  const E2eReceiptKind(this.wire);

  final String wire;
}

/// Which composer a box typing frame speaks for (E61b, E61e).
enum E2eTypingKind {
  text('t'),
  voice('v');

  const E2eTypingKind(this.wire);

  final String wire;
}

/// A box receipt: its kind and the wire ids — of messages the RECIPIENT of
/// the receipt sent — it names.
typedef E2eReceipt = ({E2eReceiptKind kind, List<String> wireIds});

/// A box typing frame: its kind and whether it starts or stops.
typedef E2eTyping = ({E2eTypingKind kind, bool on});

/// E2E encrypted message envelope format. Single source of truth for build/parse.
class E2eEnvelope {
  E2eEnvelope._();

  static const String _keyContent = 'content';
  static const String _keyMessageType = 'messageType';
  static const String _keyMediaUrl = 'mediaUrl';
  static const String _keyMediaDuration = 'mediaDuration';
  static const String _keyMediaKey = 'mediaKey';
  static const String _keyMediaIv = 'mediaIv';
  static const String _keyMediaWidth = 'mediaWidth';
  static const String _keyMediaHeight = 'mediaHeight';
  static const String _keyMediaThumbHash = 'mediaThumbHash';
  static const int _maximumMediaDimension = 32768;
  static const String _keyLinkPreview = 'linkPreview';
  static const String _keyUrl = 'url';
  static const String _keyTitle = 'title';

  /// The sender-made JPEG thumbnail, base64 (C1). A legacy `imageUrl` key is
  /// ignored on receive: no receiver loads an image from a sender's host.
  static const String _keyImage = 'img';

  /// The §5.2 layer-2 device-list cross-check (spec §12 amendment (xv)). Lives
  /// INSIDE the E2E plaintext: the server never sees it. Unknown keys are
  /// ignored by [parse], so an older peer simply omits it (the `linkPreview`
  /// precedent, root `CLAUDE.md` §7).
  static const String _keySenderListInfo = 'senderListInfo';

  /// The message's WIRE id (metadata-privacy PR2.1): the sender's `sendToken`
  /// for this send, carried inside the E2E plaintext so every receiving
  /// device learns it — the server withholds the token from everyone but the
  /// origin device. It names the message independently of any server row id,
  /// which the box path (PR3.1) will not have. An edit never carries one: it
  /// re-encrypts an existing message and must not claim a wire identity.
  static const String _keyMsgId = 'msgId';

  /// The sender's own minting shape (`_sendTokenFor`): its charset is the
  /// client's, its length the server's `sendToken` bound (8..64).
  static final RegExp _msgIdShape = RegExp(r'^[A-Za-z0-9_-]{8,64}$');

  /// What the box dispatcher routes on (metadata-privacy PR3.1, decision
  /// 13). Absent = a chat message, which is every old-path envelope.
  static const String _keyType = 't';
  static const String typeMessage = 'msg';

  /// A sibling hands this account's other devices its box SELF-queue
  /// address (metadata-privacy PR3.1 sibling queues, owner decisions 26/27):
  /// `{t, sid, sealPub}`, sent into each sibling's REQUEST queue until that
  /// sibling acknowledges it.
  static const String typeQueueHandoff = 'queue_handoff';

  /// The acknowledgement of one handoff: `{t, sid}` naming the self-queue sid
  /// it stored, sent back into the handing device's self-queue.
  static const String typeQueueHandoffAck = 'queue_handoff_ack';
  static const String _keySid = 'sid';
  static const String _keySealPub = 'sealPub';

  /// In a handoff into a request queue, the queues of the reader's account its
  /// sender holds, by name ([buildQueueHandoff]).
  static const String _keyTook = 'took';

  /// A device's account device list, carried to a friend's LIVE device
  /// inside E2E over a normal queue (metadata-privacy slice (e), E50b):
  /// `{t, auth}`, where `auth` is the authorization record exactly as
  /// `getDeviceList` serves it. Sent by every surviving device after a
  /// revoke (E50d) and in answer to a frame that shows a stale view of our
  /// list (E50f). A newly linked device's list rides OUTSIDE Signal, in its
  /// handoff's list-bearing request-queue frame (`BoxFrame.carriedList`,
  /// decision 50): it must be judged before Signal sees the frame.
  static const String typeListUpdate = 'list_update';
  static const String _keyAuth = 'auth';

  /// First contact (metadata-privacy slice (f), E15b): `{t, sid, sealPub, p}`
  /// — the queue the requester made for this account and its profile `p`
  /// (decision 55) — inside Signal, in the claim-bearing PreKey frame on each
  /// target device's request queue. The accept is a [typeQueueHandoff]
  /// carrying the accepter's `p` too.
  static const String typeFriendRequest = 'friend_request';
  static const String _keyProfile = 'p';
  static const String _keyProfileUsername = 'u';
  static const String _keyProfileTag = 'g';

  /// A profile photo reference ([ProfilePhotoRef], decision 138): `av` in a
  /// request's or an accept's `p`, and the whole payload of a [typeProfile]
  /// envelope. An older build's server-path key `a` in `p` is never read.
  static const String _keyProfileAvatarRef = 'av';

  /// The quiet profile update (decision 138): `{t: 'profile', av, ts}` to
  /// every live device of every friend this device holds an address for and
  /// to every own sibling, on a photo change, and when the last upload is 7
  /// days old. `ts` is when the file was made (the receiver clamps it to its
  /// own receive time).
  static const String typeProfile = 'profile';

  /// What a device tells its own siblings about a first contact, over the
  /// self-queues (E15e): `{t, peer}`, where `peer` is the search answer for
  /// the other account as this device holds it (`FirstContactPeer
  /// .toSiblingJson`). [typeFriendRequestSent]: this account asked it;
  /// [typeFriendAccepted]: this account accepted its request.
  static const String typeFriendRequestSent = 'friend_request_sent';
  static const String typeFriendAccepted = 'friend_accepted';
  static const String _keyPeer = 'peer';

  /// Beside [_keyPeer], the queue our request offers, by name
  /// ([buildFriendRelay]).
  static const String _keyOffered = 'offered';

  /// `{t, to}`: this account declined `to`'s request (E15e; decision 54: the
  /// requester is told nothing, only our siblings are).
  static const String typeFriendDeclined = 'friend_declined';

  /// The end of a friendship made over the box (E15j): `{t}` to each of the
  /// friend's devices; `{t, to, b?}` to our siblings, `b` when it is a block.
  static const String typeGoodbye = 'goodbye';
  static const String _keyBlock = 'b';

  /// The timer SETTING of a chat made over the box (E15k): `{t, ttl, ts}`,
  /// `ttl` null = off; to our siblings with `to`. Last writer wins on `ts`.
  static const String typeTimer = 'timer';

  /// The box's one spelling of a 32-byte id or key: unpadded base64url whose
  /// last char carries no spare bits (wire.md "First contact").
  static final RegExp _boxId32 = RegExp(
    r'^[A-Za-z0-9_-]{42}[AEIMQUYcgkosw048]$',
  );

  /// When the sender sent it, whole ms since the epoch (decision 13): a box
  /// message has no server `createdAt`. Peer-claimed, so the receiver clamps
  /// it to its own receive time.
  static const String _keySentAt = 'ts';

  /// `DateTime`'s own range; also keeps the value an exact integer on web.
  static const int _maxEpochMs = 8640000000000000;

  /// Who a SENT COPY was sent to (metadata-privacy PR3.1 sibling queues part
  /// B, E5): the peer's user id, set only on the copy a sender hands its own
  /// other devices, so a sibling files it under the right chat. Inside the
  /// E2E plaintext: the box sees no account at all.
  static const String _keySentTo = 'to';

  /// A box message's own timer in seconds (metadata-privacy item 3, E18b,
  /// decision 42): the chat's setting stays a server column, and each box
  /// message carries the one it was sent under. Only the timer sheet's range
  /// counts; anything else is no timer.
  static const String _keyTtl = 'ttl';

  /// A box reply's quote ([E2eReplyQuote], E18a): `{w?, s, k, x}`.
  static const String _keyReplyQuote = 're';
  static const String _keyQuoteWireId = 'w';
  static const String _keyQuoteSender = 's';
  static const String _keyQuoteType = 'k';
  static const String _keyQuoteSnippet = 'x';

  /// The most UTF-8 bytes a quote's snippet carries (E18a/E18c): enough to
  /// recognise the quoted message, small enough that the longest text the
  /// composer takes still fits one box frame with it.
  static const int maxQuoteSnippetBytes = 256;

  /// A box attachment's 32-byte id (E17a), spelled as the box spells one.
  static const String _keyBoxMedia = 'boxMedia';

  /// The box message actions (item 4, E19a): a reaction, a pin or unpin,
  /// an edit, a delete-for-everyone of the message `tg` names.
  static const String typeReact = 'react';
  static const String typePin = 'pin';
  static const String typeEdit = 'edit';
  static const String typeDelete = 'del';
  static const Set<String> actionTypes = {
    typeReact,
    typePin,
    typeEdit,
    typeDelete,
  };
  static const String _keyTarget = 'tg';
  static const String _keyTargetSender = 's';
  static const String _keyTargetWire = 'w';
  static const String _keyEmoji = 'e';
  static const String _keyOn = 'on';

  /// The most UTF-8 bytes a reaction's emoji may take: room for the longest
  /// ZWJ sequences with skin tones, not for text.
  static const int maxReactionEmojiBytes = 64;

  /// Receipts and typing over the box (slice (g), decisions 61–62, E61b):
  /// `{t: 'rcpt', k: 'd'|'r', w: [1..100 wire ids]}` and
  /// `{t: 'typ', k: 't'|'v', on}`. Sent only to the peer's devices. `d`
  /// (arrived) goes whatever the receipts switch says; `r` and `typ` only
  /// while it is on.
  static const String typeReceipt = 'rcpt';
  static const String typeTyping = 'typ';
  static const String _keyKind = 'k';
  static const String _keyWireIds = 'w';

  /// Decision 103: `{t: 'alive'}`, no body, from one of our devices to a
  /// live sibling through its self-queue, quiet, at most once a day per
  /// sibling. Read only from our self-queue; a build that does not know it
  /// finishes it as an unknown type.
  static const String typeAlive = 'alive';

  /// Decision 102 catch-up sync, own → own on the receiver's self-queue,
  /// quiet: `{t: 'sync_req', since}` asks one live sibling for the box
  /// messages sent since then; `{t: 'sync_resp', since, count, boxMedia,
  /// mediaKey, mediaIv}` answers with ONE encrypted box media blob.
  /// Built and parsed by `BoxCatchUpEnvelope`. A build that does not know
  /// them finishes them as an unknown type.
  static const String typeSyncRequest = 'sync_req';
  static const String typeSyncResponse = 'sync_resp';

  /// The most wire ids one receipt names.
  static const int maxReceiptWireIds = 100;

  /// Decision 101 A: `rl: 1` on a frame a device sends to a FRIEND's device
  /// says "this device relays a friend's box message to the own devices the
  /// friend could not address"; the friend keeps it per device
  /// (`ContactOutbound.relays`), and a frame from that device without it
  /// clears it. A device sends it only while every live sibling of its own
  /// is known to read `relay` (E101b). `ad: [device ids]` on a friend-bound
  /// message or action names the devices of the RECIPIENT account it was
  /// addressed to, sent only when some live device of that account was not
  /// (absent = every live device was). An older build ignores both keys.
  static const String _keyRelays = 'rl';
  static const String _keyAddressed = 'ad';

  /// A friend's message or action one of our devices read, relayed to a
  /// sibling the friend could not address (decision 101 A), own → own on
  /// the self-queue: `{t, u: friend user id, d: friend device id, e: the
  /// friend's envelope as it decrypted}`. Never relayed again. An older
  /// build finishes an unknown `t` unread.
  static const String typeRelay = 'relay';
  static const String _keyRelayUser = 'u';
  static const String _keyRelayDevice = 'd';
  static const String _keyRelayEnvelope = 'e';

  /// The wire's device id range (`BoxFrame`, `fetchPreKeyBundle`).
  static const int _maxDeviceId = 100;

  static Map<String, dynamic> build(
    String content, {
    String messageType = 'TEXT',
    String? mediaUrl,
    int? mediaDuration,
    String? mediaKey,
    String? mediaIv,
    int? mediaWidth,
    int? mediaHeight,
    String? mediaThumbHash,
    Map<String, String?>? linkPreview,
    Map<String, dynamic>? senderListInfo,
    String? msgId,
    String? type,
    DateTime? sentAt,
    int? sentTo,
    int? ttl,
    E2eReplyQuote? replyQuote,
    String? boxMedia,
  }) {
    final envelope = <String, dynamic>{_keyContent: content};
    if (type != null) envelope[_keyType] = type;
    if (sentAt != null) envelope[_keySentAt] = sentAt.millisecondsSinceEpoch;
    if (sentTo != null) envelope[_keySentTo] = sentTo;
    if (messageType != 'TEXT') envelope[_keyMessageType] = messageType;
    if (mediaUrl != null) envelope[_keyMediaUrl] = mediaUrl;
    if (mediaDuration != null) envelope[_keyMediaDuration] = mediaDuration;
    if (mediaKey != null) envelope[_keyMediaKey] = mediaKey;
    if (mediaIv != null) envelope[_keyMediaIv] = mediaIv;
    if (_areValidMediaDimensions(mediaWidth, mediaHeight)) {
      envelope[_keyMediaWidth] = mediaWidth;
      envelope[_keyMediaHeight] = mediaHeight;
    }
    if (mediaThumbHash != null && mediaThumbHash.isNotEmpty) {
      envelope[_keyMediaThumbHash] = mediaThumbHash;
    }
    if (linkPreview != null) envelope[_keyLinkPreview] = linkPreview;
    if (senderListInfo != null && senderListInfo.isNotEmpty) {
      envelope[_keySenderListInfo] = senderListInfo;
    }
    if (msgId != null) envelope[_keyMsgId] = msgId;
    if (_isValidTtl(ttl)) envelope[_keyTtl] = ttl;
    if (replyQuote != null && _isUserId(replyQuote.senderId)) {
      final wireId = replyQuote.wireId;
      envelope[_keyReplyQuote] = {
        if (wireId != null && _msgIdShape.hasMatch(wireId))
          _keyQuoteWireId: wireId,
        _keyQuoteSender: replyQuote.senderId,
        _keyQuoteType: replyQuote.type,
        _keyQuoteSnippet: _cutToBytes(
          replyQuote.snippet,
          maxQuoteSnippetBytes,
        ),
      };
    }
    if (boxMedia != null && _boxId32.hasMatch(boxMedia)) {
      envelope[_keyBoxMedia] = boxMedia;
    }
    return envelope;
  }

  static E2eEnvelopeFields parse(String jsonStr) {
    final envelope = jsonDecode(jsonStr) as Map<String, dynamic>;
    final content = envelope[_keyContent] as String? ?? '';
    final messageType = envelope[_keyMessageType] as String? ?? 'TEXT';
    final mediaUrl = envelope[_keyMediaUrl] as String?;
    final rawDuration = envelope[_keyMediaDuration];
    final mediaDuration = rawDuration is num ? rawDuration.round() : null;
    final mediaWidth = envelope[_keyMediaWidth];
    final mediaHeight = envelope[_keyMediaHeight];
    final validDimensions = _areValidMediaDimensions(mediaWidth, mediaHeight);
    final rawThumbHash = envelope[_keyMediaThumbHash];
    final mediaThumbHash = rawThumbHash is String ? rawThumbHash : null;
    final lp = envelope[_keyLinkPreview] as Map<String, dynamic>?;
    // Peer data bound for this device's disk (the `_wid` record stamp):
    // anything outside the minting shape is dropped, never the message.
    final rawMsgId = envelope[_keyMsgId];
    final rawType = envelope[_keyType];
    final rawSentAt = envelope[_keySentAt];
    final rawSentTo = envelope[_keySentTo];
    final rawTtl = envelope[_keyTtl];
    final rawBoxMedia = envelope[_keyBoxMedia];
    return (
      content: content,
      messageType: messageType,
      mediaUrl: mediaUrl,
      mediaDuration: mediaDuration,
      mediaKey: envelope[_keyMediaKey] as String?,
      mediaIv: envelope[_keyMediaIv] as String?,
      mediaWidth: validDimensions ? mediaWidth as int : null,
      mediaHeight: validDimensions ? mediaHeight as int : null,
      mediaThumbHash:
          validDimensions && mediaThumbHash != null && mediaThumbHash.isNotEmpty
          ? mediaThumbHash
          : null,
      linkPreviewUrl: lp?[_keyUrl] as String?,
      linkPreviewTitle: lp?[_keyTitle] as String?,
      linkPreviewImage: lp?[_keyImage] as String?,
      senderListInfo: envelope[_keySenderListInfo],
      msgId: rawMsgId is String && _msgIdShape.hasMatch(rawMsgId)
          ? rawMsgId
          : null,
      // A non-string t matches no type: it is never read as a message.
      type: rawType == null ? typeMessage : (rawType is String ? rawType : ''),
      sentAt: rawSentAt is int && rawSentAt > 0 && rawSentAt <= _maxEpochMs
          ? DateTime.fromMillisecondsSinceEpoch(rawSentAt, isUtc: true)
          : null,
      // A user id (a Postgres int4); anything else names no one.
      sentTo: rawSentTo is int && rawSentTo > 0 && rawSentTo <= 0x7fffffff
          ? rawSentTo
          : null,
      ttl: rawTtl is int && _isValidTtl(rawTtl) ? rawTtl : null,
      replyQuote: _parseReplyQuote(envelope[_keyReplyQuote]),
      boxMedia: rawBoxMedia is String && _boxId32.hasMatch(rawBoxMedia)
          ? rawBoxMedia
          : null,
      relays: envelope[_keyRelays] == 1,
      addressed: _addressedOf(envelope[_keyAddressed]),
    );
  }

  /// A sound `ad`: 1 to [_maxDeviceId] device ids in the wire's range;
  /// anything else names none, read as absent (no relay).
  static List<int>? _addressedOf(Object? raw) {
    if (raw is! List<dynamic> || raw.isEmpty || raw.length > _maxDeviceId) {
      return null;
    }
    final ids = <int>[];
    for (final id in raw) {
      if (id is! int || id < 1 || id > _maxDeviceId) return null;
      ids.add(id);
    }
    return ids;
  }

  /// [json] — one envelope object as `jsonEncode` wrote it — as it goes to
  /// a FRIEND's device (decision 101 A): with `rl: 1` when this device
  /// [relays] and, when given, `ad` [addressed]. Spliced in front of its
  /// keys, never re-encoded; anything that is not an object, or nothing to
  /// add, is returned as it was.
  static String toFriend(
    String json, {
    required bool relays,
    List<int>? addressed,
  }) {
    if (!json.startsWith('{') || (!relays && addressed == null)) return json;
    final keys = [
      if (relays) '"$_keyRelays":1',
      if (addressed != null) '"$_keyAddressed":${jsonEncode(addressed)}',
    ].join(',');
    final rest = json.substring(1);
    return rest.startsWith('}') ? '{$keys$rest' : '{$keys,$rest';
  }

  /// A [typeRelay] envelope carrying friend [user]'s [device]'s
  /// [envelope]: the JSON object that decrypted, spliced in verbatim — it
  /// parsed, so it is one JSON value — so it costs its own bytes and no
  /// escaping.
  static String buildRelay({
    required int user,
    required int device,
    required String envelope,
  }) =>
      '{"$_keyType":"$typeRelay","$_keyRelayUser":$user,'
      '"$_keyRelayDevice":$device,"$_keyRelayEnvelope":$envelope}';

  /// The friend, its device and the friend's envelope (as JSON) a
  /// [typeRelay] envelope carries; null for any other type, a user or
  /// device id out of range, or an `e` that is not an object.
  static ({int user, int device, String envelope})? parseRelay(
    String jsonStr,
  ) {
    if (_object(jsonStr) case {
      _keyType: typeRelay,
      _keyRelayUser: final int user,
      _keyRelayDevice: final int device,
      _keyRelayEnvelope: final Map<String, dynamic> envelope,
    } when _isUserId(user) && device >= 1 && device <= _maxDeviceId) {
      return (user: user, device: device, envelope: jsonEncode(envelope));
    }
    return null;
  }

  /// A quote a peer sent: dropped whole unless its sender, type and snippet
  /// are sound — it is shown and stored, never the reason a message is lost.
  /// A wire id outside the minting shape is dropped alone: the snippet still
  /// shows (a quoted message older than PR2.1 has none).
  static E2eReplyQuote? _parseReplyQuote(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final senderId = raw[_keyQuoteSender];
    final type = raw[_keyQuoteType];
    final snippet = raw[_keyQuoteSnippet];
    final wireId = raw[_keyQuoteWireId];
    if (senderId is! int || !_isUserId(senderId)) return null;
    if (type is! String || snippet is! String) return null;
    if (utf8.encode(snippet).length > maxQuoteSnippetBytes) return null;
    return (
      wireId: wireId is String && _msgIdShape.hasMatch(wireId) ? wireId : null,
      senderId: senderId,
      type: type,
      snippet: snippet,
    );
  }

  static bool _isValidTtl(int? ttl) =>
      ttl != null &&
      ttl >= kDisappearingMinSeconds &&
      ttl <= kDisappearingMaxSeconds;

  /// A user id (a Postgres int4).
  static bool _isUserId(int id) => id > 0 && id <= 0x7fffffff;

  /// [text] cut to at most [maxBytes] UTF-8 bytes, only ever between two
  /// code points.
  static String _cutToBytes(String text, int maxBytes) {
    var bytes = 0;
    var end = 0;
    for (final rune in text.runes) {
      bytes += rune < 0x80
          ? 1
          : rune < 0x800
          ? 2
          : rune < 0x10000
          ? 3
          : 4;
      if (bytes > maxBytes) return text.substring(0, end);
      end += rune < 0x10000 ? 1 : 2;
    }
    return text;
  }

  /// A [typeQueueHandoff] envelope handing over the queue [sid] and the key
  /// its seal layer expects; an accept (slice (f), E15d) carries the
  /// accepter's [profile] too (decision 55). [took]: the queues of the
  /// account handed to that the sender holds, by name (`boxQueueName`), only
  /// into a request queue: there nothing else tells the accept of a request
  /// from the handoff of somebody who does not know of its end (#381).
  static Map<String, dynamic> buildQueueHandoff({
    required String sid,
    required String sealPub,
    E2eProfile? profile,
    List<String> took = const [],
  }) => {
    _keyType: typeQueueHandoff,
    _keySid: sid,
    _keySealPub: sealPub,
    if (profile != null) _keyProfile: _profileJson(profile),
    if (took.isNotEmpty) _keyTook: took,
  };

  /// A [typeFriendRequest] envelope (E15b): our queue [sid]/[sealPub] for
  /// the account asked, and our [profile].
  static Map<String, dynamic> buildFriendRequest({
    required String sid,
    required String sealPub,
    required E2eProfile profile,
  }) => {
    _keyType: typeFriendRequest,
    _keySid: sid,
    _keySealPub: sealPub,
    _keyProfile: _profileJson(profile),
  };

  /// The queue a [typeFriendRequest] envelope offers and the profile it
  /// carries (null when absent or not sound); null for any other type or
  /// an address not spelled as the box spells a 32-byte id.
  static ({String sid, String sealPub, E2eProfile? profile})?
  parseFriendRequest(String jsonStr) {
    final envelope = _object(jsonStr);
    if (envelope == null || envelope[_keyType] != typeFriendRequest) {
      return null;
    }
    final sid = envelope[_keySid];
    final sealPub = envelope[_keySealPub];
    if (sid is! String || !_boxId32.hasMatch(sid)) return null;
    if (sealPub is! String || !_boxId32.hasMatch(sealPub)) return null;
    return (sid: sid, sealPub: sealPub, profile: _profileOf(envelope));
  }

  /// The profile `p` any envelope carries (a request, an accept's handoff);
  /// null when absent or not sound. Its photo is the end-to-end reference
  /// `av`, which may be null.
  static E2eProfile? profileOf(String jsonStr) {
    final envelope = _object(jsonStr);
    return envelope == null ? null : _profileOf(envelope);
  }

  static E2eProfile? _profileOf(Map<String, dynamic> envelope) {
    if (envelope[_keyProfile]
        case {
              _keyProfileUsername: final String username,
              _keyProfileTag: final String tag,
            } &&
            final Map<String, dynamic> raw
        when username.isNotEmpty &&
            username.length <= 64 &&
            tag.isNotEmpty &&
            tag.length <= 16) {
      return (
        username: username,
        tag: tag,
        avatar: ProfilePhotoRef.fromWire(raw[_keyProfileAvatarRef]),
      );
    }
    return null;
  }

  /// Only the end-to-end reference travels.
  static Map<String, dynamic> _profileJson(E2eProfile profile) => {
    _keyProfileUsername: profile.username,
    _keyProfileTag: profile.tag,
    if (profile.avatar != null) _keyProfileAvatarRef: profile.avatar!.toWire(),
  };

  /// A [typeProfile] envelope carrying [avatar] (a photo or the cleared
  /// state), made at its [ProfilePhotoRef.uploadedAt] when known.
  static Map<String, dynamic> buildProfile(ProfilePhotoRef avatar) => {
    _keyType: typeProfile,
    _keyProfileAvatarRef: avatar.toWire(),
    if (avatar.uploadedAt != null)
      _keySentAt: avatar.uploadedAt!.millisecondsSinceEpoch,
  };

  /// The reference a [typeProfile] envelope carries and when its file was
  /// made (null when `ts` is absent or unsound); null for any other type or
  /// a reference not spelled exactly ([ProfilePhotoRef.fromWire]).
  static ({ProfilePhotoRef avatar, DateTime? madeAt})? parseProfile(
    String jsonStr,
  ) {
    final envelope = _object(jsonStr);
    if (envelope == null || envelope[_keyType] != typeProfile) return null;
    final avatar = ProfilePhotoRef.fromWire(envelope[_keyProfileAvatarRef]);
    if (avatar == null) return null;
    final ts = envelope[_keySentAt];
    return (
      avatar: avatar,
      madeAt: ts is int && ts > 0 && ts <= _maxEpochMs
          ? DateTime.fromMillisecondsSinceEpoch(ts, isUtc: true)
          : null,
    );
  }

  /// A sibling copy of a first contact (E15e): [type] is
  /// [typeFriendRequestSent] or [typeFriendAccepted], [peer] the search
  /// answer for the other account. [offered]: the queue our request offers,
  /// by name (`boxQueueName`); with [typeFriendAccepted] that of the request
  /// they accepted, and none when it was theirs and we accepted.
  static Map<String, dynamic> buildFriendRelay(
    String type,
    Map<String, dynamic> peer, {
    String? offered,
  }) => {_keyType: type, _keyPeer: peer, _keyOffered: ?offered};

  /// The queue a [buildFriendRelay] copy says our request offers, or offered;
  /// null from a build that does not say it.
  static String? offeredQueue(String jsonStr) {
    final envelope = _object(jsonStr);
    final type = envelope?[_keyType];
    final offered = envelope?[_keyOffered];
    return (type == typeFriendRequestSent || type == typeFriendAccepted) &&
            offered is String &&
            _boxId32.hasMatch(offered)
        ? offered
        : null;
  }

  /// The queues of ours a [typeQueueHandoff] says its sender holds; empty from
  /// a build that does not say it.
  static Set<String> tookQueues(String jsonStr) {
    final envelope = _object(jsonStr);
    return {
      if (envelope?[_keyType] == typeQueueHandoff)
        if (envelope?[_keyTook] case final List<Object?> took)
          for (final name in took)
            if (name is String && _boxId32.hasMatch(name)) name,
    };
  }

  /// The search answer a [typeFriendRequestSent] or [typeFriendAccepted]
  /// envelope relays; null for any other type. Checked by its reader.
  static Map<String, dynamic>? relayedPeer(String jsonStr) {
    final envelope = _object(jsonStr);
    final type = envelope?[_keyType];
    if (type != typeFriendRequestSent && type != typeFriendAccepted) {
      return null;
    }
    final peer = envelope![_keyPeer];
    return peer is Map<String, dynamic> ? peer : null;
  }

  /// A [typeFriendDeclined] envelope: we declined [userId]'s request.
  static Map<String, dynamic> buildFriendDeclined(int userId) => {
    _keyType: typeFriendDeclined,
    _keySentTo: userId,
  };

  /// A [typeGoodbye] envelope; to a sibling it names the friend [sentTo]
  /// and whether it is a [block]. A block says whom, by [name], for a sibling
  /// that holds no record of them any more (#468).
  static Map<String, dynamic> buildGoodbye({
    int? sentTo,
    bool block = false,
    ({String username, String tag})? name,
  }) => {
    _keyType: typeGoodbye,
    _keySentTo: ?sentTo,
    if (block) _keyBlock: true,
    if (block && name != null)
      _keyPeer: {'username': name.username, 'tag': name.tag},
  };

  /// Whom [jsonStr]'s [typeGoodbye] blocks, by name; null when it is no block,
  /// or one of an app that does not say.
  static ({String username, String tag})? goodbyeName(
    String jsonStr,
  ) => switch (_object(jsonStr)) {
    {
      _keyType: typeGoodbye,
      _keyBlock: true,
      _keyPeer: {'username': final String username, 'tag': final String tag},
    }
        when username.isNotEmpty && tag.isNotEmpty =>
      (username: username, tag: tag),
    _ => null,
  };

  /// Whether [jsonStr]'s [typeGoodbye] is a block (a sibling copy only);
  /// null for any other type.
  static bool? goodbyeBlocks(String jsonStr) {
    final envelope = _object(jsonStr);
    if (envelope == null || envelope[_keyType] != typeGoodbye) return null;
    return envelope[_keyBlock] == true;
  }

  /// A [typeTimer] envelope: the chat's timer [ttl] (null = off) as set at
  /// [sentAt]; a sibling copy names the peer in [sentTo].
  static Map<String, dynamic> buildTimer({
    required int? ttl,
    required DateTime sentAt,
    int? sentTo,
  }) => {
    _keyType: typeTimer,
    _keyTtl: ttl,
    _keySentAt: sentAt.millisecondsSinceEpoch,
    _keySentTo: ?sentTo,
  };

  /// The setting a [typeTimer] envelope carries; null for any other type,
  /// a `ttl` outside the timer sheet's range, or no sound `ts`.
  static ({int? ttl, DateTime sentAt})? parseTimer(String jsonStr) {
    final envelope = _object(jsonStr);
    if (envelope case {
      _keyType: typeTimer,
      _keyTtl: final int? ttl,
      _keySentAt: final int ts,
    } when (ttl == null || _isValidTtl(ttl)) && ts > 0 && ts <= _maxEpochMs) {
      return (
        ttl: ttl,
        sentAt: DateTime.fromMillisecondsSinceEpoch(ts, isUtc: true),
      );
    }
    return null;
  }

  /// A [typeListUpdate] envelope carrying this account's device list [auth].
  static Map<String, dynamic> buildListUpdate(Map<String, dynamic> auth) => {
    _keyType: typeListUpdate,
    _keyAuth: auth,
  };

  /// A [typeQueueHandoffAck] envelope acknowledging the handed-over [sid].
  static Map<String, dynamic> buildQueueHandoffAck({required String sid}) => {
    _keyType: typeQueueHandoffAck,
    _keySid: sid,
  };

  /// A box message action envelope (item 4, E19a/E19e): `t`, the target
  /// `tg: {s, w}`, the sender's `ts`, and per type the reaction's `e`, the
  /// `on` of a reaction or pin, an edit's new `content`; a SENT COPY names
  /// the peer in [sentTo]. Never a `msgId`: an action is not a message.
  static Map<String, dynamic> buildAction(
    String type, {
    required int targetSender,
    required String targetWire,
    required DateTime sentAt,
    String? emoji,
    bool? on,
    String content = '',
    int? sentTo,
    Map<String, dynamic>? senderListInfo,
  }) => {
    _keyType: type,
    _keySentAt: sentAt.millisecondsSinceEpoch,
    _keyTarget: {_keyTargetSender: targetSender, _keyTargetWire: targetWire},
    if (type == typeEdit) _keyContent: content,
    _keyEmoji: ?emoji,
    _keyOn: ?on,
    _keySentTo: ?sentTo,
    if (senderListInfo != null && senderListInfo.isNotEmpty)
      _keySenderListInfo: senderListInfo,
  };

  /// [json], an action's envelope built without it, with [senderListInfo].
  static String withListInfo(
    String json,
    Map<String, dynamic> senderListInfo,
  ) => jsonEncode({
    ...jsonDecode(json) as Map<String, dynamic>,
    if (senderListInfo.isNotEmpty) _keySenderListInfo: senderListInfo,
  });

  /// The action a peer's envelope carries; null — the whole action dropped
  /// — for any other type or a target, emoji or `on` that is not sound. An
  /// edit's words are [parse]'s `content`, its time `sentAt`.
  static E2eBoxAction? parseAction(String jsonStr) {
    final envelope = _object(jsonStr);
    final type = envelope?[_keyType];
    if (envelope == null || type is! String || !actionTypes.contains(type)) {
      return null;
    }
    final target = envelope[_keyTarget];
    if (target is! Map<String, dynamic>) return null;
    final sender = target[_keyTargetSender];
    final wire = target[_keyTargetWire];
    if (sender is! int || !_isUserId(sender)) return null;
    if (wire is! String || !_msgIdShape.hasMatch(wire)) return null;
    final on = envelope[_keyOn];
    if ((type == typeReact || type == typePin) && on is! bool) return null;
    final emoji = envelope[_keyEmoji];
    if (type == typeReact &&
        (emoji is! String ||
            emoji.isEmpty ||
            utf8.encode(emoji).length > maxReactionEmojiBytes)) {
      return null;
    }
    return (
      type: type,
      targetSender: sender,
      targetWire: wire,
      emoji: type == typeReact ? emoji as String : null,
      on: on is bool ? on : null,
    );
  }

  /// A [typeReceipt] envelope naming [wireIds] — 1 to [maxReceiptWireIds];
  /// anything else throws a [RangeError].
  static Map<String, dynamic> buildReceipt(
    E2eReceiptKind kind,
    List<String> wireIds,
  ) {
    RangeError.checkValueInInterval(
      wireIds.length,
      1,
      maxReceiptWireIds,
      'wireIds.length',
    );
    return {_keyType: typeReceipt, _keyKind: kind.wire, _keyWireIds: wireIds};
  }

  /// A [typeAlive] envelope.
  static Map<String, dynamic> buildAlive() => {_keyType: typeAlive};

  /// The receipt a peer's envelope carries; null — dropped whole — for any
  /// other type, an unknown kind, or a `w` that is not 1 to
  /// [maxReceiptWireIds] ids each in the wire-id shape.
  static E2eReceipt? parseReceipt(String jsonStr) {
    if (_object(jsonStr) case {
      _keyType: typeReceipt,
      _keyKind: final String k,
      _keyWireIds: final List<dynamic> w,
    } when w.isNotEmpty && w.length <= maxReceiptWireIds) {
      final kind = E2eReceiptKind.values.where((v) => v.wire == k).firstOrNull;
      if (kind == null) return null;
      final wireIds = <String>[];
      for (final id in w) {
        if (id is! String || !_msgIdShape.hasMatch(id)) return null;
        wireIds.add(id);
      }
      return (kind: kind, wireIds: wireIds);
    }
    return null;
  }

  /// A [typeTyping] envelope.
  static Map<String, dynamic> buildTyping(
    E2eTypingKind kind, {
    required bool on,
  }) => {_keyType: typeTyping, _keyKind: kind.wire, _keyOn: on};

  /// The typing frame a peer's envelope carries; null for any other type,
  /// an unknown kind or an `on` that is not a bool.
  static E2eTyping? parseTyping(String jsonStr) {
    if (_object(jsonStr) case {
      _keyType: typeTyping,
      _keyKind: final String k,
      _keyOn: final bool on,
    }) {
      final kind = E2eTypingKind.values.where((v) => v.wire == k).firstOrNull;
      return kind == null ? null : (kind: kind, on: on);
    }
    return null;
  }

  /// The address a [typeQueueHandoff] envelope carries; null for any other
  /// type or an address not spelled as the box spells a 32-byte id — a
  /// sibling's claim is stored and later sent to, so it is never guessed at.
  static ({String sid, String sealPub})? parseQueueHandoff(String jsonStr) {
    final envelope = _object(jsonStr);
    if (envelope == null || envelope[_keyType] != typeQueueHandoff) return null;
    final sid = envelope[_keySid];
    final sealPub = envelope[_keySealPub];
    if (sid is! String || !_boxId32.hasMatch(sid)) return null;
    if (sealPub is! String || !_boxId32.hasMatch(sealPub)) return null;
    return (sid: sid, sealPub: sealPub);
  }

  /// The sid a [typeQueueHandoffAck] envelope acknowledges; null otherwise.
  static String? parseQueueHandoffAck(String jsonStr) {
    final envelope = _object(jsonStr);
    if (envelope == null || envelope[_keyType] != typeQueueHandoffAck) {
      return null;
    }
    final sid = envelope[_keySid];
    return sid is String && _boxId32.hasMatch(sid) ? sid : null;
  }

  /// The device list a [typeListUpdate] envelope carries (E50b); null for
  /// any other type, or one not carried as an object. What it holds is
  /// checked by the adoption, never here.
  static Map<String, dynamic>? carriedDeviceList(String jsonStr) {
    final envelope = _object(jsonStr);
    if (envelope == null || envelope[_keyType] != typeListUpdate) return null;
    final auth = envelope[_keyAuth];
    return auth is Map<String, dynamic> ? auth : null;
  }

  static Map<String, dynamic>? _object(String jsonStr) {
    try {
      final decoded = jsonDecode(jsonStr);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  static bool _areValidMediaDimensions(Object? width, Object? height) =>
      width is int &&
      height is int &&
      width > 0 &&
      height > 0 &&
      width <= _maximumMediaDimension &&
      height <= _maximumMediaDimension;
}

import '../../models/profile_photo.dart';
import '../../models/user_model.dart';
import '../../utils/message_ids.dart';

/// Where a peer stands with this account. Exactly one per record.
///
/// [former]: a server list stopped naming the peer, but the record holds
/// queue material no server can re-supply ([ContactRecord.queues] private
/// halves, [ContactRecord.outbound] send addresses). Absence from a list is
/// INFERRED, not an event, so the record is kept, hidden from every list, and
/// becomes whatever the next list names it again. A build older than
/// metadata-privacy PR1.2 cannot read this state: it counts the row
/// undetermined (and its contact backup then refuses to upload).
enum ContactState { friend, pendingIn, pendingOut, blocked, former }

/// An inbound queue THIS device owns for the peer (design §4.2): the peer's
/// devices send into it, this device alone can subscribe / ack / delete it.
/// Private halves never leave the device — this record is the only copy.
///
/// Binary fields are base64url, no padding: [rid]/[sid] 32 B and [nid] 16 B
/// as the box answered `createQueue`; [authPriv] the Ed25519 key as
/// seed(32) ‖ public(32) (`BoxAuthKey.bytes`); [sealPriv]/[sealPub] raw
/// 32-byte X25519 halves (`QueueSealKeyPair`). Frozen: PR2.3 backs these
/// bytes up verbatim, so a representation change is a backup-format break.
class ContactQueue {
  const ContactQueue({
    required this.rid,
    required this.sid,
    required this.nid,
    required this.authPriv,
    required this.sealPriv,
    required this.sealPub,
    this.ackedBy = const [],
    this.handedAt = const {},
    this.takenBy = const [],
    this.retiredAt,
    this.quietCleared = const [],
  });

  factory ContactQueue.fromJson(Map<String, dynamic> j) => ContactQueue(
    rid: j['rid'] as String,
    sid: j['sid'] as String,
    nid: j['nid'] as String,
    authPriv: j['authPriv'] as String,
    sealPriv: j['sealPriv'] as String,
    sealPub: j['sealPub'] as String,
    ackedBy: [
      for (final d in j['ackedBy'] as List<dynamic>? ?? const [])
        if (d is int) d,
    ],
    handedAt: {
      for (final MapEntry(:key, :value)
          in (j['handedAt'] as Map<String, dynamic>? ?? const {}).entries)
        if (int.tryParse(key) case final int device when value is int)
          device: DateTime.fromMillisecondsSinceEpoch(value, isUtc: true),
    },
    takenBy: [
      ...{
        for (final d in j['tb'] as List<dynamic>? ?? const [])
          if (d is int) d,
        for (final d in j['ackedBy'] as List<dynamic>? ?? const [])
          if (d is int) d,
        for (final key
            in (j['handedAt'] as Map<String, dynamic>? ?? const {}).keys)
          if (int.tryParse(key) case final int device) device,
      },
    ],
    retiredAt: j['retiredAt'] is int
        ? DateTime.fromMillisecondsSinceEpoch(
            j['retiredAt'] as int,
            isUtc: true,
          )
        : null,
    quietCleared: [
      for (final d in j['qs'] as List<dynamic>? ?? const [])
        if (d is int) d,
    ],
  );

  final String rid;
  final String sid;
  final String nid;
  final String authPriv;
  final String sealPriv;
  final String sealPub;

  /// The peer's device ids that acknowledged this queue's handoff (item 5,
  /// E20e): the migration hands it again ([handedAt] paces that) to every live
  /// device of the peer NOT named here. Additive to the frozen shape above:
  /// a build that predates it drops the key on its next write, which only
  /// costs one more handoff.
  final List<int> ackedBy;

  /// When this queue was last handed to each of the peer's devices that has
  /// not acknowledged it (item 5, review): a handoff to a device that never
  /// answers is sent again only after `kFriendHandoffResend`, since every
  /// one is a blob left in that device's queue. Additive, like [ackedBy].
  final Map<int, DateTime> handedAt;

  /// Every device of the peer that EVER acknowledged or was handed this queue
  /// (review 3, P1/P2-2): it may still write into it, so a retired queue is
  /// not deleted while a live one of them has not taken the lead, and a
  /// revoke of one rotates our lead away. Never cleared by
  /// [withoutHandoffState] (an anchor move, a re-announce), which only makes
  /// our handoff due again. A record written before this field reads it as
  /// the union of [ackedBy] and [handedAt]. Additive (`tb`).
  final List<int> takenBy;

  /// When this queue stopped being the one handed out, because the peer
  /// revoked a device that held it (slice (e), E50e): a newer queue leads
  /// [ContactRecord.queues], and this one stays subscribed and read until
  /// the box TTL has passed, then is deleted. Null for the current queue.
  /// Additive, like [ackedBy].
  final DateTime? retiredAt;

  /// The devices whose ACK the upgrade one-shot's re-announce cleared
  /// (review 4, P2-1) and that no handoff or ack has covered since: a handoff to one
  /// is made only on a session that is usable with what is held, by ANY
  /// pass and after a restart too, so the one-shot never makes a session
  /// (a bundle fetch) a later ordinary pass would. Ended by a handoff or an
  /// ack of the device ([withHanded], [withAck]) and by a plain
  /// [withoutHandoffState] (an anchor move, a re-mint: its own fetches). A
  /// record written before this field reads it empty. Additive (`qs`).
  final List<int> quietCleared;

  /// This queue, retired at [at] (E50e).
  ContactQueue retired(DateTime at) => ContactQueue(
    rid: rid,
    sid: sid,
    nid: nid,
    authPriv: authPriv,
    sealPriv: sealPriv,
    sealPub: sealPub,
    ackedBy: ackedBy,
    handedAt: handedAt,
    takenBy: takenBy,
    retiredAt: at,
    quietCleared: quietCleared,
  );

  /// This queue, acknowledged by the peer's [deviceId] as well.
  ContactQueue withAck(int deviceId) => ackedBy.contains(deviceId)
      ? this
      : _with(
          ackedBy: [...ackedBy, deviceId],
          takenBy: _taken(deviceId),
          quietCleared: _unquiet(deviceId),
        );

  /// This queue, handed to the peer's [deviceId] at [at].
  ContactQueue withHanded(int deviceId, DateTime at) => _with(
    handedAt: {...handedAt, deviceId: at},
    takenBy: _taken(deviceId),
    quietCleared: _unquiet(deviceId),
  );

  List<int> _taken(int deviceId) =>
      takenBy.contains(deviceId) ? takenBy : [...takenBy, deviceId];

  List<int> _unquiet(int deviceId) => quietCleared.contains(deviceId)
      ? [
          for (final d in quietCleared)
            if (d != deviceId) d,
        ]
      : quietCleared;

  /// This queue, its last handoff to the peer's [deviceId] forgotten: that
  /// device is heard from, so the day between handoffs no longer applies.
  ContactQueue withoutHanded(int deviceId) => handedAt.containsKey(deviceId)
      ? _with(handedAt: {...handedAt}..remove(deviceId))
      : this;

  /// This queue as never handed or acknowledged by any device: the peer's
  /// identity moved, so what it acknowledged under the old one proves
  /// nothing and our handoff is due again. [quiet]: the upgrade one-shot,
  /// which clears and records in [quietCleared] only the devices that had
  /// ACKED (without it they are never due again); a device handed and not
  /// acked keeps its [handedAt], so its ordinary resend a day later, with
  /// that pass's own fetch and lookup, is untouched (review 5, P2-A).
  /// Otherwise that set is dropped too.
  ContactQueue withoutHandoffState({bool quiet = false}) {
    final cleared = ackedBy.isNotEmpty || handedAt.isNotEmpty;
    if (quiet) {
      return ackedBy.isEmpty
          ? this
          : _with(
              ackedBy: const [],
              handedAt: {
                for (final e in handedAt.entries)
                  if (!ackedBy.contains(e.key)) e.key: e.value,
              },
              quietCleared: [
                ...{...quietCleared, ...ackedBy},
              ],
            );
    }
    return !cleared && quietCleared.isEmpty
        ? this
        : _with(ackedBy: const [], handedAt: const {}, quietCleared: const []);
  }

  ContactQueue _with({
    List<int>? ackedBy,
    Map<int, DateTime>? handedAt,
    List<int>? takenBy,
    List<int>? quietCleared,
  }) =>
      ContactQueue(
        rid: rid,
        sid: sid,
        nid: nid,
        authPriv: authPriv,
        sealPriv: sealPriv,
        sealPub: sealPub,
        ackedBy: ackedBy ?? this.ackedBy,
        handedAt: handedAt ?? this.handedAt,
        takenBy: takenBy ?? this.takenBy,
        retiredAt: retiredAt,
        quietCleared: quietCleared ?? this.quietCleared,
      );

  Map<String, dynamic> toJson() => {
    'rid': rid,
    'sid': sid,
    'nid': nid,
    'authPriv': authPriv,
    'sealPriv': sealPriv,
    'sealPub': sealPub,
    if (ackedBy.isNotEmpty) 'ackedBy': ackedBy,
    if (takenBy.isNotEmpty) 'tb': takenBy,
    if (quietCleared.isNotEmpty) 'qs': quietCleared,
    if (handedAt.isNotEmpty)
      'handedAt': {
        for (final MapEntry(:key, :value) in handedAt.entries)
          '$key': value.millisecondsSinceEpoch,
      },
    if (retiredAt != null) 'retiredAt': retiredAt!.millisecondsSinceEpoch,
  };
}

/// How to reach ONE of the peer's devices: the send capability for the queue
/// that device created for us, and the key its seal layer expects.
///
/// [relays]: that device said it relays our box messages to the siblings
/// we could not address (`rl`, decision 101 A), so a message addressed to
/// it covers the account. Learned from its frames, so the contact backup
/// drops it ([ContactRecord.toBackupJson]): a capability learned must not
/// move the backup's `rev`.
///
/// [idk]: the account identity (base64) that authenticated the frame this
/// address was learned from. REQUIRED so no rebuild can drop it silently;
/// null only for an address not yet migrated, or learned before the friend's
/// anchor was pinned (it is tagged at its first pin). The contact backup
/// carries it. Nothing reads it to decide a send yet.
class ContactOutbound {
  const ContactOutbound({
    required this.peerDeviceId,
    required this.sid,
    required this.sealPub,
    required this.idk,
    this.relays = false,
  });

  factory ContactOutbound.fromJson(Map<String, dynamic> j) => ContactOutbound(
    peerDeviceId: j['peerDeviceId'] as int,
    sid: j['sid'] as String,
    sealPub: j['sealPub'] as String,
    idk: j[idkKey] as String?,
    relays: j[relaysKey] == true,
  );

  /// Its key: [ContactRecord.toBackupJson] drops it.
  static const String relaysKey = 'rl';

  /// The key of [idk] in the JSON.
  static const String idkKey = 'idk';

  final int peerDeviceId;
  final String sid;
  final String sealPub;
  final String? idk;
  final bool relays;

  /// A copy with the named fields replaced; [idk] cannot be cleared, only
  /// kept or set.
  ContactOutbound copyWith({String? idk, bool? relays}) => ContactOutbound(
    peerDeviceId: peerDeviceId,
    sid: sid,
    sealPub: sealPub,
    idk: idk ?? this.idk,
    relays: relays ?? this.relays,
  );

  Map<String, dynamic> toJson() => {
    'peerDeviceId': peerDeviceId,
    'sid': sid,
    'sealPub': sealPub,
    if (idk != null) idkKey: idk,
    if (relays) relaysKey: true,
  };
}

/// A first contact's request THIS device holds undecrypted until the
/// accept-time check (metadata-privacy slice (f), E15c): libsignal's PreKey
/// decrypt would pin whatever identity key the frame brings, so its bytes
/// wait here. [signal] is `"{type}:{base64}"`, readable by this device alone
/// (the requester sealed one per device), so no backup carries it.
class KeptRequest {
  const KeptRequest({
    required this.deviceId,
    required this.signal,
    required this.at,
    this.localId,
    this.claim,
  });

  /// Null for a shape this build cannot read: the request is then absent.
  static KeptRequest? fromJson(Object? raw) => switch (raw) {
    {
      'dev': final int deviceId,
      'sig': final String signal,
      'at': final int at,
    } =>
      KeptRequest(
        deviceId: deviceId,
        signal: signal,
        at: DateTime.fromMillisecondsSinceEpoch(at, isUtc: true),
        localId: (raw as Map)['lid'] as int?,
        claim: switch (raw) {
          {'u': final String username, 'g': final String tag} => (
            username: username,
            tag: tag,
          ),
          _ => null,
        },
      ),
    _ => null,
  };

  /// The requesting device.
  final int deviceId;
  final String signal;

  /// When this device took the frame in.
  final DateTime at;

  /// The local id its delivery was journaled under: the key its decrypt's
  /// plaintext is replayed under, so an accept that fails after the
  /// decrypt reads it again instead of a spent ratchet (review).
  final int? localId;

  /// The handle this frame claims, unauthenticated like the frame: a
  /// later frame never renames the record, so the accept looks each
  /// distinct claim up until one answer names the account (review).
  final ({String username, String tag})? claim;

  Map<String, dynamic> toJson() => {
    'dev': deviceId,
    'sig': signal,
    'at': at.millisecondsSinceEpoch,
    'lid': ?localId,
    if (claim case final c?) ...{'u': c.username, 'g': c.tag},
  };
}

/// How a friendship made over the box began (metadata-privacy slice (f),
/// decisions 52–55): its presence is what marks the record as one the server
/// knows nothing of — its chat is `localConversationIdFor(userId)`, and no
/// server list may sweep it (E15g).
///
/// [at]: when the request was sent or first received; a pending one ends 30 d
/// later (E15i). [addresses]: each peer device's REQUEST queue from the
/// search answer ([ContactOutbound.sid] is the request sid) — where the
/// handoff pass reaches a device no queue handoff came from yet, since the
/// server's friends list never names this peer. [kept]: requests held
/// undecrypted on the receiving device ([KeptRequest]). [bundles]: each peer
/// device's pre-key bundle as a search answer served it, WITHOUT its
/// one-time pre-key — what a session with that device is built from, since
/// a bundle fetch would name the pair to the server (E15b/E15e).
class ContactBoxOrigin {
  const ContactBoxOrigin({
    required this.at,
    this.addresses = const [],
    this.kept = const [],
    this.bundles = const {},
    this.offered,
  });

  /// Null for a shape this build cannot read.
  static ContactBoxOrigin? fromJson(Object? raw) {
    if (raw case {'at': final int at}) {
      final json = raw as Map<String, dynamic>;
      return ContactBoxOrigin(
        at: DateTime.fromMillisecondsSinceEpoch(at, isUtc: true),
        addresses: [
          for (final a in json['addr'] as List<dynamic>? ?? const [])
            ContactOutbound.fromJson(a as Map<String, dynamic>),
        ],
        kept: [
          for (final k in json['kept'] as List<dynamic>? ?? const [])
            ?KeptRequest.fromJson(k),
        ],
        bundles: {
          if (json['bundles'] case final Map<String, dynamic> bundles)
            for (final MapEntry(:key, :value) in bundles.entries)
              if ((int.tryParse(key), value) case (
                final int deviceId,
                final Map<String, dynamic> bundle,
              ))
                deviceId: bundle,
        },
        offered: json[offeredKey] is String ? json[offeredKey] as String : null,
      );
    }
    return null;
  }

  static const String keptKey = 'kept';
  static const String offeredKey = 'offered';

  final DateTime at;
  final List<ContactOutbound> addresses;
  final List<KeptRequest> kept;
  final Map<int, Map<String, dynamic>> bundles;

  /// The queue ANOTHER device of ours offered in its request to this account,
  /// by name (`boxQueueName`): who names it back has accepted (#381). Of a
  /// friend it is the request of ours the friendship began with, whichever
  /// device asked, for the end to note it (`ContactStoreEnded.isOver`). This
  /// device's own: the server's copy of the contacts does not carry it
  /// ([ContactRecord.toBackupJson]). A build before it drops it, and this device
  /// then hears of the accept from the one that asked.
  final String? offered;

  Map<String, dynamic> toJson() => {
    'at': at.millisecondsSinceEpoch,
    offeredKey: ?offered,
    if (addresses.isNotEmpty) 'addr': [for (final a in addresses) a.toJson()],
    if (kept.isNotEmpty) keptKey: [for (final k in kept) k.toJson()],
    if (bundles.isNotEmpty)
      'bundles': {
        for (final MapEntry(:key, :value) in bundles.entries) '$key': value,
      },
  };

  ContactBoxOrigin copyWith({
    List<ContactOutbound>? addresses,
    List<KeptRequest>? kept,
    Map<int, Map<String, dynamic>>? bundles,
  }) => ContactBoxOrigin(
    at: at,
    addresses: addresses ?? this.addresses,
    kept: kept ?? this.kept,
    bundles: bundles ?? this.bundles,
    offered: offered,
  );
}

/// The chat's E2E pin (metadata-privacy item 4, decision 45, E19f): ONE
/// last-writer-wins register — the pinned message as its sender and wire id
/// (`(s, w)` names the same box message on every device), or none, written
/// at [at], the action's clamped send time. A pin and an unpin travel from
/// the peer's queue and from a sibling's self-queue with no order between
/// the two, so [supersedes] is a total order every device applies alike.
class BoxPin {
  const BoxPin({required this.at, this.senderId, this.wireId});

  /// Null for a shape this build cannot read: the register is then empty.
  static BoxPin? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final ts = raw['ts'];
    final s = raw['s'];
    final w = raw['w'];
    if (ts is! int || (s == null) != (w == null)) return null;
    if (s != null && (s is! int || w is! String)) return null;
    return BoxPin(
      at: DateTime.fromMillisecondsSinceEpoch(ts, isUtc: true),
      senderId: s as int?,
      wireId: w as String?,
    );
  }

  final DateTime at;
  final int? senderId;
  final String? wireId;

  bool get pinned => senderId != null && wireId != null;

  /// The pinned message, or null when unpinned.
  ({int senderId, String wireId})? get wire =>
      pinned ? (senderId: senderId!, wireId: wireId!) : null;

  bool names(({int senderId, String wireId}) message) => wire == message;

  /// Whether this write replaces [current]: a newer [at] wins; on a tie an
  /// unpin beats a pin, then the greater `s:w` wins; an equal write changes
  /// nothing.
  bool supersedes(BoxPin? current) {
    if (current == null) return true;
    final byTime = at.compareTo(current.at);
    if (byTime != 0) return byTime > 0;
    if (pinned != current.pinned) return !pinned;
    if (!pinned) return false;
    return '$senderId:$wireId'.compareTo(
          '${current.senderId}:${current.wireId}',
        ) >
        0;
  }

  Map<String, dynamic> toJson() => {
    's': ?senderId,
    'w': ?wireId,
    'ts': at.millisecondsSinceEpoch,
  };
}

/// Per-contact settings that used to live only on the server's
/// `conversations` row. Local from now on; the server copy still overwrites
/// while the old path exists. [boxPin] is the exception: it is E2E and only
/// the devices write it (item 4).
class ContactSettings {
  const ContactSettings({
    this.disappearingTimer,
    this.muted = false,
    this.mutedUntil,
    this.pinnedMessageId,
    this.boxPin,
    this.timerAt,
    this.chatHidden = false,
  });

  factory ContactSettings.fromJson(Map<String, dynamic> j) => ContactSettings(
    disappearingTimer: j['disappearingTimer'] as int?,
    muted: j['muted'] as bool? ?? false,
    mutedUntil: j['mutedUntil'] == null
        ? null
        : DateTime.parse(j['mutedUntil'] as String),
    pinnedMessageId: j['pinnedMessageId'] as int?,
    boxPin: BoxPin.fromJson(j[boxPinKey]),
    timerAt: switch (j['timerAt']) {
      final int ms => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
      _ => null,
    },
    chatHidden: j['chatHidden'] as bool? ?? false,
  );

  /// Seconds; null = off.
  final int? disappearingTimer;
  final bool muted;
  final DateTime? mutedUntil;
  final int? pinnedMessageId;

  /// The chat's E2E pin register ([BoxPin]); null = never written.
  final BoxPin? boxPin;

  /// When [disappearingTimer] was last set, for a chat made over the box
  /// only (slice (f), E15k): the setting travels between the devices, and
  /// the latest write wins, as the E2E pin does. Null: never set over the
  /// box.
  final DateTime? timerAt;

  /// A chat made over the box that the user deleted on this device (slice
  /// (f), decision 52): its history went, and the row stays out of the
  /// list until its next message or the user opens it again. A server
  /// chat's delete is the server's.
  final bool chatHidden;

  /// Its key: [ContactRecord.toBackupJson] drops it (E19f).
  static const String boxPinKey = 'boxPin';

  Map<String, dynamic> toJson() => {
    if (disappearingTimer != null) 'disappearingTimer': disappearingTimer,
    if (muted) 'muted': true,
    if (mutedUntil != null) 'mutedUntil': mutedUntil!.toIso8601String(),
    if (pinnedMessageId != null) 'pinnedMessageId': pinnedMessageId,
    if (boxPin != null) boxPinKey: boxPin!.toJson(),
    if (timerAt != null) 'timerAt': timerAt!.millisecondsSinceEpoch,
    if (chatHidden) 'chatHidden': true,
  };

  ContactSettings copyWith({
    int? disappearingTimer,
    bool clearDisappearingTimer = false,
    bool? muted,
    DateTime? mutedUntil,
    bool clearMutedUntil = false,
    int? pinnedMessageId,
    bool clearPinnedMessageId = false,
    BoxPin? boxPin,
    DateTime? timerAt,
    bool? chatHidden,
  }) => ContactSettings(
    disappearingTimer: clearDisappearingTimer
        ? null
        : disappearingTimer ?? this.disappearingTimer,
    muted: muted ?? this.muted,
    mutedUntil: clearMutedUntil ? null : mutedUntil ?? this.mutedUntil,
    pinnedMessageId: clearPinnedMessageId
        ? null
        : pinnedMessageId ?? this.pinnedMessageId,
    boxPin: boxPin ?? this.boxPin,
    timerAt: timerAt ?? this.timerAt,
    chatHidden: chatHidden ?? this.chatHidden,
  );
}

/// Server-side ids the old path still needs to address this contact. Every
/// field goes with Phase 4; kept in one place so the deletion is one line.
class ContactLegacy {
  const ContactLegacy({
    this.conversationId,
    this.conversationCreatedAt,
    this.requestId,
    this.requestCreatedAt,
  });

  factory ContactLegacy.fromJson(Map<String, dynamic> j) => ContactLegacy(
    conversationId: j['conversationId'] as int?,
    conversationCreatedAt: j['conversationCreatedAt'] == null
        ? null
        : DateTime.parse(j['conversationCreatedAt'] as String),
    requestId: j['requestId'] as int?,
    requestCreatedAt: j['requestCreatedAt'] == null
        ? null
        : DateTime.parse(j['requestCreatedAt'] as String),
  );

  final int? conversationId;
  final DateTime? conversationCreatedAt;
  final int? requestId;
  final DateTime? requestCreatedAt;

  Map<String, dynamic> toJson() => {
    if (conversationId != null) 'conversationId': conversationId,
    if (conversationCreatedAt != null)
      'conversationCreatedAt': conversationCreatedAt!.toIso8601String(),
    if (requestId != null) 'requestId': requestId,
    if (requestCreatedAt != null)
      'requestCreatedAt': requestCreatedAt!.toIso8601String(),
  };

  ContactLegacy copyWith({
    int? conversationId,
    bool clearConversation = false,
    DateTime? conversationCreatedAt,
    int? requestId,
    bool clearRequest = false,
    DateTime? requestCreatedAt,
  }) => ContactLegacy(
    conversationId: clearConversation
        ? null
        : conversationId ?? this.conversationId,
    conversationCreatedAt: clearConversation
        ? null
        : conversationCreatedAt ?? this.conversationCreatedAt,
    requestId: clearRequest ? null : requestId ?? this.requestId,
    requestCreatedAt: clearRequest
        ? null
        : requestCreatedAt ?? this.requestCreatedAt,
  );
}

/// What a person is called, where no record of them says so.
typedef ContactName = ({String username, String tag});

/// One contact, whole: who they are, where we stand, how to reach them, and
/// the queue material only this device holds. ONE record = ONE loss domain —
/// there is no state where a friend is known but unreachable, or reachable
/// but unknown.
///
/// Format `v: 1`. Readers must reject a higher `v` (skip the record, keep the
/// rest) rather than guess.
class ContactRecord {
  const ContactRecord({
    required this.userId,
    required this.username,
    required this.tag,
    required this.state,
    this.avatar,
    this.devices = const [],
    this.outbound = const [],
    this.settings = const ContactSettings(),
    this.queues = const [],
    this.legacy = const ContactLegacy(),
    this.boxOrigin,
    this.reannounced = true,
  });

  factory ContactRecord.fromUser(UserModel user, ContactState state) =>
      ContactRecord(
        userId: user.id,
        username: user.username,
        tag: user.tag,
        avatar: user.avatar,
        state: state,
      );

  /// Throws [FormatException] on a shape this version cannot read. Callers
  /// treat that as UNDETERMINED for this one record, never as "no contact".
  factory ContactRecord.fromJson(Map<String, dynamic> j) {
    final v = j['v'] as int?;
    if (v == null || v > currentVersion) {
      throw FormatException('contact record v=$v unsupported');
    }
    return ContactRecord(
      userId: j['userId'] as int,
      username: j['username'] as String,
      tag: j['tag'] as String,
      avatar: ProfilePhotoRef.fromWire(j['avatar']),
      state: ContactState.values.byName(j['state'] as String),
      devices: (j['devices'] as List<dynamic>? ?? const [])
          .map((d) => d as int)
          .toList(growable: false),
      outbound: (j['outbound'] as List<dynamic>? ?? const [])
          .map((o) => ContactOutbound.fromJson(o as Map<String, dynamic>))
          .toList(growable: false),
      settings: ContactSettings.fromJson(
        j['settings'] as Map<String, dynamic>? ?? const {},
      ),
      queues: (j['queues'] as List<dynamic>? ?? const [])
          .map((q) => ContactQueue.fromJson(q as Map<String, dynamic>))
          .toList(growable: false),
      legacy: ContactLegacy.fromJson(
        j['legacy'] as Map<String, dynamic>? ?? const {},
      ),
      boxOrigin: ContactBoxOrigin.fromJson(j['box']),
      reannounced: j['ra'] == true,
    );
  }

  static const int currentVersion = 1;

  final int userId;
  final String username;
  final String tag;

  /// The photo this contact sent end to end (decision 138), at the highest
  /// counter seen; null until it sends one. A restored backup keeps the
  /// reference but not the file: initials until the contact's next re-send.
  final ProfilePhotoRef? avatar;
  final ContactState state;

  /// The peer's device ids as last learned (design §4.2 announcements will
  /// keep this current; today the server list does).
  final List<int> devices;
  final List<ContactOutbound> outbound;
  final ContactSettings settings;
  final List<ContactQueue> queues;
  final ContactLegacy legacy;

  /// Set when the friendship was made over the box (slice (f)); null for
  /// every friendship the server knows of.
  final ContactBoxOrigin? boxOrigin;

  /// This record's queues were handed to the friend under THIS build's rules
  /// (the one-time re-announce after the upgrade, decision B). A record a
  /// build before it wrote reads false; a record created by this build is
  /// born true. Cleared handoff state and this flag go in ONE write
  /// (`ContactStore.reannounceOwn`), so a kill can neither lose the
  /// re-announce nor repeat it. Device-local: the backup drops it.
  final bool reannounced;

  /// The chat of this contact: its server conversation, else — a friendship
  /// made over the box (owner decision 52) — its local id. The contact
  /// backup keeps only the server chat id of `legacy` (decision 107).
  int? get chatId =>
      legacy.conversationId ??
      (boxOrigin == null ? null : localConversationIdFor(userId));

  /// The chat a box delivery of this contact belongs to: [chatId], but a chat
  /// the box made counts only while they are a friend. Asked for a pending or
  /// a blocked person, [chatId] would name a chat to read into, or to purge.
  int? get boxChatId =>
      state == ContactState.friend ? chatId : legacy.conversationId;

  /// Whether the box carries this relationship: it was made there, or queue
  /// material is held either way (our keys handed to the peer, or the peer's
  /// send addresses). A server list cannot name such a record into or out of
  /// existence: its end arrives as a box `goodbye` (Phase 4 step 1,
  /// decision 107), and a sweep would turn it `former`, whose frames the
  /// inbox drops unread (`BoxInbox`).
  bool get onBoxRoute =>
      boxOrigin != null || queues.isNotEmpty || outbound.isNotEmpty;

  ContactName get name => (username: username, tag: tag);

  /// Whether this and [other], two looks at one person, are the same friendship
  /// or the same request, and not one that ended with a new one in its place.
  /// In milliseconds: the disk keeps no more of when it began.
  bool sameContactAs(ContactRecord other) =>
      state == other.state &&
      boxOrigin?.at.millisecondsSinceEpoch ==
          other.boxOrigin?.at.millisecondsSinceEpoch;

  /// Whether [rid] is one of this device's queues for this contact now. No
  /// queue serves two friendships, so a frame that came on another one is of
  /// a friendship that ended.
  bool holdsQueue(String rid) => queues.any((q) => q.rid == rid);

  /// Whether this is a request pending over the box in [state] (`pendingIn` or
  /// `pendingOut`): no request the server carries.
  bool isBoxRequest(ContactState state) =>
      this.state == state && boxOrigin != null && legacy.requestId == null;

  Map<String, dynamic> toJson() => {
    'v': currentVersion,
    'userId': userId,
    'username': username,
    'tag': tag,
    if (avatar != null) 'avatar': avatar!.toWire(),
    'state': state.name,
    if (devices.isNotEmpty) 'devices': devices,
    if (outbound.isNotEmpty)
      'outbound': outbound.map((o) => o.toJson()).toList(),
    'settings': settings.toJson(),
    if (queues.isNotEmpty) 'queues': queues.map((q) => q.toJson()).toList(),
    'legacy': legacy.toJson(),
    if (boxOrigin != null) 'box': boxOrigin!.toJson(),
    if (reannounced) 'ra': true,
  };

  /// The half of this record another device of the same account could hold —
  /// the PR2.4 server backup's unit.
  ///
  /// [queues] is dropped because its private halves are THIS device's alone
  /// and a restored device re-mints them anyway (the identity died with the
  /// same storage); of [legacy] only the chat id stays (nothing re-supplies
  /// it once the server's lists go silent, decision 107), request ids go.
  /// The E2E pin ([ContactSettings.boxPin]) is dropped too: a pin would move
  /// the backup's `rev`/`updatedAt` — a per-pin activity clock on the
  /// server (item 4, E19f).
  /// The kept requests of a friendship made over the box go too: their
  /// Signal bytes are this device's alone (E15c). So does each address's
  /// [ContactOutbound.relays]: learned from frames, it would move `rev` as
  /// a friend device's frame arrives (decision 101 A).
  Map<String, dynamic> toBackupJson() {
    final json = toJson()
      ..remove('queues')
      ..remove('ra')
      ..['settings'] = (settings.toJson()..remove(ContactSettings.boxPinKey));
    // Of `legacy`, only the chat id: a friend from before the box keeps its
    // chat after a restore once no server list re-supplies it (Phase 4 step
    // 1, decision 107). Request ids stay out — they name rows that end.
    final chat = legacy.conversationId;
    if (chat == null) {
      json.remove('legacy');
    } else {
      json['legacy'] = {'conversationId': chat};
    }
    if (outbound.isNotEmpty) {
      json['outbound'] = [
        for (final o in outbound) o.toJson()..remove(ContactOutbound.relaysKey),
      ];
    }
    if (boxOrigin case final origin?) {
      json['box'] = origin.toJson()
        ..remove(ContactBoxOrigin.keptKey)
        ..remove(ContactBoxOrigin.offeredKey);
    }
    return json;
  }

  UserModel toUser() => UserModel(
    id: userId,
    username: username,
    tag: tag,
    avatar: avatar,
  );

  ContactRecord copyWith({
    String? username,
    String? tag,
    ProfilePhotoRef? avatar,
    bool clearAvatar = false,
    ContactState? state,
    List<int>? devices,
    List<ContactOutbound>? outbound,
    ContactSettings? settings,
    List<ContactQueue>? queues,
    ContactLegacy? legacy,
    ContactBoxOrigin? boxOrigin,
    bool clearBoxOrigin = false,
    bool? reannounced,
  }) => ContactRecord(
    userId: userId,
    username: username ?? this.username,
    tag: tag ?? this.tag,
    avatar: clearAvatar ? null : avatar ?? this.avatar,
    state: state ?? this.state,
    devices: devices ?? this.devices,
    outbound: outbound ?? this.outbound,
    settings: settings ?? this.settings,
    queues: queues ?? this.queues,
    legacy: legacy ?? this.legacy,
    boxOrigin: clearBoxOrigin ? null : boxOrigin ?? this.boxOrigin,
    reannounced: reannounced ?? this.reannounced,
  );

  /// Profile fields from a fresh server [user], everything else kept.
  ContactRecord withProfile(UserModel user) =>
      copyWith(username: user.username, tag: user.tag);
}

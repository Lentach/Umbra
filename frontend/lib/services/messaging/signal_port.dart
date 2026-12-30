import '../../models/message_model.dart';
import '../../providers/encryption_provider.dart';
import '../../utils/reply_preview_helper.dart';
import '../device_list/device_list_cache.dart';
import '../encryption/prekey_identity.dart' show FriendFrameIdentity;
import '../encryption_service.dart' show BoxSeenMarks, BoxTombstone, WireKey;

/// The Signal layer as a messaging module reads it (plan §2 rule 6): the
/// verified device lists, the sessions and the encrypt of one message to one
/// device. Nothing here builds a session or looks a list up.
abstract interface class SignalPort {
  /// Whether the encryption layer is wired yet; until it is, nothing is
  /// routed and every other member fails, except [isE2EReady] and
  /// [hadIdentityReset] (false) and [clearPendingPreKeyFetch] (nothing).
  bool get isWired;

  /// This device's id in its account's list.
  int get ownDeviceId;

  /// Whether [ownDeviceId] is the one the server confirmed for this session.
  bool get ownDeviceIdConfirmed;

  /// Whether the encryption layer can seal now: false while it is not
  /// wired, too.
  bool get isE2EReady;

  /// Whether this device's identity was made anew and is not uploaded yet (a
  /// reinstall, lost storage): what was sealed to the old one is never read.
  /// False while the encryption layer is not wired, too.
  bool get hadIdentityReset;

  /// [user]'s verified device list as held now; null when none is.
  VerifiedDeviceList? cachedDeviceList(int user);

  /// Whether the session with [deviceId] of [user] waits for a rebuild.
  bool needsSessionRebuild(int user, {required int deviceId});

  /// The account identity pinned for [user] as held now; null when none is.
  String? accountAnchorSync(int user);

  /// A send to [user] failed: the pre-key fetches still pending for any of
  /// its devices are dropped, so a retry fetches again. Nothing while the
  /// encryption layer is not wired.
  void clearPendingPreKeyFetch(int user);

  /// Whether a session with [deviceId] of [user] is held.
  Future<bool> hasSessionWith(int user, {required int deviceId});

  /// [plaintext] as one Signal message to [deviceId] of [user]; [admit]
  /// decides on the remote identity of a session it would build.
  Future<String> encrypt(
    int user,
    String plaintext, {
    required int deviceId,
    bool Function(String? remoteIdentity)? admit,
  });
}

/// Whether a box frame may be encrypted to [device] of [user] as things
/// stand: a session is held and no rebuild of it is pending. A box frame
/// never builds one (E38b).
Future<bool> boxSessionUsable(SignalPort signal, int user, int device) async =>
    !signal.needsSessionRebuild(user, deviceId: device) &&
    await signal.hasSessionWith(user, deviceId: device);

/// What only the device lists and the device seals may ask of the encryption
/// layer: a server lookup of a device list, a session built from a pre-key
/// bundle, and the lists devices carry to each other. Handed to those two
/// modules and to no sender ([SignalPort]). It fails while the encryption
/// layer is not wired ([SignalPort.isWired]).
abstract interface class DeviceListSource {
  /// [user]'s verified device list: the held one, or the server's answer when
  /// none is held or [forceRefresh]. Throws when it cannot be verified.
  Future<VerifiedDeviceList> getVerifiedDeviceList(
    int user, {
    bool forceRefresh = false,
  });

  /// Whether the server must be asked for friend [user]'s list although one
  /// is held: an announcement may have expired unread (E50c).
  bool peerListOwedByServer(int user);

  /// Whether [user]'s list comes from a search of its handle, which spends
  /// one-time pre-keys and names the pair (E15h).
  bool listIsByHandle(int user);

  /// Moves the "box-ready" stamp of E50c, once the server owes no list of
  /// [peers] any more.
  void markBoxListsReady(Iterable<int> peers);

  /// Takes the list a device of [user] carried inside E2E (E50a/E50b).
  Future<CarriedListOutcome> adoptCarriedDeviceList(
    int user,
    Object? authorization,
  );

  /// Takes [user]'s account as a search answer named it: [identityKey] becomes
  /// the account anchor when none is held, and the list it signed is adopted.
  /// Throws when another key is held or the list does not verify.
  Future<void> adoptServedAccount(
    int user, {
    required String identityKey,
    required Map<String, dynamic>? authorization,
  });

  /// The own list last recorded by [recordAnnouncedOwnList] (E50d); null
  /// before the first.
  ({int version, List<int> live})? get announcedOwnList;

  /// The own list [version], naming [live], owes the friends nothing: they
  /// were told it, or it revoked no device they knew.
  Future<void> recordAnnouncedOwnList(int version, List<int> live);

  /// The next [ensureSession] with [deviceId] of [user] builds a new session
  /// over the held one.
  void markSessionRebuild(int user, {required int deviceId});

  /// Builds a session with [deviceId] of [user] from its pre-key bundle,
  /// unless one is held that waits for no rebuild. Throws when it cannot.
  Future<void> ensureSession(int user, {required int deviceId});
}

/// What only the holds of frames under an unconfirmed key (`ForeignHolds`)
/// may ask of the encryption layer: whether such a frame may wait calmly, the
/// two kinds of hold as that layer keeps them, and the check behind the
/// person's tap. It fails while the encryption layer is not wired
/// ([isWired]), except [releaseCalm] (nothing).
abstract interface class ForeignKeyPort {
  /// Whether the encryption layer is wired yet.
  bool get isWired;

  /// Whether a frame of friend [user] under a new key may wait calmly for the
  /// person's tap (decision 152); the red bar otherwise.
  Future<bool> calmHoldEligible(int user);

  /// Friend [user]'s frames wait calmly.
  void holdCalm(int user);

  /// They wait no more and no key was confirmed: the friendship ended.
  void releaseCalm(int user);

  /// Friend [user]'s frame [ciphertext] is under a key other than his pinned
  /// one and was not decrypted: the red bar, its key the one to compare.
  Future<void> holdForeignFrame(int user, String ciphertext);

  /// The person's tap: whether the server's bundle for [deviceId] of friend
  /// [user] proves [identity], which is then pinned, the change dated
  /// [noteAtMs]. The one lookup a frame under a new key may cause.
  Future<CalmConfirm> confirmCalmKey(
    int user,
    int deviceId,
    String identity, {
    required int noteAtMs,
  });

  /// The person's tap showed that friend [user]'s held device list is out of
  /// date: it goes and is looked up anew, and until that is verified nothing is
  /// sent to the devices it names.
  void dropDeviceList(int user);

  /// The frames a confirmed key let go are read; completes once they are.
  Future<void> drainReleasedFrames(int user);
}

/// What whoever reads a frame may ask of the encryption layer: under whose key
/// it is, its plaintext, and the end of the copy kept for reading it again. It
/// fails while the encryption layer is not wired ([SignalPort.isWired]).
abstract interface class FrameReadPort {
  /// Whose key [user]'s frame [ciphertext] carries, against the one pinned here,
  /// told without a decrypt: a decrypt takes a changed key and only says so.
  Future<FriendFrameIdentity> friendFrameIdentity(int user, String ciphertext);

  /// [ciphertext] of [deviceId] of [user] in the clear. Under [messageId] the
  /// plaintext is kept, so the same frame can be read again;
  /// [onIdentity] hears the remote identity of the session that opened it.
  Future<String> decrypt(
    int user,
    String ciphertext, {
    required int deviceId,
    int? messageId,
    void Function(String? remoteIdentity)? onIdentity,
  });

  /// The plaintext [decrypt] kept under [messageId] goes: its reader is done.
  Future<void> removeRawReplay(int messageId);
}

/// What only the readers of the box inbox (`InboundReader`, `SiblingReader`)
/// may ask of the encryption layer beside [FrameReadPort]: the checks a frame
/// passes BEFORE it is decrypted, and who has a frame held unread.
abstract interface class InboxReadPort implements FrameReadPort {
  /// Whether [ciphertext] may come from one of this account's own devices: a
  /// request queue is public, and a PreKey message under any other identity
  /// is a stranger's.
  Future<bool> carriesOwnIdentity(String ciphertext);

  /// Whether [ciphertext] from [deviceId] of [user] would replace this
  /// device's session with it (decision 37, item 5).
  Future<bool> preKeyWouldReplaceSession(
    int user,
    int deviceId,
    String ciphertext,
  );

  /// Whether [ciphertext] from [deviceId] of [user] is a PreKey message of a
  /// device that made a new identity since the session with it was built: a
  /// friend's device that lost its storage (decision 88).
  Future<bool> preKeyFromNewIdentity(
    int user,
    int deviceId,
    String ciphertext,
  );

  /// Friends with a frame held unread under an identity other than their
  /// pinned one (plan B3).
  Set<int> get peersWithHeldMessages;
}

/// What only the beginning of a friendship (`FriendshipStart`,
/// `FriendRequests`) may ask of the encryption layer beside [FrameReadPort].
abstract interface class FirstContactPort implements FrameReadPort {
  /// [DeviceListSource.adoptServedAccount], handing the list back. With
  /// [replaceStaleAnchor] the served key takes the place of a pinned one: only
  /// for somebody who is no contact now (decision 112).
  Future<VerifiedDeviceList> adoptServedAccount(
    int user, {
    required String identityKey,
    required Map<String, dynamic>? authorization,
    bool replaceStaleAnchor = false,
  });

  /// The key the session with [deviceId] of [user] stands under; null when
  /// none is held, or it cannot be read now.
  Future<String?> sessionIdentity(int user, int deviceId);

  /// Whether the served [bundle] is of the account key [identity], and its
  /// signed pre-key is signed by it.
  bool bundleProves(Map<String, dynamic> bundle, String identity);

  /// A new session with [deviceId] of [user] from [bundle], which a search
  /// answer served: no fetch. Throws when it cannot be built.
  Future<void> buildSessionFromServedBundle(
    int user,
    int deviceId,
    Map<String, dynamic> bundle,
  );
}

/// The account's owed arrival confirmations (`boxowed_v1`, honest ticks), as
/// the signal sender reads and writes them.
abstract interface class OwedReceiptStore {
  /// Whether the encryption layer is wired yet; until it is, nothing is owed
  /// or sent.
  bool get isWired;

  /// Every confirmation account [own] owes: per peer, wire id → since when.
  Future<Map<int, Map<String, int>>> owedDelivered(int own);

  /// [own] owes [peer] the confirmation of [wire]; null (nothing written)
  /// while the encryption layer is not wired.
  Future<void>? oweDelivered(int own, int peer, String wire);

  /// [wires] are confirmed to (or read by) [peer]: [own] owes them no more.
  Future<void> dropOwedDelivered(int own, int peer, List<String> wires);
}

/// How far the stored records were opened before the encryption (#456).
enum EarlyRecords {
  /// Nobody asked for it (the web never does), or the account went.
  shut,

  /// They can be read, but a delete that the end of the app cut short may not
  /// be finished: nothing of them is shown.
  opening,

  /// They may not be opened. A chat reads what an encryption that has begun
  /// already lets it read; what has a timer waits all the same.
  refused,

  /// They may be shown.
  open,
}

/// The account's stored message records (plan §2 rule 6), as a module writes
/// and reads them. While the encryption layer is not wired each member does
/// nothing and answers null.
abstract interface class MessageRows {
  /// Stores [data] as message [messageId]'s record, with its chat, times and
  /// wire id ([EncryptionProvider.saveDecryptedContent]).
  Future<void>? saveDecryptedContent(
    int messageId,
    Map<String, dynamic> data, {
    int? conversationId,
    DateTime? createdAt,
    DateTime? expiresAt,
    int? disappearAfterSeconds,
    WireKey? wire,
  });

  /// Every box message stored for [conversationId], id → record.
  Future<Map<int, Map<String, dynamic>>>? localMessageRecords(
    int conversationId,
  );

  /// [localMessageRecords] of every chat, read once; each record names its
  /// chat (`PlaintextRecordCodec.conversationIdKey`).
  Future<Map<int, Map<String, dynamic>>>? allLocalMessageRecords();

  /// Whether the encryption layer is wired yet; until it is, every other
  /// member does nothing and answers null.
  bool get isWired;

  /// Whether the records can be read: they open with the encryption, on a
  /// phone before it when no server answers (#456), and until then
  /// [localMessageRecords] answers "none", whatever is stored.
  bool get recordsOpen;

  /// Whether the records are at [EarlyRecords.opening]: none of them is shown
  /// yet, though a read finds them.
  bool get recordsOpening;

  /// Whether messages with a timer are not to be shown yet: a phone looked at
  /// its records before the encryption was ready (#456), so no server was
  /// asked, and its own clock, which can be turned back, would alone say that
  /// one is over.
  bool get timersWait;

  /// Whether message [messageId]'s record is stored; null when that cannot
  /// be told.
  Future<bool?>? recordExists(int messageId);

  /// [msg] is message [messageId] as shown, held so a reply can quote it
  /// before its record is read back.
  void cacheDecryption(int messageId, MessageModel msg);

  /// [msg], a reply, quoting its message as it is held now, when that one is
  /// among [rows]: the words [cacheDecryption] holds for it, else the row's
  /// own. A quote of a message NOT among them that still says "encrypted" is
  /// filled from that cache, else named by its type. [msg] itself when nothing
  /// changes; the rows alone answer while the encryption layer is not wired.
  MessageModel withQuoteAsHeld(MessageModel msg, Iterable<MessageModel> rows);

  /// The words that stand for [held] in a reply that quotes it: its text as
  /// [cacheDecryption] holds it, cut short, else the name of its type. The
  /// row alone answers while the encryption layer is not wired.
  String replyPreviewOf(MessageModel held);

  /// The one message whose record holds [wire]; null when none or more than
  /// one does, or that cannot be told. The record itself may be gone.
  Future<int?>? wireHolder(WireKey wire);

  /// Whether a record other than [messageId]'s holds [wire] (the box dedup);
  /// null when that cannot be told.
  Future<bool?>? wireHeldByOther(WireKey wire, int messageId);

  /// Message [messageId]'s record; null when none is stored.
  Future<Map<String, dynamic>?>? getDecryptedContent(int messageId);

  /// Destroys the records of [messageIds], once the order to do so is stored:
  /// an interrupted purge is taken up again on the next `socketReady`.
  Future<void>? purgeLocalPlaintext(Iterable<int> messageIds);

  /// [purgeLocalPlaintext] for every record of [conversationIds], those this
  /// session never loaded included.
  Future<void>? purgeConversations(Iterable<int> conversationIds);

  /// [wire] was deleted for everyone: a copy that comes later is dropped.
  Future<void>? addBoxTombstone(WireKey wire);

  /// Whether [wire] was destroyed here, for everyone or on this device alone.
  Future<bool>? boxTombstoned(WireKey wire);

  /// Which of the two [boxTombstoned] means for [wire]; null when it was not
  /// destroyed here.
  Future<BoxTombstone?>? boxTombstoneOf(WireKey wire);

  /// [boxTombstoned] for many: the tombstones as they are now, read once.
  Future<bool Function(WireKey wire)>? boxTombstoneSnapshot();

  /// Keeps [action], received at [receivedAt], until [wire] is stored in
  /// [conversationId] (item 4, E19k).
  Future<void>? parkBoxAction(
    int conversationId,
    WireKey wire,
    Map<String, Object?> action, {
    required DateTime receivedAt,
  });

  /// The actions kept for [wire] in [conversationId].
  Future<List<Map<String, dynamic>>>? parkedBoxActions(
    int conversationId,
    WireKey wire,
  );

  /// The actions kept for [wire] in [conversationId] go.
  Future<void>? dropParkedBoxActions(int conversationId, WireKey wire);

  /// [conversationId] was shown here with its newest box message sent at
  /// [upTo] (decision 73).
  Future<void>? markBoxChatSeen(int conversationId, DateTime upTo);

  /// Every chat's seen mark and the mark of a chat never shown here (decision
  /// 73, E73a); null when they cannot be read.
  Future<BoxSeenMarks?>? boxSeenMarks();

  /// Keeps send [tempId] of account [own] that did not go out (decision
  /// 104) as [entry].
  Future<void>? saveBoxUnsent(
    int own,
    String tempId,
    Map<String, Object?> entry,
  );

  /// The kept sends of account [own] in [conversationId], tempId → entry.
  Future<Map<String, Map<String, dynamic>>>? boxUnsent(
    int own,
    int conversationId,
  );

  /// Every kept send of account [own] waiting in line, tempId → entry.
  Future<Map<String, Map<String, dynamic>>>? boxUnsentWaiting(int own);

  /// Kept send [tempId] of account [own] waits in line, or no longer does;
  /// [queuedAt] gives it a new place at the end of the line.
  Future<void>? setBoxUnsentWaiting(
    int own,
    String tempId, {
    required bool waiting,
    int? queuedAt,
  });

  /// Kept send [tempId] of account [own] goes.
  Future<void>? dropBoxUnsent(int own, String tempId);

  /// Every kept send of account [own] goes.
  Future<void>? clearBoxUnsent(int own);

  /// Account [own] owes [peer] no arrival confirmation any more.
  Future<void>? dropBoxOwedOfPeer(int own, int peer);
}

/// Every port of this file over the app's [EncryptionProvider], once the shell
/// is handed one ([provider]); the shell holds the provider here and nowhere
/// else. Every member is a plain call that returns the provider's own answer:
/// no `async`, no extra turn of the event loop.
final class EncryptionSignalPort
    implements
        SignalPort,
        DeviceListSource,
        ForeignKeyPort,
        FirstContactPort,
        InboxReadPort,
        OwedReceiptStore,
        MessageRows {
  /// The encryption layer; null until the shell is wired.
  EncryptionProvider? provider;

  @override
  bool get isWired => provider != null;

  @override
  int get ownDeviceId => provider!.ownDeviceId;

  @override
  bool get ownDeviceIdConfirmed => provider!.ownDeviceIdConfirmed;

  @override
  bool get isE2EReady => provider?.isE2EReady ?? false;

  /// It says nothing about sealing or sending: that stays [isE2EReady].
  EarlyRecords early = EarlyRecords.shut;

  @override
  bool get recordsOpen {
    if (isE2EReady) return true;
    final encryption = provider;
    // A page that hides the app until this install's keys are in order.
    return early == EarlyRecords.open &&
        encryption != null &&
        !encryption.needsDeviceLink &&
        !encryption.keepKeysPending;
  }

  @override
  bool get recordsOpening => !isE2EReady && early == EarlyRecords.opening;

  @override
  bool get timersWait => !isE2EReady && early != EarlyRecords.shut;

  @override
  bool get hadIdentityReset => provider?.hadIdentityReset == true;

  @override
  VerifiedDeviceList? cachedDeviceList(int user) =>
      provider!.cachedDeviceList(user);

  @override
  bool needsSessionRebuild(int user, {required int deviceId}) =>
      provider!.needsSessionRebuild(user, deviceId: deviceId);

  @override
  String? accountAnchorSync(int user) => provider!.accountAnchorSync(user);

  @override
  void clearPendingPreKeyFetch(int user) =>
      provider?.clearPendingPreKeyFetch(user);

  @override
  Future<bool> hasSessionWith(int user, {required int deviceId}) =>
      provider!.hasSessionWith(user, deviceId: deviceId);

  @override
  Future<String> encrypt(
    int user,
    String plaintext, {
    required int deviceId,
    bool Function(String? remoteIdentity)? admit,
  }) => provider!.encrypt(user, plaintext, deviceId: deviceId, admit: admit);

  @override
  Future<VerifiedDeviceList> getVerifiedDeviceList(
    int user, {
    bool forceRefresh = false,
  }) => provider!.getVerifiedDeviceList(user, forceRefresh: forceRefresh);

  @override
  bool peerListOwedByServer(int user) => provider!.peerListOwedByServer(user);

  @override
  bool listIsByHandle(int user) => provider!.listIsByHandle(user);

  @override
  void markBoxListsReady(Iterable<int> peers) =>
      provider!.markBoxListsReady(peers);

  @override
  Future<CarriedListOutcome> adoptCarriedDeviceList(
    int user,
    Object? authorization,
  ) => provider!.adoptCarriedDeviceList(user, authorization);

  @override
  Future<VerifiedDeviceList> adoptServedAccount(
    int user, {
    required String identityKey,
    required Map<String, dynamic>? authorization,
    bool replaceStaleAnchor = false,
  }) => provider!.adoptServedAccount(
    user,
    identityKey: identityKey,
    authorization: authorization,
    replaceStaleAnchor: replaceStaleAnchor,
  );

  @override
  Future<String?> sessionIdentity(int user, int deviceId) =>
      provider!.sessionRemoteIdentity(user, deviceId: deviceId);

  @override
  bool bundleProves(Map<String, dynamic> bundle, String identity) =>
      provider!.encryptionService.bundleProvesIdentity(bundle, identity);

  @override
  Future<void> buildSessionFromServedBundle(
    int user,
    int deviceId,
    Map<String, dynamic> bundle,
  ) => provider!.buildSessionFromServedBundle(user, deviceId, bundle);

  @override
  Future<FriendFrameIdentity> friendFrameIdentity(
    int user,
    String ciphertext,
  ) => provider!.friendFrameIdentity(user, ciphertext);

  @override
  Future<String> decrypt(
    int user,
    String ciphertext, {
    required int deviceId,
    int? messageId,
    void Function(String? remoteIdentity)? onIdentity,
  }) => provider!.decrypt(
    user,
    ciphertext,
    messageId: messageId,
    deviceId: deviceId,
    onIdentity: onIdentity,
  );

  @override
  Future<void> removeRawReplay(int messageId) =>
      provider!.removeRawReplay(messageId);

  @override
  Future<bool> carriesOwnIdentity(String ciphertext) =>
      provider!.carriesOwnIdentity(ciphertext);

  @override
  Future<bool> preKeyWouldReplaceSession(
    int user,
    int deviceId,
    String ciphertext,
  ) => provider!.preKeyWouldReplaceSession(user, deviceId, ciphertext);

  @override
  Future<bool> preKeyFromNewIdentity(
    int user,
    int deviceId,
    String ciphertext,
  ) => provider!.preKeyFromNewIdentity(user, deviceId, ciphertext);

  @override
  Set<int> get peersWithHeldMessages => provider!.peersWithHeldMessages;

  @override
  ({int version, List<int> live})? get announcedOwnList =>
      provider!.announcedOwnList;

  @override
  Future<void> recordAnnouncedOwnList(int version, List<int> live) =>
      provider!.recordAnnouncedOwnList(version, live);

  @override
  void markSessionRebuild(int user, {required int deviceId}) =>
      provider!.markSessionRebuild(user, deviceId: deviceId);

  @override
  Future<void> ensureSession(int user, {required int deviceId}) =>
      provider!.ensureSession(user, deviceId: deviceId);

  @override
  Future<bool> calmHoldEligible(int user) => provider!.calmHoldEligible(user);

  @override
  void holdCalm(int user) => provider!.holdCalm(user);

  @override
  void releaseCalm(int user) => provider?.releaseCalm(user);

  @override
  Future<void> holdForeignFrame(int user, String ciphertext) =>
      provider!.holdForeignFrame(user, ciphertext);

  @override
  Future<CalmConfirm> confirmCalmKey(
    int user,
    int deviceId,
    String identity, {
    required int noteAtMs,
  }) => provider!.confirmCalmKey(user, deviceId, identity, noteAtMs: noteAtMs);

  @override
  void dropDeviceList(int user) =>
      provider!.invalidateDeviceList(user, byPerson: true);

  @override
  Future<void> drainReleasedFrames(int user) =>
      provider!.drainReleasedFrames(user);

  @override
  Future<Map<int, Map<String, int>>> owedDelivered(int own) =>
      provider!.boxOwedDelivered(own);

  @override
  Future<void>? oweDelivered(int own, int peer, String wire) =>
      provider?.oweBoxDelivered(own, peer, wire);

  @override
  Future<void> dropOwedDelivered(int own, int peer, List<String> wires) =>
      provider!.dropBoxOwedDelivered(own, peer, wires);

  @override
  Future<void>? saveDecryptedContent(
    int messageId,
    Map<String, dynamic> data, {
    int? conversationId,
    DateTime? createdAt,
    DateTime? expiresAt,
    int? disappearAfterSeconds,
    WireKey? wire,
  }) => provider?.saveDecryptedContent(
    messageId,
    data,
    conversationId: conversationId,
    createdAt: createdAt,
    expiresAt: expiresAt,
    disappearAfterSeconds: disappearAfterSeconds,
    wire: wire,
  );

  @override
  Future<Map<int, Map<String, dynamic>>>? localMessageRecords(
    int conversationId,
  ) => provider?.localMessageRecords(conversationId);

  @override
  Future<Map<int, Map<String, dynamic>>>? allLocalMessageRecords() =>
      provider?.allLocalMessageRecords();

  @override
  Future<bool?>? recordExists(int messageId) =>
      provider?.recordExists(messageId);

  @override
  void cacheDecryption(int messageId, MessageModel msg) =>
      provider?.cacheDecryption(messageId, msg);

  @override
  MessageModel withQuoteAsHeld(MessageModel msg, Iterable<MessageModel> rows) =>
      enrichMessageReplyPreview(
        msg,
        encryption: provider,
        messagesForLookup: rows,
      );

  @override
  String replyPreviewOf(MessageModel held) {
    const labels = kReplyPreviewLabels;
    return replyPreviewForMessageModel(
      held,
      encryption: provider,
      encryptedMessageLabel: labels.encryptedMessageLabel,
      voiceMessageLabel: labels.voiceMessageLabel,
      imageLabel: labels.imageLabel,
      gifLabel: labels.gifLabel,
      documentLabel: labels.documentLabel,
      pingLabel: labels.pingLabel,
      videoLabel: labels.videoLabel,
    );
  }

  @override
  Future<int?>? wireHolder(WireKey wire) => provider?.wireHolder(wire);

  @override
  Future<bool?>? wireHeldByOther(WireKey wire, int messageId) =>
      provider?.wireHeldByOther(wire, messageId);

  @override
  Future<Map<String, dynamic>?>? getDecryptedContent(int messageId) =>
      provider?.getDecryptedContent(messageId);

  @override
  Future<void>? purgeLocalPlaintext(Iterable<int> messageIds) =>
      provider?.purgeLocalPlaintext(messageIds);

  @override
  Future<void>? purgeConversations(Iterable<int> conversationIds) =>
      provider?.purgeConversations(conversationIds);

  @override
  Future<void>? addBoxTombstone(WireKey wire) =>
      provider?.addBoxTombstone(wire);

  @override
  Future<bool>? boxTombstoned(WireKey wire) => provider?.boxTombstoned(wire);

  @override
  Future<BoxTombstone?>? boxTombstoneOf(WireKey wire) =>
      provider?.boxTombstoneOf(wire);

  @override
  Future<bool Function(WireKey wire)>? boxTombstoneSnapshot() =>
      provider?.boxTombstoneSnapshot();

  @override
  Future<void>? parkBoxAction(
    int conversationId,
    WireKey wire,
    Map<String, Object?> action, {
    required DateTime receivedAt,
  }) => provider?.parkBoxAction(
    conversationId,
    wire,
    action,
    receivedAt: receivedAt,
  );

  @override
  Future<List<Map<String, dynamic>>>? parkedBoxActions(
    int conversationId,
    WireKey wire,
  ) => provider?.parkedBoxActions(conversationId, wire);

  @override
  Future<void>? dropParkedBoxActions(int conversationId, WireKey wire) =>
      provider?.dropParkedBoxActions(conversationId, wire);

  @override
  Future<void>? markBoxChatSeen(int conversationId, DateTime upTo) =>
      provider?.markBoxChatSeen(conversationId, upTo);

  @override
  Future<BoxSeenMarks?>? boxSeenMarks() => provider?.boxSeenMarks();

  @override
  Future<void>? saveBoxUnsent(
    int own,
    String tempId,
    Map<String, Object?> entry,
  ) => provider?.saveBoxUnsent(own, tempId, entry);

  @override
  Future<Map<String, Map<String, dynamic>>>? boxUnsent(
    int own,
    int conversationId,
  ) => provider?.boxUnsent(own, conversationId);

  @override
  Future<Map<String, Map<String, dynamic>>>? boxUnsentWaiting(int own) =>
      provider?.boxUnsentWaiting(own);

  @override
  Future<void>? setBoxUnsentWaiting(
    int own,
    String tempId, {
    required bool waiting,
    int? queuedAt,
  }) => provider?.setBoxUnsentWaiting(
    own,
    tempId,
    waiting: waiting,
    queuedAt: queuedAt,
  );

  @override
  Future<void>? dropBoxUnsent(int own, String tempId) =>
      provider?.dropBoxUnsent(own, tempId);

  @override
  Future<void>? clearBoxUnsent(int own) => provider?.clearBoxUnsent(own);

  @override
  Future<void>? dropBoxOwedOfPeer(int own, int peer) =>
      provider?.dropBoxOwedOfPeer(own, peer);
}

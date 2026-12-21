import '../../models/message_model.dart';
import '../../providers/encryption_provider.dart';
import '../device_list/device_list_cache.dart';
import '../encryption_service.dart' show WireKey;

/// The Signal layer as a messaging module reads it (plan §2 rule 6): the
/// verified device lists, the sessions and the encrypt of one message to one
/// device. Nothing here builds a session or looks a list up.
abstract interface class SignalPort {
  /// Whether the encryption layer is wired yet; until it is, nothing is
  /// routed and every other member fails, except [isE2EReady] (false) and
  /// [clearPendingPreKeyFetch] (nothing).
  bool get isWired;

  /// This device's id in its account's list.
  int get ownDeviceId;

  /// Whether [ownDeviceId] is the one the server confirmed for this session.
  bool get ownDeviceIdConfirmed;

  /// Whether the encryption layer can seal now: false while it is not
  /// wired, too.
  bool get isE2EReady;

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

  /// Whether the encryption layer is wired yet; until it is, every other
  /// member does nothing and answers null.
  bool get isWired;

  /// Whether message [messageId]'s record is stored; null when that cannot
  /// be told.
  Future<bool?>? recordExists(int messageId);

  /// [msg] is message [messageId] as shown, held so a reply can quote it
  /// before its record is read back.
  void cacheDecryption(int messageId, MessageModel msg);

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

/// [SignalPort], [OwedReceiptStore] and [MessageRows] over the app's
/// [EncryptionProvider], once the shell is handed one ([provider]); the shell
/// holds the provider here and nowhere else. Every member is a plain call
/// that returns the provider's own answer: no `async`, no extra turn of the
/// event loop.
final class EncryptionSignalPort
    implements SignalPort, OwedReceiptStore, MessageRows {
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
  Future<bool?>? recordExists(int messageId) =>
      provider?.recordExists(messageId);

  @override
  void cacheDecryption(int messageId, MessageModel msg) =>
      provider?.cacheDecryption(messageId, msg);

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

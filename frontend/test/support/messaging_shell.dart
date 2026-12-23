import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/models/profile_photo.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart'
    show CarriedListOutcome;
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/services/box/box_first_contact.dart';
import 'package:fireplace/services/box/box_friend_gate.dart';
import 'package:fireplace/services/box/box_friends.dart';
import 'package:fireplace/services/box/box_outbox.dart';
import 'package:fireplace/services/box/box_siblings.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/device_list/device_list_cache.dart';
import 'package:fireplace/services/device_list/device_list_canonical.dart';
import 'package:fireplace/services/encryption/prekey_identity.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/messaging/box_action_failure.dart';
import 'package:fireplace/services/messaging/box_link_slot.dart';
import 'package:fireplace/services/messaging/calm_holds.dart';
import 'package:fireplace/services/profile/profile_photos.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:shared_preferences/shared_preferences.dart';

import 'box_send_harness.dart';
import 'chat_seed.dart';

/// THE one place the shell safety tests of the messaging refactor (step 2.0,
/// `docs/plans/2026-12-15-messaging-refactor-plan.md` §3) build and wire a
/// [MessagingProvider].
///
/// Those tests must stay byte-identical while the class is taken apart
/// (phases 2 and 3), so they may touch the provider only through the entry
/// points the plan fixes (§2 rule 7). The compiler holds them to it: a test
/// gets [MessagingShell.messaging], typed [MessagingEntryPoints], and never
/// names `MessagingProvider`. Everything else a test needs — how the
/// provider is built, what is handed to it, the session calls
/// `ConnectionProvider` makes, the fakes behind it — is HERE, and changes
/// here when the wiring changes.

/// The entry points the plan fixes on the shell (§2 rule 7), and nothing
/// else. A member is added here only when the plan's list grows.
abstract interface class MessagingEntryPoints {
  // Sending.
  void sendMessage(String text, {int? expiresIn, int? replyToMessageId});
  void sendPing(int recipientId);
  Future<bool> sendImageMessage(XFile imageFile, int recipientId);
  Future<void> sendVoiceMessage({
    required int recipientId,
    required int duration,
    int? conversationId,
    String? localAudioPath,
    List<int>? localAudioBytes,
  });
  Future<bool> sendVideoMessage(
    List<int> videoBytes,
    int recipientId, {
    int? duration,
    int? width,
    int? height,
    String? thumbHash,
  });
  Future<void> sendGif(String gifUrl, int recipientId);
  Future<bool> sendFileMessage(
    List<int> fileBytes,
    String fileName,
    String fileMimeType,
    int recipientId,
  );
  Future<void> retryFailedMessage(String tempId);
  void deleteMessage(int messageId, {required bool forEveryone});
  void editMessage(int messageId, String newContent);

  // The open chat.
  void getMessages(int conversationId);

  /// The LIVE list, as the UI reads it.
  List<MessageModel> get messages;
  List<MessageModel> cachedMessagesFor(int conversationId);
  MessageModel? messageById(int messageId);
  void clearMessages();
  void onLocalHistoryWiped();

  // The box.
  Future<bool> consumeBoxEntry(BoxInboxEntry entry, ContactRecord? peer);
  void kickSendPumps();
  void kickSendPump(int friend, {int? addressChangedDevice});

  // The session.
  // The provider's own signature.
  // ignore: avoid_positional_boolean_parameters
  void onConnect(bool isReconnect);
  void onDisconnect();
  void clearAll();
  void setCurrentUserId(int userId);

  // Listening.
  void addListener(VoidCallback listener);
  void removeListener(VoidCallback listener);
}

/// [MessagingEntryPoints] over the real provider. Every member hands back
/// what the provider's own member returns — the same `Future`, the same
/// list — with no `async` of its own: one more hop would be a different
/// order of events than the app has.
class _ProviderEntryPoints implements MessagingEntryPoints {
  _ProviderEntryPoints(this._p);

  final MessagingProvider _p;

  @override
  void sendMessage(String text, {int? expiresIn, int? replyToMessageId}) =>
      _p.sendMessage(
        text,
        expiresIn: expiresIn,
        replyToMessageId: replyToMessageId,
      );

  @override
  void sendPing(int recipientId) => _p.sendPing(recipientId);

  @override
  Future<bool> sendImageMessage(XFile imageFile, int recipientId) =>
      _p.sendImageMessage(imageFile, recipientId);

  @override
  Future<void> sendVoiceMessage({
    required int recipientId,
    required int duration,
    int? conversationId,
    String? localAudioPath,
    List<int>? localAudioBytes,
  }) => _p.sendVoiceMessage(
    recipientId: recipientId,
    duration: duration,
    conversationId: conversationId,
    localAudioPath: localAudioPath,
    localAudioBytes: localAudioBytes,
  );

  @override
  Future<bool> sendVideoMessage(
    List<int> videoBytes,
    int recipientId, {
    int? duration,
    int? width,
    int? height,
    String? thumbHash,
  }) => _p.sendVideoMessage(
    videoBytes,
    recipientId,
    duration: duration,
    width: width,
    height: height,
    thumbHash: thumbHash,
  );

  @override
  Future<void> sendGif(String gifUrl, int recipientId) =>
      _p.sendGif(gifUrl, recipientId);

  @override
  Future<bool> sendFileMessage(
    List<int> fileBytes,
    String fileName,
    String fileMimeType,
    int recipientId,
  ) => _p.sendFileMessage(fileBytes, fileName, fileMimeType, recipientId);

  @override
  Future<void> retryFailedMessage(String tempId) =>
      _p.retryFailedMessage(tempId);

  @override
  void deleteMessage(int messageId, {required bool forEveryone}) =>
      _p.deleteMessage(messageId, forEveryone: forEveryone);

  @override
  void editMessage(int messageId, String newContent) =>
      _p.editMessage(messageId, newContent);

  @override
  void getMessages(int conversationId) => _p.getMessages(conversationId);

  @override
  List<MessageModel> get messages => _p.messages;

  @override
  List<MessageModel> cachedMessagesFor(int conversationId) =>
      _p.cachedMessagesFor(conversationId);

  @override
  MessageModel? messageById(int messageId) => _p.messageById(messageId);

  @override
  void clearMessages() => _p.clearMessages();

  @override
  void onLocalHistoryWiped() => _p.onLocalHistoryWiped();

  @override
  Future<bool> consumeBoxEntry(BoxInboxEntry entry, ContactRecord? peer) =>
      _p.consumeBoxEntry(entry, peer);

  @override
  void kickSendPumps() => _p.kickSendPumps();

  @override
  void kickSendPump(int friend, {int? addressChangedDevice}) =>
      _p.kickSendPump(friend, addressChangedDevice: addressChangedDevice);

  @override
  void onConnect(bool isReconnect) => _p.onConnect(isReconnect);

  @override
  void onDisconnect() => _p.onDisconnect();

  @override
  void clearAll() => _p.clearAll();

  @override
  void setCurrentUserId(int userId) => _p.setCurrentUserId(userId);

  @override
  void addListener(VoidCallback listener) => _p.addListener(listener);

  @override
  void removeListener(VoidCallback listener) => _p.removeListener(listener);
}

/// The send side of [ScriptedSendEncryption] plus what a READ needs: the
/// plaintext each frame decrypts to, a read held in flight, and a log of
/// what reached Signal and the record store.
class ShellEncryption extends ScriptedSendEncryption {
  ShellEncryption(super.store);

  /// What the frame with that local id decrypts to: a plaintext, or an
  /// [Exception] to throw. Filled by [MessagingShell.inbound].
  final Map<int, Object> plaintexts = {};

  /// While set for a local id, its decrypt waits for it: a read in flight.
  final Map<int, Completer<void>> decryptHold = {};

  /// The local ids whose decrypt started, and those whose decrypt returned,
  /// each in order.
  final List<int> decryptStarted = [];
  final List<int> decryptDone = [];

  /// Every plaintext record write asked of the store, by message id.
  final List<int> saved = [];

  /// The accounts whose kept unsent copies were destroyed.
  final List<int> unsentCleared = [];

  @override
  Future<String> decrypt(
    int senderId,
    String ciphertext, {
    int? messageId,
    int deviceId = 1,
    void Function(String? remoteIdentity)? onIdentity,
  }) async {
    final id = messageId!;
    decryptStarted.add(id);
    await decryptHold[id]?.future;
    decryptDone.add(id);
    final answer = plaintexts[id];
    if (answer is Exception) throw answer;
    return answer! as String;
  }

  // rows 20 and 21
  /// Every device a session was built with from a bundle a search served.
  final List<(int, int)> sessionsBuilt = [];

  @override
  Future<void> buildSessionFromServedBundle(
    int peerId,
    int deviceId,
    Map<String, dynamic> bundle,
  ) async {
    sessionsBuilt.add((peerId, deviceId));
    sessions.add((peerId, deviceId));
  }

  // rows 20 and 21
  /// While set for (user, device), a frame sealed for it waits: another tab
  /// holds the lock of that session. A sign-out ends no such wait.
  final Map<(int, int), Completer<void>> encryptHold = {};

  @override
  Future<String> encrypt(
    int recipientId,
    String plaintext, {
    int deviceId = 1,
    bool Function(String? remoteIdentity)? admit,
  }) async {
    final frame = await super.encrypt(
      recipientId,
      plaintext,
      deviceId: deviceId,
      admit: admit,
    );
    await encryptHold[(recipientId, deviceId)]?.future;
    return frame;
  }

  @override
  Future<void> saveDecryptedContent(
    int messageId,
    Map<String, dynamic> data, {
    int? conversationId,
    DateTime? createdAt,
    DateTime? expiresAt,
    int? disappearAfterSeconds,
    WireKey? wire,
  }) {
    saved.add(messageId);
    return super.saveDecryptedContent(
      messageId,
      data,
      conversationId: conversationId,
      createdAt: createdAt,
      expiresAt: expiresAt,
      disappearAfterSeconds: disappearAfterSeconds,
      wire: wire,
    );
  }

  // PR 2.0-5
  /// While set, a kept unsent copy is written and then its send waits for
  /// it: a send in flight between its keep and the box.
  Completer<void>? afterKeepHold;

  // PR 2.0-5
  @override
  Future<void> saveBoxUnsent(
    int userId,
    String tempId,
    Map<String, Object?> entry,
  ) async {
    await super.saveBoxUnsent(userId, tempId, entry);
    await afterKeepHold?.future;
  }

  @override
  Future<void> clearBoxUnsent(int userId) {
    unsentCleared.add(userId);
    return super.clearBoxUnsent(userId);
  }

  // PR 2.0-3
  /// While set, every read of the waiting list (the kept copies waiting to
  /// be sent) takes what the store holds at that moment and answers it only
  /// once this completes: a read that answers late, with what it saw.
  Completer<void>? waitingReadHold;

  // PR 2.0-3
  /// How many reads of the waiting list [waitingReadHold] held so far.
  int waitingReadsHeld = 0;

  // PR 2.0-3
  @override
  Future<Map<String, Map<String, dynamic>>> boxUnsentWaiting(
    int userId,
  ) async {
    final hold = waitingReadHold;
    final records = await super.boxUnsentWaiting(userId);
    if (hold != null) {
      waitingReadsHeld++;
      await hold.future;
    }
    return records;
  }

  // PR 2.4-0
  /// Whether this device minted a new identity in this process.
  bool identityWasReset = false;

  @override
  bool get hadIdentityReset => identityWasReset;

  // PR 2.4-0
  /// Whose key a friend's PreKey frame carries, and whether its device
  /// minted that key since our session with it.
  FriendFrameIdentity frameIdentity = FriendFrameIdentity.matches;
  bool frameFromNewIdentity = false;

  @override
  Future<FriendFrameIdentity> friendFrameIdentity(
    int userId,
    String ciphertext,
  ) async {
    await judgeHold?.future;
    return frameIdentity;
  }

  @override
  Future<bool> preKeyFromNewIdentity(
    int userId,
    int deviceId,
    String ciphertext,
  ) async => frameFromNewIdentity;

  // PR 2.4-3
  /// Whether a friend's frame under a new key may wait calmly for the
  /// person's tap; the red bar otherwise.
  bool mayWaitCalmly = false;

  // row 19
  /// While set, whether a frame may wait calmly is answered once it completes.
  Completer<void>? eligibleHold;

  @override
  Future<bool> calmHoldEligible(int userId) async {
    await eligibleHold?.future;
    return mayWaitCalmly;
  }

  // row 19
  /// The friends whose red bar a held frame put up, a warning that is stored
  /// for the account signed in.
  final List<int> redBars = [];

  @override
  Future<void> holdForeignFrame(int userId, String ciphertext) async =>
      redBars.add(userId);

  // row 27
  /// While set, a frame's key is judged once it completes, by what holds then.
  Completer<void>? judgeHold;

  // row 27
  /// Whether a frame from our own devices carries this account's key.
  bool frameIsOurs = true;

  @override
  Future<bool> carriesOwnIdentity(String ciphertext) async {
    await judgeHold?.future;
    return frameIsOurs;
  }

  // row 27
  /// While set, a lookup of a message by its wire id answers once it
  /// completes, with what the store held when it was asked.
  Completer<void>? wireHold;

  Future<T> _answeredLate<T>(Future<T> lookup) async {
    final answer = await lookup;
    await wireHold?.future;
    return answer;
  }

  @override
  Future<int?> wireHolder(WireKey wire) =>
      _answeredLate(super.wireHolder(wire));

  @override
  Future<bool?> wireHeldByOther(WireKey wire, int messageId) =>
      _answeredLate(super.wireHeldByOther(wire, messageId));

  // row 27
  /// The key the account [user]'s raw replay row of [localId] is kept under:
  /// the only copy of a message whose key is spent and whose record is not
  /// stored yet.
  static String _replayKey(int user, int localId) =>
      'e2e_${user}_decrypt_raw_v1_$localId';

  // row 27
  /// Account [user] decrypted message [localId], [words], and has not stored
  /// it yet.
  Future<void> leaveReplay(int user, int localId, String words) async =>
      (await store.contentKv).setString(_replayKey(user, localId), words);

  // row 27
  /// What [leaveReplay] left, null once it is gone.
  Future<String?> replayLeft(int user, int localId) async =>
      (await store.contentKv).getString(_replayKey(user, localId));

  @override
  Future<bool> preKeyWouldReplaceSession(
    int userId,
    int deviceId,
    String ciphertext,
  ) async => false;

  @override
  Future<VerifiedDeviceList> adoptServedAccount(
    int userId, {
    required String identityKey,
    required Map<String, dynamic>? authorization,
    bool replaceStaleAnchor = false,
  }) async => enrolledList([1]);

  // PR 2.4-1
  /// The list a friend's device carries to us, by friend: taken as signed.
  /// One that is not set, or not carried as an object, is refused.
  final Map<int, VerifiedDeviceList> carriedLists = {};

  @override
  Future<CarriedListOutcome> adoptCarriedDeviceList(
    int userId,
    Object? authorization,
  ) async {
    final list = carriedLists[userId];
    if (list == null || authorization is! Map) {
      return CarriedListOutcome.refused;
    }
    lists[userId] = list;
    return CarriedListOutcome.adopted;
  }

  // PR 2.4-0
  /// Every write of a chat's seen mark, as (chat, newest message seen).
  final List<(int, DateTime)> seenMarks = [];

  @override
  Future<void> markBoxChatSeen(int conversationId, DateTime upTo) {
    seenMarks.add((conversationId, upTo));
    return super.markBoxChatSeen(conversationId, upTo);
  }
}

// PR 2.4-0
/// The links a box session hands over besides the outbox, as far as a read
/// goes, over the contact records the shell holds.
class ShellLinks implements BoxSiblingLink, BoxFriendLink, BoxFirstContactLink {
  ShellLinks(this._contacts);

  final Map<int, ContactRecord> _contacts;

  // rows 20 and 21
  /// The account of this session signed out: it answers nobody and does
  /// nothing more, as a disposed `BoxSession`.
  bool ended = false;

  // rows 20 and 21
  /// This session's contact store is closed: it holds nothing and refuses
  /// every write.
  bool storeClosed = false;

  /// Every friend's device our device list was sent to.
  final List<(int, int)> listsSent = [];

  /// Every friend's device whose handed-over queue was taken.
  final List<(int, int)> handoffsTaken = [];

  // row 27
  /// What reads told the session of or asked of it, by name, in order.
  final List<String> acts = [];

  @override
  late final BoxFirstContact firstContact = _ShellFirstContact(
    _contacts,
    closed: () => storeClosed,
  );

  @override
  bool get onBox => true;

  @override
  ContactRecord? contactOf(int userId) => ended ? null : _contacts[userId];

  @override
  bool awaitingRekeyFrom(int deviceId) => false;

  @override
  void rekeyAnswered(int deviceId) => acts.add('rekeyAnswered');

  // row 27
  @override
  Future<void> rekeySibling(int deviceId) async => acts.add('rekeySibling');

  @override
  bool awaitingFriendRekeyFrom(int userId, int deviceId) => false;

  @override
  void friendRekeyAnswered(int userId, int deviceId) =>
      acts.add('friendRekeyAnswered');

  @override
  void friendHeard(int userId, int deviceId) => acts.add('friendHeard');

  @override
  Future<void> friendRelays(
    int userId,
    int deviceId, {
    required bool relays,
  }) async => acts.add('friendRelays');

  @override
  Future<bool> sendListUpdate(
    int userId,
    int deviceId,
    Map<String, dynamic> auth,
  ) async {
    listsSent.add((userId, deviceId));
    return true;
  }

  @override
  Future<FriendWrite> takeFriendHandoff(
    int userId,
    int deviceId, {
    required String sid,
    required String sealPub,
    required String? learnedUnder,
  }) async {
    if (ended) return FriendWrite.retryLater;
    handoffsTaken.add((userId, deviceId));
    acts.add('takeFriendHandoff');
    return FriendWrite.stored;
  }

  @override
  Future<FriendWrite> acceptFirstContact(
    int userId,
    int deviceId, {
    required String sid,
    required String sealPub,
    required E2eProfile profile,
    required String? learnedUnder,
  }) async {
    if (ended) return FriendWrite.retryLater;
    acts.add('acceptFirstContact');
    return FriendWrite.stored;
  }

  @override
  void firstContactFriend(int userId) {
    if (!ended) acts.add('firstContactFriend');
  }

  // rows 20 and 21
  @override
  Future<ContactQueue?> firstContactQueue(int userId) async =>
      const ContactQueue(
        rid: 'rid-offered',
        sid: 'sid-offered',
        nid: 'nid-offered',
        authPriv: 'auth',
        sealPriv: 'seal',
        sealPub: 'seal-offered',
      );

  // rows 20 and 21
  @override
  Future<BoxRequestSend> deliverRequest(
    ContactOutbound to,
    Uint8List body,
  ) async {
    if (ended) return BoxRequestSend.failed;
    acts.add('deliverRequest');
    return BoxRequestSend.taken;
  }

  // rows 20 and 21
  @override
  void friendSessionStarted(int userId, int deviceId) {}

  // rows 20 and 21
  @override
  Future<void> retireFirstContact(int userId) async {
    if (!ended) acts.add('retireFirstContact');
  }

  // rows 20 and 21
  @override
  Future<void> endBoxFriendship(int userId, {required bool block}) async {
    if (ended) return;
    acts.add('endBoxFriendship');
    _contacts.remove(userId);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The contact records' side of a first contact: a request becomes a friend.
class _ShellFirstContact implements BoxFirstContact {
  _ShellFirstContact(this._contacts, {required this.closed});

  final Map<int, ContactRecord> _contacts;

  /// The store is closed: it holds nothing and refuses every write.
  final bool Function() closed;

  // rows 20 and 21
  /// While set, a contact write is done and answers once this completes: the
  /// store's lock is given back late.
  Completer<void>? writeHold;

  @override
  E2eProfile? get ownProfile =>
      closed() ? null : (username: 'me', tag: '0001', avatar: null);

  @override
  ContactRecord? contactOf(int userId) => _contacts[userId];

  @override
  Future<bool> befriend(
    int userId, {
    FirstContactClaim? profile,
    ProfilePhotoRef? avatar,
    List<ContactOutbound>? addresses,
    Map<int, Map<String, dynamic>>? bundles,
  }) async {
    final current = _contacts[userId];
    if (closed() || current == null) return false;
    _contacts[userId] = current.copyWith(state: ContactState.friend);
    await writeHold?.future;
    return true;
  }

  // rows 20 and 21
  @override
  Future<bool> asked({
    required int userId,
    required FirstContactClaim profile,
    required List<ContactOutbound> addresses,
    Map<int, Map<String, dynamic>> bundles = const {},
  }) async {
    if (closed()) return false;
    _contacts[userId] = ContactRecord(
      userId: userId,
      username: profile.username,
      tag: profile.tag,
      state: ContactState.pendingOut,
      boxOrigin: ContactBoxOrigin(
        at: DateTime.now().toUtc(),
        addresses: addresses,
        bundles: bundles,
      ),
    );
    await writeHold?.future;
    return true;
  }

  // rows 20 and 21
  @override
  Future<bool> decline(int userId) async {
    if (_contacts[userId]?.state != ContactState.pendingIn) return false;
    _contacts.remove(userId);
    await writeHold?.future;
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// rows 20 and 21
/// The box as one sign-in's own session reaches it: nothing goes out any more
/// once that account signed out ([ended]), as with a disposed `BoxSession`.
class _SessionBox implements BoxOutbox, BoxFriendGateOutbox {
  _SessionBox(this._box);

  final ShellBox _box;
  bool ended = false;

  @override
  Map<int, ContactOutbound> addressesFor(int peerUserId) =>
      ended ? const {} : _box.addressesFor(peerUserId);

  @override
  Map<int, ContactOutbound> siblingAddresses() =>
      ended ? const {} : _box.siblingAddresses();

  @override
  Iterable<int> coveredPeers() => ended ? const [] : _box.coveredPeers();

  @override
  Future<int?> nextLocalId() => _box.nextLocalId();

  @override
  FriendPermit? permitFor(
    int friend, {
    Iterable<ContactOutbound> to = const [],
    bool goodbye = false,
  }) => ended ? null : _box.permitFor(friend, to: to, goodbye: goodbye);

  @override
  Future<BoxSendOutcome> deliver(
    ContactOutbound to,
    Uint8List body, {
    BoxSendMode? mode,
  }) async =>
      ended ? BoxSendOutcome.failed : _box.deliver(to, body, mode: mode);

  @override
  Future<BoxSendOutcome> deliverFriend(
    ContactOutbound to,
    Uint8List body, {
    BoxSendMode? mode,
    FriendPermit? permit,
  }) async => ended
      ? BoxSendOutcome.failed
      : _box.deliverFriend(to, body, mode: mode, permit: permit);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// rows 19 and 20
/// How far the sign-in of an account is, in the order of
/// `ConnectionProvider.connect` (`connection_provider_box_test` pins it).
enum SignInPoint {
  /// The account before it signed out; nobody is named yet.
  nobody,

  /// The account is named; its contacts are still being opened.
  named,

  /// Its contacts are read and its box is handed over; the keys are still
  /// those of the account before it.
  boxAttached,

  /// Its keys are being loaded: nothing can be sealed or opened yet.
  keysLoading,
}

// rows 20 and 21
/// This account's photos: none, and the look whether one is due may wait.
class _ShellPhotos implements ProfilePhotos {
  _ShellPhotos(this._due);

  final Future<void>? Function() _due;

  @override
  Future<ProfilePhotoOutcome?> refreshIfDue() async {
    await _due();
    return null;
  }

  @override
  ProfilePhotoRef? get own => null;

  @override
  bool get ownPending => false;

  @override
  Future<void> fetchMissing() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// One device with one [MessagingProvider] over fakes of everything below
/// it: the real plaintext store, scripted Signal ([ShellEncryption]) and a
/// scripted box ([ShellBox]).
class MessagingShell {
  MessagingShell._(this.conversations, this.encryption, this.box) {
    _provider = MessagingProvider()
      ..setConversationsProvider(conversations)
      ..setEncryptionProvider(encryption)
      ..setIncomingMessageSoundEnabledForTest(false)
      ..setMediaCryptoForTest(mediaCrypto)
      ..setEmitCallback((event, data) => emitted.add(event))
      // The friends' side says it only of somebody it holds a record of.
      ..onBoxFriendshipMade = ((id, {required outgoing}) {
        if (_contacts.containsKey(id)) friendshipsTold.add(id);
      });
  }

  /// A device on which account [user] has just signed in ([signIn]).
  static Future<MessagingShell> start({int user = 1}) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final shell = MessagingShell._(
      ConversationsProvider(),
      ShellEncryption(EncryptionService()),
      ShellBox(),
    );
    await shell.signIn(user);
    return shell;
  }

  /// The provider under test, for this file alone.
  late final MessagingProvider _provider;

  /// The provider under test as a test sees it: its fixed entry points.
  late final MessagingEntryPoints messaging = _ProviderEntryPoints(_provider);
  final ConversationsProvider conversations;
  final ShellEncryption encryption;
  final ShellBox box;
  final ReversingMediaCrypto mediaCrypto = ReversingMediaCrypto();

  /// Every event the provider emitted on the account socket.
  final List<String> emitted = [];

  // rows 20 and 21
  /// Every account the person was told is a friend now.
  final List<int> friendshipsTold = [];

  /// When the box delivered every [inbound] frame.
  final DateTime receivedAt = DateTime.utc(2026, 9, 24, 12);

  /// The account signed in, null after [signOut].
  int? get user => _user;
  int? _user;

  final Map<int, Map<String, dynamic>> _chats = {};
  Map<int, ContactRecord> _contacts = {};
  int _nextLocal = kFirstLocalMessageId;

  // ---------- The session, as `ConnectionProvider` drives it ----------

  // rows 20 and 21
  /// Whether each sign-in gets a box session and a contact store of its own,
  /// dead after its sign-out, as in the app. Off, every account uses the one [box] and the
  /// one [links], and what a dead session would swallow still shows there.
  bool ownSessions = false;
  _SessionBox? _session;

  /// `ConnectionProvider.connect` for an account that is not the one
  /// connected: the sub-providers are cleared, connected fresh and told the
  /// account, then the box is handed over; the record store then opens for
  /// that account (its records are its own). The chat list starts empty.
  ///
  /// [at] runs at each [SignInPoint], with encryption not ready before the
  /// sign-in is through, and [people] puts the account's contacts in place
  /// when they are read.
  Future<void> signIn(
    int user, {
    void Function()? people,
    Future<void> Function(SignInPoint point)? at,
  }) async {
    if (at != null) {
      encryption.ready = false;
      await at(SignInPoint.nobody);
    }
    conversations.clearAll();
    _provider.clearAll();
    _chats.clear();
    _contacts.clear();
    if (ownSessions) _contacts = {};
    conversations
      ..onConnect(false)
      ..setCurrentUserId(user);
    _provider
      ..onConnect(false)
      ..setCurrentUserId(user)
      ..setToken('tok');
    if (at != null) await at(SignInPoint.named);
    _provider.boxLinks.attach(BoxLinks(outbox: _openSession()), alive: null);
    _user = user;
    people?.call();
    if (at != null) await at(SignInPoint.boxAttached);
    await encryption.store.initialize(
      user,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    if (at != null) {
      await at(SignInPoint.keysLoading);
      encryption.ready = true;
    }
    // Box-ready a moment ago: a held peer list is kept (decision 51).
    await encryption.store.markBoxListsReady(
      DateTime.now().millisecondsSinceEpoch,
    );
  }

  /// `ConnectionProvider.connect` for the account already connected: the
  /// account socket came back.
  void reconnect() {
    final user = _user!;
    conversations
      ..onConnect(true)
      ..setCurrentUserId(user);
    _provider
      ..onConnect(true)
      ..setCurrentUserId(user)
      ..setToken('tok');
  }

  // rows 20 and 21
  BoxOutbox _openSession() {
    if (!ownSessions) return box;
    _links = null;
    return _session = _SessionBox(box);
  }

  /// Logout: the sub-providers are cleared and the box is taken away.
  ///
  /// [removed]: this device was taken off its account. Its box session still
  /// deletes its queues, and its contact store stays open meanwhile.
  void signOut({bool removed = false}) {
    if (removed) {
      _contacts = {};
    } else if (ownSessions) {
      _session?.ended = true;
      _links
        ?..ended = true
        ..storeClosed = true;
    }
    conversations.clearAll();
    _provider
      ..clearAll()
      ..setActiveConversationIdForTest(null)
      ..boxLinks.reset();
    _chats.clear();
    _contacts.clear();
    _user = null;
  }

  // rows 20 and 21
  /// This install became a new device of the account signed in, by a link:
  /// its old box session is over, its contacts are wiped, and it connects
  /// again over the same contact store.
  void newDeviceLife() {
    final user = _user;
    signOut();
    _links?.storeClosed = false;
    _user = user;
    reconnect();
    _provider.boxLinks.attach(BoxLinks(outbox: _openSession()), alive: null);
  }

  // ---------- People and chats ----------

  /// Friend [id] of the account signed in: a chat [chat] with it, its live
  /// [devices], and a box queue address for each of them.
  /// [routed]: its contact record names those addresses too.
  void friend(
    int id, {
    required int chat,
    List<int> devices = const [1],
    bool routed = false,
  }) {
    final own = _user!;
    _chats[chat] = {
      'id': chat,
      'userOne': {'id': own, 'username': 'user$own', 'tag': '0001'},
      'userTwo': {'id': id, 'username': 'user$id', 'tag': '0002'},
      'createdAt': '2026-01-01T00:00:00.000Z',
      'disappearingTimer': null,
      'unreadCount': 0,
      'lastMessage': null,
    };
    seedConversations(conversations, _chats.values.toList());
    _contacts[id] = ContactRecord(
      userId: id,
      username: 'user$id',
      tag: '0002',
      state: ContactState.friend,
      legacy: ContactLegacy(conversationId: chat),
    );
    encryption.lists[id] = enrolledList(devices);
    box.addresses[id] = {
      for (final device in devices)
        device: ContactOutbound(
          peerDeviceId: device,
          sid: 'sid-$id-$device',
          sealPub: 'seal-$id-$device',
          idk: null,
        ),
    };
    if (routed) {
      _contacts[id] = _contacts[id]!.copyWith(
        outbound: box.addresses[id]!.values.toList(),
      );
    }
    _provider.refreshBoxDeviceLists();
  }

  /// The person opens [chat]: it is the chat on screen and its stored rows
  /// are read.
  Future<void> openChat(int chat) async {
    conversations.openConversation(chat);
    _provider
      ..setActiveConversationIdForTest(chat)
      ..getMessages(chat);
    await settle(80);
  }

  /// The conversation list names no active chat (it may lag the chat just
  /// opened), while the provider's rows stay as they are.
  void noActiveChat() {
    conversations.closeConversation();
    _provider.setActiveConversationIdForTest(null);
  }

  /// The person leaves the chat on screen.
  void leaveChat() {
    conversations.closeConversation();
    _provider
      ..setActiveConversationIdForTest(null)
      ..clearMessages();
  }

  // ---------- The box, inbound ----------

  /// A journaled delivery from friend [from]'s [device] that decrypts to the
  /// message [text]. Local ids count up from the first one, as on a device;
  /// [localId] names one outright (an account switch starts them again).
  BoxInboxEntry inbound(
    String text, {
    required int from,
    int device = 1,
    int? localId,
    String? wireId,
    DateTime? sentAt,
  }) {
    final id = localId ?? _nextLocal++;
    encryption.plaintexts[id] = jsonEncode(
      E2eEnvelope.build(
        text,
        msgId: wireId ?? 'wire-in-${id.toString().padLeft(8, '0')}',
        sentAt: sentAt,
      ),
    );
    return BoxInboxEntry(
      rid: 'rid-$from',
      id: 'm$id',
      localId: id,
      peerUserId: from,
      senderDeviceId: device,
      signal: '2:AQID',
      receivedAt: receivedAt,
      acked: true,
    );
  }

  // PR 2.1-0
  /// Friend [id]'s new-key frame waits calmly for the person's tap (decision
  /// 152): what the box reader leaves when it holds one.
  void calmHold(int id) =>
      _provider.seedCalmHoldForTest(id, CalmHoldState.waiting);

  // PR 2.4-3
  /// What friend [id]'s calm line shows; null when none waits.
  CalmHoldState? calmLine(int id) => _provider.calmHoldState(id);

  // PR 2.0-4
  /// The account's "read receipts and typing" switch, as `ConnectionProvider`
  /// wires it from the settings (off until a test turns it on).
  void receiptsAndTyping({required bool on}) =>
      _provider.receiptsAndTyping = () => on;

  // PR 2.2-1
  /// The person types in [chat], a box chat with friend [peer] (the
  /// composer's typing call).
  void typing(int peer, int chat) => _provider.sendTypingIndicator(peer, chat);

  // PR 2.2-2
  /// Each box action NO device took, as the chat screen hears of it.
  Stream<BoxActionFailure> get actionFailures => _provider.boxActionFailures;

  // reset-tests
  /// Whether the chat shows friend [chat]'s peer typing (the typing dots).
  bool peerTyping(int chat) => _provider.isPartnerTyping(chat);

  /// Whether the chat shows [chat]'s peer recording a voice note.
  bool peerRecordingVoice(int chat) => _provider.isPartnerRecordingVoice(chat);

  /// The box inbox read everything queued so far (`BoxInbox.onReadsIdle`):
  /// what this device took since the last drain is confirmed to its senders
  /// after one random delay.
  void readsIdle() => _provider.onBoxReadsIdle();

  // PR 2.2-3
  /// The account's profile photos (decision 138) handed over with the box,
  /// as `ConnectionProvider` wires them.
  void profilePhotos(ProfilePhotos photos) => _provider.boxLinks.attach(
    BoxLinks(outbox: box, profilePhotos: photos),
    alive: null,
  );

  /// The photo pass a box (re)connect runs (`onReady`, `onBoxReady`).
  Future<void> syncOwnPhoto() => _provider.syncOwnPhoto();

  // PR 2.0-4
  /// A journaled delivery from friend [from]'s [device] that decrypts to a
  /// `rcpt` of [kind] naming [wires] (the wire ids of messages we sent).
  BoxInboxEntry inboundReceipt(
    E2eReceiptKind kind,
    List<String> wires, {
    required int from,
    int device = 1,
  }) => inboundOf(
    E2eEnvelope.buildReceipt(kind, wires),
    from: from,
    device: device,
  );

  // PR 2.2-1
  /// A journaled delivery from friend [from]'s [device] that decrypts to a
  /// `typ` of [kind], [on] or off.
  BoxInboxEntry inboundTyping(
    E2eTypingKind kind, {
    required bool on,
    required int from,
    int device = 1,
  }) => inboundOf(
    E2eEnvelope.buildTyping(kind, on: on),
    from: from,
    device: device,
  );

  // PR 2.4-0
  /// This account's other live device ([linkSibling]).
  static const int siblingDevice = 3;

  /// The queue ids a handed-over queue is named by: any well-formed ones.
  static final String _queueId = '${'q' * 42}A';

  /// The box session's links besides the outbox, once [linkSibling] ran.
  ShellLinks get links => _links ??= ShellLinks(_contacts);
  ShellLinks? _links;

  /// This account has a second live device, [siblingDevice], and the box
  /// session's other links are handed over with the outbox.
  void linkSibling() {
    encryption.lists[_user!] = VerifiedDeviceList.enrolled(
      version: 3,
      listHash: 'H' * 44,
      authorization: const {'version': 3},
      devices: [
        for (final id in const [1, siblingDevice])
          DeviceListEntry(deviceId: id, platform: 'test', addedAtMs: 0),
      ],
    );
    _provider.boxLinks.attach(
      BoxLinks(
        outbox: _session ?? box,
        siblings: links,
        friends: links,
        firstContact: links,
        profilePhotos: _ShellPhotos(() => photoHold?.future),
      ),
      alive: null,
    );
  }

  /// A journaled delivery that decrypts to [envelope] (a map, or an
  /// [Exception] its decrypt throws) from [from]'s [device], 1 unless said —
  /// or, when [from] is this account, from [siblingDevice] through our
  /// self-queue.
  /// [preKey]: it is the first message of a Signal session.
  /// [viaRequest]: it came through our public request queue; [claim]: with the
  /// name a first contact claims there.
  BoxInboxEntry inboundOf(
    Object envelope, {
    required int from,
    int device = 1,
    int? localId,
    bool preKey = false,
    bool viaRequest = false,
    String? claim,
  }) {
    final id = localId ?? _nextLocal++;
    final own = from == _user;
    encryption.plaintexts[id] = envelope is Map
        ? jsonEncode(envelope)
        : envelope;
    return BoxInboxEntry(
      rid: own ? 'rid-self' : 'rid-$from',
      id: 'm$id',
      localId: id,
      peerUserId: from,
      senderDeviceId: own ? siblingDevice : device,
      signal: preKey ? _preKeyFrame : '2:AQID',
      receivedAt: receivedAt,
      acked: true,
      viaSelfQueue: own,
      viaRequestQueue: viaRequest,
      carriedClaim: claim,
    );
  }

  // row 27
  /// Friend [from]'s device hands us its queue through our request queue.
  BoxInboxEntry requestHandoff({required int from}) => inboundOf(
    E2eEnvelope.buildQueueHandoff(sid: _queueId, sealPub: _queueId),
    from: from,
    preKey: true,
    viaRequest: true,
  );

  // row 27
  /// This account asked account [id] over the box and waits for its answer.
  /// [served]: its record keeps the key bundle the search answer served.
  void askedOverBox(int id, {bool served = false}) {
    encryption.lists[id] = enrolledList([1]);
    _contacts[id] = ContactRecord(
      userId: id,
      username: 'user$id',
      tag: '0002',
      state: ContactState.pendingOut,
      boxOrigin: ContactBoxOrigin(
        at: DateTime.now().toUtc(),
        bundles: served
            ? {
                1: {'identityPublicKey': 'key-$id'},
              }
            : const {},
      ),
    );
  }

  // rows 20 and 21
  /// Account [id] as a search answers it: one device, on the box.
  static Map<String, dynamic> searchEntry(int id) => {
    'id': id,
    'username': 'user$id',
    'tag': '0002',
    'authorization': null,
    'devices': [
      {
        'deviceId': 1,
        'bundle': {'identityPublicKey': 'key-$id'},
        'requestSid': _queueId,
        'sealPub': _queueId,
      },
    ],
  };

  // rows 20 and 21
  /// The person's own acts on somebody, as the friends screens start them.
  Future<Object?> ask(int id) =>
      _provider.sendBoxFriendRequest(searchEntry(id));
  Future<Object?> accept(int id) {
    _provider.lookupHandle = (handle) async {
      lookups.add(handle);
      return [searchEntry(id)];
    };
    return _provider.acceptBoxFriendRequest(id);
  }

  Future<void> decline(int id) => _provider.declineBoxFriendRequest(id);

  /// Contact writes answer late from here on.
  Completer<void> holdContactWrites() =>
      (links.firstContact as _ShellFirstContact).writeHold = Completer();

  /// The own photo is being made again: what a request and an accept wait for.
  Completer<void>? photoHold;

  /// What this account's contacts are, by id.
  Map<int, ContactState> get contactStates => {
    for (final MapEntry(:key, :value) in _contacts.entries) key: value.state,
  };

  /// Every handle this device asked the server for.
  final List<String> lookups = [];

  Future<void> unfriend(int id) => _provider.endBoxFriendship(id, block: false);
  Future<void> setChatTimer(int id, int seconds) =>
      _provider.sendBoxChatTimer(id, seconds, receivedAt);

  // row 27
  /// Account [from]'s own request, sent while ours was on its way to it.
  BoxInboxEntry crossingRequest({required int from}) => inboundOf(
    E2eEnvelope.buildFriendRequest(
      sid: _queueId,
      sealPub: _queueId,
      profile: (username: 'user$from', tag: '0002', avatar: null),
    ),
    from: from,
    preKey: true,
    viaRequest: true,
    claim: BoxFirstContact.encodeClaim((username: 'user$from', tag: '0002')),
  );

  // row 27
  /// [envelope] as a friend's device seals it for us when it could address
  /// only this one: the rest of our devices get it from us.
  static Map<String, dynamic> toThisDeviceOnly(Map<String, dynamic> envelope) =>
      jsonDecode(
            E2eEnvelope.toFriend(
              jsonEncode(envelope),
              relays: true,
              addressed: const [1],
            ),
          )
          as Map<String, dynamic>;

  /// Our sibling read friend [of]'s message [text] and relays it to us.
  BoxInboxEntry relayed(String text, {required int of}) => inboundOf(
    E2eEnvelope.buildRelay(
      user: of,
      device: 1,
      envelope: jsonEncode(
        E2eEnvelope.build(text, msgId: 'wire-relayed-0001', sentAt: receivedAt),
      ),
    ),
    from: _user!,
  );

  /// Our sibling's copy of the message [text] it sent to friend [to].
  BoxInboxEntry siblingSent(String text, {required int to}) => inboundOf(
    E2eEnvelope.build(
      text,
      msgId: 'wire-sibling-0001',
      sentAt: receivedAt,
      sentTo: to,
    ),
    from: _user!,
  );

  /// Account [id] asked us over the box and its request is kept here unread.
  /// The local id of the kept frame.
  int keptRequest(int id) {
    final local = _nextLocal++;
    final E2eProfile profile = (username: 'user$id', tag: '0002', avatar: null);
    encryption.plaintexts[local] = jsonEncode(
      E2eEnvelope.buildFriendRequest(
        sid: _queueId,
        sealPub: _queueId,
        profile: profile,
      ),
    );
    _contacts[id] = ContactRecord(
      userId: id,
      username: profile.username,
      tag: profile.tag,
      state: ContactState.pendingIn,
      boxOrigin: ContactBoxOrigin(
        at: receivedAt,
        kept: [
          KeptRequest(
            deviceId: 1,
            signal: _preKeyFrame,
            at: receivedAt,
            localId: local,
          ),
        ],
      ),
    );
    return local;
  }

  /// Our sibling's word that it accepted account [id]'s request.
  BoxInboxEntry siblingAccepted(int id) => inboundOf(
    E2eEnvelope.buildFriendRelay(E2eEnvelope.typeFriendAccepted, {
      'id': id,
      'username': 'user$id',
      'tag': '0002',
      'authorization': null,
      'devices': [
        {
          'deviceId': 1,
          'bundle': {'identityPublicKey': 'key-$id'},
        },
      ],
    }),
    from: _user!,
  );

  /// Friend [from] hands us a queue in the first message of a session this
  /// device did not ask for.
  BoxInboxEntry inboundHandoff({required int from, int? localId}) => inboundOf(
    E2eEnvelope.buildQueueHandoff(sid: _queueId, sealPub: _queueId),
    from: from,
    localId: localId,
    preKey: true,
  );

  /// Whether the ping animation shows now, and the end of its animation.
  bool get pingShown => _provider.showPingEffect;
  void pingPlayed() => _provider.clearPingEffect();

  /// Offers [entry] to the provider as the box inbox does, with the contact
  /// record of its sender as the account signed in holds it (none for a
  /// stranger). The answer is the inbox's "finished with it".
  Future<bool> offer(BoxInboxEntry entry) =>
      _provider.consumeBoxEntry(entry, _contacts[entry.peerUserId]);

  // ---------- The box, outbound ----------

  /// The texts of the messages written to friend [id]'s queues so far, in
  /// order (control frames — receipts, typing, handoffs — are not messages).
  List<String> sentTo(int id) => [
    for (final (to, frame) in box.delivered)
      if (to.sid.startsWith('sid-$id-'))
        if (E2eEnvelope.parse(utf8.decode(frame.signal)) case final fields
            when fields.type == E2eEnvelope.typeMessage)
          fields.content,
  ];

  // PR 2.0-3
  /// The device-list refresh the session runs after an account socket
  /// reconnect ([reconnect] forgets the lists looked up this connect).
  void refreshDeviceLists() => _provider.refreshBoxDeviceLists();

  // PR 2.0-3
  /// The wire id (`msgId`) of every message frame written to friend [id]'s
  /// queues so far, in order: one entry per frame, so a message written
  /// twice shows twice.
  List<String?> wireIdsTo(int id) => [
    for (final (to, frame) in box.delivered)
      if (to.sid.startsWith('sid-$id-'))
        if (E2eEnvelope.parse(utf8.decode(frame.signal)) case final fields
            when fields.type == E2eEnvelope.typeMessage)
          fields.msgId,
  ];

  // PR 2.0-5
  /// Friend [id]'s verified device list is no longer held: the next inbound
  /// read from it must look it up. Lets the refresh [friend] started finish
  /// first, so it cannot put the list back.
  Future<void> forgetList(int id) async {
    await settle();
    encryption
      ..lists.remove(id)
      ..fetches.clear()
      ..forcedFetches.clear();
  }

  // PR 2.0-5
  /// [entry] as the box delivered it at [at] (an entry's delivery time is
  /// fixed when it is made; the read of a withheld frame depends on its age).
  BoxInboxEntry deliveredAt(BoxInboxEntry entry, DateTime at) => BoxInboxEntry(
    rid: entry.rid,
    id: entry.id,
    localId: entry.localId,
    peerUserId: entry.peerUserId,
    senderDeviceId: entry.senderDeviceId,
    signal: entry.signal,
    receivedAt: at,
    acked: entry.acked,
  );

  // PR 2.0-5
  /// While set, the page a link preview fetches is not answered yet.
  Completer<void>? previewHold;

  // PR 2.0-5
  /// The pages the link-preview fetch asked for, in order.
  final List<Uri> previewRequests = [];

  // PR 2.0-5
  /// `sendMessage` of [text] with the device's network answering link-preview
  /// fetches from a fake web page (after [previewHold], when set).
  void sendTextWithPreview(String text) => http.runWithClient(
    () => messaging.sendMessage(text),
    () => MockClient((request) async {
      previewRequests.add(request.url);
      await previewHold?.future;
      return http.Response(
        '<html><head><title>A page</title></head></html>',
        200,
        headers: {'content-type': 'text/html'},
      );
    }),
  );

  /// A secret note written in [chat]: encrypted, uploaded, then sent as a link.
  Future<void> sendSecretNote(String text, {required int chat}) =>
      _provider.sendAntiQuantumNote(
        content: text,
        expiresInSeconds: 3600,
        conversationId: chat,
      );

  // ---------- Time ----------

  /// Lets everything already scheduled run: [turns] event-loop turns.
  Future<void> settle([int turns = 40]) async {
    for (var i = 0; i < turns; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  void dispose() => _provider.dispose();
}

// PR 2.4-0
/// A well-formed PreKey message under some identity: what it carries is read
/// without a decrypt; [ShellEncryption] scripts everything else about it.
const String _preKeyFrame =
    '3:MwgBEiEF8XtNDxeg2ODSgZF9WzVljKAMi3o96BhcopC0f2ZzJA8aIQWh/Y/iTdmccK1M'
    'nZQbohLmkNKukx7hQq+GoBM91A3QOSJCMwohBWZpIX1eQ70M8lhtsgQWqySjribgVuGVTemA'
    'E6pPRc1DEAAYACIQG37J1whZWDe3BNmtRAH7JZh4RSdyY8BeKAEwAQ==';

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/services/box/box_friend_gate.dart';
import 'package:fireplace/services/box/box_outbox.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'box_send_harness.dart';
import 'chat_seed.dart';

/// THE one place the shell safety tests of the messaging refactor (step 2.0,
/// `docs/plans/2026-12-15-messaging-refactor-plan.md` §3) build and wire a
/// [MessagingProvider].
///
/// Those tests must stay byte-identical while the class is taken apart
/// (phases 2 and 3), so they may touch the provider only through the entry
/// points the plan fixes (§2 rule 7): `sendMessage` and the media sends,
/// `retryFailedMessage`, `deleteMessage`, `editMessage`, `getMessages`,
/// `messages`, `cachedMessagesFor`, `messageById`, `consumeBoxEntry`,
/// `kickSendPumps`, `kickSendPump`, `onConnect`, `clearAll`, `onDisconnect`,
/// `setCurrentUserId`, `clearMessages`, `onLocalHistoryWiped` and the
/// listener methods. Everything else a test needs — how the provider is
/// built, what is handed to it, the session calls `ConnectionProvider`
/// makes, the fakes behind it — is HERE, and changes here when the wiring
/// changes. A test that reaches past this file for a `setXxx`, a box field
/// or a `…ForTest` hook has left the fixed set.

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

  @override
  Future<void> clearBoxUnsent(int userId) {
    unsentCleared.add(userId);
    return super.clearBoxUnsent(userId);
  }
}

/// The box as the provider sees it, with the friend write gate as a switch
/// ([gateClosed]; open unless a test closes it).
class ShellBox extends ScriptedSendOutbox implements BoxFriendGateOutbox {
  bool gateClosed = false;

  @override
  FriendPermit? permitFor(
    int friend, {
    Iterable<ContactOutbound> to = const [],
    bool goodbye = false,
  }) => gateClosed ? null : FriendPermit.ungated(friend);

  @override
  Future<BoxSendOutcome> deliverFriend(
    ContactOutbound to,
    Uint8List body, {
    BoxSendMode? mode,
    FriendPermit? permit,
  }) async =>
      gateClosed ? BoxSendOutcome.failed : deliver(to, body, mode: mode);

  @override
  Future<BoxResult<BoxMediaRef>> uploadMediaFriend(
    ContactOutbound to,
    Uint8List framed, {
    FriendPermit? permit,
  }) => uploadMedia(to, framed);
}

/// One device with one [MessagingProvider] over fakes of everything below
/// it: the real plaintext store, scripted Signal ([ShellEncryption]) and a
/// scripted box ([ShellBox]).
class MessagingShell {
  MessagingShell._(this.conversations, this.encryption, this.box) {
    messaging = MessagingProvider()
      ..setConversationsProvider(conversations)
      ..setEncryptionProvider(encryption)
      ..setIncomingMessageSoundEnabledForTest(false)
      ..setMediaCryptoForTest(mediaCrypto)
      ..setEmitCallback((event, data) => emitted.add(event));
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

  /// The provider under test. Tests call only the fixed entry points on it.
  late final MessagingProvider messaging;
  final ConversationsProvider conversations;
  final ShellEncryption encryption;
  final ShellBox box;
  final ReversingMediaCrypto mediaCrypto = ReversingMediaCrypto();

  /// Every event the provider emitted on the account socket.
  final List<String> emitted = [];

  /// When the box delivered every [inbound] frame.
  final DateTime receivedAt = DateTime.utc(2026, 9, 24, 12);

  /// The account signed in, null after [signOut].
  int? get user => _user;
  int? _user;

  final Map<int, Map<String, dynamic>> _chats = {};
  final Map<int, ContactRecord> _contacts = {};
  int _nextLocal = kFirstLocalMessageId;

  // ---------- The session, as `ConnectionProvider` drives it ----------

  /// `ConnectionProvider.connect` for an account that is not the one
  /// connected: the sub-providers are cleared, connected fresh and told the
  /// account, then the box is handed over; the record store then opens for
  /// that account (its records are its own). The chat list starts empty.
  Future<void> signIn(int user) async {
    conversations.clearAll();
    messaging.clearAll();
    _chats.clear();
    _contacts.clear();
    conversations
      ..onConnect(false)
      ..setCurrentUserId(user);
    messaging
      ..onConnect(false)
      ..setCurrentUserId(user)
      ..setToken('tok')
      ..boxOutbox = box;
    _user = user;
    await encryption.store.initialize(
      user,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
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
    messaging
      ..onConnect(true)
      ..setCurrentUserId(user)
      ..setToken('tok');
  }

  /// Logout: the sub-providers are cleared and the box is taken away.
  void signOut() {
    conversations.clearAll();
    messaging
      ..clearAll()
      ..setActiveConversationIdForTest(null)
      ..boxOutbox = null;
    _chats.clear();
    _contacts.clear();
    _user = null;
  }

  // ---------- People and chats ----------

  /// Friend [id] of the account signed in: a chat [chat] with it, its live
  /// [devices], and a box queue address for each of them.
  void friend(int id, {required int chat, List<int> devices = const [1]}) {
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
    messaging.refreshBoxDeviceLists();
  }

  /// The person opens [chat]: it is the chat on screen and its stored rows
  /// are read.
  Future<void> openChat(int chat) async {
    conversations.openConversation(chat);
    messaging
      ..setActiveConversationIdForTest(chat)
      ..getMessages(chat);
    await settle(80);
  }

  /// The person leaves the chat on screen.
  void leaveChat() {
    conversations.closeConversation();
    messaging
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

  /// Offers [entry] to the provider as the box inbox does, with the contact
  /// record of its sender as the account signed in holds it (none for a
  /// stranger). The answer is the inbox's "finished with it".
  Future<bool> offer(BoxInboxEntry entry) =>
      messaging.consumeBoxEntry(entry, _contacts[entry.peerUserId]);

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

  // ---------- Time ----------

  /// Lets everything already scheduled run: [turns] event-loop turns.
  Future<void> settle([int turns = 40]) async {
    for (var i = 0; i < turns; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  void dispose() => messaging.dispose();
}

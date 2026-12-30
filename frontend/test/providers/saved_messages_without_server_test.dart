// The app opened without a network shows the messages this device keeps (#456):
// when they may be read before a server answered, and what the chat and the
// chat list make of it. Reading alone: nothing is sealed, sent or published
// before the encryption is ready.

import 'dart:async';

import 'package:fireplace/models/user_model.dart';
import 'package:fireplace/providers/connection_provider.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/providers/friends_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/passcode_unlock_gate.dart';
import 'package:fireplace/services/plaintext_record_codec.dart';
import 'package:fireplace/services/socket_service.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/contact_seed.dart';

const _me = 1;
const _bob = 2;
const _chat = 10;

/// A server that never answers.
class _NoServer extends SocketService {
  @override
  bool get isConnected => false;
  @override
  void connect({required String baseUrl, required String token}) {}
  @override
  void disconnect() {}
  @override
  void on(String event, void Function(dynamic) callback) {}
  @override
  void onConnect(void Function() callback) {}
  @override
  void onDisconnect(void Function(dynamic) callback) {}
}

class _Connection extends ConnectionProvider {
  _Connection() : super(socketService: _NoServer());

  final emitted = <String>[];

  @override
  void emit(String event, dynamic data) => emitted.add(event);
}

/// The encryption layer that no server has answered: it answers for the
/// records of the account they were opened for, and "none" until then.
class _Encryption extends EncryptionProvider {
  bool ready = false;
  int? openFor;
  bool otherLife = false;
  bool pageForKeys = false;
  final Map<int, Map<int, Map<String, dynamic>>> stored = {};

  @override
  bool get isE2EReady => ready;
  @override
  bool get needsDeviceLink => pageForKeys;
  @override
  Future<bool> stillPreviousDeviceLife(int userId) async => otherLife;
  @override
  Future<Map<int, Map<String, dynamic>>> allLocalMessageRecords() async => {
    ...?stored[openFor],
  };
  @override
  Future<Map<int, Map<String, dynamic>>> localMessageRecords(
    int conversationId,
  ) async => (await allLocalMessageRecords())
    ..removeWhere(
      (_, r) => r[PlaintextRecordCodec.conversationIdKey] != conversationId,
    );

  /// The newest message shown per chat, as it was marked.
  final Map<int, int> seen = {};
  @override
  Future<BoxSeenMarks?> boxSeenMarks() async => (base: 0, chats: {...seen});
  @override
  Future<void> markBoxChatSeen(int conversationId, DateTime upTo) async =>
      seen[conversationId] = upTo.millisecondsSinceEpoch;

  @override
  Future<int?> wireHolder(WireKey wire) async {
    final records = await allLocalMessageRecords();
    return records.keys
        .where(
          (id) => records[id]![PlaintextRecordCodec.wireIdKey] == wire.wireId,
        )
        .firstOrNull;
  }

  @override
  Future<Map<String, dynamic>?> getDecryptedContent(int messageId) async =>
      stored[openFor]?[messageId];

  /// A message whose delete the app did not finish before it ended.
  int? owedDelete;
  bool drainFails = false;
  @override
  Future<void> drainPurgeBacklog() async {
    if (drainFails) throw StateError('the store does not answer');
    stored[openFor]?.remove(owedDelete);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Encryption encryption;
  late ConversationsProvider chats;
  late MessagingProvider messaging;
  late _Connection connection;
  late ContactStore contacts;
  late List<int> asked;
  late Future<void> contactsReady;
  late int signedIn;

  Map<String, dynamic> record(
    String words,
    int minute, {
    DateTime? at,
    int? timer,
  }) => {
    'content': words,
    'senderId': _bob,
    PlaintextRecordCodec.conversationIdKey: _chat,
    PlaintextRecordCodec.createdAtKey:
        (at ?? DateTime.utc(2026, 12, 29, 10, minute)).millisecondsSinceEpoch,
    PlaintextRecordCodec.disappearAfterKey: ?timer,
    PlaintextRecordCodec.wireIdKey: 'wire-$minute',
    PlaintextRecordCodec.wireSenderKey: _bob,
  };

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    PasscodeUnlockGate.instance = PasscodeUnlockGate();
    addTearDown(() => PasscodeUnlockGate.instance = PasscodeUnlockGate());
    final kv = await PrefsContentKv.open();
    contactsReady = Future.value();
    contacts = ContactStore(
      open: () => contactsReady.then((_) => kv),
      selfProfile: () => UserModel(id: signedIn, username: 'self', tag: '0001'),
      lock: <T>(_, action) => action(),
      accepts: (_) => true,
    );
    for (final account in [_me, 7]) {
      signedIn = account;
      await contacts.open(account);
      await contacts.update(
        _bob,
        (_) => contactRecord(_bob, 'bob', ContactState.friend, chatId: _chat),
      );
      await contacts.settled;
      contacts.close();
    }
    encryption = _Encryption()
      ..stored[_me] = {
        kFirstLocalMessageId: record('one', 1),
        kFirstLocalMessageId + 1: record('two', 2),
      };
    chats = ConversationsProvider();
    messaging = MessagingProvider()
      ..setEncryptionProvider(encryption)
      ..setConversationsProvider(chats);
    asked = [];
    connection = _Connection()
      ..setProviders(
        encryption: encryption,
        friends: FriendsProvider(),
        conversations: chats,
        messaging: messaging,
        contactStore: contacts,
      )
      ..openRecords = (user) async {
        asked.add(user);
        encryption.openFor = user;
        return true;
      };
    addTearDown(connection.dispose);
  });

  Future<void> start([int user = _me]) async {
    signedIn = user;
    await connection.connect(user, 'token', 'http://api.test', immediate: true);
    await pumpEventQueue();
  }

  /// A phone so slow that the start stops waiting for its contacts.
  Future<void> startWithoutContacts() => runZoned(
    start,
    zoneSpecification: ZoneSpecification(
      createTimer: (_, parent, zone, wait, done) => parent.createTimer(
        zone,
        wait == ConnectionProvider.kContactStoreOpenBudget
            ? Duration.zero
            : wait,
        done,
      ),
    ),
  );

  List<String> shown() => [for (final m in messaging.messages) m.content];

  Future<List<String>> openChat() async {
    chats.openConversation(_chat);
    messaging.getMessages(_chat);
    await pumpEventQueue();
    return shown();
  }

  /// The server answered after all.
  Future<void> encryptionReady() async {
    encryption.ready = true;
    encryption.onE2EReady!();
    await pumpEventQueue();
  }

  test('no server: the chat and the chat list have what is kept, and nothing '
      'was sent for it', () async {
    await start();
    expect(chats.lastMessages[_chat]?.content, 'two');
    expect(chats.unreadCounts[_chat], 2);
    expect(await openChat(), ['one', 'two']);
    expect(messaging.storedRead(_chat), isTrue);
    expect(encryption.isE2EReady, isFalse);
    expect(connection.emitted, isEmpty);
  });

  test('a chat opened before the records are gets its rows by itself', () async {
    final opened = Completer<bool>();
    connection.openRecords = (user) async {
      final yes = await opened.future;
      encryption.openFor = user;
      return yes;
    };
    await start();
    expect(await openChat(), isEmpty);
    expect(messaging.storedRead(_chat), isFalse);
    opened.complete(true);
    await pumpEventQueue();
    expect([for (final m in messaging.messages) m.content], ['one', 'two']);
  });

  test('contacts that open too late for the start bring the messages with '
      'them', () async {
    final late = Completer<void>();
    contactsReady = late.future;
    await startWithoutContacts();
    expect(asked, isEmpty);
    late.complete();
    await pumpEventQueue();
    expect(asked, [_me]);
    expect(chats.lastMessages[_chat]?.content, 'two');
    expect(await openChat(), ['one', 'two']);
  });

  test('the encryption is ready later: no row stands twice, and what was read '
      'meanwhile is not unread again', () async {
    await start();
    await openChat();
    chats.openConversation(null);
    await encryptionReady();
    expect(chats.unreadCounts[_chat] ?? 0, 0);
    expect(await openChat(), ['one', 'two']);
  });

  group('a message with a timer waits for the encryption, for only this '
      "phone's own clock could say that it is over:", () {
    late DateTime now;
    setUp(() {
      now = DateTime.now();
      encryption.stored[_me] = {
        kFirstLocalMessageId: record(
          'older',
          1,
          at: now.subtract(const Duration(hours: 3)),
        ),
        kFirstLocalMessageId + 1: record(
          'fleeting',
          2,
          at: now.subtract(const Duration(hours: 2)),
          timer: 3600,
        ),
        kFirstLocalMessageId + 2: record(
          'newer',
          3,
          at: now.subtract(const Duration(hours: 1)),
        ),
      };
    });

    test('its chat shows the others and knows that one is missing', () async {
      await start();
      expect(await openChat(), ['older', 'newer']);
      expect(messaging.timersWaitIn(_chat), isTrue);
      await encryptionReady();
      expect(shown(), ['older', 'fleeting', 'newer']);
      expect(messaging.timersWaitIn(_chat), isFalse);
      expect(messaging.storedRead(_chat), isTrue);
    });

    test('a chat with nothing else does not say that it is empty', () async {
      encryption.stored[_me]!
        ..remove(kFirstLocalMessageId)
        ..remove(kFirstLocalMessageId + 2);
      await start();
      expect(await openChat(), isEmpty);
      expect(messaging.timersWaitIn(_chat), isTrue);
      expect(messaging.storedRead(_chat), isFalse);
      await encryptionReady();
      expect(shown(), ['fleeting']);
    });

    test('the list keeps the last words and the count of its chat back, but '
        'not its place, and then has them whole', () async {
      DateTime? place() => chats.rowTimeOf(_chat)?.toLocal();
      final sent = now.subtract(const Duration(hours: 1));
      await start();
      expect(chats.lastMessages, isEmpty);
      expect(chats.unreadCounts[_chat] ?? 0, 0);
      expect(place()!.difference(sent).inSeconds, 0);
      await encryptionReady();
      expect(chats.lastMessages[_chat]?.content, 'newer');
      expect(chats.unreadCounts[_chat], 3);
      expect(place()!.difference(sent).inSeconds, 0);
    });

    test('its chat keeps no place for messages that are gone by then', () async {
      await start();
      expect(chats.rowTimeOf(_chat), isNotNull);
      encryption.stored[_me]!.clear();
      await encryptionReady();
      expect(chats.rowTimeOf(_chat), isNull);
    });

    test('nothing of its chat counts as seen meanwhile, or it would too', () async {
      await start();
      await openChat();
      chats.openConversation(null);
      await encryptionReady();
      expect(chats.unreadCounts[_chat], 3);
    });

    test('pinned, it does not stand at the top either', () async {
      signedIn = _me;
      await contacts.open(_me);
      await contacts.update(
        _bob,
        (_) => contactRecord(
          _bob,
          'bob',
          ContactState.friend,
          chatId: _chat,
          settings: ContactSettings(
            boxPin: BoxPin(at: now.toUtc(), senderId: _bob, wireId: 'wire-2'),
          ),
        ),
      );
      await contacts.settled;
      contacts.close();
      await start();
      await openChat();
      expect(
        chats.getConversationById(_chat)!.pinnedMessagePreview,
        isNull,
      );
      await encryptionReady();
      expect(
        chats.getConversationById(_chat)!.pinnedMessagePreview?.content,
        'fleeting',
      );
    });

    test('one that is over is not waited for', () async {
      encryption.stored[_me]![kFirstLocalMessageId + 1] = record(
        'fleeting',
        2,
        at: now.subtract(const Duration(days: 2)),
        timer: 3600,
      );
      await start();
      expect(chats.lastMessages[_chat]?.content, 'newer');
      expect(await openChat(), ['older', 'newer']);
      expect(messaging.timersWaitIn(_chat), isFalse);
      expect(messaging.storedRead(_chat), isTrue);
    });

    test('a chat that is cleared meanwhile waits for nothing', () async {
      await start();
      await openChat();
      messaging.clearChatHistory(_chat);
      expect(messaging.timersWaitIn(_chat), isFalse);
    });

    test('nor does one whose messages all went with "delete all"', () async {
      await start();
      await openChat();
      messaging.onLocalHistoryWiped();
      expect(messaging.timersWaitIn(_chat), isFalse);
    });
  });

  test('a delete that the end of the app cut short is finished before anything '
      'shows', () async {
    encryption.owedDelete = kFirstLocalMessageId + 1;
    await start();
    expect(chats.lastMessages[_chat]?.content, 'one');
    expect(await openChat(), ['one']);
  });

  test('owed deletes that cannot be looked at keep everything shut', () async {
    encryption.drainFails = true;
    await start();
    expect(messaging.recordsOpen, isFalse);
    expect(chats.lastMessages, isEmpty);
  });

  test('nothing is read while the gate of the app lock is closed', () async {
    PasscodeUnlockGate.instance.close();
    await start();
    expect(asked, isEmpty);
    expect(await openChat(), isEmpty);
    PasscodeUnlockGate.instance.open();
    await pumpEventQueue();
    expect(asked, [_me]);
    expect([for (final m in messaging.messages) m.content], ['one', 'two']);
  });

  test('an install that was another device of the account stays shut', () async {
    encryption.otherLife = true;
    await start();
    expect(asked, isEmpty);
    expect(messaging.recordsOpen, isFalse);
  });

  test('an install that may not open them (no keys of its own) is as before: '
      'the chat does not say that it is empty', () async {
    connection.openRecords = (_) async => false;
    await start();
    expect(await openChat(), isEmpty);
    expect(messaging.recordsOpen, isFalse);
    expect(messaging.storedRead(_chat), isFalse);
  });

  test('where nobody opens them (the web) they wait for the encryption', () async {
    connection.openRecords = null;
    await start();
    expect(await openChat(), isEmpty);
    expect(messaging.recordsOpen, isFalse);
  });

  test('a page that asks for the keys shuts them again', () async {
    await start();
    expect(messaging.recordsOpen, isTrue);
    encryption.pageForKeys = true;
    expect(messaging.recordsOpen, isFalse);
  });

  test('the app lock takes the stores away: they are open no more', () async {
    await start();
    encryption.onPasscodeLockRevoke!();
    expect(messaging.recordsOpen, isFalse);
  });

  test('signed out while they were being opened: nothing opens', () async {
    final opened = Completer<bool>();
    connection.openRecords = (user) {
      encryption.openFor = user;
      return opened.future;
    };
    await start();
    connection.disconnect(isLogout: true);
    opened.complete(true);
    await pumpEventQueue();
    expect(messaging.recordsOpen, isFalse);
    expect(chats.lastMessages, isEmpty);
  });

  test('another account signs in: it sees its own alone', () async {
    await start();
    expect(await openChat(), ['one', 'two']);
    connection
      ..disconnect(isLogout: true)
      ..openRecords = (_) async => false;
    await start(7);
    expect(messaging.recordsOpen, isFalse);
    expect(messaging.messages, isEmpty);
    expect(chats.lastMessages, isEmpty);
    expect(chats.unreadCounts, isEmpty);
  });
}

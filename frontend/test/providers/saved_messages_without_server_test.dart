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
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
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
  bool askedToKeepKeys = false;
  final Map<int, Map<int, Map<String, dynamic>>> stored = {};

  @override
  bool get isE2EReady => ready;
  @override
  bool get needsDeviceLink => pageForKeys;
  @override
  bool get keepKeysPending => askedToKeepKeys;
  @override
  Future<bool> stillPreviousDeviceLife(int userId) async => otherLife;
  @override
  Future<Map<int, Map<String, dynamic>>> allLocalMessageRecords() async => {
    ...?stored[openFor],
  };

  /// The next read of a chat gives what it found only once this completes.
  Completer<void>? holdNextRead;
  @override
  Future<Map<int, Map<String, dynamic>>> localMessageRecords(
    int conversationId,
  ) async {
    final hold = holdNextRead;
    holdNextRead = null;
    final found = await allLocalMessageRecords();
    await hold?.future;
    return found..removeWhere(
      (_, r) => r[PlaintextRecordCodec.conversationIdKey] != conversationId,
    );
  }

  /// The newest message shown per chat, as it was marked: never backwards.
  final Map<int, int> seen = {};
  @override
  Future<BoxSeenMarks?> boxSeenMarks() async => (base: 0, chats: {...seen});
  @override
  Future<void> markBoxChatSeen(int conversationId, DateTime upTo) async {
    final at = upTo.millisecondsSinceEpoch;
    if (at > (seen[conversationId] ?? 0)) seen[conversationId] = at;
  }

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
  Completer<void>? holdDrain;
  @override
  Future<void> drainPurgeBacklog() async {
    await holdDrain?.future;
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
    DateTime? shownAt,
    int from = _bob,
  }) => {
    'content': words,
    'senderId': from,
    PlaintextRecordCodec.conversationIdKey: _chat,
    PlaintextRecordCodec.createdAtKey:
        (at ?? DateTime.utc(2026, 12, 29, 10, minute)).millisecondsSinceEpoch,
    PlaintextRecordCodec.disappearAfterKey: ?timer,
    // Its countdown runs from there.
    'ttlFrom': ?shownAt?.millisecondsSinceEpoch,
    PlaintextRecordCodec.wireIdKey: 'wire-$minute',
    PlaintextRecordCodec.wireSenderKey: from,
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

  /// As its screen does when it comes.
  Future<List<String>> openChat() async {
    chats.openConversation(_chat);
    messaging
      ..loadCachedMessages(_chat)
      ..getMessages(_chat);
    await pumpEventQueue();
    return shown();
  }

  /// As its screen does when it goes.
  void leaveChat() {
    chats.closeConversation();
    messaging.clearMessages();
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

  test('nothing shows while they are being opened, though they can be read: a '
      'delete may not be finished', () async {
    final opened = Completer<bool>();
    encryption.owedDelete = kFirstLocalMessageId + 1;
    connection.openRecords = (user) {
      encryption.openFor = user;
      return opened.future;
    };
    await start();
    expect(await openChat(), isEmpty);
    await messaging.applyStoredBoxLastMessages(again: true);
    expect(chats.lastMessages, isEmpty);
    expect(chats.unreadCounts, isEmpty);
    expect(messaging.recordsOpen, isFalse);
    expect(messaging.storedRead(_chat), isFalse);
    opened.complete(true);
    await pumpEventQueue();
    expect(shown(), ['one']);
    expect(chats.lastMessages[_chat]?.content, 'one');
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

  test('so do contacts that would not open and are asked for again', () async {
    contactsReady = Future.error(const ContactStoreUnavailable('keystore'));
    await start();
    expect(connection.contactStoreFailed, isTrue);
    expect(asked, isEmpty);
    contactsReady = Future.value();
    await connection.retryContactStore();
    await pumpEventQueue();
    expect(asked, [_me]);
    expect(chats.lastMessages[_chat]?.content, 'two');
    expect(await openChat(), ['one', 'two']);
  });

  test('a second try for the contacts that outlives its sign-in brings the '
      'next account nothing', () async {
    contactsReady = Future.error(const ContactStoreUnavailable('keystore'));
    connection.openRecords = (user) async {
      asked.add(user);
      if (user != _me) return false;
      encryption.openFor = user;
      return true;
    };
    await start();
    final late = Completer<void>();
    contactsReady = late.future;
    final retry = connection.retryContactStore();
    await pumpEventQueue();
    connection.disconnect(isLogout: true);
    contactsReady = Future.value();
    await start(7);
    late.complete();
    await retry;
    await pumpEventQueue();
    expect(asked, [7]);
    expect(chats.lastMessages, isEmpty);
    expect(await openChat(), isEmpty);
  });

  test('a chat opened while they were being opened reads what it can once that '
      'is refused, for the encryption has begun; what has a timer waits all '
      'the same', () async {
    encryption.stored[_me]![kFirstLocalMessageId + 2] = record(
      'fleeting',
      3,
      at: DateTime.now().subtract(const Duration(minutes: 1)),
      timer: 3600,
    );
    connection.openRecords = (user) {
      encryption.openFor = user;
      return Completer<bool>().future;
    };
    await start();
    expect(await openChat(), isEmpty);
    connection.openRecords = (_) async => false;
    await start();
    expect(shown(), ['one', 'two']);
    expect(messaging.recordsOpen, isFalse);
    expect(messaging.timersWaitIn(_chat), isTrue);
    await encryptionReady();
    expect(shown(), ['one', 'two', 'fleeting']);
    expect(messaging.timersWaitIn(_chat), isFalse);
  });

  test("the phone's card stays until the unread messages were counted whole", () async {
    encryption.stored[_me] = {
      kFirstLocalMessageId: record(
        'fleeting',
        1,
        at: DateTime.now().subtract(const Duration(minutes: 1)),
        timer: 3600,
      ),
    };
    var taken = 0;
    chats
      ..boxCaughtUp = (() => true)
      ..onAllRead = () => taken++;
    await start();
    expect(messaging.recordsOpen, isTrue);
    expect(taken, 0);
    await encryptionReady();
    expect(chats.unreadCounts[_chat], 1);
    expect(taken, 0);
  });

  test('the encryption is ready later: no row stands twice, and what was read '
      'meanwhile is not unread again', () async {
    await start();
    await openChat();
    leaveChat();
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

    void onlyFleeting() => encryption.stored[_me]!
      ..remove(kFirstLocalMessageId)
      ..remove(kFirstLocalMessageId + 2);

    test('a chat with nothing else does not say that it is empty', () async {
      onlyFleeting();
      await start();
      expect(await openChat(), isEmpty);
      expect(messaging.timersWaitIn(_chat), isTrue);
      expect(messaging.storedRead(_chat), isFalse);
      await encryptionReady();
      expect(shown(), ['fleeting']);
    });

    test('whoever shows the chat is told that they wait, with no row to '
        'show either', () async {
      onlyFleeting();
      await start();
      var told = 0;
      messaging.addListener(() {
        if (messaging.timersWaitIn(_chat)) told++;
      });
      await openChat();
      expect(told, 1);
    });

    test('nor does it show while the records are being opened, or under a page '
        'that asks for the keys', () async {
      final opened = Completer<bool>();
      connection.openRecords = (user) {
        encryption.openFor = user;
        return opened.future;
      };
      await start();
      expect(await openChat(), isEmpty);
      opened.complete(true);
      await pumpEventQueue();
      expect(shown(), ['older', 'newer']);
      encryption.pageForKeys = true;
      expect(await openChat(), ['older', 'newer']);
    });

    test('none waits any more once the encryption is ready, in a chat that '
        'was left as well', () async {
      await start();
      await openChat();
      leaveChat();
      await encryptionReady();
      expect(messaging.timersWaitIn(_chat), isFalse);
    });

    test('a read that began before the records were open, and found none, '
        'does not say that none waits', () async {
      final early = encryption.holdNextRead = Completer<void>();
      final opened = Completer<bool>();
      connection.openRecords = (user) async {
        final yes = await opened.future;
        encryption.openFor = user;
        return yes;
      };
      signedIn = _me;
      unawaited(
        connection.connect(_me, 'token', 'http://api.test', immediate: true),
      );
      chats.openConversation(_chat);
      messaging.getMessages(_chat);
      await pumpEventQueue();
      opened.complete(true);
      await pumpEventQueue();
      expect(shown(), ['older', 'newer']);
      expect(messaging.timersWaitIn(_chat), isTrue);
      early.complete();
      await pumpEventQueue();
      expect(messaging.timersWaitIn(_chat), isTrue);
      expect(messaging.storedRead(_chat), isFalse);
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

    test('what was read of its chat stays read, up to the first one that '
        'waits, which would count as seen with a newer one', () async {
      await start();
      await openChat();
      leaveChat();
      await encryptionReady();
      expect(chats.unreadCounts[_chat], 2);
    });

    test('nor does it count as seen when the encryption is ready but its chat '
        'was not read whole yet', () async {
      await start();
      await openChat();
      // Again, as a return to the app does: its rows stay in memory from now on.
      await openChat();
      leaveChat();
      await encryptionReady();
      final read = encryption.holdNextRead = Completer<void>();
      expect(await openChat(), ['older', 'newer']);
      leaveChat();
      read.complete();
      await pumpEventQueue();
      final fleeting = encryption.stored[_me]![kFirstLocalMessageId + 1]!;
      expect(
        encryption.seen[_chat],
        lessThan(fleeting[PlaintextRecordCodec.createdAtKey] as int),
      );
      await openChat();
      expect(
        encryption.seen[_chat],
        greaterThan(fleeting[PlaintextRecordCodec.createdAtKey] as int),
      );
    });

    test('one that was shown before and still runs down keeps nothing '
        'unread', () async {
      final sent = now.subtract(const Duration(hours: 2));
      encryption
        ..stored[_me]![kFirstLocalMessageId + 1] = record(
          'fleeting',
          2,
          at: sent,
          timer: 3600 * 24,
          shownAt: sent.add(const Duration(minutes: 1)),
        )
        ..seen[_chat] = sent.millisecondsSinceEpoch;
      await start();
      expect(await openChat(), ['older', 'newer']);
      expect(messaging.timersWaitIn(_chat), isTrue);
      leaveChat();
      await encryptionReady();
      expect(chats.unreadCounts[_chat] ?? 0, 0);
    });

    test('one of our own that waits keeps nothing unread', () async {
      encryption.stored[_me]![kFirstLocalMessageId + 1] = record(
        'ours',
        2,
        at: now.subtract(const Duration(hours: 2)),
        timer: 3600 * 24,
        from: _me,
      );
      await start();
      expect(await openChat(), ['older', 'newer']);
      expect(messaging.timersWaitIn(_chat), isTrue);
      leaveChat();
      await encryptionReady();
      expect(chats.unreadCounts[_chat] ?? 0, 0);
      expect(await openChat(), ['older', 'ours', 'newer']);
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

    test('a chat that is cleared meanwhile waits for nothing and is empty', () async {
      await start();
      await openChat();
      messaging.clearChatHistory(_chat);
      expect(messaging.messages, isEmpty);
      expect(messaging.timersWaitIn(_chat), isFalse);
      expect(messaging.storedRead(_chat), isTrue);
    });

    test('so does one whose messages all went with "delete all"', () async {
      await start();
      await openChat();
      messaging.onLocalHistoryWiped();
      expect(messaging.messages, isEmpty);
      expect(messaging.timersWaitIn(_chat), isFalse);
      expect(messaging.storedRead(_chat), isTrue);
    });
  });

  test('a delete that the end of the app cut short is finished before anything '
      'shows', () async {
    encryption.owedDelete = kFirstLocalMessageId + 1;
    await start();
    expect(chats.lastMessages[_chat]?.content, 'one');
    expect(await openChat(), ['one']);
  });

  test('owed deletes that cannot be looked at keep everything shut until the '
      'encryption is ready', () async {
    encryption.drainFails = true;
    await start();
    expect(messaging.recordsOpen, isFalse);
    expect(chats.lastMessages, isEmpty);
    expect(await openChat(), isEmpty);
    expect(messaging.storedRead(_chat), isFalse);
    await encryptionReady();
    expect(shown(), ['one', 'two']);
    expect(chats.lastMessages[_chat]?.content, 'two');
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

  test('where they may not be opened because the encryption has begun already, '
      'a chat reads what it can, as before', () async {
    connection.openRecords = (_) async => false;
    encryption.openFor = _me;
    await start();
    expect(messaging.recordsOpen, isFalse);
    expect(await openChat(), ['one', 'two']);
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
    encryption
      ..pageForKeys = false
      ..askedToKeepKeys = true;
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

  test('signed out while an unfinished delete was being finished: nothing '
      'opens', () async {
    final drained = encryption.holdDrain = Completer<void>();
    await start();
    expect(asked, [_me]);
    connection.disconnect(isLogout: true);
    drained.complete();
    await pumpEventQueue();
    expect(messaging.recordsOpen, isFalse);
    expect(chats.lastMessages, isEmpty);
  });

  group('another account signs in: the encryption layer lets the one before '
      'go', () {
    const nobody = ServerIdentityGuard(exists: false);
    setUp(() => FlutterSecureStorage.setMockInitialValues({}));

    test('at once, though the connect itself is put off for a moment', () async {
      final service = encryption.encryptionService;
      await service.initialize(_me, checkServerIdentity: () async => nobody);
      await start();
      connection.disconnect(isLogout: true);
      expect(service.activeUserId, _me, reason: 'the sign-in decides');

      unawaited(connection.connect(7, 'token', 'http://api.test'));
      expect(service.activeUserId, isNull);
      expect(service.isInitialized, isFalse);
    });

    test('but never on a reconnect of its own', () async {
      final service = encryption.encryptionService;
      await service.initialize(_me, checkServerIdentity: () async => nobody);
      await start();
      await start();
      expect(service.activeUserId, _me);
      expect(service.isInitialized, isTrue);
    });

    test('also when its messages were still being opened then', () async {
      await EncryptionService().initialize(
        _me,
        checkServerIdentity: () async => nobody,
      );
      final service = encryption.encryptionService;
      final slow = Completer<void>();
      connection.openRecords = (user) async {
        await slow.future;
        return service.openRecords(user);
      };
      await start();
      connection
        ..disconnect(isLogout: true)
        ..openRecords = (_) async => false;
      await start(7);
      slow.complete();
      await pumpEventQueue();
      expect(service.activeUserId, isNull);
      expect(messaging.recordsOpen, isFalse);
    });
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

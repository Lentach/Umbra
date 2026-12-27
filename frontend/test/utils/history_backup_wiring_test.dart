import 'dart:convert';

import 'package:fireplace/models/user_model.dart';
import 'package:fireplace/providers/connection_provider.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/providers/friends_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/services/backup/history_backup.dart';
import 'package:fireplace/services/backup/history_backup_service.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/plaintext_record_codec.dart';
import 'package:fireplace/services/socket_service.dart';
import 'package:fireplace/utils/history_backup_wiring.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/passcode_fakes.dart';

class _MuteSocket extends SocketService {
  final _handlers = <String, void Function(dynamic)>{};
  @override
  bool get isConnected => false;
  @override
  void connect({required String baseUrl, required String token}) {}
  @override
  void disconnect() {}
  @override
  void on(String event, void Function(dynamic) callback) =>
      _handlers[event] = callback;
  @override
  void onConnect(void Function() callback) {}
  @override
  void onDisconnect(void Function(dynamic) callback) {}
  void ready() => _handlers['socketReady']?.call({'deviceId': 1});
}

/// The keys of this phone are in order.
class _Keys extends EncryptionProvider {
  _Keys(EncryptionService service) : super(service: service);
  @override
  bool get isE2EReady => true;
  @override
  Future<void> initializeE2E(int userId) async {}
}

/// Writes down whom each pass over the friends' device lists found.
class _Lists extends MessagingProvider {
  _Lists(this.people);
  final Iterable<int> Function() people;
  final passes = <List<int>>[];
  @override
  void refreshBoxDeviceLists() => passes.add([...people()]);
}

/// A friend who comes only from the history file is a friend at once: in the
/// lists, with the last text of the chat, and their devices are looked up,
/// without which a text to them waits. It used to take a restart.
void main() {
  const chat = 281474976710700;

  Map<String, Object> text(String content, int sender, int inChat) => {
    'content': content,
    'senderId': sender,
    PlaintextRecordCodec.conversationIdKey: inChat,
    PlaintextRecordCodec.createdAtKey: DateTime.utc(
      2026,
      12,
      20,
    ).millisecondsSinceEpoch,
  };

  ContactRecord friendOf(int id, int inChat) => ContactRecord(
    userId: id,
    username: 'peer$id',
    tag: '0001',
    state: ContactState.friend,
    legacy: ContactLegacy(conversationId: inChat),
  );

  /// Reads a file with friend 42 and one text of theirs in on a phone that
  /// is [online], or was started without a network and gets one afterwards.
  /// [before]: what this phone holds already.
  Future<({FriendsProvider friends, ConversationsProvider chats, _Lists lists})>
  readIn(
    WidgetTester tester, {
    required bool online,
    Future<void> Function(ContactStore store, EncryptionService service)?
    before,
  }) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final service = EncryptionService();
    final keys = _Keys(service);
    final friends = FriendsProvider();
    final chats = ConversationsProvider();
    final socket = _MuteSocket();
    late final ContactStore store;
    late final _Lists lists;
    late final ConnectionProvider connection;
    late final HistoryBackupCodec codec;
    Future<void> networkIsThere() async {
      await service.initialize(
        7,
        checkServerIdentity: () async =>
            const ServerIdentityGuard(exists: false),
      );
      socket.ready();
      keys.onE2EReady?.call();
      await pumpEventQueue();
    }

    await tester.runAsync(() async {
      codec = HistoryBackupCodec(
        kdf: FakePasscodeKdf(),
        sealer: FakeContentSealer(),
      );
      store = ContactStore(
        open: () => service.contentKv,
        lock: <T>(_, action) => action(),
        accepts: (_) => true,
      );
      lists = _Lists(() => store.all.map((r) => r.userId))
        ..setEncryptionProvider(keys)
        ..setConversationsProvider(chats);
      connection = ConnectionProvider(socketService: socket)
        ..setProviders(
          encryption: keys,
          friends: friends,
          conversations: chats,
          messaging: lists,
          contactStore: store,
        );
      await connection.connect(7, 'jwt', 'http://t', immediate: true);
      await store.setSelf(UserModel(id: 7, username: 'me', tag: '0007'));
      await before?.call(store, service);
      if (online) await networkIsThere();
    });
    addTearDown(() => connection.disconnect(isLogout: true));

    late HistoryBackupService backup;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<EncryptionProvider>.value(value: keys),
          ChangeNotifierProvider<ConversationsProvider>.value(value: chats),
          ChangeNotifierProvider<ConnectionProvider>.value(value: connection),
        ],
        child: Builder(
          builder: (context) {
            backup = historyBackupOf(context, codec: codec);
            return const SizedBox();
          },
        ),
      ),
    );
    expect(friends.friends.where((f) => f.id == 42), isEmpty);

    await tester.runAsync(() async {
      final counts = await backup.importBytes(
        userId: 7,
        bytes: await codec.seal(
          HistoryBackupPayload(
            userId: 7,
            records: {
              'e2e_7_decrypted_$kFirstLocalMessageId': jsonEncode(
                text('an old text', 42, chat),
              ),
            },
            contacts: {
              ContactStore.recordKey(7, 42): jsonEncode(
                friendOf(42, chat).toJson(),
              ),
            },
          ),
          'pw',
        ),
        passphrase: 'pw',
      );
      expect(counts, (records: 1, contacts: 1));
      if (!online) await networkIsThere();
    });
    // The pass over the stored rows reads the disk, in steps of the real and of
    // the test's clock: wait for what it brings.
    for (var i = 0; i < 100 && chats.lastMessages[chat] == null; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    return (friends: friends, chats: chats, lists: lists);
  }

  testWidgets('a friend from the file is there without a restart, with the '
      'last text, and their devices are looked up', (tester) async {
    final (:friends, :chats, :lists) = await readIn(tester, online: true);

    expect([for (final f in friends.friends) f.id], [42]);
    expect([for (final c in chats.conversations) c.id], [chat]);
    expect(lists.passes.last, [42]);
    expect(chats.lastMessages[chat]?.content, 'an old text');
  });

  // The first pass over the stored rows needs this phone's keys, which come
  // with the network. A file read in before that must not use the pass up.
  testWidgets('read in without a network: once it is there every chat has its '
      'last line and its badge', (tester) async {
    const here = 281474976710710;
    final (:friends, :chats, :lists) = await readIn(
      tester,
      online: false,
      before: (store, service) async {
        await store.update(41, (_) => friendOf(41, here));
        await store.allocateLocalIds(5);
        await (await service.contentKv).setString(
          'e2e_7_decrypted_${kFirstLocalMessageId + 1}',
          jsonEncode(text('already here', 41, here)),
        );
        await (await service.contentKv).setString(
          'e2e_7_boxseen_v1',
          jsonEncode({'b': 0, 'c': <String, int>{}}),
        );
      },
    );

    expect([for (final f in friends.friends) f.id]..sort(), [41, 42]);
    expect(lists.passes, isNotEmpty);
    expect(chats.lastMessages[here]?.content, 'already here');
    expect(chats.lastMessages[chat]?.content, 'an old text');
    expect(chats.getUnreadCount(here), 1);
  });
}

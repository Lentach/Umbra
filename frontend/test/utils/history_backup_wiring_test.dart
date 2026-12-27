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
/// lists, with the last text of the chat, and with the pass behind him that
/// makes texts to him possible. It used to take a restart.
void main() {
  testWidgets('a friend from the file is there without a restart, and texts '
      'to them can go', (tester) async {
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
    await tester.runAsync(() async {
      await service.initialize(
        7,
        checkServerIdentity: () async =>
            const ServerIdentityGuard(exists: false),
      );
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
      socket.ready();
      keys.onE2EReady?.call();
      await pumpEventQueue();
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
    expect(friends.friends, isEmpty, reason: 'precondition');

    const chat = 281474976710700;
    final text = {
      'content': 'an old text',
      'senderId': 42,
      PlaintextRecordCodec.conversationIdKey: chat,
      PlaintextRecordCodec.createdAtKey: DateTime.utc(
        2026,
        12,
        20,
      ).millisecondsSinceEpoch,
    };
    await tester.runAsync(() async {
      final counts = await backup.importBytes(
        userId: 7,
        bytes: await codec.seal(
          HistoryBackupPayload(
            userId: 7,
            records: {'e2e_7_decrypted_$kFirstLocalMessageId': jsonEncode(text)},
            contacts: {
              ContactStore.recordKey(7, 42): jsonEncode(
                ContactRecord(
                  userId: 42,
                  username: 'peer42',
                  tag: '0001',
                  state: ContactState.friend,
                  legacy: const ContactLegacy(conversationId: chat),
                ).toJson(),
              ),
            },
          ),
          'pw',
        ),
        passphrase: 'pw',
      );
      expect(counts, (records: 1, contacts: 1));
      await pumpEventQueue(times: 100);
    });

    expect([for (final f in friends.friends) f.id], [42]);
    expect([for (final c in chats.conversations) c.id], [chat]);
    expect(lists.passes.last, [42]);
    expect(chats.lastMessages[chat]?.content, 'an old text');
  });
}

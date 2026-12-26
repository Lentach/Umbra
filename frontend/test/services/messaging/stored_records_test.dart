import 'dart:convert';

import 'package:fireplace/models/message_labels.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/messaging/account_scope.dart';
import 'package:fireplace/services/messaging/chat_directory.dart';
import 'package:fireplace/services/messaging/signal_port.dart';
import 'package:fireplace/services/messaging/stored_records.dart';
import 'package:fireplace/services/plaintext_record_codec.dart';
import 'package:fireplace/utils/message_expiry.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/box_send_fakes.dart';
import '../../support/chat_seed.dart';
import '../../support/profile_photo_fakes.dart';

/// The stored records' rules (PR 2.3-1 of the messaging refactor, release-3
/// design §2): a box message written as its record (decision 14: the record
/// is the only copy), and a record read back as the row it stands for. Each
/// test is red under a recorded mutant (`scripts/messaging-mutants.mjs`, ids
/// C01 to C15).
///
/// This device is device 1 of account 5 (the two ids differ on purpose: a
/// record that named the account as its writer must fail); Bob (2) is a
/// friend, chat 7.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const own = 5;
  const ownDevice = 1; // SendEncryption.ownDeviceId
  const bob = 2;
  const chat = 7;

  late EncryptionService store;
  late StoredRecords records;
  late AccountScope account;

  /// When every message here was sent: now, in whole ms (a record keeps ms).
  late DateTime sentAt;

  int local(int n) => kFirstLocalMessageId + n;

  MessageModel message(
    int id,
    int senderId, {
    String content = 'hello',
    MessageDeliveryStatus status = MessageDeliveryStatus.sent,
    String? wireId,
    int? ttl,
    DateTime? expiresAt,
  }) => MessageModel(
    id: id,
    content: content,
    senderId: senderId,
    senderUsername: '',
    conversationId: chat,
    createdAt: sentAt,
    deliveryStatus: status,
    wireId: wireId,
    disappearAfterSeconds: ttl,
    expiresAt: expiresAt,
  );

  Future<Map<int, MessageModel>> rows() async => {
    for (final row in await records.rowsOf(chat)) row.id: row,
  };

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    store = EncryptionService();
    await store.initialize(
      own,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    sentAt = DateTime.fromMillisecondsSinceEpoch(
      DateTime.now().millisecondsSinceEpoch,
      isUtc: true,
    );
    final chats = ConversationsProvider()..setCurrentUserId(own);
    seedConversations(chats, [
      {
        'id': chat,
        'userOne': {'id': own, 'username': 'user$own', 'tag': '0001'},
        'userTwo': {'id': bob, 'username': 'user$bob', 'tag': '0002'},
        'createdAt': '2026-01-01T00:00:00.000Z',
        'disappearingTimer': null,
      },
    ]);

    final port = EncryptionSignalPort()..provider = SendEncryption(store);
    account = AccountScope()..userId = own;
    records = BoxStoredRecords(
      account: account,
      signal: port,
      rows: port,
      chats: ConversationsChatDirectory()..provider = chats,
    );
  });

  group('the writer', () {
    test(
      'our own message sent from here names this device as its writer and '
      'the identity it was sealed for',
      () async {
        await records.persist(
          message(local(1), own, wireId: 'w1'),
          writtenHere: true,
          sealedFor: 'idk-bob',
        );

        expect(
          await store.getDecryptedContent(local(1)),
          allOf(
            containsPair(PlaintextRecordCodec.writtenHereKey, ownDevice),
            containsPair(PlaintextRecordCodec.sealedForKey, 'idk-bob'),
          ),
        );
      },
    );

    test(
      "a sibling's sent copy names no writer, so the re-send never takes it "
      'for one of ours',
      () async {
        await records.persist(
          message(local(2), own, wireId: 'w2'),
          sealedFor: 'idk-bob',
        );

        final record = await store.getDecryptedContent(local(2));
        expect(record, isNotNull);
        expect(
          record!.keys,
          isNot(
            anyOf(
              contains(PlaintextRecordCodec.writtenHereKey),
              contains(PlaintextRecordCodec.sealedForKey),
            ),
          ),
        );
      },
    );

    test('a row holding the decryption-failed label stores nothing', () async {
      await records.persist(
        message(local(3), bob, content: kDecryptionFailedLabel),
      );

      expect(await store.recordExists(local(3)), isFalse);
    });

    test(
      'a received disappearing message not shown yet is stamped to be '
      'destroyed 1 day after its send',
      () async {
        await records.persist(message(local(4), bob, wireId: 'w4', ttl: 3600));

        expect(
          await store.getDecryptedContent(local(4)),
          containsPair(
            PlaintextRecordCodec.expiresAtKey,
            sentAt
                .add(const Duration(seconds: kNeverReadRetentionSeconds))
                .millisecondsSinceEpoch,
          ),
        );
      },
    );
  });

  group('a record read back', () {
    test(
      'comes back at its tick: our delivered and read messages and a peer '
      "one we reported read; a peer's delivered one is stored with no tick",
      () async {
        for (final (n, sender, status) in [
          (10, own, MessageDeliveryStatus.delivered),
          (11, own, MessageDeliveryStatus.read),
          (12, own, MessageDeliveryStatus.sent),
          (13, bob, MessageDeliveryStatus.delivered),
          (14, bob, MessageDeliveryStatus.read),
        ]) {
          await records.persist(
            message(local(n), sender, status: status, wireId: 'w$n'),
          );
        }

        expect((await rows()).map((id, r) => MapEntry(id, r.deliveryStatus)), {
          local(10): MessageDeliveryStatus.delivered,
          local(11): MessageDeliveryStatus.read,
          local(12): MessageDeliveryStatus.sent,
          local(13): MessageDeliveryStatus.delivered,
          local(14): MessageDeliveryStatus.read,
        });
        expect(
          (await store.getDecryptedContent(local(13)))!.keys,
          isNot(contains(kBoxTickKey)),
        );
      },
    );

    test(
      'a started countdown comes back at the same deadline; one not started '
      'comes back with none',
      () async {
        final shownAt = sentAt.add(const Duration(minutes: 5));
        await records.persist(
          message(
            local(20),
            bob,
            wireId: 'w20',
            ttl: 3600,
            expiresAt: shownAt.add(const Duration(seconds: 3600)),
          ),
        );
        await records.persist(
          message(local(21), bob, wireId: 'w21', ttl: 3600),
        );

        final back = await rows();
        expect(
          back[local(20)],
          isA<MessageModel>()
              .having((m) => m.disappearAfterSeconds, 'timer', 3600)
              .having(
                (m) => m.expiresAt,
                'deadline',
                shownAt.add(const Duration(seconds: 3600)),
              ),
        );
        expect(
          back[local(21)],
          isA<MessageModel>()
              .having((m) => m.disappearAfterSeconds, 'timer', 3600)
              .having((m) => m.expiresAt, 'deadline', isNull),
        );
      },
    );

    test(
      'comes back as the row it was: sender, type, attachment, wire id, '
      'quote, reactions and edit time',
      () async {
        const quote = ReplyToPreview(
          id: 0,
          content: 'what about lunch',
          senderUsername: 'user1',
          messageType: MessageType.text,
          wireId: 'w-quoted',
          senderId: own,
        );
        final editedAt = sentAt.add(const Duration(minutes: 1));
        await records.persist(
          MessageModel(
            id: local(30),
            content: '',
            senderId: bob,
            senderUsername: 'user2',
            conversationId: chat,
            createdAt: sentAt,
            deliveryStatus: MessageDeliveryStatus.delivered,
            messageType: MessageType.image,
            mediaUrl: 'box:media-30',
            mediaKey: 'key-30',
            mediaIv: 'iv-30',
            mediaWidth: 640,
            mediaHeight: 480,
            mediaThumbHash: 'thumb-30',
            wireId: 'w30',
            replyTo: quote,
            reactions: const {
              '👍': [own],
            },
            editedAt: editedAt,
          ),
        );

        final row = (await rows())[local(30)];
        expect(
          row,
          isA<MessageModel>()
              .having((m) => m.senderId, 'sender', bob)
              .having((m) => m.senderUsername, 'sender name', 'user2')
              .having((m) => m.createdAt, 'sent at', sentAt)
              .having((m) => m.messageType, 'type', MessageType.image)
              .having((m) => m.mediaUrl, 'attachment', 'box:media-30')
              .having((m) => m.mediaKey, 'key', 'key-30')
              .having((m) => m.mediaIv, 'iv', 'iv-30')
              .having((m) => m.mediaWidth, 'width', 640)
              .having((m) => m.mediaHeight, 'height', 480)
              .having((m) => m.mediaThumbHash, 'thumb hash', 'thumb-30')
              .having((m) => m.wireId, 'wire id', 'w30')
              .having((m) => m.reactions, 'reactions', {
                '👍': [own],
              })
              .having((m) => m.editedAt, 'edited at', editedAt),
        );
        expect(row!.replyTo?.toJson(), quote.toJson());
      },
    );

    test(
      'a record holding the decryption-failed label is no row; a readable '
      'one beside it is',
      () async {
        await store.saveDecryptedContent(
          local(40),
          {'content': kDecryptionFailedLabel, 'senderId': bob},
          conversationId: chat,
          createdAt: sentAt,
        );
        await store.saveDecryptedContent(
          local(41),
          {'content': 'still readable', 'senderId': bob},
          conversationId: chat,
          createdAt: sentAt,
        );

        expect((await rows()).keys, [local(41)]);
      },
    );

    test(
      'a link preview comes back with its address, title and, off web, its '
      'thumbnail',
      () async {
        final thumb = base64Encode(jpegHeader(320, 168));
        await records.persist(
          MessageModel(
            id: local(32),
            content: 'see https://example.com/a',
            senderId: bob,
            senderUsername: '',
            conversationId: chat,
            createdAt: sentAt,
            wireId: 'w32',
            linkPreviewUrl: 'https://example.com/a',
            linkPreviewTitle: 'Example A',
            linkPreviewImage: thumb,
          ),
        );

        expect(
          (await rows())[local(32)],
          isA<MessageModel>()
              .having(
                (m) => m.linkPreviewUrl,
                'address',
                'https://example.com/a',
              )
              .having((m) => m.linkPreviewTitle, 'title', 'Example A')
              .having((m) => m.linkPreviewImage, 'thumbnail', thumb),
        );
      },
    );

    test(
      'a timer at either end of the allowed range comes back with its row; '
      'one past the range comes back with none',
      () async {
        for (final (n, ttl) in [
          (60, kDisappearingMinSeconds),
          (61, kDisappearingMaxSeconds),
          (62, kDisappearingMaxSeconds + 1),
        ]) {
          await store.saveDecryptedContent(
            local(n),
            {'content': 'timer $ttl', 'senderId': bob},
            conversationId: chat,
            createdAt: sentAt,
            disappearAfterSeconds: ttl,
          );
        }

        expect(
          (await rows()).map((id, r) => MapEntry(id, r.disappearAfterSeconds)),
          {
            local(60): kDisappearingMinSeconds,
            local(61): kDisappearingMaxSeconds,
            local(62): null,
          },
        );
      },
    );
  });

  group('a read of rows that are written meanwhile', () {
    test('gets what was being written when it began, and what is written '
        'before it ends, but nothing written before', () async {
      await records.persist(message(local(70), bob, content: 'done'));
      final running = records.persist(message(local(71), bob, content: 'new'));
      expect(records.beingWritten(local(71))?.content, 'new');
      final read = records.reading((latest) async {
        await running;
        await records.persist(message(local(72), bob, content: 'newer'));
        return [
          for (final n in [70, 71, 72])
            latest(message(local(n), bob, content: 'as read')).content,
        ];
      });
      expect(await read, ['as read', 'new', 'newer']);
      expect(records.beingWritten(local(71)), isNull);
    });

    test('gets nothing of another account, whose ids are the same', () async {
      final running = records.persist(message(local(73), bob, content: 'own'));
      account.userId = bob;
      expect(records.beingWritten(local(73)), isNull);
      final read = records.reading(
        (latest) async =>
            latest(message(local(73), own, content: 'theirs')).content,
      );
      expect(await read, 'theirs');
      await running;
    });
  });

  test(
    'a wire id is keyed to the account that sent it; a message without one '
    'has no key',
    () {
      expect(records.wireKeyOf(bob, 'w50'), (senderId: bob, wireId: 'w50'));
      expect(records.wireKeyOf(bob, null), isNull);
    },
  );
}

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/services/box/box_frame.dart';
import 'package:fireplace/services/messaging/box_action_failure.dart';
import 'package:fireplace/utils/message_edit_eligibility.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';

import '../support/box_send_harness.dart';
import '../support/chat_seed.dart';

/// The composer's reply and edit targets belong to the chat they were
/// picked in: chat 10 is with Bob (2), chat 11 with Carol (3).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late BoxSendHarness h;
  late MessagingProvider provider;
  late ConversationsProvider conversations;
  late SendOutbox outbox;

  setUp(() async {
    h = await BoxSendHarness.create();
    provider = h.provider;
    conversations = h.conversations;
    outbox = h.outbox;
    seedConversations(conversations, [
      boxSendConversation(),
      {
        'id': 11,
        'userOne': {'id': 1, 'username': 'alice', 'tag': '0001'},
        'userTwo': {'id': 3, 'username': 'carol', 'tag': '0003'},
        'createdAt': '2026-01-01T00:00:00.000Z',
        'unreadCount': 0,
        'lastMessage': null,
      },
    ]);
    for (final peer in [2, 3]) {
      h.encryption.lists[peer] = enrolledList([1]);
      outbox.addresses[peer] = {1: boxAddress(1)};
    }
    provider
      ..refreshBoxDeviceLists()
      ..getMessages(10);
    await h.pump();
  });

  tearDown(() => h.dispose());

  /// What the chat screen does when [id] becomes the chat on screen.
  Future<void> open(int id) async {
    conversations.openConversation(id);
    provider
      ..setActiveConversationIdForTest(id)
      ..getMessages(id);
    await h.pump();
  }

  /// The active id alone has moved to [id]: the chat's rows are not
  /// installed yet (the frame between the sidebar tap and the chat screen's
  /// post-frame open).
  void activeOnly(int id) {
    conversations.openConversation(id);
    provider.setActiveConversationIdForTest(id);
  }

  Future<MessageModel> send(String text) async {
    provider.sendMessage(text);
    await h.pump();
    return provider.messages.last;
  }

  Map<String, dynamic> envelopeOf(BoxFrame frame) =>
      jsonDecode(utf8.decode(frame.signal)) as Map<String, dynamic>;

  /// The message envelopes handed to the box since the last clear.
  List<Map<String, dynamic>> sentEnvelopes() => [
    for (final (_, frame) in outbox.delivered) envelopeOf(frame),
  ];

  MessageModel fromBob({int id = 5}) => MessageModel(
    id: id,
    content: 'what Bob said in private',
    senderId: 2,
    senderUsername: 'bob',
    conversationId: 10,
    createdAt: DateTime.utc(2026, 9, 20),
    wireId: 'wire-00000005',
  );

  group('reply target', () {
    test('a reply picked and sent in one chat quotes the message, then the '
        'target is gone', () async {
      provider.setReplyingTo(fromBob());
      expect(provider.replyingToMessage?.id, 5);

      final reply = await send('re: that');

      expect(reply.conversationId, 10);
      expect(reply.replyTo?.id, 5);
      expect(reply.replyTo?.content, 'what Bob said in private');
      expect(sentEnvelopes().single['re'], {
        'w': 'wire-00000005',
        's': 2,
        'k': 'TEXT',
        'x': 'what Bob said in private',
      });
      expect(provider.replyingToMessage, isNull);
    });

    test('opening the same chat again keeps its reply target', () async {
      provider.setReplyingTo(fromBob());

      await open(10);

      expect(provider.replyingToMessage?.id, 5);
    });

    test('opening another chat drops the reply target: its composer shows no '
        'reply bar and a send there quotes nothing', () async {
      provider.setReplyingTo(fromBob());

      await open(11);
      expect(provider.replyingToMessage, isNull);

      final sent = await send('hello Carol');
      expect(sent.conversationId, 11);
      expect(sent.replyToMessageId, isNull);
      expect(sent.replyTo, isNull);
      expect(sentEnvelopes().single.containsKey('re'), isFalse);

      await open(10);
      expect(
        provider.replyingToMessage,
        isNull,
        reason: 'coming back starts with no reply bar',
      );
    });

    test('a line that drops and comes back leaves the reply target, a sign-out '
        'and another account take it', () async {
      provider
        ..setReplyingTo(fromBob())
        ..onDisconnect()
        ..onConnect(true)
        ..refreshBoxDeviceLists();
      expect(provider.replyingToMessage?.id, 5);
      final reply = await send('re: that');
      expect(reply.replyTo?.id, 5);
      expect(sentEnvelopes().single['re'], containsPair('w', 'wire-00000005'));

      provider
        ..setReplyingTo(fromBob())
        ..clearAll();
      expect(provider.replyingToMessage, isNull);
      provider
        ..setReplyingTo(fromBob())
        ..onConnect(false);
      expect(provider.replyingToMessage, isNull);
    });

    for (final (what, gone) in <(String, void Function(MessageModel))>[
      (
        'deleted while the line was down',
        (theirs) {
          provider
            ..onDisconnect()
            ..onConnect(true)
            ..refreshBoxDeviceLists()
            ..deleteMessage(theirs.id, forEveryone: false);
        },
      ),
      (
        'run out',
        (theirs) => provider.setReplyingTo(
          theirs.copyWith(
            expiresAt: DateTime.now().subtract(const Duration(seconds: 1)),
          ),
        ),
      ),
    ]) {
      test('a reply target never outlives its message: $what, it is gone and a '
          'send quotes nothing', () async {
        final theirs = fromBob(id: kFirstLocalMessageId + 900);
        provider
          ..seedMessagesForTest(10, [theirs])
          ..setReplyingTo(theirs);
        gone(theirs);
        expect(provider.replyingToMessage, isNull);

        final sent = await send('re: that');
        expect(sent.replyToMessageId, isNull);
        expect(sent.replyTo, isNull);
        expect(sentEnvelopes().single.containsKey('re'), isFalse);
      });
    }

    test('a send never quotes a message of another chat, even while that '
        'target is still held', () async {
      provider.setReplyingTo(fromBob());
      activeOnly(11);

      provider.sendMessage('hello Carol');
      final optimistic = provider.messages.last;
      expect(optimistic.conversationId, 11);
      expect(optimistic.replyToMessageId, isNull);
      expect(optimistic.replyTo, isNull);

      await h.pump();
      final envelopes = sentEnvelopes();
      expect(envelopes, isNotEmpty);
      for (final envelope in envelopes) {
        expect(envelope.containsKey('re'), isFalse);
        expect(jsonEncode(envelope), isNot(contains('what Bob said')));
      }
    });

    test('a voice note never quotes a message of another chat', () async {
      provider.setReplyingTo(fromBob());
      activeOnly(11);

      final sending = provider.sendVoiceMessage(
        recipientId: 3,
        duration: 2,
        localAudioBytes: List<int>.filled(64, 7),
      );
      final optimistic = provider.messages.last;
      expect(optimistic.messageType, MessageType.voice);
      expect(optimistic.conversationId, 11);
      expect(optimistic.replyToMessageId, isNull);
      expect(optimistic.replyTo, isNull);
      await sending;
      await h.pump();
    });

    /// [send] starts in Carol's chat while Bob's message is still the held
    /// reply target: the [type] row quotes nothing and is not failed.
    Future<void> expectQuotesNothing(
      MessageType type,
      Future<void> Function() send,
    ) async {
      provider.setReplyingTo(fromBob());
      activeOnly(11);

      final sending = send();
      final optimistic = provider.messages.last;
      expect(optimistic.messageType, type);
      expect(optimistic.conversationId, 11);
      expect(optimistic.replyToMessageId, isNull);
      expect(optimistic.replyTo, isNull);
      await sending;
      await h.pump();

      final row = provider.messages.lastWhere((m) => m.messageType == type);
      expect(row.replyToMessageId, isNull);
      expect(row.deliveryStatus, isNot(MessageDeliveryStatus.failed));
    }

    test('a photo never quotes a message of another chat', () async {
      await expectQuotesNothing(
        MessageType.image,
        () => provider.sendImageMessage(
          XFile.fromData(
            Uint8List.fromList(List<int>.generate(2000, (i) => i % 251)),
            name: 'a.jpg',
          ),
          3,
        ),
      );
    });

    test('a GIF never quotes a message of another chat', () async {
      await expectQuotesNothing(
        MessageType.gif,
        () => http.runWithClient(
          () => provider.sendGif('https://giphy.test/a.gif', 3),
          () => MockClient((_) async => http.Response.bytes([1, 2, 3], 200)),
        ),
      );
    });

    test('a file never quotes a message of another chat', () async {
      await expectQuotesNothing(
        MessageType.file,
        () => provider.sendFileMessage(
          [5, 6, 7],
          'plan.pdf',
          'application/pdf',
          3,
        ),
      );
    });

    test('a video never quotes a message of another chat', () async {
      await expectQuotesNothing(
        MessageType.video,
        () => provider.sendVideoMessage(List<int>.filled(64, 7), 3),
      );
    });
  });

  group('edit target', () {
    late List<BoxActionFailure> failures;

    setUp(() {
      failures = [];
      provider.boxActionFailures.listen(failures.add);
    });

    /// The words of the edit that stands in the composer of [chat]; null
    /// without one.
    String? edited(int chat) => conversations.editedIn(chat) == null
        ? null
        : conversations.typedText(chat);

    /// [message] is edited in the composer, to [words].
    void edit(MessageModel message, String words) {
      provider.beginEditMessage(message);
      conversations.keepTypedText(message.conversationId, words);
    }

    /// Our message 'typo', edited to 'fixed' in the composer and not sent.
    Future<MessageModel> editing() async {
      final mine = await send('typo');
      edit(mine, 'fixed');
      outbox.delivered.clear();
      return mine;
    }

    String contentOf(MessageModel message) =>
        provider.messages.singleWhere((m) => m.id == message.id).content;

    test('an edit begun and sent in one chat still edits that message and is '
        'over', () async {
      final mine = await editing();
      expect(edited(10), 'fixed');

      provider.editMessage(mine.id, 'fixed');
      await h.pump();

      expect(edited(10), isNull);
      expect(contentOf(mine), 'fixed');
      expect(sentEnvelopes().last['t'], 'edit');
      expect(failures, isEmpty);
    });

    test('opening its chat again, or another one, leaves an edit where it is, '
        'and so does a line that comes back', () async {
      await editing();

      await open(10);
      expect(edited(10), 'fixed');
      await open(11);
      expect(edited(11), isNull);
      expect(edited(10), 'fixed');

      provider
        ..onDisconnect()
        ..onConnect(true);
      expect(edited(10), 'fixed');
    });

    test('an edit of a message the open chat does not hold is not sent, and '
        'stays', () async {
      final mine = await editing();
      provider
        ..clearMessages()
        ..editMessage(mine.id, 'fixed');
      await h.pump();

      expect(edited(10), 'fixed');
      expect(outbox.delivered, isEmpty);
      expect(failures, [BoxActionFailure.edit]);
    });

    test('an edit never reaches a message of another chat, and stays with its '
        'own', () async {
      final mine = await editing();
      activeOnly(11);

      provider.editMessage(mine.id, 'fixed');
      await h.pump();

      expect(edited(11), isNull);
      expect(edited(10), 'fixed');
      expect(contentOf(mine), 'typo');
      expect(outbox.delivered, isEmpty);
    });

    test('an edit that changes nothing is over, however late', () async {
      final old = MessageModel(
        id: kFirstLocalMessageId + 900,
        content: 'as it was',
        senderId: 1,
        senderUsername: 'alice',
        conversationId: 10,
        createdAt: DateTime.now().subtract(kMessageEditWindow),
        wireId: 'wire-00000900',
      );
      provider
        ..seedMessagesForTest(10, [old])
        ..beginEditMessage(old)
        ..editMessage(old.id, 'as it was ');
      await h.pump();

      expect(edited(10), isNull);
      expect(failures, isEmpty);
    });

    group('sent and refused', () {
      late Completer<void> slow;

      /// The edit of [mine] to 'fixed' goes out to a box that takes its time.
      Future<void> sendSlowly(MessageModel mine) async {
        slow = Completer<void>();
        outbox.beforeDeliver = (_) => slow.future;
        provider.editMessage(mine.id, 'fixed');
        await h.pump();
        expect(edited(10), isNull);
        expect(contentOf(mine), 'fixed');
      }

      /// The box refuses what it was given; the line is there again after.
      Future<void> refuse() async {
        outbox.refuse.add(1);
        slow.complete();
        await h.pump();
        outbox
          ..beforeDeliver = null
          ..refuse.clear()
          ..delivered.clear();
      }

      test('with another chat open and the line back meanwhile: it waits in '
          'its own chat, the message has its old words, and the second try goes '
          'out', () async {
        final mine = await editing();
        await sendSlowly(mine);
        await open(11);
        provider
          ..onDisconnect()
          ..onConnect(true)
          ..refreshBoxDeviceLists();
        await refuse();

        expect(failures, [BoxActionFailure.edit]);
        expect(edited(11), isNull);
        expect(conversations.typedText(11), isEmpty);
        expect(edited(10), 'fixed');
        expect(conversations.lastMessages[10]?.content, 'typo');

        await open(10);
        expect(contentOf(mine), 'typo');
        provider.editMessage(mine.id, 'fixed');
        await h.pump();
        expect(sentEnvelopes().single['t'], 'edit');
        expect(edited(10), isNull);
        expect(contentOf(mine), 'fixed');
      });

      // The record of a message that ran out goes with the next sweep, and a
      // sign-out keeps the account's messages for its next sign-in.
      for (final (what, destroyed, gone)
          in <(String, bool, FutureOr<void> Function(MessageModel))>[
            (
              'the message was deleted',
              true,
              (mine) => provider.deleteMessage(mine.id, forEveryone: false),
            ),
            (
              'the message ran out',
              false,
              (mine) => conversations.messagesRanOut(
                mine.expiresAt!.add(const Duration(seconds: 1)),
              ),
            ),
            (
              'the chat was cleared',
              true,
              (_) => provider.clearChatHistory(10),
            ),
            (
              'the chat was deleted',
              true,
              (_) {
                provider.onConversationsRemovedForUser([10]);
                conversations.deleteConversation(10);
              },
            ),
            (
              'everything was wiped from this device',
              true,
              (_) async {
                await h.encryption.purgeConversations([10]);
                provider.onLocalHistoryWiped();
              },
            ),
            (
              'the account signed out',
              false,
              (_) {
                conversations.clearAll();
                provider.clearAll();
              },
            ),
          ]) {
        test('nothing comes back when $what in the meantime', () async {
          seedConversations(conversations, [boxSendConversation(timer: 60)]);
          final mine = await editing();
          await sendSlowly(mine);
          await gone(mine);
          await h.pump();
          await refuse();

          expect(edited(10), isNull);
          expect(conversations.typedText(10), isEmpty);
          if (destroyed) {
            final store = h.encryption.store;
            expect(await store.getDecryptedContent(mine.id), isNull);
          }
        });
      }

      test('the edit of another message was begun: that one stands', () async {
        final other = await send('another one');
        final mine = await editing();
        await sendSlowly(mine);
        provider.beginEditMessage(other);
        await refuse();

        expect(edited(10), 'another one');
      });

      test(
        'a second edit of the same message was begun: its words win',
        () async {
          final mine = await editing();
          await sendSlowly(mine);
          edit(provider.messages.last, 'fixed twice');
          await refuse();

          expect(edited(10), 'fixed twice');
          expect(contentOf(mine), 'typo');
          provider.editMessage(mine.id, 'fixed twice');
          await h.pump();
          expect(edited(10), isNull);
          expect(contentOf(mine), 'fixed twice');
        },
      );

      test(
        'an older one refused while a newer one is on its way brings nothing '
        'back',
        () async {
          final mine = await editing();
          await sendSlowly(mine);
          final older = slow;
          edit(provider.messages.last, 'fixed twice');
          final newer = Completer<void>();
          outbox.beforeDeliver = (_) => newer.future;
          provider.editMessage(mine.id, 'fixed twice');
          await h.pump();

          outbox.refuse.add(1);
          older.complete();
          await h.pump();
          expect(failures, [BoxActionFailure.edit]);
          expect(edited(10), isNull);

          outbox.refuse.clear();
          newer.complete();
          await h.pump();
          expect(edited(10), isNull);
          expect(contentOf(mine), 'fixed twice');
        },
      );

      test('its 15 minutes are over by then: it says so, and so does another '
          'try, which is not sent', () async {
        const left = Duration(milliseconds: 200);
        final mine = MessageModel(
          id: kFirstLocalMessageId + 900,
          content: 'typo',
          senderId: 1,
          senderUsername: 'alice',
          conversationId: 10,
          createdAt: DateTime.now().subtract(kMessageEditWindow - left),
          wireId: 'wire-00000900',
        );
        provider.seedMessagesForTest(10, [mine]);
        edit(mine, 'fixed');
        await sendSlowly(mine);
        await Future<void>.delayed(left);
        await refuse();
        expect(failures, [BoxActionFailure.editTooLate]);
        expect(edited(10), 'fixed');

        provider.editMessage(mine.id, 'fixed');
        await h.pump();
        expect(failures, [
          BoxActionFailure.editTooLate,
          BoxActionFailure.editTooLate,
        ]);
        expect(outbox.delivered, isEmpty);
        expect(edited(10), 'fixed');
        expect(contentOf(mine), 'typo');
      });
    });
  });
}

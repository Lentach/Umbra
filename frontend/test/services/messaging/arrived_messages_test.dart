import 'dart:convert';

import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/services/encryption_service.dart' show BoxTombstone;
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/read_ground.dart';

/// The rules of a box frame that was read (`ArrivedMessages`, PR 2.4-4 of the
/// messaging refactor): which copy is stored and which is finished unread,
/// when a read counts as finished, what showing a message starts, and in
/// which order.
///
/// This device belongs to account 5. Bob (2) writes into chat 10, Carol (3)
/// into chat 11. The person views Bob's chat.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const own = 5;
  const bob = 2;
  const carol = 3;

  late ReadGround ground;
  final at = DateTime.utc(2026, 5, 4, 10);

  MessageModel message(
    int id, {
    int from = bob,
    int? chat,
    String content = 'hi',
    String? wire = 'w1',
    MessageType type = MessageType.text,
  }) => MessageModel(
    id: id,
    content: content,
    senderId: from,
    senderUsername: '',
    conversationId: chat ?? (from == carol ? 11 : 10),
    createdAt: at,
    wireId: wire,
    messageType: type,
  );

  /// What showing a peer's text in the chat on screen does, in its order.
  List<String> shownInView(int id, {int chat = 10, String content = 'hi'}) => [
    'chat $chat back',
    'row $id: $content',
    'last message of $chat',
    'read $chat',
    'screen',
    'page card for $chat',
    'countdowns of $chat',
    'cache of $chat',
    'sound',
  ];

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ground = ReadGround()..viewing = 10;
  });

  group('showing a message', () {
    test('a friend\'s message in the chat on screen: the chat comes back, the '
        'row, the last message, read at once, the screen, the page\'s card, '
        'its countdown, the cache, the sound; no badge', () {
      ground.arrived.show(message(1));

      expect(ground.steps, shownInView(1));
    });

    test('a friend\'s message in another chat: its badge counts and the '
        'page is asked for a card; nothing is marked read, nothing sounds, no '
        'countdown starts', () {
      ground.arrived.show(message(1, from: carol));

      expect(ground.steps, [
        'chat 11 back',
        'row 1: hi',
        'last message of 11',
        'badge of 11',
        'screen',
        'page card for 11',
      ]);
    });

    test('the chat last opened counts as on screen while the chat list '
        'names none', () {
      ground
        ..viewing = null
        ..timeline.openConversationId = 10;

      ground.arrived.show(message(1));

      // Read marks follow the chat list alone: none here, and a badge.
      expect(ground.steps, [
        'chat 10 back',
        'row 1: hi',
        'last message of 10',
        'badge of 10',
        'screen',
        'page card for 10',
        'countdowns of 10',
        'cache of 10',
        'sound',
      ]);
    });

    test('our own message from another device is ours: no badge, no read '
        'mark, no card, no sound', () {
      ground.arrived.show(message(1, from: own));

      expect(ground.steps, [
        'chat 10 back',
        'row 1: hi',
        'last message of 10',
        'screen',
        'countdowns of 10',
        'cache of 10',
      ]);
    });

    test('a friend\'s ping in the chat on screen plays its effect before the '
        'row is there, and no sound; in another chat neither', () {
      ground.arrived.show(message(1, content: '', type: MessageType.ping));

      expect(ground.steps.take(2), ['chat 10 back', 'ping 1']);
      expect(ground.steps, isNot(contains('sound')));

      ground.steps.clear();
      ground.arrived.show(
        message(2, from: carol, content: '', type: MessageType.ping),
      );
      expect(ground.steps, isNot(contains('ping 2')));
      expect(ground.steps, isNot(contains('sound')));
    });
  });

  group('storing a message', () {
    test('its record is written and read back, it is shown, the hidden '
        'app\'s card is raised, then the arrival is owed to its sender, its '
        'attachment is fetched and the actions that waited for it are '
        'applied: finished', () async {
      final finished = await ground.arrived.store(
        message(1),
        alreadyShown: false,
        receivedAt: at,
      );

      expect(finished, isTrue);
      expect(ground.steps, [
        'cached 1',
        'record written 1',
        ...shownInView(1),
        'native card',
        'unsaved 1 let go',
        'arrival owed to $bob for w1',
        'attachment of 1',
        'parked actions of 1',
      ]);
    });

    test('a record that is not on disk after the write: the message is kept '
        'for the next offer BEFORE it is shown, nothing is owed or fetched, '
        'and the read is not finished', () async {
      ground.rows.stored = false;

      final finished = await ground.arrived.store(
        message(1),
        alreadyShown: false,
        receivedAt: at,
      );

      expect(finished, isFalse);
      expect(ground.steps, [
        'cached 1',
        'record written 1',
        'held unsaved 1',
        ...shownInView(1),
        'native card',
      ]);
    });

    test('the next offer of a message already shown only stores it: no '
        'second row, no second card, no second sound', () async {
      final finished = await ground.arrived.store(
        message(1),
        alreadyShown: true,
        receivedAt: at,
      );

      expect(finished, isTrue);
      expect(ground.steps, [
        'cached 1',
        'record written 1',
        'unsaved 1 let go',
        'arrival owed to $bob for w1',
        'attachment of 1',
        'parked actions of 1',
      ]);
    });

    test('a read that outlived its account writes nothing and shows '
        'nothing', () async {
      ground.chains.stale = true;

      final finished = await ground.arrived.store(
        message(1),
        alreadyShown: false,
        receivedAt: at,
      );

      expect(finished, isFalse);
      expect(ground.steps, isEmpty);
    });

    test('the hidden app\'s card is not raised for a muted chat, nor for our '
        'own message from another device', () async {
      ground.chats.muted.add(10);
      await ground.arrived.store(
        message(1),
        alreadyShown: false,
        receivedAt: at,
      );
      await ground.arrived.store(
        message(2, from: own, wire: 'w2'),
        alreadyShown: false,
        receivedAt: at,
      );

      expect(ground.steps, isNot(contains('native card')));
    });

    test(
      'our own message from another device owes nobody an arrival',
      () async {
        await ground.arrived.store(
          message(1, from: own),
          alreadyShown: false,
          receivedAt: at,
        );

        expect(
          ground.steps.where((step) => step.startsWith('arrival owed')),
          isEmpty,
        );
        expect(ground.steps, contains('attachment of 1'));
      },
    );

    test('actions that waited for the message and cannot be applied do not '
        'undo the store: the read is finished', () async {
      ground.chatRows.parkedFails = StateError('the park is closed');

      final finished = await ground.arrived.store(
        message(1),
        alreadyShown: false,
        receivedAt: at,
      );

      expect(finished, isTrue);
    });
  });

  group('a copy that came', () {
    test('a message new here is stored and shown, then goes on to our other '
        'devices, once', () async {
      var relayed = 0;

      final finished = await ground.arrived.consume(
        message(1),
        receivedAt: at,
        relay: () => relayed++,
      );

      expect(finished, isTrue);
      expect(relayed, 1);
      expect(ground.timeline.rows.single.id, 1);
    });

    test('it goes on to our other devices also while its record is not on '
        'disk yet: the next offer stores it and never relays again', () async {
      ground.rows.stored = false;
      var relayed = 0;

      final finished = await ground.arrived.consume(
        message(1),
        receivedAt: at,
        relay: () => relayed++,
      );

      expect(finished, isFalse);
      expect(relayed, 1);
    });

    test(
      'a second copy of a message held here is finished, owes its sender '
      'the arrival again, and is neither stored, shown nor relayed',
      () async {
        ground.rows.heldByOther = true;
        var relayed = 0;

        final finished = await ground.arrived.consume(
          message(7),
          receivedAt: at,
          relay: () => relayed++,
        );

        expect(finished, isTrue);
        expect(ground.steps, ['arrival owed to $bob for w1']);
        expect(relayed, 0);
      },
    );

    test('a copy of a message this device destroyed is finished and not '
        'shown, and its sender is still owed the arrival', () async {
      ground.rows.tombstones['w1'] = BoxTombstone.local;

      final finished = await ground.arrived.consume(message(7), receivedAt: at);

      expect(finished, isTrue);
      expect(ground.steps, ['arrival owed to $bob for w1']);
    });

    test('a copy of a message deleted for everyone is finished, not shown, '
        'and owes nothing', () async {
      ground.rows.tombstones['w1'] = BoxTombstone.everyone;

      final finished = await ground.arrived.consume(message(7), receivedAt: at);

      expect(finished, isTrue);
      expect(ground.steps, isEmpty);
    });

    test('while the store cannot say whether it holds the copy, it is offered '
        'again: not stored, not shown, not lost', () async {
      ground.rows.heldByOther = null;

      final finished = await ground.arrived.consume(message(7), receivedAt: at);

      expect(finished, isFalse);
      expect(ground.steps, isEmpty);
    });

    test('a read that outlived its account confirms nothing in the name of '
        'the account signed in now', () async {
      ground.rows.heldByOther = true;
      ground.chains.stale = true;

      final finished = await ground.arrived.consume(message(7), receivedAt: at);

      expect(finished, isFalse);
      expect(ground.steps, isEmpty);
    });

    test('a text with no words and no attachment is finished without a '
        'row', () async {
      var relayed = 0;

      final finished = await ground.arrived.consume(
        message(1, content: ''),
        receivedAt: at,
        relay: () => relayed++,
      );

      expect(finished, isTrue);
      expect(ground.steps, isEmpty);
      expect(relayed, 0);
    });

    test(
      'a message without a wire id is stored without asking for copies',
      () async {
        ground.rows.heldByOther = true;

        final finished = await ground.arrived.consume(
          message(1, wire: null),
          receivedAt: at,
        );

        expect(finished, isTrue);
        expect(ground.timeline.rows.single.id, 1);
      },
    );
  });

  group('what the envelope of a message says', () {
    MessageModel read(Map<String, dynamic> envelope) => ground.arrived
        .fromEnvelope(message(1), E2eEnvelope.parse(jsonEncode(envelope)));

    test("a link preview's picture that is no picture is left out, and the "
        'preview stays', () {
      final shown = read(
        E2eEnvelope.build(
          'look',
          linkPreview: {
            'url': 'https://example.org',
            'title': 'A page',
            'img': '!',
          },
        ),
      );

      expect(shown.linkPreviewTitle, 'A page');
      expect(shown.linkPreviewImage, isNull);
    });

    test('a text names no attachment, whatever its envelope carries', () {
      final shown = read(
        E2eEnvelope.build(
          'hi',
          boxMedia: 'A' * 43,
          mediaKey: 'key',
          mediaIv: 'iv',
        ),
      );

      expect(shown.content, 'hi');
      expect(shown.mediaUrl, isNull);
    });
  });
}

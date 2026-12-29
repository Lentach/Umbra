import 'dart:typed_data';

import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/services/box/box_media_url.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/messaging_shell.dart';

/// Shell safety tests, step 2.0-4 of the messaging refactor: how many times
/// the provider notifies its listeners in each message flow, and what a
/// listener sees at each of those moments (the rows of `messages` and what
/// `cachedMessagesFor` answers), seen only through the fixed entry points
/// (`test/support/messaging_shell.dart`).
///
/// Rule 4 of the plan: no notification may move relative to the state
/// writes around it. The UI reads `messages` and the chat cache INSIDE its
/// listeners, and a few notifications fire before the cache is written; a
/// listener sees the cache one step old there, and a split must keep it so.
///
/// These must stay byte-identical while `MessagingProvider` is taken apart.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bob = 2;
  const dave = 3;
  const chat = 10;
  const otherChat = 11;

  late MessagingShell shell;
  late MessagingEntryPoints messaging;

  setUp(() async {
    shell = await MessagingShell.start();
    messaging = shell.messaging;
    shell
      ..friend(bob, chat: chat)
      ..friend(dave, chat: otherChat);
    await shell.openChat(chat);
  });

  tearDown(() => shell.dispose());

  /// One row as a listener sees it: content, status, and `temp` while it is
  /// still the optimistic row (negative id), `waiting` while it queues, `held`
  /// while its file lies on the device and not on the box yet.
  String rowText(MessageModel m) {
    final parts = <String>[
      if (m.messageType != MessageType.text) m.messageType.name,
      m.content,
      m.deliveryStatus.name,
      if (m.waitingToSend) 'waiting',
      if (m.id < 0) 'temp',
      if (unsentMediaIdOf(m.mediaUrl) != null)
        'held'
      else if (m.mediaUrl != null)
        'uploaded',
    ];
    return parts.where((p) => p.isNotEmpty).join('|');
  }

  /// Everything a listener can read of [forChat] right now.
  String snapshot(int forChat) {
    final rows = [for (final m in messaging.messages) rowText(m)];
    final cache = [
      for (final m in messaging.cachedMessagesFor(forChat)) rowText(m),
    ];
    return 'rows=$rows cache=$cache';
  }

  /// A listener on the provider that records [snapshot] at every
  /// notification, in order.
  List<String> record([int forChat = chat]) {
    final seen = <String>[];
    void listener() => seen.add(snapshot(forChat));
    messaging.addListener(listener);
    addTearDown(() => messaging.removeListener(listener));
    return seen;
  }

  /// Bob's message shown in the open chat, then the chat opened again: its
  /// cache entry now holds [text] (a chat's cache starts when the chat is
  /// read while it shows rows).
  Future<void> warmCacheWith(String text) async {
    expect(await shell.offer(shell.inbound(text, from: bob)), isTrue);
    await shell.settle();
    await shell.openChat(chat);
    expect(messaging.cachedMessagesFor(chat).map(rowText), [
      '$text|${MessageDeliveryStatus.read.name}',
    ]);
  }

  /// The one own row, sent: its id and wire id.
  Future<MessageModel> sentRow(String text) async {
    messaging.sendMessage(text);
    await shell.settle();
    final row = messaging.messages.singleWhere((m) => m.content == text);
    expect(row.deliveryStatus, MessageDeliveryStatus.sent);
    return row;
  }

  group('sending a text that goes out', () {
    test('cold cache: the optimistic row, then the sent row', () async {
      final seen = record();

      messaging.sendMessage('hi');
      await shell.settle();

      expect(seen, [
        'rows=[hi|sending|temp] cache=[]',
        'rows=[hi|sent] cache=[]',
      ]);
    });

    test(
      'warm cache: the sent row is shown BEFORE the cache takes it',
      () async {
        await warmCacheWith('old');
        final seen = record();

        messaging.sendMessage('hi');
        await shell.settle();

        expect(seen, [
          'rows=[old|read, hi|sending|temp] cache=[old|read]',
          'rows=[old|read, hi|sent] cache=[old|read]',
        ]);
        expect(messaging.cachedMessagesFor(chat).map(rowText), [
          'old|read',
          'hi|sent',
        ]);
      },
    );
  });

  group('sending a text the box refuses', () {
    test('the row fails and stays, one notification each step', () async {
      shell.box.refuse.add(1);
      final seen = record();

      messaging.sendMessage('no');
      await shell.settle();

      expect(seen, [
        'rows=[no|sending|temp] cache=[]',
        'rows=[no|failed|temp] cache=[]',
      ]);
    });
  });

  group('sending a video', () {
    test('optimistic row, its file on the device, upload done, sent row', () async {
      final seen = record();

      expect(
        await messaging.sendVideoMessage(Uint8List.fromList([1, 2, 3]), bob),
        isTrue,
      );
      await shell.settle();

      expect(seen, [
        'rows=[video|sending|temp] cache=[]',
        'rows=[video|sending|temp|held] cache=[]',
        'rows=[video|sending|temp|uploaded] cache=[]',
        'rows=[video|sent|uploaded] cache=[]',
      ]);
    });
  });

  group('a message arriving in the open chat', () {
    test('cold cache', () async {
      final seen = record();

      expect(await shell.offer(shell.inbound('hey', from: bob)), isTrue);
      await shell.settle();

      expect(seen, [
        'rows=[hey|delivered] cache=[]',
        'rows=[hey|read] cache=[]',
      ]);
    });

    test('warm cache: shown BEFORE the cache takes it', () async {
      await warmCacheWith('old');
      final seen = record();

      expect(await shell.offer(shell.inbound('hey', from: bob)), isTrue);
      await shell.settle();

      expect(seen, [
        'rows=[old|read, hey|delivered] cache=[old|read]',
        'rows=[old|read, hey|read] cache=[old|read, hey|read]',
      ]);
    });
  });

  group('a message arriving in a chat that is not open', () {
    test(
      'the open chat hears one notification and shows nothing new',
      () async {
        await warmCacheWith('old');
        final seen = record();

        expect(
          await shell.offer(shell.inbound('far away', from: dave)),
          isTrue,
        );
        await shell.settle();

        expect(seen, ['rows=[old|read] cache=[old|read]']);
        expect(messaging.cachedMessagesFor(otherChat), isEmpty);
        expect(messaging.messages.map((m) => m.content), ['old']);
      },
    );
  });

  group('editing an own sent message', () {
    test('warm cache', () async {
      await warmCacheWith('old');
      final own = await sentRow('one');
      final seen = record();

      messaging.editMessage(own.id, 'two');
      await shell.settle();

      expect(seen, [
        'rows=[old|read, two|sent] cache=[old|read, two|sent]',
        'rows=[old|read, two|sent] cache=[old|read, two|sent]',
      ]);
    });
  });

  group('deleting a message', () {
    test('for me, warm cache', () async {
      await warmCacheWith('old');
      final own = await sentRow('one');
      final seen = record();

      messaging.deleteMessage(own.id, forEveryone: false);
      await shell.settle();

      expect(seen, ['rows=[old|read] cache=[old|read, one|sent]']);
      expect(messaging.cachedMessagesFor(chat).map(rowText), ['old|read']);
    });

    test('for everyone, warm cache', () async {
      await warmCacheWith('old');
      final own = await sentRow('one');
      final seen = record();

      messaging.deleteMessage(own.id, forEveryone: true);
      await shell.settle();

      expect(seen, ['rows=[old|read] cache=[old|read, one|sent]']);
      expect(messaging.cachedMessagesFor(chat).map(rowText), ['old|read']);
    });

    test(
      'a failed unsent row: gone from the cache before the notification',
      () async {
        await warmCacheWith('old');
        shell.box.refuse.add(1);
        messaging.sendMessage('no');
        await shell.settle();
        final failed = messaging.messages.singleWhere((m) => m.content == 'no');
        expect(failed.deliveryStatus, MessageDeliveryStatus.failed);
        final seen = record();

        messaging.deleteMessage(failed.id, forEveryone: false);
        await shell.settle();

        expect(seen, ['rows=[old|read] cache=[old|read]']);
      },
    );
  });

  group('a receipt for a sent message', () {
    test('delivered, then read: one notification each', () async {
      shell.receiptsAndTyping(on: true);
      final own = await sentRow('one');
      final seen = record();

      expect(
        await shell.offer(
          shell.inboundReceipt(E2eReceiptKind.delivered, [
            own.wireId!,
          ], from: bob),
        ),
        isTrue,
      );
      await shell.settle();
      expect(
        await shell.offer(
          shell.inboundReceipt(E2eReceiptKind.read, [own.wireId!], from: bob),
        ),
        isTrue,
      );
      await shell.settle();

      expect(seen, [
        'rows=[one|delivered] cache=[]',
        'rows=[one|read] cache=[]',
      ]);
    });

    test('with the switch off a delivered tick is honoured, a read one is '
        'ignored without a notification', () async {
      final own = await sentRow('one');
      final seen = record();

      await shell.offer(
        shell.inboundReceipt(E2eReceiptKind.delivered, [
          own.wireId!,
        ], from: bob),
      );
      await shell.settle();
      await shell.offer(
        shell.inboundReceipt(E2eReceiptKind.read, [own.wireId!], from: bob),
      );
      await shell.settle();

      expect(seen, ['rows=[one|delivered] cache=[]']);
    });

    test('warm cache: the row and the cache change together', () async {
      await warmCacheWith('old');
      final own = await sentRow('one');
      final seen = record();

      await shell.offer(
        shell.inboundReceipt(E2eReceiptKind.delivered, [
          own.wireId!,
        ], from: bob),
      );
      await shell.settle();

      expect(seen, [
        'rows=[old|read, one|delivered] cache=[old|read, one|delivered]',
      ]);
    });
  });

  group('opening a chat', () {
    test(
      'rows held, cache cold: the notification sees the old cache',
      () async {
        expect(await shell.offer(shell.inbound('kept', from: bob)), isTrue);
        await shell.settle();
        final seen = record();

        await shell.openChat(chat);

        expect(seen, ['rows=[kept|read] cache=[]']);
        expect(messaging.cachedMessagesFor(chat).map(rowText), ['kept|read']);
      },
    );

    test('rows only on disk', () async {
      expect(await shell.offer(shell.inbound('kept', from: bob)), isTrue);
      await shell.settle();
      shell.leaveChat();
      final seen = record();

      await shell.openChat(chat);

      expect(seen, ['rows=[] cache=[]', 'rows=[kept|read] cache=[]']);
    });
  });
}

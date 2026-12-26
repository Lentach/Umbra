import 'dart:async';
import 'dart:typed_data';

import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/services/messaging/calm_holds.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';

import '../support/box_send_harness.dart';

/// The pump can be held right AFTER it read the waiting records
/// ([readDone] says it did; it goes on when [afterRead] completes).
class _HeldReadEncryption extends ScriptedSendEncryption {
  _HeldReadEncryption(super.store);

  Completer<void>? afterRead;
  Completer<void>? readDone;

  /// While set, the save of a kept send waits for it.
  Completer<void>? saveHold;

  @override
  Future<void> saveBoxUnsent(
    int userId,
    String tempId,
    Map<String, Object?> entry,
  ) async {
    await saveHold?.future;
    return super.saveBoxUnsent(userId, tempId, entry);
  }

  @override
  Future<Map<String, Map<String, dynamic>>> boxUnsentWaiting(int userId) async {
    final records = await super.boxUnsentWaiting(userId);
    final gate = afterRead;
    if (gate != null) {
      afterRead = null;
      readDone?.complete();
      await gate.future;
    }
    return records;
  }
}

/// Issue #380: a send kept on the device because it did not go out
/// (decision 104, `boxunsent`) belongs to its chat. Clearing the chat,
/// unfriending, blocking and a goodbye all purge the chat on this device
/// (`ChatRows.purge`); the kept copy goes with it, or the chat
/// opened again (a box chat's id is fixed per peer) shows the discarded
/// message as a red row with Retry.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late BoxSendHarness h;
  late _HeldReadEncryption encryption;
  late ScriptedSendOutbox outbox;
  late MessagingProvider provider;

  setUp(() async {
    outbox = ScriptedSendOutbox();
    h = await BoxSendHarness.create(
      encryption: (store) => encryption = _HeldReadEncryption(store),
      outbox: outbox,
    );
    provider = h.provider;
    h.bob([1]);
    encryption.sessions.add((2, 1));
    await h.pump();
  });

  tearDown(() => h.dispose());

  /// What this device keeps for chat [conversationId] of account 1.
  Future<Iterable<String>> keptOf(int conversationId) async =>
      (await encryption.store.boxUnsent(1, conversationId)).keys;

  /// A send the box refused: a red row, kept on the device.
  Future<MessageModel> failedSend(String text) async {
    outbox.refuse.add(1);
    provider.sendMessage(text);
    await h.pump();
    outbox.refuse.clear();
    final row = provider.messages.lastWhere((m) => m.content == text);
    expect(row.deliveryStatus, MessageDeliveryStatus.failed);
    return row;
  }

  /// A send held by the untapped calm line: a waiting row, kept on the
  /// device with its place in line.
  Future<MessageModel> waitingSend(String text) async {
    provider
      ..seedCalmHoldForTest(2, CalmHoldState.waiting)
      ..sendMessage(text);
    await h.pump();
    final row = provider.messages.lastWhere((m) => m.content == text);
    expect(row.waitingToSend, isTrue);
    return row;
  }

  /// Another chat's kept send (chat 11, with someone else).
  Future<void> keepInOtherChat() => encryption.store.saveBoxUnsent(
    1,
    'temp_other_1_1',
    {
      'c': 11,
      'at': DateTime.now().millisecondsSinceEpoch,
      'w': 'wire-other-1234',
      'type': 'TEXT',
      'content': 'other chat',
    },
  );

  /// The person opens chat 10 again.
  Future<void> reopenChat() async {
    provider
      ..clearMessages()
      ..getMessages(10);
    await h.pump(80);
  }

  test('CLEAR THIS CHAT drops its kept send: the chat opens again empty, '
      "and another chat's kept send stays", () async {
    final failed = await failedSend('discarded');
    await keepInOtherChat();
    expect(await keptOf(10), [failed.tempId]);

    provider.clearChatHistory(10);
    await h.pump(80);

    expect(await keptOf(10), isEmpty);
    await reopenChat();
    expect(provider.messages, isEmpty, reason: 'no red row comes back');
    expect(await keptOf(11), ['temp_other_1_1']);
  });

  test(
    'UNFRIEND with a waiting row (calm line untapped) drops its kept '
    'send: the chat made again opens empty and nothing is ever sent',
    () async {
      await waitingSend('never mind');
      await keepInOtherChat();

      // As ConnectionProvider's onRemoveConversationsForUser does it.
      provider
        ..onFriendshipEnded(2, conversationIds: const {10})
        ..onConversationsRemovedForUser(const {10});
      await h.pump(80);

      expect(await keptOf(10), isEmpty);
      expect(await encryption.store.boxUnsentWaiting(1), isEmpty);
      await reopenChat();
      expect(provider.messages, isEmpty, reason: 'no red row comes back');
      provider
        ..clearCalmHoldForTest(2)
        ..kickSendPump(2);
      await h.pump(80);
      expect(outbox.delivered, isEmpty);
      expect(await keptOf(11), ['temp_other_1_1']);
    },
  );

  test('CLEAR THIS CHAT while a send is on its way into the storage: no kept '
      'copy afterwards (#479)', () async {
    final saved = encryption.saveHold = Completer<void>();
    outbox.refuse.add(1);
    provider.sendMessage('never mind');
    await h.pump();
    expect(await keptOf(10), isEmpty);

    provider.clearChatHistory(10);
    await h.pump();
    encryption.saveHold = null;
    saved.complete();
    await h.pump(80);

    expect(await keptOf(10), isEmpty);
    expect(outbox.delivered, isEmpty);
    await reopenChat();
    expect(provider.messages, isEmpty, reason: 'no red row comes back');
  });

  test('a pump that read the waiting row before the chat was cleared never '
      'sends it', () async {
    await waitingSend('cleared before it went');
    final read = encryption.readDone = Completer<void>();
    final release = encryption.afterRead = Completer<void>();
    provider
      ..clearCalmHoldForTest(2)
      ..kickSendPump(2);
    await read.future;

    provider.clearChatHistory(10);
    await h.pump(80);
    release.complete();
    await h.pump(80);

    expect(outbox.delivered, isEmpty);
    expect(encryption.encryptCalls, isEmpty);
    expect(await keptOf(10), isEmpty);
  });

  test('UNFRIEND while a text with a link fetches its preview: the send '
      'that fails afterwards keeps no copy for the purged chat', () async {
    final fetch = Completer<void>();
    outbox.refuse.add(1);
    await http.runWithClient(
      () async {
        provider.sendMessage('look https://example.com/page');
        await h.pump();
        expect(provider.messages.single.content, contains('example.com'));

        provider
          ..onFriendshipEnded(2, conversationIds: const {10})
          ..onConversationsRemovedForUser(const {10});
        await h.pump(80);
        fetch.complete();
        await h.pump(80);
      },
      () => MockClient((_) async {
        await fetch.future;
        return http.Response('', 404);
      }),
    );

    expect(await keptOf(10), isEmpty);
    await reopenChat();
    expect(provider.messages, isEmpty, reason: 'no red row comes back');
  });

  /// A text with a link whose preview fetch is held until [fetch]
  /// completes; [meanwhile] runs while it is held, then the fetch ends and
  /// the send fails (Bob's box refuses it).
  Future<void> sendWithHeldPreview(Future<void> Function() meanwhile) async {
    final fetch = Completer<void>();
    outbox.refuse.add(1);
    await http.runWithClient(
      () async {
        provider.sendMessage('look https://example.com/page');
        await h.pump();
        await meanwhile();
        fetch.complete();
        await h.pump(80);
      },
      () => MockClient((_) async {
        await fetch.future;
        return http.Response('', 404);
      }),
    );
  }

  Future<void> unfriendBob() async {
    provider
      ..onFriendshipEnded(2, conversationIds: const {10})
      ..onConversationsRemovedForUser(const {10});
    await h.pump(80);
  }

  test('UNFRIEND after leaving the chat while its send fetches a preview '
      '(the row only in the warm cache): no kept copy afterwards', () async {
    // One message sent first, so the chat's warm cache is not empty.
    provider.sendMessage('before');
    await h.pump();
    provider.getMessages(10);
    await h.pump(80);
    final before = provider.messages.single;
    await sendWithHeldPreview(() async {
      // Any change to the chat while it is open refreshes its warm cache,
      // the running send's row included (here an edit).
      provider.editMessage(before.id, 'before, edited');
      await h.pump();
      provider.clearMessages();
      await h.pump();
      expect(provider.messages, isEmpty);
      expect(
        provider.cachedMessagesFor(10).map((m) => m.content),
        contains(contains('example.com')),
      );
      await unfriendBob();
    });

    expect(await keptOf(10), isEmpty);
    await reopenChat();
    expect(provider.messages, isEmpty, reason: 'no red row comes back');
  });

  test('UNFRIEND while a send fetches a preview whose row no chat holds '
      '(left it, its cache cold): no kept copy afterwards', () async {
    await sendWithHeldPreview(() async {
      provider
        ..clearMessages()
        ..seedCacheForTest(10, const []);
      await h.pump();
      expect(provider.messages, isEmpty);
      expect(provider.cachedMessagesFor(10), isEmpty);
      await unfriendBob();
    });

    expect(await keptOf(10), isEmpty);
    await reopenChat();
    expect(provider.messages, isEmpty, reason: 'no red row comes back');
  });

  test(
    'CLEAR THIS CHAT while a GIF still downloads, after leaving the chat '
    'and coming back: the send that fails afterwards keeps no copy',
    () async {
      final download = Completer<void>();
      outbox.refuse.add(1);
      await http.runWithClient(
        () async {
          final sending = provider.sendGif('https://giphy.test/a.gif', 2);
          await h.pump();
          // Left and opened again: the outbox has not been handed the send
          // yet, but it knows of it and shows it (#479).
          await reopenChat();
          expect(
            provider.messages.single.deliveryStatus,
            MessageDeliveryStatus.sending,
          );
          provider.clearChatHistory(10);
          await h.pump(80);
          download.complete();
          await sending;
          await h.pump(80);
        },
        () => MockClient((_) async {
          await download.future;
          return http.Response.bytes([1, 2, 3], 200);
        }),
      );

      expect(await keptOf(10), isEmpty);
      await reopenChat();
      expect(provider.messages, isEmpty, reason: 'no red row comes back');
    },
  );

  test('CLEAR THIS CHAT during an attachment upload: the send that fails '
      'afterwards keeps no copy for the purged chat', () async {
    final upload = outbox.uploadHold = Completer<void>();
    outbox.refuse.add(1);
    final sending = provider.sendImageMessage(
      XFile.fromData(
        Uint8List.fromList(List<int>.generate(5000, (i) => i % 251)),
        name: 'a.jpg',
      ),
      2,
    );
    await h.pump();
    expect(outbox.uploads, hasLength(1), reason: 'the upload is in flight');

    provider.clearChatHistory(10);
    await h.pump(80);
    upload.complete();
    expect(await sending, isFalse);
    await h.pump(80);

    expect(await keptOf(10), isEmpty);
    await reopenChat();
    expect(provider.messages, isEmpty, reason: 'no red row comes back');
  });
}

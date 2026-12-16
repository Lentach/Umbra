import 'dart:async';

import 'package:fireplace/models/message_model.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/messaging_shell.dart';

/// Shell safety tests, step 2.0-2 of the messaging refactor: what a
/// sign-out, a fresh connect, a same-account reconnect and an account switch
/// leave behind, seen only through the provider's fixed entry points and the
/// fakes below it (`test/support/messaging_shell.dart`).
///
/// These must stay byte-identical while `MessagingProvider` is taken apart:
/// every reset below is today one line in one of three hand-written lists,
/// and a split hands those lines to different modules.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const alice = 1;
  const bob = 2;
  const carol = 5;
  const chat = 10;

  late MessagingShell shell;
  late MessagingEntryPoints messaging;

  setUp(() async {
    shell = await MessagingShell.start();
    messaging = shell.messaging;
    shell.friend(bob, chat: chat);
    await shell.openChat(chat);
  });

  tearDown(() => shell.dispose());

  List<String> shown() => [for (final m in messaging.messages) m.content];

  MessageModel rowOf(String text) =>
      messaging.messages.singleWhere((m) => m.content == text);

  group('a box read still running when its session ends', () {
    /// Bob's message, offered to the provider, its decrypt held in flight.
    Future<({BoxRead read, Completer<void> decrypt})> readInFlight(
      String text,
    ) async {
      final entry = shell.inbound(text, from: bob);
      final decrypt = shell.encryption.decryptHold[entry.localId] =
          Completer<void>();
      final finished = shell.offer(entry);
      await shell.settle();
      expect(shell.encryption.decryptStarted, [entry.localId]);
      return (read: (id: entry.localId, finished: finished), decrypt: decrypt);
    }

    Future<void> expectNothingWritten(BoxRead read) async {
      expect(await read.finished, isFalse, reason: 'offered again, not done');
      await shell.settle();
      expect(shell.encryption.saved, isNot(contains(read.id)));
      expect(await shell.encryption.store.getDecryptedContent(read.id), isNull);
      expect(messaging.messages, isEmpty);
      expect(messaging.cachedMessagesFor(chat), isEmpty);
    }

    test('signed out before it was decrypted: nothing is stored or shown',
        () async {
      final (:read, :decrypt) = await readInFlight('after sign-out');

      shell.signOut();
      decrypt.complete();

      await expectNothingWritten(read);
    });

    test('another account signed in before it was decrypted: nothing of it '
        'reaches that account, whose chat and local ids are the same numbers',
        () async {
      final (:read, :decrypt) = await readInFlight('for alice only');

      shell.signOut();
      await shell.signIn(carol);
      shell.friend(bob, chat: chat);
      await shell.openChat(chat);
      decrypt.complete();

      await expectNothingWritten(read);
      expect(shell.conversations.getUnreadCount(chat), 0);
    });

    test('another account signed in while its record was being stored: it '
        'is not shown to that account', () async {
      final (:read, :decrypt) = await readInFlight('stored then orphaned');
      final proof = shell.encryption.recordHold = Completer<void>();
      decrypt.complete();
      await shell.settle();
      expect(shell.encryption.saved, [read.id], reason: 'the write is out');

      shell.signOut();
      await shell.signIn(carol);
      shell.friend(bob, chat: chat);
      shell.encryption.recordHold = null;
      await shell.openChat(chat);
      proof.complete();

      expect(await read.finished, isFalse, reason: 'offered again, not done');
      await shell.settle();
      expect(messaging.messages, isEmpty);
      expect(shell.conversations.getUnreadCount(chat), 0);
    });

    test('the same account connected afresh before it was decrypted: nothing '
        'is stored or shown', () async {
      final (:read, :decrypt) = await readInFlight('before a fresh connect');

      messaging.onConnect(false);
      decrypt.complete();

      await expectNothingWritten(read);
    });

    test('the account socket only reconnected: the read lands — stored, '
        'shown, finished', () async {
      final (:read, :decrypt) = await readInFlight('across a reconnect');

      shell.reconnect();
      decrypt.complete();

      expect(await read.finished, isTrue);
      await shell.settle();
      expect(shown(), ['across a reconnect']);
      final record = await shell.encryption.store.getDecryptedContent(read.id);
      expect(record?['content'], 'across a reconnect');
    });
  });

  group('the per-sender read chain', () {
    test('a read of the signed-out session that never returns does not hold '
        "the next session's reads from that sender", () async {
      final stuck = shell.inbound('never returns', from: bob);
      shell.encryption.decryptHold[stuck.localId] = Completer<void>();
      unawaited(shell.offer(stuck));
      await shell.settle();

      shell.signOut();
      await shell.signIn(alice);
      shell.friend(bob, chat: chat);
      await shell.openChat(chat);
      final next = shell.inbound('next session', from: bob);

      expect(await shell.offer(next), isTrue);
      expect(shown(), ['next session']);
    });
  });

  group('the send pump', () {
    test('a pump of the signed-out session that never returns does not hold '
        "the next session's sends to that friend", () async {
      // A waiting message, then the gate opens and the box never answers:
      // Bob's pump is running for good.
      shell.box.gateClosed = true;
      messaging.sendMessage('one');
      await shell.settle();
      expect(rowOf('one').waitingToSend, isTrue);
      shell.box
        ..hold = Completer<void>()
        ..gateClosed = false;
      messaging.kickSendPump(bob);
      await shell.settle();
      expect(shell.sentTo(bob), ['one'], reason: 'handed over, unanswered');

      shell.signOut();
      await shell.signIn(alice);
      shell.friend(bob, chat: chat);
      shell.box.hold = null;
      await shell.openChat(chat);
      messaging.sendMessage('two');
      await shell.settle();

      expect(shell.sentTo(bob), ['one', 'two']);
      expect(rowOf('two').deliveryStatus, MessageDeliveryStatus.sent);
      expect(rowOf('two').waitingToSend, isFalse);
    });
  });

  group('a send still running across a connect', () {
    /// A text handed to a box that has not answered yet.
    Future<Completer<void>> sendInFlight(String text) async {
      final answer = shell.box.hold = Completer<void>();
      messaging.sendMessage(text);
      await shell.settle();
      expect(rowOf(text).deliveryStatus, MessageDeliveryStatus.sending);
      return answer;
    }

    Future<void> reopenChat() async {
      shell.leaveChat();
      await shell.openChat(chat);
    }

    test('a same-account reconnect: the chat opened again shows it still '
        'sending, once; when the box answers it is one sent row', () async {
      final answer = await sendInFlight('in flight');

      shell.reconnect();
      await reopenChat();
      expect(rowOf('in flight').deliveryStatus, MessageDeliveryStatus.sending);

      answer.complete();
      await shell.settle(80);
      expect(rowOf('in flight').deliveryStatus, MessageDeliveryStatus.sent);
      expect(shell.sentTo(bob), ['in flight']);
    });

    test('a fresh connect of the same account: the chat opened again shows '
        'it still sending, never as a failed row to retry', () async {
      final answer = await sendInFlight('in flight');

      messaging.onConnect(false);
      await reopenChat();
      expect(rowOf('in flight').deliveryStatus, MessageDeliveryStatus.sending);

      answer.complete();
      await shell.settle(80);
      expect(shell.sentTo(bob), ['in flight'], reason: 'sealed once');
    });
  });

  group('what each reset leaves of the open chat', () {
    /// One message from Bob shown in the open chat and held in its cache
    /// (a chat's cache starts when the chat is read while it shows rows).
    Future<void> oneShown() async {
      expect(await shell.offer(shell.inbound('kept?', from: bob)), isTrue);
      await shell.openChat(chat);
      expect(shown(), ['kept?']);
      expect(messaging.cachedMessagesFor(chat), hasLength(1));
    }

    test('a same-account reconnect keeps the rows and the cache', () async {
      await oneShown();

      shell.reconnect();

      expect(shown(), ['kept?']);
      expect(messaging.cachedMessagesFor(chat), hasLength(1));
    });

    test('a fresh connect empties the rows and keeps the cache', () async {
      await oneShown();

      messaging.onConnect(false);

      expect(messaging.messages, isEmpty);
      expect(messaging.cachedMessagesFor(chat), hasLength(1));
    });

    test('sign-out empties the rows and the cache', () async {
      await oneShown();

      messaging.clearAll();

      expect(messaging.messages, isEmpty);
      expect(messaging.cachedMessagesFor(chat), isEmpty);
    });

    test('leaving the chat empties the rows and keeps the cache', () async {
      await oneShown();

      messaging.clearMessages();

      expect(messaging.messages, isEmpty);
      expect(messaging.cachedMessagesFor(chat), hasLength(1));
    });

    test('wiping the local history empties the rows and the cache', () async {
      await oneShown();

      messaging.onLocalHistoryWiped();

      expect(messaging.messages, isEmpty);
      expect(messaging.cachedMessagesFor(chat), isEmpty);
    });
  });

  // PR 2.1-0
  group('a calm hold (decision 152)', () {
    test('it keeps what is sent to that friend waiting', () async {
      shell.calmHold(bob);

      messaging.sendMessage('held');
      await shell.settle();

      expect(rowOf('held').waitingToSend, isTrue);
      expect(shell.sentTo(bob), isEmpty);
    });

    test('a same-account reconnect keeps it: what is sent still waits',
        () async {
      shell
        ..calmHold(bob)
        ..reconnect()
        ..refreshDeviceLists();

      messaging.sendMessage('still held');
      await shell.settle();

      expect(rowOf('still held').waitingToSend, isTrue);
      expect(shell.sentTo(bob), isEmpty);
    });

    test('a fresh connect ends it: what is sent to that friend goes',
        () async {
      shell.calmHold(bob);
      messaging.onConnect(false);
      shell.refreshDeviceLists();

      messaging.sendMessage('goes');
      await shell.settle();

      expect(shell.sentTo(bob), ['goes']);
      expect(rowOf('goes').deliveryStatus, MessageDeliveryStatus.sent);
    });

    test('a full reset ends it even when the same account then only '
        'reconnects (a new device life): what is sent to that friend goes',
        () async {
      shell.calmHold(bob);
      messaging.clearAll();
      shell
        ..reconnect()
        ..refreshDeviceLists();

      messaging.sendMessage('new life');
      await shell.settle();

      expect(shell.sentTo(bob), ['new life']);
      expect(rowOf('new life').deliveryStatus, MessageDeliveryStatus.sent);
    });
  });

  // PR 2.1-0
  group('an account switch', () {
    test('what the next account sends goes out as that account', () async {
      shell.signOut();
      await shell.signIn(carol);
      shell.friend(bob, chat: chat);
      await shell.openChat(chat);

      messaging.sendMessage('from carol');
      await shell.settle();

      expect(rowOf('from carol').senderId, carol);
      expect(shell.sentTo(bob), ['from carol']);
    });
  });

  group('kept unsent copies (decision 104)', () {
    Future<void> oneKept() async {
      shell.box.refuse.add(1);
      messaging.sendMessage('did not go');
      await shell.settle();
      expect(rowOf('did not go').deliveryStatus, MessageDeliveryStatus.failed);
      expect(await shell.encryption.store.boxUnsent(alice, chat), hasLength(1));
    }

    test('sign-out destroys the copies of the account that signs out',
        () async {
      await oneKept();

      messaging.clearAll();
      await shell.settle();

      expect(shell.encryption.unsentCleared, [alice]);
      expect(await shell.encryption.store.boxUnsent(alice, chat), isEmpty);
    });

    test('a fresh connect and a reconnect keep them: the chat opened again '
        'shows the row, failed, to retry', () async {
      await oneKept();

      shell.reconnect();
      messaging.onConnect(false);
      await shell.settle();
      shell.leaveChat();
      await shell.openChat(chat);

      expect(shell.encryption.unsentCleared, isEmpty);
      expect(rowOf('did not go').deliveryStatus, MessageDeliveryStatus.failed);
    });
  });
}

/// A box read offered to the provider: the local id of its frame and the
/// answer the inbox is waiting for.
typedef BoxRead = ({int id, Future<bool> finished});

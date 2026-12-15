import 'dart:async';

import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/messaging_shell.dart';

/// Shell safety tests, step 2.0-3 of the messaging refactor: what order and
/// concurrency the provider keeps — one send pump per friend, a send across a
/// reconnect, one read at a time per sender — seen only through the provider's
/// fixed entry points and the fakes below it
/// (`test/support/messaging_shell.dart`).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bob = 2;
  const carol = 5;
  const chat = 10;
  const carolChat = 11;

  late MessagingShell shell;

  setUp(() async {
    shell = await MessagingShell.start()
      ..friend(bob, chat: chat);
    await shell.openChat(chat);
  });

  tearDown(() => shell.dispose());

  MessageModel rowOf(String text) =>
      shell.messaging.messages.singleWhere((m) => m.content == text);

  List<String> shown() => [for (final m in shell.messaging.messages) m.content];

  group('the send pump', () {
    /// Messages that wait for the gate, then the gate opens with the box
    /// holding every write: bob's pump is running and has handed the first
    /// one over.
    Future<Completer<void>> runningPump(List<String> texts) async {
      shell.box.gateClosed = true;
      for (final text in texts) {
        shell.messaging.sendMessage(text);
        await shell.settle();
        expect(rowOf(text).waitingToSend, isTrue);
      }
      final answer = shell.box.hold = Completer<void>();
      shell.box.gateClosed = false;
      shell.messaging.kickSendPump(bob);
      await shell.settle();
      expect(shell.sentTo(bob), [texts.first], reason: 'handed over');
      return answer;
    }

    test('kicks while it runs start no second pump: nothing is written twice '
        'and the waiting messages go out in their order', () async {
      final answer = await runningPump(['one', 'two', 'three']);

      shell.messaging
        ..kickSendPump(bob)
        ..kickSendPump(bob)
        ..kickSendPumps();
      await shell.settle();
      expect(shell.sentTo(bob), ['one'], reason: 'still waiting for the box');

      shell.box.hold = null;
      answer.complete();
      await shell.settle(120);

      expect(shell.sentTo(bob), ['one', 'two', 'three']);
      expect(shell.wireIdsTo(bob).toSet(), hasLength(3));
      for (final text in ['one', 'two', 'three']) {
        expect(rowOf(text).deliveryStatus, MessageDeliveryStatus.sent);
        expect(rowOf(text).waitingToSend, isFalse);
      }
    });

    test('a message that starts waiting while the pump looks for the next '
        'one still goes: the kick it made is not lost', () async {
      // The pump has read the waiting list (empty) but not yet answered.
      final read = shell.encryption.waitingReadHold = Completer<void>();
      shell.messaging.kickSendPump(bob);
      await shell.settle();
      expect(shell.encryption.waitingReadsHeld, 1);

      shell.messaging.sendMessage('late');
      await shell.settle();
      expect(rowOf('late').waitingToSend, isTrue, reason: 'joined the line');
      expect(shell.sentTo(bob), isEmpty, reason: 'the pump was running');

      read.complete();
      await shell.settle(120);

      expect(shell.sentTo(bob), ['late']);
      expect(rowOf('late').deliveryStatus, MessageDeliveryStatus.sent);
      expect(rowOf('late').waitingToSend, isFalse);
    });

    test('a kick after the pump finished starts a new one', () async {
      shell.box.gateClosed = true;
      shell.messaging.sendMessage('first');
      await shell.settle();
      shell.box.gateClosed = false;
      shell.messaging.kickSendPump(bob);
      await shell.settle(120);
      expect(shell.sentTo(bob), ['first']);

      shell.box.gateClosed = true;
      shell.messaging.sendMessage('second');
      await shell.settle();
      expect(rowOf('second').waitingToSend, isTrue);
      shell.box.gateClosed = false;
      shell.messaging.kickSendPump(bob);
      await shell.settle(120);

      expect(shell.sentTo(bob), ['first', 'second']);
      expect(rowOf('second').deliveryStatus, MessageDeliveryStatus.sent);
    });
  });

  group('a send across a same-account reconnect', () {
    test('handed to a box that has not answered: when it answers there is '
        'one frame and one sent row', () async {
      final answer = shell.box.hold = Completer<void>();
      shell.messaging.sendMessage('across');
      await shell.settle();
      expect(rowOf('across').deliveryStatus, MessageDeliveryStatus.sending);

      // What follows a reconnect: every pump looks again, the chat is read
      // again.
      shell
        ..reconnect()
        ..leaveChat();
      shell.messaging
        ..kickSendPumps()
        ..kickSendPump(bob);
      await shell.openChat(chat);
      expect(shown(), ['across'], reason: 'still one row');
      expect(rowOf('across').deliveryStatus, MessageDeliveryStatus.sending);
      expect(shell.sentTo(bob), ['across'], reason: 'not handed over again');

      answer.complete();
      await shell.settle(80);

      expect(shell.sentTo(bob), ['across']);
      expect(shell.wireIdsTo(bob), hasLength(1));
      expect(shown(), ['across']);
      expect(rowOf('across').deliveryStatus, MessageDeliveryStatus.sent);
    });

    test('one that failed before the reconnect and is retried after it is '
        'sealed under the SAME wire id', () async {
      shell.box.refuse.add(1);
      shell.messaging.sendMessage('failed once');
      await shell.settle();
      final failed = rowOf('failed once');
      expect(failed.deliveryStatus, MessageDeliveryStatus.failed);
      expect(failed.waitingToSend, isFalse);
      final wire = shell.wireIdsTo(bob).single;
      expect(wire, isNotNull);

      shell
        ..reconnect()
        ..refreshDeviceLists()
        ..box.refuse.clear();
      await shell.messaging.retryFailedMessage(failed.tempId!);
      await shell.settle(80);

      expect(shell.wireIdsTo(bob), [wire, wire]);
      expect(shown(), ['failed once'], reason: 'one row, not two');
      expect(rowOf('failed once').deliveryStatus, MessageDeliveryStatus.sent);
    });
  });

  group('the reads of one sender', () {
    setUp(() async {
      shell.friend(carol, chat: carolChat);
    });

    test('the second frame is not decrypted until the first read finished, '
        'and both are shown in arrival order', () async {
      final first = shell.inbound('first', from: bob);
      final second = shell.inbound('second', from: bob);
      final hold = shell.encryption.decryptHold[first.localId] =
          Completer<void>();

      final firstDone = shell.offer(first);
      final secondDone = shell.offer(second);
      await shell.settle();
      expect(shell.encryption.decryptStarted, [first.localId]);
      expect(shown(), isEmpty);

      hold.complete();
      expect(await firstDone, isTrue);
      expect(await secondDone, isTrue);
      await shell.settle();

      expect(shell.encryption.decryptStarted, [first.localId, second.localId]);
      expect(shell.encryption.decryptDone, [first.localId, second.localId]);
      expect(shown(), ['first', 'second']);
    });

    test('a frame from ANOTHER sender is not held by it', () async {
      final stuck = shell.inbound('bob waits', from: bob);
      final other = shell.inbound('carol passes', from: carol);
      shell.encryption.decryptHold[stuck.localId] = Completer<void>();

      unawaited(shell.offer(stuck));
      await shell.settle();
      final otherDone = shell.offer(other);
      await shell.settle();

      expect(shell.encryption.decryptStarted, [stuck.localId, other.localId]);
      expect(shell.encryption.decryptDone, [other.localId]);
      expect(await otherDone, isTrue);
      await shell.openChat(carolChat);
      expect(shown(), ['carol passes']);
    });
  });
}

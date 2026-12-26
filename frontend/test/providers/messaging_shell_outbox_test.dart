import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/messaging_shell.dart';

/// Shell safety tests added by PR 2.3-2 of the messaging refactor (the
/// outbox leaves `MessagingProvider`): the shell's calls into the outbox at
/// each reset site, the own sent row as the chat shows it, and the ids of the
/// rows shown before they have a local one. Each test is red under a recorded
/// mutant (`scripts/messaging-mutants.mjs`, ids KR6, KR10, KR12, K21, K26).
/// Seen only through the provider's fixed entry points and the fakes below it.
/// Alice is account 5 on device 1; Bob's one device is 4: no two ids alike,
/// so a read of one where the other belongs cannot pass.
///
/// Same rule as the 2.0 shell tests: this file stays byte-identical while
/// `MessagingProvider` is taken apart.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const alice = 5;
  const bob = 2;
  const bobDevice = 4;
  const chat = 10;

  test('a dispose with the retry 4 seconds after a timeout armed: nothing is '
      'sealed or shown after it', () {
    fakeAsync((clock) {
      // Built in fake time: a future made in the real zone never completes
      // inside `fakeAsync`.
      MessagingShell? built;
      unawaited(
        MessagingShell.start(user: alice).then((started) async {
          started.friend(bob, chat: chat, devices: const [bobDevice]);
          await started.openChat(chat);
          built = started;
        }),
      );
      clock.elapse(const Duration(seconds: 1));
      final shell = built!;
      shell.encryption.encryptError = TimeoutException('seal timed out');
      shell.messaging.sendMessage('slow');
      clock.elapse(const Duration(milliseconds: 10));
      shell.encryption.encryptError = null;

      shell.dispose();
      // Decided here, before the retry could fire: once it fires on a
      // disposed provider, the notice throws in debug before the seal.
      expect(
        clock.pendingTimers.where(
          (t) => t.duration == const Duration(seconds: 4),
        ),
        isEmpty,
        reason: 'the 4 s retry ends with the shell',
      );
      clock.elapse(const Duration(seconds: 30));

      expect(shell.encryption.encryptCalls, hasLength(1));
      expect(shell.sentTo(bob), isEmpty);
    });
  });

  group('Bob a friend, his chat open', _openChatTests);
}

void _openChatTests() {
  const alice = 5;
  const bob = 2;
  const bobDevice = 4;
  const chat = 10;

  late MessagingShell shell;
  late MessagingEntryPoints messaging;

  setUp(() async {
    shell = await MessagingShell.start(user: alice)
      ..friend(bob, chat: chat, devices: const [bobDevice]);
    messaging = shell.messaging;
    await shell.openChat(chat);
  });

  tearDown(() => shell.dispose());

  MessageModel rowOf(String text) =>
      messaging.messages.singleWhere((m) => m.content == text);

  test('a fresh connect forgets a file waiting in RAM for the gate: the next '
      'text to that friend goes at once, never waiting in line', () async {
    shell.box.gateClosed = true;
    await messaging.sendFileMessage([1, 2, 3], 'a.txt', 'text/plain', bob);
    await shell.settle();
    expect(messaging.messages.single.waitingToSend, isTrue);

    // The session looks the lists up again after a connect; the gate is
    // still closed, so the pump that refresh kicks sends nothing.
    messaging.onConnect(false);
    shell.refreshDeviceLists();
    await shell.settle();
    shell.box.gateClosed = false;
    final waited = <bool>[];
    messaging
      ..addListener(() {
        for (final m in messaging.messages) {
          if (m.content == 'next') waited.add(m.waitingToSend);
        }
      })
      ..sendMessage('next');
    await shell.settle(80);

    expect(shell.sentTo(bob), ['next']);
    expect(waited, isNot(contains(true)));
    expect(shell.box.uploads, isEmpty);
  });

  test('a send still running shows the clock when its chat is opened again; a '
      'disconnect keeps its latch: a Retry on its row, shown red all the same, '
      'seals nothing, the message goes once', () async {
    // The send is kept on the device and has not reached the box yet.
    final held = shell.encryption.afterKeepHold = Completer<void>();
    messaging.sendMessage('once');
    await shell.settle();
    expect(shell.encryption.encryptCalls, isEmpty);
    shell.leaveChat();
    await shell.openChat(chat);
    expect(rowOf('once').deliveryStatus, MessageDeliveryStatus.sending);
    final at = messaging.messages.indexOf(rowOf('once'));
    messaging.messages[at] = rowOf('once').copyWith(
      deliveryStatus: MessageDeliveryStatus.failed,
    );

    messaging.onDisconnect();
    shell.encryption.afterKeepHold = null;
    unawaited(messaging.retryFailedMessage(rowOf('once').tempId!));
    await shell.settle(80);
    held.complete();
    await shell.settle(80);

    expect(shell.encryption.encryptCalls, hasLength(1));
    expect(shell.sentTo(bob), ['once']);
    expect(rowOf('once').deliveryStatus, MessageDeliveryStatus.sent);
  });

  test("our own message shown ends the friend's typing dots, as one that "
      'arrives does', () async {
    shell.receiptsAndTyping(on: true);
    await shell.offer(
      shell.inboundTyping(
        E2eTypingKind.text,
        on: true,
        from: bob,
        device: bobDevice,
      ),
    );
    expect(shell.peerTyping(chat), isTrue);

    messaging.sendMessage('hi');
    await shell.settle();

    expect(shell.sentTo(bob), ['hi']);
    expect(shell.peerTyping(chat), isFalse);
  });

  test('a row shown again from its kept copy and a new one never share an '
      'id: deleting the new one leaves the other', () async {
    shell.box.refuse.add(bobDevice);
    messaging.sendMessage('first');
    await shell.settle();
    expect(rowOf('first').deliveryStatus, MessageDeliveryStatus.failed);
    shell.leaveChat();
    await shell.openChat(chat);
    messaging.sendMessage('second');
    await shell.settle();
    expect(await shell.encryption.store.boxUnsent(alice, chat), hasLength(2));

    expect(messaging.messages.map((m) => m.id).toSet(), hasLength(2));
    messaging.deleteMessage(rowOf('second').id, forEveryone: false);
    await shell.settle();

    expect(messaging.messages.map((m) => m.content), ['first']);
  });
}

import 'dart:convert';

import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/messaging_shell.dart';

/// Shell safety tests added by PR 2.2-1 of the messaging refactor (plan §2
/// rules 3 and 4): the shell's resets as the signal sender sees them,
/// through the typing throttle (typing goes at most once per 5 s per chat):
/// a full reset and a fresh connect forget when typing last went, a
/// same-account reconnect keeps it; and the shell's notification when the
/// peer's typing indicator changes. Seen only through the provider's fixed
/// entry points and the composer's typing call.
///
/// Same rule as the 2.0 shell tests: this file stays byte-identical while
/// `MessagingProvider` is taken apart.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bob = 2;
  const chat = 10;

  /// How many typing frames went to Bob's devices so far.
  int typingFrames(MessagingShell shell) => [
    for (final (to, frame) in shell.box.delivered)
      if (to.sid.startsWith('sid-$bob-'))
        if (E2eEnvelope.parseTyping(utf8.decode(frame.signal)) != null) to,
  ].length;

  group('typing at most once per 5 s', () {
    late MessagingShell shell;
    late MessagingEntryPoints messaging;

    setUp(() async {
      shell = await MessagingShell.start();
      messaging = shell.messaging;
      shell
        ..receiptsAndTyping(on: true)
        ..friend(bob, chat: chat, devices: [1, 2]);
      await shell.settle();
      shell.typing(bob, chat);
      await shell.settle();
      expect(typingFrames(shell), 2);
    });

    tearDown(() => shell.dispose());

    test('is forgotten by a full reset', () async {
      messaging.clearAll();
      shell
        ..reconnect()
        ..refreshDeviceLists();
      await shell.settle();

      shell.typing(bob, chat);
      await shell.settle();

      expect(typingFrames(shell), 4);
    });

    test('is forgotten by a fresh connect', () async {
      messaging.onConnect(false);
      shell.refreshDeviceLists();
      await shell.settle();

      shell.typing(bob, chat);
      await shell.settle();

      expect(typingFrames(shell), 4);
    });

    test('holds across a same-account reconnect', () async {
      shell
        ..reconnect()
        ..refreshDeviceLists();
      await shell.settle();

      shell.typing(bob, chat);
      await shell.settle();

      expect(typingFrames(shell), 2);
    });
  });

  test("a typing frame taken from the peer notifies the shell's listeners "
      'once', () async {
    final shell = await MessagingShell.start();
    addTearDown(shell.dispose);
    shell
      ..receiptsAndTyping(on: true)
      ..friend(bob, chat: chat);
    await shell.openChat(chat);
    var notified = 0;
    shell.messaging.addListener(() => notified++);

    final taken = await shell.offer(
      shell.inboundTyping(E2eTypingKind.text, on: true, from: bob),
    );
    await shell.settle();

    expect(taken, isTrue);
    expect(notified, 1);
  });
}

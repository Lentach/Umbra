import 'package:flutter_test/flutter_test.dart';

import '../support/messaging_shell.dart';

/// Shell safety tests added by PR 2.1-1 of the messaging refactor (plan §2
/// rule 3): the shell's resets leave the timeline exactly as its reset table
/// says. The part no other shell test sees is the open chat: a sign-out (and
/// so a new device life) and a fresh connect KEEP it, so a message of the
/// chat last opened is still shown while the conversation list names no
/// active chat. Seen only through the provider's fixed entry points.
///
/// Same rule as the 2.0 shell tests: this file stays byte-identical while
/// `MessagingProvider` is taken apart.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bob = 2;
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

  /// Bob's message reaches this device and is stored.
  Future<void> fromBob(String text) async {
    expect(await shell.offer(shell.inbound(text, from: bob)), isTrue);
    await shell.settle();
  }

  test('a full reset (a new device life: the same account then only '
      'reconnects) keeps the chat last opened', () async {
    await fromBob('before');
    expect(shown(), ['before']);
    shell.noActiveChat();

    messaging.clearAll();
    expect(messaging.messages, isEmpty);
    expect(messaging.cachedMessagesFor(chat), isEmpty);
    shell
      ..reconnect()
      ..refreshDeviceLists();
    await fromBob('after');

    expect(shown(), ['after']);
  });

  test('a fresh connect keeps the chat last opened', () async {
    await fromBob('before');
    shell.noActiveChat();

    messaging.onConnect(false);
    expect(messaging.messages, isEmpty);
    shell.refreshDeviceLists();
    await fromBob('after');

    expect(shown(), ['after']);
  });
}

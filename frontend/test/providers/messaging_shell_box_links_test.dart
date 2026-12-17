import 'package:fireplace/models/message_model.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/messaging_shell.dart';

/// Shell safety test added by PR 2.1-2 of the messaging refactor (plan §2
/// rule 3): the shell's own resets never touch the box slot. Only
/// `ConnectionProvider` attaches and resets it; a full reset that keeps the
/// account (a new device life: the same account then only reconnects) and a
/// fresh connect must leave the box wired, or every send after them fails
/// with no route. Seen only through the provider's fixed entry points.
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

  MessageModel rowOf(String text) =>
      messaging.messages.singleWhere((m) => m.content == text);

  test('a full reset keeps the box: the next send after the reconnect goes '
      'out', () async {
    messaging.clearAll();
    shell
      ..reconnect()
      ..refreshDeviceLists();

    messaging.sendMessage('after');
    await shell.settle();

    expect(rowOf('after').deliveryStatus, MessageDeliveryStatus.sent);
  });

  test('a fresh connect keeps the box: the next send goes out', () async {
    messaging.onConnect(false);
    shell.refreshDeviceLists();

    messaging.sendMessage('after');
    await shell.settle();

    expect(rowOf('after').deliveryStatus, MessageDeliveryStatus.sent);
  });
}

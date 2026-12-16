import 'package:fireplace/models/message_model.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/messaging_shell.dart';

/// Shell safety tests added by PR 2.1-0 of the messaging refactor, for the two
/// holders it introduced (`AccountScope`, `CalmHolds`): what a reconnect, a
/// fresh connect, a full reset and an account switch do to a calm hold and to
/// the account a send goes out as. Seen only through the provider's fixed
/// entry points (`test/support/messaging_shell.dart`).
///
/// Same rule as the 2.0 shell tests: this file stays byte-identical while
/// `MessagingProvider` is taken apart.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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

  MessageModel rowOf(String text) =>
      messaging.messages.singleWhere((m) => m.content == text);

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
}

import 'dart:async';

import 'package:fireplace/models/message_model.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/messaging_shell.dart';

/// Shell tests, step 2.0-5 of the messaging refactor: two places that looked
/// like defects, and were mended (#479).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const alice = 1;
  const bob = 2;
  const chat = 10;

  late MessagingShell shell;

  setUp(() async {
    shell = await MessagingShell.start()
      ..friend(bob, chat: chat);
    await shell.openChat(chat);
  });

  tearDown(() => shell.dispose());

  test('a chat left and opened again while its message is on its way, then a '
      'reconnect: the row shows the clock, and a Retry seals and delivers '
      'nothing a second time (#479)', () async {
    // It was red then, and the Retry sealed it twice (the Double Ratchet moves
    // twice) and handed it to the friend's devices twice. The latch under the
    // missing button is held in message_outbox_test.dart.
    final messaging = shell.messaging;
    // The send is kept on the device and has not reached the box yet.
    final held = shell.encryption.afterKeepHold = Completer<void>();
    messaging.sendMessage('twice?');
    await shell.settle();
    expect(shell.encryption.encryptCalls, isEmpty);

    shell.leaveChat();
    await shell.openChat(chat);
    MessageModel row() =>
        messaging.messages.singleWhere((m) => m.content == 'twice?');
    expect(row().deliveryStatus, MessageDeliveryStatus.sending);

    // The socket comes back, and with it the lists.
    shell
      ..reconnect()
      ..refreshDeviceLists();
    await shell.settle();
    shell.encryption.afterKeepHold = null;
    expect(row().deliveryStatus, MessageDeliveryStatus.sending);
    unawaited(messaging.retryFailedMessage(row().tempId!));
    await shell.settle(80);
    held.complete();
    await shell.settle(80);

    expect(shell.encryption.encryptCalls, hasLength(1));
    expect(shell.sentTo(bob), ['twice?']);
    expect(row().deliveryStatus, MessageDeliveryStatus.sent);
    expect(await shell.encryption.store.boxUnsent(alice, chat), isEmpty);
  });

  test('a text with a link is kept as waiting before its page is asked for: a '
      'reload while that hangs loses nothing (#479)', () async {
    // It was kept after the page, which may hang for up to 8 s.
    final messaging = shell.messaging;
    shell.box.refuse.add(1); // the send fails, so its kept copy stays
    final page = shell.previewHold = Completer<void>();

    shell.sendTextWithPreview('look https://example.com/page');
    await shell.settle();

    expect(shell.previewRequests, hasLength(1));
    expect(
      messaging.messages.single.deliveryStatus,
      MessageDeliveryStatus.sending,
    );
    final store = shell.encryption.store;
    expect(await store.boxUnsentWaiting(alice), hasLength(1));

    page.complete();
    await shell.settle(80);

    expect(
      messaging.messages.single.deliveryStatus,
      MessageDeliveryStatus.failed,
    );
    expect(await store.boxUnsentWaiting(alice), isEmpty);
    expect(await store.boxUnsent(alice, chat), hasLength(1));
  });
}

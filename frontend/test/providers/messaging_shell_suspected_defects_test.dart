import 'dart:async';

import 'package:fireplace/models/message_model.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/messaging_shell.dart';

/// Shell tests, step 2.0-5 of the messaging refactor, that pin what the
/// provider does TODAY in two places that look like defects. Unlike the other
/// shell tests they are NOT byte-identical through the refactor: the
/// behavioural PR that fixes a defect changes its test here.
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

  test('pins a suspected defect: a same-account reconnect clears the '
      'duplicate-send latch while the send is still running, so a Retry '
      'seals and delivers the same message a second time', () async {
    // The behavioural PR that fixes this (the latch must survive a reconnect
    // while its send runs) will change this test.
    // Suspected harm: one message is sealed twice (the Double Ratchet moves
    // twice) and the friend's devices are handed it twice.
    final messaging = shell.messaging;
    // The send is kept on the device and has not reached the box yet.
    final held = shell.encryption.afterKeepHold = Completer<void>();
    messaging.sendMessage('twice?');
    await shell.settle();
    expect(shell.encryption.encryptCalls, isEmpty);

    // The person leaves the chat and opens it again: the kept copy comes
    // back as a red row, since no box send is running for it yet.
    shell.leaveChat();
    await shell.openChat(chat);
    final row = messaging.messages.singleWhere((m) => m.content == 'twice?');
    expect(row.deliveryStatus, MessageDeliveryStatus.failed);

    // The socket comes back (and with it the lists), then Retry is tapped
    // on the red row while the first attempt still runs.
    shell
      ..reconnect()
      ..refreshDeviceLists();
    await shell.settle();
    shell.encryption.afterKeepHold = null;
    unawaited(messaging.retryFailedMessage(row.tempId!));
    await shell.settle(80);
    held.complete();
    await shell.settle(80);

    // Both attempts ran: two seals, two frames, under one wire id.
    expect(shell.encryption.encryptCalls, hasLength(2));
    expect(shell.sentTo(bob), ['twice?', 'twice?']);
    expect(await shell.encryption.store.boxUnsent(alice, chat), isEmpty);
  });

  test('pins a suspected defect: a text with a link is kept as an unsent '
      'copy only after the link-preview fetch, so a preview that hangs '
      'leaves the message unkept', () async {
    // The behavioural PR that fixes this (keep first, then fetch) will change
    // this test.
    // Suspected harm: the page may hang for up to 5 s (plus 3 s for its
    // image); a reload in that time loses a message the person saw as sent.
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
    expect(await shell.encryption.store.boxUnsent(alice, chat), isEmpty);

    page.complete();
    await shell.settle(80);

    expect(
      messaging.messages.single.deliveryStatus,
      MessageDeliveryStatus.failed,
    );
    expect(await shell.encryption.store.boxUnsent(alice, chat), hasLength(1));
  });
}

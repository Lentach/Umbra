import 'dart:convert';

import 'package:fireplace/services/messaging/box_action_failure.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/messaging_shell.dart';

/// Finding F5 (#365): a box action whose frames went out but whose answers
/// never came — the box's timeout, or a socket that dropped — may still
/// reach the friend: a browser flushes a frame it held when the network
/// returns. Such an action stands on the sender and is sent again to every
/// device not known to hold it, instead of being undone and reported while
/// the friend applies it. A delete for everyone is the exception (E19o): no
/// device's word, no delete — kept and reported, it leaves the sender a
/// message to delete again, where a delete lost on its way would leave the
/// friend one the sender can no longer delete. Seen only through the
/// provider's fixed entry points.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bob = 2;
  const chat = 10;

  /// The envelopes of [type] written to Bob's [device]'s queue so far.
  List<E2eEnvelopeFields> toDevice(
    MessagingShell shell,
    int device,
    String type,
  ) => [
    for (final (to, frame) in shell.box.delivered)
      if (to.sid == 'sid-$bob-$device')
        if (E2eEnvelope.parse(utf8.decode(frame.signal)) case final fields
            when fields.type == type)
          fields,
  ];

  test('an edit no device answered stays edited, says that it waits, and goes '
      'again to every device once the box answers', () async {
    final shell = await MessagingShell.start();
    addTearDown(shell.dispose);
    final messaging = shell.messaging;
    final heard = <BoxActionFailure>[];
    shell.actionFailures.listen(heard.add);
    shell.friend(bob, chat: chat, devices: [1, 2]);
    await shell.openChat(chat);
    messaging.sendMessage('one');
    await shell.settle();
    final sent = messaging.messages.last;

    shell.box.unanswered.addAll([1, 2]);
    messaging.editMessage(sent.id, 'two');
    await shell.settle();

    expect(messaging.messageById(sent.id)?.content, 'two');
    expect(heard, [BoxActionFailure.waits]);

    shell.box.unanswered.clear();
    shell.refreshDeviceLists();
    await shell.settle();
    for (final device in [1, 2]) {
      expect(
        [
          for (final f in toDevice(shell, device, E2eEnvelope.typeEdit))
            f.content,
        ],
        ['two', 'two'],
        reason: 'device $device',
      );
    }
  });

  test('a delete for everyone no device answered is not done here, is '
      'reported, and is not sent again (E19o)', () async {
    final shell = await MessagingShell.start();
    addTearDown(shell.dispose);
    final messaging = shell.messaging;
    final heard = <BoxActionFailure>[];
    shell.actionFailures.listen(heard.add);
    shell.friend(bob, chat: chat, devices: [1, 2]);
    await shell.openChat(chat);
    messaging.sendMessage('regret');
    await shell.settle();
    final sent = messaging.messages.last;

    shell.box.unanswered.addAll([1, 2]);
    messaging.deleteMessage(sent.id, forEveryone: true);
    await shell.settle();

    expect(messaging.messageById(sent.id)?.content, 'regret');
    expect(heard, [BoxActionFailure.delete]);

    shell.box.unanswered.clear();
    shell.refreshDeviceLists();
    await shell.settle();
    for (final device in [1, 2]) {
      expect(
        toDevice(shell, device, E2eEnvelope.typeDelete),
        hasLength(1),
        reason: 'device $device: only the first, unanswered frame',
      );
    }
  });
}

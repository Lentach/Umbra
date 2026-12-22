import 'dart:convert';

import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/box_send_fakes.dart';
import '../support/messaging_shell.dart';

/// Shell safety test added by PR 2.4-1 of the messaging refactor: what the
/// shell runs when a device list moved. Its resets of the lists are pinned by
/// `messaging_shell_read_resets_test.dart` and the older list tests. Seen
/// only through the provider's fixed entry points.
///
/// Same rule as the 2.0 shell tests: this file stays byte-identical while
/// `MessagingProvider` is taken apart.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bob = 2;
  const chat = 10;

  /// The texts of the messages written to Bob's [device]'s queue so far.
  List<String> sentToDevice(MessagingShell shell, int device) => [
    for (final (to, frame) in shell.box.delivered)
      if (to.sid == 'sid-$bob-$device')
        if (E2eEnvelope.parse(utf8.decode(frame.signal)) case final fields
            when fields.type == E2eEnvelope.typeMessage)
          fields.content,
  ];

  test("a friend's device list that moved sends again at once what one of its "
      'devices did not take', () async {
    final shell = await MessagingShell.start();
    addTearDown(shell.dispose);
    shell.friend(bob, chat: chat, devices: [1, 2]);
    await shell.openChat(chat);
    shell.box.refuse.add(2);
    shell.messaging.sendMessage('one');
    await shell.settle();
    shell.box.refuse.clear();
    expect(sentToDevice(shell, 2), ['one']);

    shell.encryption.carriedLists[bob] = enrolledList([1, 2]);
    await shell.offer(
      shell.inboundOf(
        E2eEnvelope.buildListUpdate(const {'listVersion': 4}),
        from: bob,
      ),
    );
    await shell.settle();

    expect(sentToDevice(shell, 2), ['one', 'one']);
  });
}

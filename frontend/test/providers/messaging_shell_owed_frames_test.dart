import 'dart:async';
import 'dart:convert';

import 'package:fireplace/services/messaging/box_action_failure.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/messaging_shell.dart';

/// Shell safety tests added by PR 2.2-2 of the messaging refactor (plan §2
/// rule 3): the shell's resets as the retry ladder and the action sender
/// see them. Frames a friend's device did not take are sent again after a
/// fresh connect and forgotten by a full reset; a box action no device took
/// is still reported after a full reset, and one still in flight across it
/// is owed again. Seen only through the provider's fixed entry points.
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

  /// The words of the edits written to Bob's [device]'s queue so far.
  List<String?> editsToDevice(MessagingShell shell, int device) => [
    for (final (to, frame) in shell.box.delivered)
      if (to.sid == 'sid-$bob-$device')
        if (E2eEnvelope.parse(utf8.decode(frame.signal)) case final fields
            when fields.type == E2eEnvelope.typeEdit)
          fields.content,
  ];

  group("a message one of the friend's devices did not take", () {
    late MessagingShell shell;
    late MessagingEntryPoints messaging;

    setUp(() async {
      shell = await MessagingShell.start();
      messaging = shell.messaging;
      shell.friend(bob, chat: chat, devices: [1, 2]);
      await shell.openChat(chat);
      shell.box.refuse.add(2);
      messaging.sendMessage('one');
      await shell.settle();
      shell.box.refuse.clear();
    });

    tearDown(() => shell.dispose());

    test('is sent to it again after a fresh connect', () async {
      messaging.onConnect(false);
      shell.refreshDeviceLists();
      await shell.settle();

      expect(sentToDevice(shell, 1), ['one']);
      expect(sentToDevice(shell, 2), ['one', 'one']);
    });

    test('is forgotten by a full reset', () async {
      messaging.clearAll();
      shell
        ..reconnect()
        ..refreshDeviceLists();
      await shell.settle();

      expect(sentToDevice(shell, 2), ['one']);
    });
  });

  test('a box action no device took is still reported after a full '
      'reset', () async {
    final shell = await MessagingShell.start();
    addTearDown(shell.dispose);
    final heard = <BoxActionFailure>[];
    shell.actionFailures.listen(heard.add);

    shell.messaging.clearAll();
    shell
      ..reconnect()
      ..refreshDeviceLists();
    shell.messaging.deleteMessage(
      kFirstLocalMessageId + 999,
      forEveryone: true,
    );
    await shell.settle();

    expect(heard, [BoxActionFailure.delete]);
  });

  test('an older edit still in flight across a full reset is owed to the '
      'device that refused it, though a newer one was taken before', () async {
    final shell = await MessagingShell.start();
    addTearDown(shell.dispose);
    final messaging = shell.messaging;
    shell.friend(bob, chat: chat, devices: [1, 2]);
    await shell.openChat(chat);
    messaging.sendMessage('one');
    await shell.settle();
    final sent = messaging.messages.last;
    shell.box.refuse.add(2);
    final held = shell.box.hold = Completer<void>();
    messaging.editMessage(sent.id, 'older');
    await shell.settle();
    shell.box.hold = null;
    messaging.editMessage(sent.id, 'newer');
    await shell.settle();

    messaging.clearAll();
    shell
      ..reconnect()
      ..refreshDeviceLists();
    held.complete();
    await shell.settle();
    shell.box.refuse.clear();
    shell.refreshDeviceLists();
    await shell.settle();

    expect(editsToDevice(shell, 2), ['older', 'newer', 'older']);
  });
}

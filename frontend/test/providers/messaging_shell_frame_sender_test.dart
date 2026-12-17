import 'dart:convert';

import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/messaging_shell.dart';

/// Shell safety tests added by PR 2.1-3 of the messaging refactor (plan §2
/// rule 3): the shell's resets as the frame sender sees them. A device whose
/// queue is full stays paused across a fresh connect and is tried again
/// after a full reset. Seen only through the provider's fixed entry points.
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

  group('a device whose queue is full', () {
    late MessagingShell shell;
    late MessagingEntryPoints messaging;

    setUp(() async {
      shell = await MessagingShell.start();
      messaging = shell.messaging;
      shell.friend(bob, chat: chat, devices: [1, 2]);
      await shell.openChat(chat);
      shell.box.full.add(2);
      messaging.sendMessage('one');
      await shell.settle();
      shell.box.full.clear();
    });

    tearDown(() => shell.dispose());

    test('is tried again after a full reset', () async {
      messaging.clearAll();
      shell
        ..reconnect()
        ..refreshDeviceLists();

      messaging.sendMessage('two');
      await shell.settle();

      expect(sentToDevice(shell, 1), ['one', 'two']);
      expect(sentToDevice(shell, 2), ['one', 'two']);
    });

    test('stays paused across a fresh connect', () async {
      messaging.onConnect(false);
      shell.refreshDeviceLists();

      messaging.sendMessage('two');
      await shell.settle();

      expect(sentToDevice(shell, 1), ['one', 'two']);
      expect(sentToDevice(shell, 2), ['one']);
    });
  });
}

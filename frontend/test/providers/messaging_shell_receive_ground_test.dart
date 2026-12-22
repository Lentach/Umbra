import 'dart:async';

import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/device_list/device_list_cache.dart';
import 'package:fireplace/services/encryption/prekey_identity.dart';
import 'package:fireplace/services/messaging/calm_holds.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/messaging_shell.dart';

/// Shell safety tests added by PR 2.4-3 of the messaging refactor: what the
/// modules under the reader (the alerts, the held frames, the read chains)
/// cannot show by themselves, because the shell asks them, resets them or draws
/// what they changed. Seen only through the provider's fixed entry points
/// (`test/support/messaging_shell.dart`).
///
/// Same rule as the 2.0 shell tests: this file stays byte-identical while
/// `MessagingProvider` is taken apart.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bob = 2;
  const chat = 10;

  late MessagingShell shell;

  setUp(() async {
    shell = await MessagingShell.start(user: 7)
      ..friend(bob, chat: chat)
      ..linkSibling();
    await shell.openChat(chat);
  });

  tearDown(() => shell.dispose());

  test('our own ping plays its effect', () async {
    shell.messaging.sendPing(bob);

    expect(shell.pingShown, isTrue);
    await shell.settle();
  });

  group('a fresh connect', () {
    test('leaves a ping still playing', () async {
      shell.messaging.sendPing(bob);

      shell.messaging.onConnect(false);

      expect(shell.pingShown, isTrue);
      await shell.settle();
    });

    test("leaves a friend's next message waiting for the read still "
        'running', () async {
      final first = shell.inbound('first', from: bob);
      final running = Completer<void>();
      shell.encryption.decryptHold[first.localId] = running;
      unawaited(shell.offer(first));
      await shell.settle();

      shell.messaging.onConnect(false);
      final next = shell.offer(shell.inbound('next', from: bob));
      await shell.settle();
      expect(shell.encryption.decryptStarted, [first.localId]);

      running.complete();
      await next;
      expect(shell.encryption.decryptStarted, hasLength(2));
    });
  });

  group("a frame of Bob's new install that waits for the person's tap", () {
    late BoxInboxEntry frame;

    /// How many times the UI was told to draw, and Bob's line at the first.
    final drawn = <CalmHoldState?>[];

    setUp(() async {
      // Bob has one device by construction, and it minted a new key.
      shell.encryption
        ..lists[bob] = const VerifiedDeviceList.notEnrolled()
        ..mayWaitCalmly = true
        ..frameIdentity = FriendFrameIdentity.foreign
        ..frameFromNewIdentity = true;
      frame = shell.inboundHandoff(from: bob);
      drawn.clear();
      void draw() => drawn.add(shell.calmLine(bob));
      shell.messaging.addListener(draw);
      expect(await shell.offer(frame), isFalse, reason: 'held');
      shell.messaging.removeListener(draw);
    });

    test('has its line drawn', () {
      expect(drawn, [CalmHoldState.waiting]);
    });

    test('loses its line once that key is accepted another way, though it is '
        'still the first of a new install', () async {
      shell.encryption.frameIdentity = FriendFrameIdentity.matches;

      await shell.offer(frame);

      expect(shell.calmLine(bob), isNull);
    });
  });
}

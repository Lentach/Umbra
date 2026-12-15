import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/box_send_harness.dart' show enrolledList;
import '../support/messaging_shell.dart';

/// Shell safety tests, step 2.0-5 of the messaging refactor: two stretches of
/// the provider that no other test runs — the automatic retry four seconds
/// after a send timed out, and the one device-list lookup a box read makes
/// for a sender whose verified list is not held — seen only through the
/// provider's fixed entry points and the fakes below it
/// (`test/support/messaging_shell.dart`).
///
/// These must stay byte-identical while `MessagingProvider` is taken apart.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bob = 2;
  const chat = 10;

  group('the automatic retry four seconds after a timeout', () {
    /// [body] with a signed-in shell, Bob a friend and his chat open, all
    /// built in fake time (a future made in the real zone never completes
    /// inside `fakeAsync`).
    void inFakeTime(
      void Function(FakeAsync clock, MessagingShell shell) body,
    ) => fakeAsync((clock) {
      MessagingShell? built;
      unawaited(
        MessagingShell.start().then((shell) async {
          shell.friend(bob, chat: chat);
          await shell.openChat(chat);
          built = shell;
        }),
      );
      clock.elapse(const Duration(seconds: 1));
      final shell = built!;
      body(clock, shell);
      shell.dispose();
    });

    /// Lets the event loop settle without moving the clock noticeably.
    void turns(FakeAsync clock) =>
        clock.elapse(const Duration(milliseconds: 10));

    void timeouts(MessagingShell shell) =>
        shell.encryption.encryptError = TimeoutException('seal timed out');

    /// Sends [text] with the encryption timing out: one failed row, the
    /// retry armed.
    void sendTimedOut(FakeAsync clock, MessagingShell shell, String text) {
      timeouts(shell);
      shell.messaging.sendMessage(text);
      turns(clock);
    }

    MessageModel rowOf(MessagingShell shell, String text) =>
        shell.messaging.messages.singleWhere((m) => m.content == text);

    test('a send that timed out is sent again by itself after 4 seconds, '
        'once', () {
      inFakeTime((clock, shell) {
        sendTimedOut(clock, shell, 'slow');
        expect(
          rowOf(shell, 'slow').deliveryStatus,
          MessageDeliveryStatus.failed,
        );
        expect(shell.encryption.encryptCalls, hasLength(1));
        shell.encryption.encryptError = null;

        clock.elapse(const Duration(milliseconds: 3900));
        expect(shell.encryption.encryptCalls, hasLength(1), reason: 'not yet');

        clock.elapse(const Duration(milliseconds: 200));
        expect(shell.encryption.encryptCalls, hasLength(2));
        expect(shell.sentTo(bob), ['slow']);
        expect(rowOf(shell, 'slow').deliveryStatus, MessageDeliveryStatus.sent);

        clock.elapse(const Duration(seconds: 30));
        expect(shell.encryption.encryptCalls, hasLength(2), reason: 'once');
        expect(shell.sentTo(bob), ['slow']);
      });
    });

    test('a retry that times out again is armed again: every 4 seconds '
        'until one goes through', () {
      inFakeTime((clock, shell) {
        sendTimedOut(clock, shell, 'slow');

        clock.elapse(const Duration(milliseconds: 4100));
        expect(shell.encryption.encryptCalls, hasLength(2));
        clock.elapse(const Duration(milliseconds: 4000));
        expect(shell.encryption.encryptCalls, hasLength(3));
        expect(
          rowOf(shell, 'slow').deliveryStatus,
          MessageDeliveryStatus.failed,
        );

        shell.encryption.encryptError = null;
        clock.elapse(const Duration(milliseconds: 4000));
        expect(shell.sentTo(bob), ['slow']);
        clock.elapse(const Duration(seconds: 30));
        expect(shell.encryption.encryptCalls, hasLength(4));
      });
    });

    test('a failure that is not a timeout is not retried by itself', () {
      inFakeTime((clock, shell) {
        shell.encryption.encryptError = StateError('no key');
        shell.messaging.sendMessage('broken');
        turns(clock);
        expect(
          rowOf(shell, 'broken').deliveryStatus,
          MessageDeliveryStatus.failed,
        );
        shell.encryption.encryptError = null;

        clock.elapse(const Duration(seconds: 30));

        expect(shell.encryption.encryptCalls, hasLength(1));
        expect(shell.sentTo(bob), isEmpty);
      });
    });

    test('a second timeout takes the one slot: only the newest message is '
        'retried, and at its own time', () {
      inFakeTime((clock, shell) {
        sendTimedOut(clock, shell, 'first');
        clock.elapse(const Duration(seconds: 2));
        sendTimedOut(clock, shell, 'second');
        expect(shell.encryption.encryptCalls, hasLength(2));
        shell.encryption.encryptError = null;

        // The first message's own 4 seconds are over at 2 s from here.
        clock.elapse(const Duration(milliseconds: 2500));
        expect(shell.encryption.encryptCalls, hasLength(2), reason: 'replaced');

        clock.elapse(const Duration(milliseconds: 1700));
        expect(shell.sentTo(bob), ['second']);
        clock.elapse(const Duration(seconds: 30));
        expect(shell.sentTo(bob), ['second']);
        expect(
          rowOf(shell, 'first').deliveryStatus,
          MessageDeliveryStatus.failed,
        );
      });
    });

    test('a Retry tap on the row takes the slot with it: nothing more happens '
        'at the 4 seconds', () {
      inFakeTime((clock, shell) {
        sendTimedOut(clock, shell, 'slow');
        shell.encryption.encryptError = null;
        final tempId = rowOf(shell, 'slow').tempId!;

        unawaited(shell.messaging.retryFailedMessage(tempId));
        turns(clock);
        expect(shell.sentTo(bob), ['slow']);
        var notified = 0;
        shell.messaging.addListener(() => notified++);

        clock.elapse(const Duration(seconds: 30));

        expect(notified, 0, reason: 'the timer was cancelled');
        expect(shell.encryption.encryptCalls, hasLength(2));
      });
    });

    test('the row gone from the open chat by then: nothing is sent', () {
      inFakeTime((clock, shell) {
        sendTimedOut(clock, shell, 'slow');
        shell.encryption.encryptError = null;
        shell.leaveChat();

        clock.elapse(const Duration(seconds: 30));

        expect(shell.encryption.encryptCalls, hasLength(1));
        expect(shell.sentTo(bob), isEmpty);
      });
    });

    /// Each of these ends the slot: after it, the 4 seconds pass in silence.
    final resets = <String, void Function(MessagingShell shell)>{
      'sign-out (clearAll)': (shell) => shell.messaging.clearAll(),
      'a fresh connect': (shell) => shell.messaging.onConnect(false),
      'a same-account reconnect': (shell) => shell.messaging.onConnect(true),
      'a disconnect': (shell) => shell.messaging.onDisconnect(),
    };
    for (final MapEntry(:key, :value) in resets.entries) {
      test('$key cancels it: no notification and no send at the 4 seconds', () {
        inFakeTime((clock, shell) {
          sendTimedOut(clock, shell, 'slow');
          shell.encryption.encryptError = null;

          value(shell);
          turns(clock);
          var notified = 0;
          shell.messaging.addListener(() => notified++);
          clock.elapse(const Duration(seconds: 30));

          expect(notified, 0);
          expect(shell.encryption.encryptCalls, hasLength(1));
          expect(shell.sentTo(bob), isEmpty);
        });
      });
    }
  });

  group('a read from a sender whose verified device list is not held', () {
    late MessagingShell shell;

    setUp(() async {
      shell = await MessagingShell.start()
        ..friend(bob, chat: chat);
      await shell.forgetList(bob);
      await shell.openChat(chat);
    });

    tearDown(() => shell.dispose());

    List<String> shown() => [
      for (final m in shell.messaging.messages) m.content,
    ];

    test(
      'one lookup finds the device live: the frame is read and shown',
      () async {
        shell.encryption.served[bob] = enrolledList([1, 2]);

        final entry = shell.inbound('from the phone', from: bob, device: 2);

        expect(await shell.offer(entry), isTrue);
        expect(shell.encryption.forcedFetches, [bob], reason: 'asked once');
        expect(shown(), ['from the phone']);
      },
    );

    /// [entry] as delivered a moment ago: inside the 30 days the box could
    /// still redeliver it (the helper's own delivery time is long past).
    BoxInboxEntry justNow(BoxInboxEntry entry) =>
        shell.deliveredAt(entry, DateTime.now().toUtc());

    test(
      'one lookup finds the device not on the list: the frame is withheld '
      'unread and offered again, while the box could still redeliver it',
      () async {
        shell.encryption.served[bob] = enrolledList([1]);

        final entry = justNow(
          shell.inbound('from a stranger', from: bob, device: 2),
        );

        expect(await shell.offer(entry), isFalse);
        expect(shell.encryption.forcedFetches, [bob]);
        expect(shell.encryption.decryptStarted, isEmpty);
        expect(shown(), isEmpty);
      },
    );

    test(
      '...and finished unread once it is older than the box redelivers',
      () async {
        shell.encryption.served[bob] = enrolledList([1]);
        final entry = shell.deliveredAt(
          shell.inbound('from a stranger', from: bob, device: 2),
          DateTime.now().toUtc().subtract(const Duration(days: 40)),
        );

        expect(await shell.offer(entry), isTrue);
        expect(shell.encryption.decryptStarted, isEmpty);
        expect(shown(), isEmpty);
      },
    );

    test('a device the list names revoked: finished at once, unread', () async {
      shell.encryption.served[bob] = enrolledList([1], revoked: [2]);

      final entry = shell.inbound('from a revoked one', from: bob, device: 2);

      expect(await shell.offer(entry), isTrue);
      expect(shell.encryption.decryptStarted, isEmpty);
      expect(shown(), isEmpty);
    });

    test('the lookup fails: device 1 is read all the same', () async {
      shell.encryption.unverifiable.add(bob);

      final entry = shell.inbound('from the primary', from: bob);

      expect(await shell.offer(entry), isTrue);
      expect(shell.encryption.forcedFetches, [bob]);
      expect(shown(), ['from the primary']);
    });

    test('the lookup fails: a device above 1 is withheld unread', () async {
      shell.encryption.unverifiable.add(bob);

      final entry = justNow(
        shell.inbound('from the phone', from: bob, device: 2),
      );

      expect(await shell.offer(entry), isFalse);
      expect(shell.encryption.forcedFetches, [bob]);
      expect(shell.encryption.decryptStarted, isEmpty);
      expect(shown(), isEmpty);
    });
  });
}

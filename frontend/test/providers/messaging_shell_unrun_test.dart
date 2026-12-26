import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/box_send_harness.dart' show enrolledList;
import '../support/messaging_shell.dart';

/// Shell safety tests, step 2.0-5 of the messaging refactor: a stretch of the
/// provider that no other test runs — the one device-list lookup a box read
/// makes for a sender whose verified list is not held — seen only through the
/// provider's fixed entry points and the fakes below it
/// (`test/support/messaging_shell.dart`).
///
/// These must stay byte-identical while `MessagingProvider` is taken apart.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bob = 2;
  const chat = 10;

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

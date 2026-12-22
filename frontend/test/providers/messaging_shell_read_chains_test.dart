import 'dart:async';

import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/messaging_shell.dart';

/// Shell safety tests before step 2.4 of the messaging refactor: how the read
/// chains of two accounts nest. A read of our own devices may wait for a read
/// of a friend (a relay, a kept request), never the other way round: with both
/// directions two reads could wait for each other for ever.
///
/// A read that never ends shows here as one missing from the ended ones after a
/// bounded number of turns, never as a test that hangs.
///
/// Same rule as the 2.0 shell tests: this file stays byte-identical while
/// `MessagingProvider` is taken apart.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bob = 2;
  const carol = 5;
  const chat = 10;

  late MessagingShell shell;

  /// The local ids of the deliveries read to the end, in that order.
  late List<int> ended;

  setUp(() async {
    ended = [];
    shell = await MessagingShell.start(user: 7)
      ..friend(bob, chat: chat)
      ..linkSibling();
    await shell.openChat(chat);
  });

  tearDown(() => shell.dispose());

  /// Offers [entry] and lets its read go as far as it can now.
  Future<void> offer(BoxInboxEntry entry) async {
    unawaited(
      shell.offer(entry).then((finished) {
        if (finished) ended.add(entry.localId);
      }),
    );
    await shell.settle();
  }

  /// Holds the decrypt of [entry]: its read stays running until completed.
  Completer<void> hold(BoxInboxEntry entry) =>
      shell.encryption.decryptHold[entry.localId] = Completer<void>();

  List<String> shown() => [for (final m in shell.messaging.messages) m.content];

  test("a friend's message relayed by our sibling waits for the read of that "
      'friend still running, and lands after it', () async {
    final direct = shell.inbound('direct', from: bob);
    final relayed = shell.relayed('relayed', of: bob);
    final running = hold(direct);

    await offer(direct);
    await offer(relayed);
    expect(shell.encryption.decryptDone, [relayed.localId]);
    expect(shell.encryption.saved, isEmpty);

    running.complete();
    await shell.settle(120);
    expect(ended, [direct.localId, relayed.localId]);
    expect(shown(), ['direct', 'relayed']);
  });

  test('a request kept here, accepted on our sibling, is opened only after '
      'the read of that account still running', () async {
    final kept = shell.keptRequest(carol);
    final earlier = shell.inbound('earlier', from: carol);
    final accepted = shell.siblingAccepted(carol);
    final running = hold(earlier);

    await offer(earlier);
    await offer(accepted);
    expect(shell.encryption.decryptStarted, [
      earlier.localId,
      accepted.localId,
    ]);

    running.complete();
    await shell.settle(120);
    expect(shell.encryption.decryptStarted.last, kept);
    expect(ended, [earlier.localId, accepted.localId]);
  });

  test('a second delivery of our own devices waits for the relay in front of '
      'it, which waits for the friend', () async {
    final direct = shell.inbound('direct', from: bob);
    final relayed = shell.relayed('relayed', of: bob);
    final copy = shell.siblingSent('from our sibling', to: bob);
    final running = hold(direct);

    await offer(direct);
    await offer(relayed);
    await offer(copy);
    expect(shell.encryption.decryptStarted, [direct.localId, relayed.localId]);

    running.complete();
    await shell.settle(120);
    expect(ended, [direct.localId, relayed.localId, copy.localId]);
  });

  test("a friend's read does not wait for a read of our own devices still "
      'running', () async {
    final copy = shell.siblingSent('from our sibling', to: bob);
    final direct = shell.inbound('direct', from: bob);
    final running = hold(copy);

    await offer(copy);
    await offer(direct);
    expect(ended, [direct.localId]);
    expect(shown(), ['direct']);

    running.complete();
    await shell.settle(120);
    expect(ended, [direct.localId, copy.localId]);
  });

  test("a friend's next message still waits for the read running since "
      'before a same-account reconnect', () async {
    final first = shell.inbound('first', from: bob);
    final next = shell.inbound('next', from: bob);
    final running = hold(first);
    await offer(first);

    shell.reconnect();
    await offer(next);
    expect(shell.encryption.decryptStarted, [first.localId]);

    running.complete();
    await shell.settle(120);
    expect(ended, [first.localId, next.localId]);
    expect(shown(), ['first', 'next']);
  });
}

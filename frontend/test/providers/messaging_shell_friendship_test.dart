import 'dart:convert';

import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/messaging_shell.dart';

/// What leaves this device when a friendship ends, when its timer changes and
/// when somebody becomes a friend: which queue, what is in it, and that it
/// wakes nobody. This account has two more devices (3 and 4), Bob has two.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bob = 2;
  const carol = 5;
  const quiet = BoxSendMode.quiet;

  late MessagingShell shell;

  setUp(() async {
    shell = await MessagingShell.start()
      ..alsoOn([3, 4])
      ..overBox(bob, chat: 10, devices: [1, 2]);
    await shell.settle();
  });

  tearDown(() => shell.dispose());

  final goodbye = jsonEncode(E2eEnvelope.buildGoodbye());

  for (final block in [false, true]) {
    test('${block ? 'blocking' : 'removing'} a friend tells our other devices '
        'first, whom and how, then every device of the friend, and wakes '
        'nobody', () async {
      await shell.endFriendship(bob, block: block);

      final copy = jsonEncode(
        E2eEnvelope.buildGoodbye(
          sentTo: bob,
          block: block,
          name: shell.links.contactOf(bob)!.name,
        ),
      );
      expect(shell.framesSent, [
        ('sid-3', copy, quiet),
        ('sid-4', copy, quiet),
        ('sid-2-1', goodbye, quiet),
        ('sid-2-2', goodbye, quiet),
      ]);
      expect(shell.links.ended, [(bob, block)]);
    });
  }

  test('blocking one who was removed before it tells our other devices whom, '
      'and the one who is no friend any more nothing (#468)', () async {
    const name = (username: 'zoe', tag: '0099');
    expect(shell.links.contactOf(99), isNull);

    await shell.endFriendship(99, block: true, name: name);

    final copy = jsonEncode(
      E2eEnvelope.buildGoodbye(sentTo: 99, block: true, name: name),
    );
    expect(shell.framesSent, [('sid-3', copy, quiet), ('sid-4', copy, quiet)]);
    expect(shell.links.ended, [(99, true)]);
  });

  test('a friend whose queue is full is removed all the same', () async {
    shell.box.full.addAll([1, 2]);

    await shell.endFriendship(bob, block: false);

    expect(shell.framesSent.map((f) => f.$1), contains('sid-2-2'));
    expect(shell.links.ended, [(bob, false)]);
  });

  test('while our own devices cannot be looked up, a removal is refused: '
      'nothing is said and the friendship stands', () async {
    shell.encryption
      ..lists.remove(1)
      ..unverifiable.add(1);

    await expectLater(
      shell.endFriendship(bob, block: false),
      throwsStateError,
    );

    expect(shell.framesSent, isEmpty);
    expect(shell.links.ended, isEmpty);
  });

  test('deleting the account says goodbye to every device of every friend, '
      'and wakes nobody', () async {
    shell.overBox(carol, chat: 11, devices: [1, 6]);
    await shell.settle();

    await (await shell.sealAccountGoodbyes())();

    expect(
      shell.framesSent,
      unorderedEquals([
        for (final queue in ['sid-2-1', 'sid-2-2', 'sid-5-1', 'sid-5-6'])
          (queue, goodbye, quiet),
      ]),
    );
  });

  test('an account deleted right after the app was opened says goodbye all '
      'the same', () async {
    shell.box.journalJudged = false;

    await (await shell.sealAccountGoodbyes())();

    expect(shell.framesSent.map((f) => f.$1), ['sid-2-1', 'sid-2-2']);
  });

  test("a chat's timer goes to every device of the friend and, with the "
      "friend's name on it, to our other devices, and wakes nobody", () async {
    final at = DateTime.utc(2026, 12, 24, 8);

    await shell.setChatTimer(bob, 3600, at);

    final set = jsonEncode(E2eEnvelope.buildTimer(ttl: 3600, sentAt: at));
    final copy = jsonEncode(
      E2eEnvelope.buildTimer(ttl: 3600, sentAt: at, sentTo: bob),
    );
    expect(shell.framesSent, [
      ('sid-2-1', set, quiet),
      ('sid-2-2', set, quiet),
      ('sid-3', copy, quiet),
      ('sid-4', copy, quiet),
    ]);
  });

  test("a chat's timer that one device of the friend may not have now, and "
      'one of ours does not take, still goes to all the others', () async {
    shell.box
      ..staleAddresses.add('sid-2-1')
      ..full.add(3);

    await shell.setChatTimer(bob, 3600, DateTime.utc(2026, 12, 24, 8));

    expect(shell.framesSent.map((f) => f.$1), ['sid-2-2', 'sid-3', 'sid-4']);
  });

  test('when somebody we asked accepts, our other devices are handed all they '
      'need of them: the signed device list, and the key and the request queue '
      'of each device', () async {
    shell.overBox(
      carol,
      chat: 11,
      devices: [1, 6],
      state: ContactState.pendingOut,
    );
    await shell.settle();

    await shell.offer(shell.inboundHandoff(from: carol));

    final words = [
      for (final (queue, envelope, mode) in shell.framesSent)
        if (E2eEnvelope.relayedPeer(envelope) case final peer?)
          (queue: queue, peer: peer, mode: mode),
    ];
    expect(
      [for (final w in words) (w.queue, w.mode)],
      [
        ('sid-3', quiet),
        ('sid-4', quiet),
      ],
    );
    expect(words.first.peer, {
      'id': carol,
      'username': 'user5',
      'tag': '0002',
      'authorization': {'listVersion': 7, 'signedBy': carol},
      'devices': [
        for (final device in [1, 6])
          {
            'deviceId': device,
            'bundle': {'identityPublicKey': 'key-5', 'registrationId': device},
            'requestSid': MessagingShell.requestQueueOf(device),
            'sealPub': MessagingShell.requestQueueOf(device),
          },
      ],
    });
  });
}

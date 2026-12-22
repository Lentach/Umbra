import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:fireplace/services/device_list/device_list_cache.dart';
import 'package:fireplace/services/encryption/prekey_identity.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/messaging_shell.dart';

/// Shell safety tests before step 2.4 of the messaging refactor: what the
/// receive side forgets when a session ends, one test per line of the
/// provider's hand-written reset lists that no fault covered.
///
/// A sign-out is followed by a same-account RECONNECT here, as after
/// `ConnectionProvider._startFreshDeviceLife`: a fresh connect clears the same
/// state again and would hide a line missing from `clearAll`.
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

  /// Each way a session ends, and what starts the next one.
  final newSessions = <String, void Function()>{
    'a sign-out': () {
      shell.messaging.clearAll();
      shell.reconnect();
    },
    'a fresh connect': () => shell.messaging.onConnect(false),
  };

  /// A delivery from Bob whose decrypt fails with [error].
  Future<void> unreadable(String error) async {
    await shell.offer(shell.inboundOf(Exception(error), from: bob));
    await shell.settle();
  }

  int rekeysAsked() =>
      shell.emitted.where((event) => event == 'requestSessionRebuild').length;

  var oldViews = 0;

  /// Bob's message written while his device still held our device list 2 (ours
  /// is 3).
  Future<void> underOldList() async {
    await shell.offer(
      shell.inboundOf(
        E2eEnvelope.build(
          'hello',
          msgId: 'wire-old-000${oldViews++}',
          senderListInfo: const {'peerVersion': 2},
        ),
        from: bob,
      ),
    );
    await shell.settle();
  }

  /// Bob's new install hands us its queue under a key we do not know yet: the
  /// frame is held, unread. Its local id.
  Future<int> heldHandoff() async {
    shell.encryption
      ..lists[bob] = const VerifiedDeviceList.notEnrolled()
      ..frameIdentity = FriendFrameIdentity.foreign
      ..frameFromNewIdentity = true;
    final frame = shell.inboundHandoff(from: bob);
    expect(await shell.offer(frame), isFalse, reason: 'held');
    shell.encryption
      ..frameIdentity = FriendFrameIdentity.matches
      ..frameFromNewIdentity = false;
    return frame.localId;
  }

  newSessions.forEach((name, start) {
    group('after $name', () {
      test('a friend whose messages do not open is asked to re-key again, '
          'once', () async {
        await unreadable('NoSessionException');
        await unreadable('NoSessionException');
        expect(rekeysAsked(), 1);

        start();
        await unreadable('NoSessionException');
        await unreadable('NoSessionException');

        expect(rekeysAsked(), 2);
      });

      test('a friend still writing to the identity this device lost is told '
          'again, once', () async {
        shell.encryption.identityWasReset = true;
        await unreadable('no key for it');
        await unreadable('no key for it');
        expect(rekeysAsked(), 1);

        start();
        await unreadable('no key for it');
        await unreadable('no key for it');

        expect(rekeysAsked(), 2);
      });

      test('a friend that still holds an old device list of ours is sent the '
          'current one again, once', () async {
        await underOldList();
        await underOldList();
        expect(shell.links.listsSent, [(bob, 1)]);

        start();
        await underOldList();
        await underOldList();

        expect(shell.links.listsSent, [(bob, 1), (bob, 1)]);
      });

      test('a ping under a local id the last session used plays', () async {
        // Never proven stored, so the next session reads the id afresh, as
        // it does the first ids of another account.
        shell.encryption.recordsUnproven = true;
        final ping = shell.inboundOf(
          E2eEnvelope.build('', messageType: 'PING', msgId: 'wire-ping-0001'),
          from: bob,
        );
        await shell.offer(ping);
        expect(shell.pingShown, isTrue);
        shell.pingPlayed();
        expect(shell.pingShown, isFalse);

        start();
        await shell.offer(ping);

        expect(shell.pingShown, isTrue);
      });

      test(
        'a queue handed over unasked is refused, although the last session '
        'held a new install of that friend under the same local id',
        () async {
          final id = await heldHandoff();

          start();
          await shell.offer(shell.inboundHandoff(from: bob, localId: id));
          await shell.settle();

          expect(shell.links.handoffsTaken, isEmpty);
        },
      );

      test('the chat shown again has its seen mark written again', () async {
        await shell.offer(shell.inbound('hello', from: bob));
        await shell.openChat(chat);
        expect(shell.encryption.seenMarks, [(chat, shell.receivedAt)]);

        start();
        await shell.openChat(chat);

        expect(shell.encryption.seenMarks, hasLength(2));
      });
    });
  });

  group('a same-account reconnect', () {
    test('asks no friend to re-key a second time', () async {
      await unreadable('NoSessionException');
      expect(rekeysAsked(), 1);

      shell.reconnect();
      await unreadable('NoSessionException');

      expect(rekeysAsked(), 1);
    });

    test('tells no friend of the lost identity a second time', () async {
      shell.encryption.identityWasReset = true;
      await unreadable('no key for it');
      expect(rekeysAsked(), 1);

      shell.reconnect();
      await unreadable('no key for it');

      expect(rekeysAsked(), 1);
    });

    test('sends no friend our device list a second time', () async {
      await underOldList();
      expect(shell.links.listsSent, [(bob, 1)]);

      shell.reconnect();
      await underOldList();

      expect(shell.links.listsSent, [(bob, 1)]);
    });

    test("still takes the queue of a friend's new install held before it, "
        'once its key is accepted', () async {
      final id = await heldHandoff();

      shell.reconnect();
      await shell.offer(shell.inboundHandoff(from: bob, localId: id));
      await shell.settle();

      expect(shell.links.handoffsTaken, [(bob, 1)]);
    });

    test('leaves a ping still playing', () async {
      await shell.offer(
        shell.inboundOf(
          E2eEnvelope.build('', messageType: 'PING', msgId: 'wire-ping-0003'),
          from: bob,
        ),
      );
      expect(shell.pingShown, isTrue);

      shell.reconnect();

      expect(shell.pingShown, isTrue);
    });
  });

  test('a sign-out ends a ping still playing', () async {
    await shell.offer(
      shell.inboundOf(
        E2eEnvelope.build('', messageType: 'PING', msgId: 'wire-ping-0002'),
        from: bob,
      ),
    );
    expect(shell.pingShown, isTrue);

    shell.messaging.clearAll();

    expect(shell.pingShown, isFalse);
  });

  group(
    'a device-list lookup that failed is not made again by itself after',
    () {
      <String, void Function(MessagingShell)>{
        'a sign-out': (shell) => shell.messaging.clearAll(),
        'a fresh connect': (shell) => shell.messaging.onConnect(false),
        'a dispose': (shell) => shell.dispose(),
      }.forEach((name, end) {
        test(name, () {
          fakeAsync((clock) {
            MessagingShell? built;
            unawaited(
              MessagingShell.start(user: 7).then((shell) {
                shell.encryption.unverifiable.add(bob);
                built = shell..friend(bob, chat: chat);
              }),
            );
            clock.elapse(const Duration(seconds: 1));
            final shell = built!;
            final fetches = shell.encryption.fetches;
            expect(fetches, contains(bob));
            fetches.clear();

            end(shell);
            clock.elapse(const Duration(seconds: 6));

            expect(fetches, isEmpty);
            if (name != 'a dispose') shell.dispose();
          });
        });
      });
    },
  );
}

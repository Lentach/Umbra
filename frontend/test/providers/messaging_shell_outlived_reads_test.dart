import 'dart:async';
import 'dart:convert';

import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/encryption/prekey_identity.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/box_send_fakes.dart';
import '../support/messaging_shell.dart';

/// Program §10 row 27: a box read still running when its account signs out and
/// another one signs in on this device says, shows, forwards and removes
/// nothing under that account, and its own account reads the frame again.
///
/// Local ids restart at the same base for every account, so the read's id also
/// names a message of the account signed in now. Both accounts know Bob, and
/// both asked Carol: the worst case, where every act would find its target.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const first = 7;
  const second = 8;
  const bob = 2;
  const carol = 5;
  const chat = 10;
  const secondsWords = 'words of the second account';
  final siblingQueue = boxAddress(MessagingShell.siblingDevice);

  late MessagingShell shell;

  /// [user] signs in on this device: friend Bob, a request to Carol on its
  /// way, and a second live device it has a session with.
  Future<void> signIn(int user) async {
    await shell.signIn(user);
    shell
      ..friend(bob, chat: chat)
      ..askedOverBox(carol)
      ..linkSibling();
    shell.encryption.sessions.add((user, MessagingShell.siblingDevice));
    shell.box.siblings[MessagingShell.siblingDevice] = siblingQueue;
    await shell.openChat(chat);
  }

  setUp(() async {
    shell = await MessagingShell.start(user: first);
    await signIn(first);
  });

  tearDown(() => shell.dispose());

  /// The first account signs out while the read of [entry] runs and the second
  /// signs in, holding an unstored message under the same local id.
  Future<void> switchAccounts(BoxInboxEntry entry) async {
    shell.signOut();
    await signIn(second);
    await shell.encryption.leaveReplay(second, entry.localId, secondsWords);
    shell.emitted.clear();
    shell.links.acts.clear();
    shell.box.delivered.clear();
    shell.encryption.encryptCalls.clear();
  }

  /// Nothing came of the read of [entry] under the second account.
  Future<void> expectNothingDone(BoxInboxEntry entry) async {
    await shell.settle();
    expect(shell.emitted, isEmpty, reason: 'told the server');
    expect(shell.links.acts, isEmpty, reason: 'told the box session');
    expect(shell.encryption.encryptCalls, isEmpty, reason: 'sealed a frame');
    expect(shell.box.delivered, isEmpty, reason: 'sent a frame');
    expect(shell.messaging.messages, isEmpty, reason: 'shown');
    expect(
      await shell.encryption.store.getDecryptedContent(entry.localId),
      isNull,
      reason: 'stored',
    );
    expect(shell.conversations.getUnreadCount(chat), 0);
    expect(shell.links.contactOf(carol)?.state, ContactState.pendingOut);
    expect(await shell.encryption.store.boxOwedDelivered(second), isEmpty);
    expect(
      await shell.encryption.replayLeft(second, entry.localId),
      secondsWords,
    );
  }

  List<String> shown() => [for (final m in shell.messaging.messages) m.content];

  /// One delivery per place the reader decrypts at, and what it leaves once
  /// its own account has read it.
  final reads =
      <String, ({BoxInboxEntry Function() entry, void Function() read})>{
        "a friend's message": (
          entry: () => shell.inboundOf(
            MessagingShell.toThisDeviceOnly(
              E2eEnvelope.build('hello', msgId: 'wire-bob-0001'),
            ),
            from: bob,
          ),
          read: () => expect(shown(), ['hello']),
        ),
        "our other device's copy": (
          entry: () => shell.siblingSent('sent there', to: bob),
          read: () => expect(shown(), ['sent there']),
        ),
        "a friend's queue on the request queue": (
          entry: () => shell.requestHandoff(from: bob),
          read: () => expect(shell.links.handoffsTaken, [(bob, 1)]),
        ),
        'a request that crossed ours': (
          entry: () => shell.crossingRequest(from: carol),
          read: () => expect(
            shell.links.contactOf(carol)?.state,
            ContactState.friend,
          ),
        ),
      };

  /// How a decrypt held over the switch ends: null, it opens the frame.
  const endings = <String, String?>{
    'opens': null,
    'finds no session': 'NoSessionException',
    'finds another session': 'Bad Mac!',
  };

  reads.forEach((name, delivery) {
    group('$name,', () {
      endings.forEach((ending, error) {
        test('its decrypt held over the switch $ending: nothing comes of it, '
            'and its own account reads it at its next start', () async {
          final entry = delivery.entry();
          final opens = shell.encryption.plaintexts[entry.localId]!;
          if (error != null) {
            shell.encryption.plaintexts[entry.localId] = Exception(error);
          }
          final decrypt = shell.encryption.decryptHold[entry.localId] =
              Completer<void>();
          final finished = shell.offer(entry);
          await shell.settle();
          expect(shell.encryption.decryptStarted, [entry.localId]);

          await switchAccounts(entry);
          decrypt.complete();

          expect(await finished, isFalse, reason: 'offered again, not done');
          await expectNothingDone(entry);

          shell.encryption.plaintexts[entry.localId] = opens;
          shell.signOut();
          await signIn(first);
          expect(await shell.offer(entry), isTrue);
          await shell.settle();
          delivery.read();
        });
      });

      test('judged before its decrypt by what the other account knows: not '
          'finished, and never decrypted there', () async {
        final entry = delivery.entry();
        final judged = shell.encryption.judgeHold = Completer<void>();
        shell.encryption.recordHold = judged;
        final finished = shell.offer(entry);
        await shell.settle();
        expect(shell.encryption.decryptStarted, isEmpty);

        shell.encryption.recordHold = null;
        await switchAccounts(entry);
        // The second account would refuse the frame for good: Bob's device is
        // revoked in its list, the key is not the one it knows.
        shell.encryption
          ..lists[bob] = enrolledList([2], revoked: [1])
          ..frameIsOurs = false
          ..frameIdentity = FriendFrameIdentity.foreign;
        judged.complete();

        expect(await finished, isFalse, reason: 'offered again, not done');
        expect(shell.encryption.decryptStarted, isEmpty);
        await expectNothingDone(entry);
      });
    });
  });

  test("a friend's message waiting for its turn at the switch is not decrypted "
      "with the other account's keys", () async {
    final running = shell.inbound('running', from: bob);
    final waiting = shell.inbound('waiting', from: bob);
    final decrypt = shell.encryption.decryptHold[running.localId] =
        Completer<void>();
    final finished = [shell.offer(running), shell.offer(waiting)];
    await shell.settle();

    await switchAccounts(waiting);
    decrypt.complete();

    expect(await Future.wait(finished), [false, false]);
    expect(shell.encryption.decryptStarted, [running.localId]);
    await expectNothingDone(waiting);
  });

  test("a friend's message whose record was being stored at the switch does "
      'not go on to a device of the other account', () async {
    final entry = reads["a friend's message"]!.entry();
    final decrypt = shell.encryption.decryptHold[entry.localId] =
        Completer<void>();
    final finished = shell.offer(entry);
    await shell.settle();
    final stored = shell.encryption.recordHold = Completer<void>();
    decrypt.complete();
    await shell.settle();
    expect(shell.encryption.saved, [entry.localId]);

    shell.encryption.recordHold = null;
    await switchAccounts(entry);
    stored.complete();

    expect(await finished, isFalse);
    await expectNothingDone(entry);
  });

  test("a friend's message without a wire id, whose quote was being looked up "
      'at the switch, is not stored under the other account', () async {
    final entry = shell.inboundOf(
      E2eEnvelope.build(
        'from an older app',
        replyQuote: (
          senderId: first,
          wireId: 'wire-ours-0001',
          type: 'TEXT',
          snippet: 'ours',
        ),
      ),
      from: bob,
    );
    final lookup = shell.encryption.wireHold = Completer<void>();
    final finished = shell.offer(entry);
    await shell.settle();
    expect(shell.encryption.decryptDone, [entry.localId]);

    shell.encryption.wireHold = null;
    await switchAccounts(entry);
    lookup.complete();

    expect(await finished, isFalse);
    await expectNothingDone(entry);
  });

  test(
    "a friend's reaction whose message was being looked up at the switch "
    'does not go on to a device of the other account, and is not finished',
    () async {
      final entry = shell.inboundOf(
        MessagingShell.toThisDeviceOnly(
          E2eEnvelope.buildAction(
            E2eEnvelope.typeReact,
            targetSender: first,
            targetWire: 'wire-ours-0001',
            sentAt: shell.receivedAt,
            emoji: '👍',
            on: true,
          ),
        ),
        from: bob,
      );
      final lookup = shell.encryption.wireHold = Completer<void>();
      final finished = shell.offer(entry);
      await shell.settle();
      expect(shell.encryption.decryptDone, [entry.localId]);

      shell.encryption.wireHold = null;
      await switchAccounts(entry);
      lookup.complete();

      expect(await finished, isFalse);
      await expectNothingDone(entry);
    },
  );

  test("a second copy of a friend's message found at the switch is not "
      "confirmed to him in the other account's name", () async {
    expect(
      await shell.offer(
        shell.inbound('hello', from: bob, wireId: 'wire-bob-0001'),
      ),
      isTrue,
    );
    final copy = shell.inbound('hello', from: bob, wireId: 'wire-bob-0001');
    final lookup = shell.encryption.wireHold = Completer<void>();
    final finished = shell.offer(copy);
    await shell.settle();
    expect(shell.encryption.decryptDone.last, copy.localId);

    shell.encryption.wireHold = null;
    await switchAccounts(copy);
    lookup.complete();

    expect(await finished, isFalse);
    await expectNothingDone(copy);
  });

  test(
    'without a switch the same message goes on to our other device',
    () async {
      shell.box.delivered.clear();

      expect(await shell.offer(reads["a friend's message"]!.entry()), isTrue);
      await shell.settle();

      expect(
        [
          for (final (to, frame) in shell.box.delivered)
            (
              to.sid,
              E2eEnvelope.parseRelay(utf8.decode(frame.signal))?.user,
            ),
        ],
        [(siblingQueue.sid, bob)],
      );
    },
  );
}

import 'dart:async';

import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/encryption/prekey_identity.dart';
import 'package:fireplace/services/messaging/calm_holds.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/box_send_fakes.dart';
import '../support/messaging_shell.dart';

/// Program §10 rows 19 to 21: what was begun for one account and still runs when
/// another one signed in on this device. Both accounts know the same people: the
/// worst case, where every act would find its target. A send is not here: it
/// belongs to its account since row 36 (`messaging_shell_account_switch_test`).
///
/// RED on purpose, 16 of 24, until the cure of these rows is decided.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const first = 7;
  const second = 8;
  const bob = 2;
  const carol = 5;
  const dave = 6;
  const chat = 10;
  const secondsWords = 'words of the second account';

  late MessagingShell shell;

  Future<void> signIn(int user) async {
    await shell.signIn(user);
    shell.friend(bob, chat: chat);
    await shell.openChat(chat);
  }

  setUp(() async {
    shell = await MessagingShell.start(user: first);
    await signIn(first);
  });

  tearDown(() => shell.dispose());

  Future<void> switchAccounts() async {
    shell.signOut();
    await signIn(second);
  }

  /// What the account signed in writes to Bob, once everything had time to go.
  Future<List<String>> sentToBob(String text) async {
    shell.messaging.sendMessage(text);
    await shell.settle();
    return shell.sentTo(bob);
  }

  group("a frame of Bob's new install", () {
    setUp(() => shell.encryption.frameIdentity = FriendFrameIdentity.foreign);

    test('whose key was being judged at the switch puts no line in the other '
        'account, and what that account writes goes out', () async {
      shell.encryption.mayWaitCalmly = true;
      final judged = shell.encryption.judgeHold = Completer<void>();
      final finished = shell.offer(shell.inboundHandoff(from: bob));
      await shell.settle();

      await switchAccounts();
      judged.complete();

      expect(await finished, isFalse, reason: 'offered again to its account');
      expect(shell.calmLine(bob), isNull);
      expect(await sentToBob('from the second'), ['from the second']);
    });

    test('that was being looked up as one that may wait puts no line there '
        'either', () async {
      shell.encryption.mayWaitCalmly = true;
      final looked = shell.encryption.eligibleHold = Completer<void>();
      final finished = shell.offer(shell.inboundHandoff(from: bob));
      await shell.settle();

      await switchAccounts();
      looked.complete();

      expect(await finished, isFalse);
      expect(shell.calmLine(bob), isNull);
      expect(await sentToBob('from the second'), ['from the second']);
    });

    for (final (state, hold) in <(String, void Function(Completer<void>))>[
      ('judged', (wait) => shell.encryption.judgeHold = wait),
      ('looked up', (wait) => shell.encryption.eligibleHold = wait),
    ]) {
      test('that may not wait, still being $state at the switch, stores no '
          'warning about Bob for the other account', () async {
        final wait = Completer<void>();
        hold(wait);
        final finished = shell.offer(shell.inboundHandoff(from: bob));
        await shell.settle();

        await switchAccounts();
        wait.complete();

        expect(await finished, isFalse);
        expect(shell.encryption.redBars, isEmpty);
      });
    }

    test('that its account had accepted, still being judged at the switch, '
        "leaves the other account's line for that key, and what waits behind "
        'it', () async {
      final judged = shell.encryption.judgeHold = Completer<void>();
      final finished = shell.offer(shell.inboundHandoff(from: bob));
      await shell.settle();

      await switchAccounts();
      shell.encryption
        ..judgeHold = null
        ..mayWaitCalmly = true;
      await shell.offer(shell.inboundHandoff(from: bob));
      expect(shell.calmLine(bob), CalmHoldState.waiting);
      expect(await sentToBob('waits for the tap'), isEmpty);
      // The first account accepted this key: its frame is under a pinned one.
      shell.encryption.frameIdentity = FriendFrameIdentity.matches;
      judged.complete();

      expect(await finished, isFalse);
      await shell.settle();
      expect(shell.calmLine(bob), CalmHoldState.waiting);
      expect(shell.sentTo(bob), isEmpty);
    });
  });

  group('what waited over the switch leaves the other account alone,', () {
    late int keptOfDave;

    /// [user] signs in with a box session of its own and a second device:
    /// friend Bob, a request to Carol on its way, one of Dave's kept unread.
    Future<void> signInWithEveryone(int user) async {
      await shell.signIn(user);
      // `socketReady` names this device on every connect; until then nothing
      // goes to this account's other devices.
      shell.encryption.setOwnDeviceId(1);
      shell
        ..friend(bob, chat: chat, routed: true)
        ..askedOverBox(carol, served: true)
        ..linkSibling();
      keptOfDave = shell.keptRequest(dave);
      shell.encryption.lists[dave] = enrolledList([1]);
      for (final peer in [bob, carol, dave]) {
        shell.encryption.sessions.add((peer, 1));
      }
      shell.encryption.sessions.add((user, MessagingShell.siblingDevice));
      shell.box.siblings[MessagingShell.siblingDevice] = boxAddress(
        MessagingShell.siblingDevice,
      );
      await shell.openChat(chat);
      await shell.settle();
    }

    setUp(() async {
      shell.ownSessions = true;
      await signInWithEveryone(first);
    });

    /// What an act left in the account signed in now.
    Future<Map<String, Object?>> leftBehind(int kept) async => {
      'told the person of a friend': [...shell.friendshipsTold],
      'asked the server for': [...shell.lookups],
      'told the server': [...shell.emitted],
      'sessions built': [...shell.encryption.sessionsBuilt],
      'frames sealed for': [...shell.encryption.encryptCalls],
      'frames sent': shell.box.delivered.length,
      'contacts': shell.contactStates,
      "Bob's line": shell.calmLine(bob),
      'the only copy of its message': await shell.encryption.replayLeft(
        second,
        kept,
      ),
    };

    /// [begin]'s work waits; the accounts change; [wait] ends. The second
    /// account is as it was.
    Future<void> leavesTheOtherAccountAlone(
      Future<Object?> Function() begin,
      Completer<void> Function() hold,
    ) async {
      final wait = hold();
      final kept = keptOfDave;
      var done = false;
      final running = begin()
          .then<void>((_) {}, onError: (_) {})
          .whenComplete(() => done = true);
      await shell.settle();
      expect(done, isFalse, reason: 'it waits');

      shell
        ..signOut()
        ..photoHold = null;
      await signInWithEveryone(second);
      shell.calmHold(bob);
      await shell.encryption.leaveReplay(second, kept, secondsWords);
      shell
        ..friendshipsTold.clear()
        ..lookups.clear()
        ..emitted.clear()
        ..box.delivered.clear()
        ..encryption.sessionsBuilt.clear()
        ..encryption.encryptCalls.clear();
      final before = await leftBehind(kept);
      wait.complete();
      await running;
      await shell.settle();

      final after = await leftBehind(kept);
      expect(
        {
          for (final MapEntry(:key, :value) in after.entries)
            if (!equals(before[key]).matches(value, {})) key: value,
        },
        isEmpty,
        reason: 'what it did to the account signed in now',
      );
    }

    Completer<void> sealFor(int user, int device) =>
        shell.encryption.encryptHold[(user, device)] = Completer<void>();
    Completer<void> copySealed() =>
        sealFor(first, MessagingShell.siblingDevice);
    Completer<void> photoMade() => shell.photoHold = Completer<void>();
    Completer<void> contactWritten() => shell.holdContactWrites();

    final acts =
        <
          String,
          ({
            Future<Object?> Function() begin,
            Map<String, Completer<void> Function()> waits,
          })
        >{
          "the person's accept": (
            begin: () => shell.accept(dave),
            waits: {
              'the own photo': photoMade,
              'the kept request being opened': () =>
                  shell.encryption.decryptHold[keptOfDave] = Completer<void>(),
              'the friend being written': contactWritten,
              'the copy to our other device being sealed': copySealed,
            },
          ),
          "the person's request": (
            begin: () => shell.ask(9),
            waits: {
              'the own photo': photoMade,
              'the request being written': contactWritten,
              'the copy to our other device being sealed': copySealed,
              'its frame being sealed': () => sealFor(9, 1),
            },
          ),
          "the person's decline": (
            begin: () => shell.decline(dave),
            waits: {
              'the request being dropped': contactWritten,
              'the copy to our other device being sealed': copySealed,
            },
          ),
          "the person's unfriend": (
            begin: () => shell.unfriend(bob),
            waits: {
              'the copy to our other device being sealed': copySealed,
              'the goodbye being sealed': () => sealFor(bob, 1),
            },
          ),
          "the person's chat timer": (
            begin: () => shell.setChatTimer(bob, 3600),
            waits: {
              'its frame being sealed': () => sealFor(bob, 1),
              'the copy to our other device being sealed': copySealed,
            },
          ),
          'the read of the answer to our request': (
            begin: () => shell.offer(shell.requestHandoff(from: carol)),
            waits: {
              'the friend being written': contactWritten,
              'the copy to our other device being sealed': copySealed,
            },
          ),
          'the read of a request that crossed ours': (
            begin: () => shell.offer(shell.crossingRequest(from: carol)),
            waits: {
              'the own photo': photoMade,
              'the friend being written': contactWritten,
              'the copy to our other device being sealed': copySealed,
            },
          ),
        };

    acts.forEach((act, work) {
      work.waits.forEach((wait, hold) {
        test(
          '$act: $wait',
          () => leavesTheOtherAccountAlone(work.begin, hold),
        );
      });
    });
  });
}

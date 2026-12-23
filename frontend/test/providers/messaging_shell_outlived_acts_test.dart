import 'dart:async';
import 'dart:convert';

import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/encryption/prekey_identity.dart';
import 'package:fireplace/services/messaging/calm_holds.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/box_send_fakes.dart';
import '../support/messaging_shell.dart';

/// Program §10 rows 19 to 21: what was begun for one account and still runs when
/// another one signed in on this device. Both accounts know the same people: the
/// worst case, where every act would find its target. A send is not here: it
/// belongs to its account since row 36 (`messaging_shell_account_switch_test`).
///
/// Also what such an act owes when nobody else came: the same account signed in
/// again, nobody did, or this install became a new device of that account.
///
/// RED on purpose, 33 of 128, until these rows are cured.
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

  late int keptOfDave;

  /// The people of account [user], which has a second device: friend Bob, a
  /// request to Carol on its way, and Dave, whose request is kept unread
  /// unless [daveIs] says he is something else by now, or nobody.
  void everyoneOf(
    int user, {
    ContactState? daveIs = ContactState.pendingIn,
  }) {
    // `socketReady` names this device on every connect; until then nothing
    // goes to this account's other devices.
    shell.encryption.setOwnDeviceId(1);
    shell
      ..friend(bob, chat: chat, routed: true)
      ..askedOverBox(carol, served: true)
      ..linkSibling();
    if (daveIs == ContactState.pendingIn) keptOfDave = shell.keptRequest(dave);
    if (daveIs == ContactState.friend) shell.friend(dave, chat: 11);
    shell.encryption.lists[dave] = enrolledList([1]);
    for (final peer in [bob, carol, dave]) {
      shell.encryption.sessions.add((peer, 1));
    }
    shell.encryption.sessions.add((user, MessagingShell.siblingDevice));
    shell.box.siblings[MessagingShell.siblingDevice] = boxAddress(
      MessagingShell.siblingDevice,
    );
  }

  /// [user] signs in with a box session of its own and [everyoneOf] it.
  Future<void> signInWithEveryone(
    int user, {
    ContactState? daveIs = ContactState.pendingIn,
  }) async {
    await shell.signIn(user);
    everyoneOf(user, daveIs: daveIs);
    await shell.openChat(chat);
    await shell.settle();
  }

  /// [begin]'s work, stopped at the wait [hold] sets up, and what it answers
  /// or throws in the end.
  Future<({Completer<void> wait, Future<Object?> answer})> stopped(
    Future<Object?> Function() begin,
    Completer<void> Function() hold,
  ) async {
    final wait = hold();
    var done = false;
    final answer = begin()
        .then<Object?>((value) => value, onError: (Object error) => error)
        .whenComplete(() => done = true);
    await shell.settle();
    expect(done, isFalse, reason: 'it waits');
    return (wait: wait, answer: answer);
  }

  Completer<void> sealFor(int user, int device) =>
      shell.encryption.encryptHold[(user, device)] = Completer<void>();
  Completer<void> copySealed() => sealFor(first, MessagingShell.siblingDevice);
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

  group('what waited over the switch leaves the other account alone,', () {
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

    /// The [work] goes on and ends. The second account is as it was.
    Future<void> endsWithoutATrace(
      ({Completer<void> wait, Future<Object?> answer}) work,
      int kept,
    ) async {
      await shell.encryption.leaveReplay(second, kept, secondsWords);
      shell
        ..friendshipsTold.clear()
        ..lookups.clear()
        ..emitted.clear()
        ..box.delivered.clear()
        ..encryption.sessionsBuilt.clear()
        ..encryption.encryptCalls.clear();
      final before = await leftBehind(kept);
      work.wait.complete();
      await work.answer;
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

    /// [begin]'s work waits; the accounts change; the wait ends.
    /// [removed]: the first account ended because this device was taken off it.
    Future<void> leavesTheOtherAccountAlone(
      Future<Object?> Function() begin,
      Completer<void> Function() hold, {
      bool removed = false,
    }) async {
      final kept = keptOfDave;
      final work = await stopped(begin, hold);
      shell
        ..signOut(removed: removed)
        ..photoHold = null;
      await signInWithEveryone(second);
      shell.calmHold(bob);
      await endsWithoutATrace(work, kept);
    }

    acts.forEach((act, work) {
      work.waits.forEach((wait, hold) {
        test(
          '$act: $wait',
          () => leavesTheOtherAccountAlone(work.begin, hold),
        );
      });
      final photo = work.waits['the own photo'];
      if (photo == null) return;
      test(
        '$act: the own photo, on a device taken off its account',
        () => leavesTheOtherAccountAlone(work.begin, photo, removed: true),
      );
    });

    for (final point in SignInPoint.values) {
      group('and it wakes while that one signs in (${point.name}),', () {
        acts.forEach((act, work) {
          work.waits.forEach((wait, hold) {
            test('$act: $wait', () async {
              final kept = keptOfDave;
              final held = await stopped(work.begin, hold);
              shell
                ..signOut()
                ..photoHold = null;
              await shell.signIn(
                second,
                people: () => everyoneOf(second),
                at: (now) async {
                  if (now == point) await endsWithoutATrace(held, kept);
                },
              );
            });
          });
        });
      });
    }
  });

  group('the same account signs in again, and', () {
    late int kept;

    setUp(() async {
      shell.ownSessions = true;
      await signInWithEveryone(first);
      kept = keptOfDave;
      await shell.encryption.leaveReplay(first, kept, 'the words of Dave');
    });

    /// What this account's other device was told since [signedInAgain], by kind.
    List<String?> toldOurOtherDevice() => [
      for (final (to, frame) in shell.box.delivered)
        if (to.peerDeviceId == MessagingShell.siblingDevice)
          E2eEnvelope.parse(utf8.decode(frame.signal)).type,
    ];

    /// The [work] was stopped; its account signs out and in again, Dave being
    /// what the act made of him; it goes on and ends. What it answers.
    Future<Object?> signedInAgain(
      ({Completer<void> wait, Future<Object?> answer}) work, {
      ContactState? daveIs = ContactState.pendingIn,
    }) async {
      shell
        ..signOut()
        ..photoHold = null;
      await signInWithEveryone(first, daveIs: daveIs);
      shell
        ..friendshipsTold.clear()
        ..box.delivered.clear();
      work.wait.complete();
      final answer = await work.answer;
      await shell.settle();
      return answer;
    }

    test('the accept that waited is finished: our other device and the person '
        'hear of it, and what the request said is gone', () async {
      final work = await stopped(() => shell.accept(dave), contactWritten);
      await signedInAgain(work, daveIs: ContactState.friend);

      expect(toldOurOtherDevice(), [E2eEnvelope.typeFriendAccepted]);
      expect(shell.friendshipsTold, [dave]);
      expect(await shell.encryption.replayLeft(first, kept), isNull);
    });

    test('our other device hears of the decline that waited', () async {
      final work = await stopped(() => shell.decline(dave), contactWritten);
      await signedInAgain(work, daveIs: null);

      expect(toldOurOtherDevice(), [E2eEnvelope.typeFriendDeclined]);
    });

    test('our other device hears of the chat timer that waited', () async {
      final work = await stopped(
        () => shell.setChatTimer(bob, 3600),
        () => sealFor(bob, 1),
      );
      await signedInAgain(work);

      expect(toldOurOtherDevice(), [E2eEnvelope.typeTimer]);
    });

    // Its queue and its frame need the session it began in: it never goes out.
    test('our other device hears nothing of the request that waited', () async {
      final work = await stopped(() => shell.ask(9), contactWritten);
      await signedInAgain(work);

      expect(toldOurOtherDevice(), isEmpty);
    });

    // Without a second device nothing else stops it: no goodbye goes out, and
    // the friendship stays.
    test('the unfriend that waited is not called done', () async {
      shell.encryption
        ..served[first] = enrolledList([1])
        ..lists.remove(first);
      final work = await stopped(
        () => shell.unfriend(bob),
        () => shell.encryption.holdFor[first] = Completer<void>(),
      );
      shell.encryption.holdFor.remove(first);
      final answer = await signedInAgain(work);

      expect(shell.contactStates[bob], ContactState.friend);
      expect(answer, isA<StateError>());
    });
  });

  test("the accept that waited clears what Dave's request said though nobody "
      'is signed in', () async {
    shell.ownSessions = true;
    await signInWithEveryone(first);
    final kept = keptOfDave;
    await shell.encryption.leaveReplay(first, kept, 'the words of Dave');
    final work = await stopped(() => shell.accept(dave), contactWritten);

    shell.signOut();
    work.wait.complete();
    await work.answer;

    expect(await shell.encryption.replayLeft(first, kept), isNull);
  });

  group('this install becomes a new device of its account, with no contact, '
      'and has none after', () {
    setUp(() async {
      shell.ownSessions = true;
      await signInWithEveryone(first);
    });

    acts.forEach((act, work) {
      work.waits.forEach((wait, hold) {
        test('$act: $wait', () async {
          final held = await stopped(work.begin, hold);
          shell
            ..newDeviceLife()
            ..photoHold = null;
          held.wait.complete();
          await held.answer;
          await shell.settle();

          expect(shell.contactStates, isEmpty);
        });
      });
    });
  });
}

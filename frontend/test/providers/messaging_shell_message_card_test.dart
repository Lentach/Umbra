import 'package:fake_async/fake_async.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/messaging_shell.dart';

/// The phone's card "You have a new message" names no chat, and there is
/// never more than one. It used to stay in the shade after the message was
/// read in the app. It goes when nothing is unread any more and the box has
/// brought all it held, and not before.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bob = 2;
  const dave = 3;
  const bobsChat = 10;
  const davesChat = 11;

  group('with real messages', () {
    late MessagingShell shell;

    setUp(() async {
      shell = await MessagingShell.start()
        ..friend(bob, chat: bobsChat)
        ..friend(dave, chat: davesChat)
        ..onPhone();
      await shell.storedPass();
    });

    tearDown(() {
      shell
        ..dispose()
        ..conversations.dispose();
    });

    Future<void> arrives(
      String text, {
      required int from,
      DateTime? at,
    }) async {
      final entry = shell.inbound(
        text,
        from: from,
        sentAt: at,
        deliveredAt: at,
      );
      expect(await shell.offer(entry), isTrue);
      await shell.settle();
    }

    /// The app is started anew: the process of the last run is gone, the card
    /// in the shade is not.
    Future<void> startAgain() async {
      await shell.signIn(1);
      shell
        ..friend(bob, chat: bobsChat)
        ..friend(dave, chat: davesChat);
    }

    test('goes when the message is read in its chat, not when the person only '
        'comes back', () async {
      shell.leaveApp();
      await arrives('hi', from: bob);
      expect(shell.cardStands, isTrue);

      await shell.comeBack();
      expect(shell.cardStands, isTrue, reason: 'one is unread');

      await shell.openChat(bobsChat);
      expect(shell.cardStands, isFalse);
    });

    test('stands while another chat is unread and goes with the last', () async {
      shell.leaveApp();
      await arrives('hi', from: bob);
      await arrives('hello', from: dave);
      await shell.comeBack();

      await shell.openChat(bobsChat);
      expect(shell.cardStands, isTrue);

      shell.leaveChat();
      await shell.openChat(davesChat);
      expect(shell.cardStands, isFalse);
    });

    test('the chat stayed open under the hidden app: goes as the person comes '
        'back', () async {
      await shell.openChat(bobsChat);
      shell.leaveApp();
      await arrives('hi', from: bob);
      expect(shell.cardStands, isTrue, reason: 'nobody has read it');

      await shell.comeBack();
      expect(shell.cardStands, isFalse);
    });

    test('two friends wrote while the line was dead: the first message, read '
        'at once in the chat on screen, does not take the card of the second, '
        'which is still on its way', () async {
      await shell.openChat(bobsChat);
      shell
        ..leaveApp()
        ..cardStands = true
        ..boxCaughtUp = false;
      await shell.comeBack();

      await arrives('hi', from: bob);
      expect(shell.cardStands, isTrue);

      await arrives('hello', from: dave);
      shell.boxCaughtUp = true;
      await arrives('and one more', from: bob);
      expect(shell.cardStands, isTrue, reason: "Dave's is unread");

      shell.leaveChat();
      await shell.openChat(davesChat);
      expect(shell.cardStands, isFalse);
    });

    test('a start alone leaves it while a message is on its way or unread',
        () async {
      await arrives('read long ago', from: bob);
      await shell.openChat(bobsChat);
      shell.leaveChat();

      await startAgain();
      shell
        ..cardStands = true
        ..boxCaughtUp = false;
      await shell.storedPass();
      await shell.openChat(bobsChat);
      expect(shell.cardStands, isTrue, reason: 'the box has not brought it');

      await arrives('what the card told of', from: dave);
      shell
        ..boxCaughtUp = true
        ..leaveChat();
      expect(shell.cardStands, isTrue, reason: 'it is unread');

      await shell.openChat(davesChat);
      expect(shell.cardStands, isFalse);
    });

    test('what an earlier run left unread keeps the card, also before it is '
        'counted', () async {
      // After the install's first pass, the one in [setUp]: only what came
      // since counts.
      final at = DateTime.now().add(const Duration(minutes: 1));
      shell.leaveApp();
      await arrives('for later', from: dave, at: at);
      await arrives('hi', from: bob, at: at);

      // The person is quicker than the count of the stored messages.
      await startAgain();
      await shell.comeBack();
      await shell.openChat(bobsChat);
      expect(shell.cardStands, isTrue);

      await shell.storedPass();
      expect(shell.cardStands, isTrue, reason: "Dave's is unread");

      shell.leaveChat();
      await shell.openChat(davesChat);
      expect(shell.cardStands, isFalse);
    });

    test('a card from before the start goes once nothing is unread', () async {
      expect(shell.cardsTaken, 1, reason: 'the first start');
      await startAgain();
      shell.cardStands = true;

      await shell.storedPass();
      expect(shell.cardStands, isFalse);
    });

    test('an unread message that goes away takes the card along once the '
        'person looks', () async {
      shell.leaveApp();
      final entry = shell.inbound('regretted', from: bob);
      expect(await shell.offer(entry), isTrue);
      await shell.settle();

      shell.conversations.messageGone(entry.localId);
      expect(shell.cardStands, isTrue, reason: 'the app is hidden');

      await shell.comeBack();
      expect(shell.cardStands, isFalse);
    });

    test("a muted chat's message counts as in the app's own number", () async {
      shell.conversations.setConversationMute(davesChat, '1w');
      shell.leaveApp();
      await arrives('hi', from: bob);
      await arrives('muted', from: dave);
      await shell.comeBack();

      await shell.openChat(bobsChat);
      expect(shell.cardStands, isTrue);

      shell.leaveChat();
      await shell.openChat(davesChat);
      expect(shell.cardStands, isFalse);
    });

    test('so does one the calm line holds for a new key', () async {
      shell.leaveApp();
      await arrives('hi', from: bob);
      shell.conversations.countHeldUnread(davesChat, 1 << 40);
      await shell.comeBack();

      await shell.openChat(bobsChat);
      expect(shell.cardStands, isTrue);

      shell.leaveChat();
      await shell.openChat(davesChat);
      expect(shell.cardStands, isFalse);
    });

    test('under the code lock nobody has read what came for the chat on '
        'screen', () async {
      var locked = false;
      shell.conversations.lockUp = () => locked;
      await shell.openChat(bobsChat);
      shell.leaveApp();
      await arrives('hi', from: bob);
      locked = true;
      await shell.comeBack();
      expect(shell.cardStands, isTrue);

      locked = false;
      await shell.comeBack();
      expect(shell.cardStands, isFalse);
    });

    test('a message right after the reading is told again, inside the ten '
        'seconds of the last alert', () async {
      final now = DateTime.utc(2026, 12, 25, 9);
      shell
        ..onPhone(now: () => now)
        ..leaveApp();
      await arrives('one', from: bob);
      await shell.comeBack();
      await shell.openChat(bobsChat);
      shell.leaveChat();
      expect(shell.cardStands, isFalse);

      shell.leaveApp();
      await arrives('two', from: bob);
      expect(shell.cardStands, isTrue);
    });
  });

  group('the box does not say when it has brought everything', () {
    late ConversationsProvider chats;
    late bool? caughtUp;
    late int told;

    /// A start with nothing unread; the box is still at it.
    void start({bool? box = false}) {
      caughtUp = box;
      told = 0;
      chats = ConversationsProvider()
        ..boxCaughtUp = (() => caughtUp)
        ..onAllRead = (() => told++)
        ..setCurrentUserId(1)
        ..unreadIsCounted();
    }

    test('it is asked again until it has, and then no more', () {
      fakeAsync((async) {
        start();
        async.elapse(const Duration(seconds: 20));
        expect(told, 0);

        caughtUp = true;
        async.elapse(const Duration(seconds: 1));
        expect(told, 1);
        expect(async.pendingTimers, isEmpty);
        chats.dispose();
      });
    });

    test('without a line nobody counts the seconds; the card goes when the '
        'line is back', () {
      fakeAsync((async) {
        start(box: null);
        expect(async.pendingTimers, isEmpty);

        caughtUp = false;
        chats.boxConnected();
        async.elapse(const Duration(seconds: 1));
        caughtUp = null;
        async.elapse(const Duration(seconds: 1));
        expect(async.pendingTimers, isEmpty, reason: 'lost again');

        async.elapse(const Duration(minutes: 1));
        caughtUp = false;
        chats.boxConnected();
        caughtUp = true;
        async.elapse(const Duration(seconds: 1));
        expect(told, 1);
        chats.dispose();
      });
    });

    test('a box that never comes to rest is asked for half a minute, and again '
        'at the next return', () {
      fakeAsync((async) {
        start();
        async.elapse(const Duration(seconds: 31));
        expect(async.pendingTimers, isEmpty);

        chats
          ..setClientVisible(false)
          ..setClientVisible(true);
        expect(async.pendingTimers, hasLength(1));
        caughtUp = true;
        async.elapse(const Duration(seconds: 1));
        expect(told, 1);
        chats.dispose();
      });
    });

    test('who reads and leaves at once has read: it goes behind their back, '
        'but not when something came meanwhile', () {
      fakeAsync((async) {
        start();
        chats.setClientVisible(false);
        async.elapse(const Duration(seconds: 5));
        caughtUp = true;
        async.elapse(const Duration(seconds: 1));
        expect(told, 1);
        chats.dispose();

        start();
        chats
          ..setClientVisible(false)
          ..postHiddenArrivalCard(bobsChat);
        caughtUp = true;
        async.elapse(const Duration(minutes: 1));
        expect(told, 0);
        chats.dispose();
      });
    });

    test('left before the first connect, which takes the app for visible: the '
        'next return looks all the same', () {
      fakeAsync((async) {
        start(box: true);
        expect(told, 1);
        // It was hidden all the time and got a card: this return is no change.
        chats
          ..setClientVisible(true)
          ..countHeldUnread(bobsChat, 1)
          ..openConversation(bobsChat);
        expect(told, 2);
        chats.dispose();
      });
    });

    test('while the app is looked at no card comes: one start or return, one '
        'closing', () {
      fakeAsync((async) {
        start(box: true);
        chats
          ..countHeldUnread(bobsChat, 1)
          ..openConversation(bobsChat);
        expect(told, 1);

        chats
          ..setClientVisible(false)
          ..setClientVisible(true);
        expect(told, 2);
        chats.dispose();
      });
    });
  });
}

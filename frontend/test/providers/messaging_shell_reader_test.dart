import 'package:fireplace/models/profile_photo.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/services/box/box_friends.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/contact_seed.dart';
import '../support/messaging_shell.dart';
import '../support/profile_photo_fakes.dart';
import '../support/profile_sync_fakes.dart';

/// What happens to a frame that comes in, where no test watched it before the
/// reader leaves `MessagingProvider` (2.4-4 of the messaging refactor). Seen
/// only through the provider's fixed entry points
/// (`test/support/messaging_shell.dart`), so this file stays as it is while
/// the code moves. Each test is red under a recorded fault
/// (`scripts/messaging-mutants.mjs`, ids RD01 and up).
///
/// Account 1 has a second device and a friend, Bob; Carol is whoever a test
/// makes of her.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const bob = 2;
  const carol = 5;
  const chat = 10;

  late MessagingShell shell;
  late _ChatList chatList;

  setUp(() async {
    chatList = _ChatList();
    shell = await MessagingShell.start(conversations: chatList)
      ..friend(bob, chat: chat)
      ..linkSibling();
  });

  tearDown(() => shell.dispose());

  group('a queue handoff on our public request queue', () {
    for (final state in [ContactState.blocked, ContactState.pendingIn]) {
      test('from somebody who is ${state.name} here is refused at the door: '
          'nothing is opened, stored or answered', () async {
        shell.overBox(carol, chat: 11, devices: [1], state: state);

        expect(await shell.offer(shell.requestHandoff(from: carol)), isTrue);

        expect(shell.encryption.decryptStarted, isEmpty);
        expect(shell.links.acts, isEmpty);
      });
    }
  });

  group("a friend's queue handoff on our public request queue", () {
    test('that the store cannot take now is kept for the next offer', () async {
      shell.links.friendWrite = FriendWrite.retryLater;
      final handoff = shell.requestHandoff(from: bob);
      expect(await shell.offer(handoff), isFalse);

      shell.links.friendWrite = FriendWrite.stored;
      expect(await shell.offer(handoff), isTrue);

      expect(shell.links.handoffsTaken, [(bob, 1), (bob, 1)]);
    });

    test('offered before the keys are ready is handed back unread', () async {
      shell.encryption.ready = false;

      expect(await shell.offer(shell.requestHandoff(from: bob)), isFalse);

      expect(shell.encryption.decryptStarted, isEmpty);
      expect(shell.links.acts, isEmpty);
    });
  });

  test("a friend's queue handoff over our queue for it ends our wait for its "
      're-key, then is stored', () async {
    final queue = MessagingShell.requestQueueOf(1);
    final handoff = shell.inboundOf(
      E2eEnvelope.buildQueueHandoff(sid: queue, sealPub: queue),
      from: bob,
    );

    expect(await shell.offer(handoff), isTrue);

    expect(
      shell.links.acts,
      containsAllInOrder(['friendRekeyAnswered', 'takeFriendHandoff']),
    );
  });

  test("a friend's device that writes to us is noted as heard", () async {
    await shell.offer(shell.inbound('hello', from: bob));

    expect(shell.links.acts, contains('friendHeard'));
  });

  test('a friend whose frame could be read again is asked anew when a later '
      'one cannot', () async {
    Future<bool> unreadable() => shell.offer(
      shell.inboundOf(Exception('NoSessionException'), from: bob),
    );

    await unreadable();
    await shell.offer(shell.inbound('hello', from: bob));
    await unreadable();
    await shell.settle();

    expect(
      shell.emitted.where((event) => event == 'requestSessionRebuild'),
      hasLength(2),
    );
  });

  test("a friend's ack of our queue that the store cannot take now is kept "
      'for the next offer', () async {
    shell.links.friendWrite = FriendWrite.retryLater;
    final ack = shell.inboundOf(
      E2eEnvelope.buildQueueHandoffAck(sid: MessagingShell.requestQueueOf(1)),
      from: bob,
    );
    expect(await shell.offer(ack), isFalse);

    shell.links.friendWrite = FriendWrite.stored;
    expect(await shell.offer(ack), isTrue);
  });

  test(
    "a friend's ack of our queue is handed on with the identity its frame "
    'was read under: one of an old install must not count for the new one',
    () async {
      shell.encryption.sessionIdentity = 'the-key-this-session-is-with';
      final ack = shell.inboundOf(
        E2eEnvelope.buildQueueHandoffAck(sid: MessagingShell.requestQueueOf(1)),
        from: bob,
      );

      expect(await shell.offer(ack), isTrue);

      expect(shell.links.learnedUnder, ['the-key-this-session-is-with']);
    },
  );

  test('a message read while the store cannot say whether it holds that '
      'message already is offered again, not dropped', () async {
    final hello = shell.inbound('hello', from: bob);
    shell.encryption.wireUnknown = true;
    expect(await shell.offer(hello), isFalse);

    shell.encryption.wireUnknown = false;
    expect(await shell.offer(hello), isTrue);
    await shell.openChat(chat);

    expect(shell.messaging.messages.map((m) => m.content), ['hello']);
  });

  test('a goodbye in the name of our own account, through the public request '
      'queue, which anybody can fill, ends no friendship', () async {
    shell.overBox(bob, chat: chat, devices: [1]);
    final goodbye = E2eEnvelope.buildGoodbye(sentTo: bob);

    expect(await shell.offer(shell.ownOnRequestQueue(goodbye)), isTrue);
    await shell.settle();

    expect(shell.links.ended, isEmpty);
  });

  group('a frame of a friend made over the box that cannot be read', () {
    setUp(() => shell.overBox(carol, chat: 11, devices: [1]));

    for (final lost in ['NoSessionException', 'Bad Mac']) {
      test('($lost) is answered by our own re-key over the box, and the '
          'server, which does not know the two, is not asked', () async {
        await shell.offer(shell.inboundOf(Exception(lost), from: carol));
        await shell.settle();

        expect(shell.links.acts, contains('rekeyFriend'));
        expect(shell.emitted, isNot(contains('requestSessionRebuild')));
      });
    }

    test('after our own keys were made anew is not told to the server '
        'either', () async {
      shell.encryption.identityWasReset = true;

      await shell.offer(
        shell.inboundOf(Exception('NoSessionException'), from: carol),
      );
      await shell.settle();

      expect(shell.emitted, isNot(contains('requestSessionRebuild')));
    });
  });

  test('a message our other device relays from somebody who is blocked here '
      'is neither stored nor shown', () async {
    shell.overBox(carol, chat: 11, devices: [1], state: ContactState.blocked);

    expect(await shell.offer(shell.relayed('hello', of: carol)), isTrue);
    await shell.openChat(11);

    expect(shell.encryption.saved, isEmpty);
    expect(shell.messaging.messages, isEmpty);
  });

  group('shown, but its record did not commit', () {
    setUp(() => shell.openChat(chat));

    test('a copy of what our other device sent is only stored at the next '
        'offer, never opened a second time', () async {
      final copy = shell.siblingSent('hello', to: bob);
      shell.encryption.recordsUnproven = true;
      expect(await shell.offer(copy), isFalse);

      shell.encryption.recordsUnproven = false;
      expect(await shell.offer(copy), isTrue);

      expect(shell.encryption.decryptStarted, [copy.localId]);
      expect(shell.messaging.messages.map((m) => m.content), ['hello']);
    });

    test("a friend's message our other device relayed is only stored at the "
        'next offer: it rings once', () async {
      final relayed = shell.relayed('hello', of: bob);
      shell.encryption.recordsUnproven = true;
      expect(await shell.offer(relayed), isFalse);
      expect(shell.soundsAsked, 1);

      shell.encryption.recordsUnproven = false;
      expect(await shell.offer(relayed), isTrue);
      await shell.settle();

      expect(shell.soundsAsked, 1);
      expect(shell.messaging.messages.map((m) => m.content), ['hello']);
    });
  });

  test("a friend's message our other device relayed, offered again after it "
      'was stored, is finished and does not ring again', () async {
    await shell.openChat(chat);
    final relayed = shell.relayed('hello', of: bob);
    expect(await shell.offer(relayed), isTrue);

    expect(await shell.offer(relayed), isTrue);
    await shell.settle();

    expect(shell.soundsAsked, 1);
  });

  group('a clock that runs ahead', () {
    late DateTime ahead;

    setUp(() async {
      await shell.openChat(chat);
      ahead = shell.receivedAt.add(const Duration(days: 1));
    });

    test('on our other device: the copy of what it sent is filed at the time '
        'it came', () async {
      expect(
        await shell.offer(shell.siblingSent('hello', to: bob, sentAt: ahead)),
        isTrue,
      );

      expect(shell.messaging.messages.single.createdAt, shell.receivedAt);
    });

    test("on a friend's device: the message our other device relayed is "
        'filed at the time it came', () async {
      expect(
        await shell.offer(shell.relayed('hello', of: bob, sentAt: ahead)),
        isTrue,
      );
      await shell.settle();

      expect(shell.messaging.messages.single.createdAt, shell.receivedAt);
    });
  });

  group('for a chat this device has not linked yet', () {
    final now = DateTime.now().toUtc();

    setUp(() => shell.friendWithoutChat(carol));

    test('what we did to a message on our other device waits', () async {
      final reaction = E2eEnvelope.buildAction(
        E2eEnvelope.typeReact,
        targetSender: carol,
        targetWire: 'wire-in-00000001',
        sentAt: now,
        emoji: '+',
        on: true,
        sentTo: carol,
      );

      expect(
        await shell.offer(
          shell.deliveredAt(shell.inboundOf(reaction, from: 1), now),
        ),
        isFalse,
      );
    });
  });

  group("a friend's message our other device relays, for a chat this device "
      'has not linked yet', () {
    final now = DateTime.now().toUtc();

    setUp(() => shell.friendWithoutChat(carol));

    test('waits, and is read once the chat is here', () async {
      final relayed = shell.deliveredAt(shell.relayed('hello', of: carol), now);
      expect(await shell.offer(relayed), isFalse);

      shell.friend(carol, chat: 11);
      expect(await shell.offer(relayed), isTrue);
      await shell.openChat(11);

      expect(shell.messaging.messages.map((m) => m.content), ['hello']);
    });

    test('is given up once the box no longer holds it', () async {
      final old = shell.deliveredAt(
        shell.relayed('hello', of: carol),
        now.subtract(kBoxRedeliveryWindow + const Duration(minutes: 1)),
      );

      expect(await shell.offer(old), isTrue);
    });
  });

  group('a profile frame', () {
    late CountingPhotos photos;
    late ContactStore store;
    var repaints = 0;
    void onRepaint() => repaints++;

    /// The reference of a photo with counter [rev].
    Future<ProfilePhotoRef> photo(int rev) async => (await sealPhoto(
      TagMediaCrypto(),
      fakeJpeg(rev),
      rev: rev,
      idFill: rev,
    )).ref;

    ProfilePhotoRef? bobsPhoto() =>
        store.all.singleWhere((record) => record.userId == bob).avatar;

    setUp(() async {
      store = await openContactStore([
        contactRecord(bob, 'user2', ContactState.friend),
      ], resetPrefs: false);
      photos = await profilePhotosOver(store, shell.box);
      shell.linkSibling(photos: photos);
      repaints = 0;
      shell.messaging.addListener(onRepaint);
    });

    test('of a friend with a newer photo: the photo is taken, and the friends '
        'lists, the chat list and the screen hear of it', () async {
      final frame = E2eEnvelope.buildProfile(await photo(2));

      expect(await shell.offer(shell.inboundOf(frame, from: bob)), isTrue);
      await shell.settle();

      expect(bobsPhoto()?.rev, 2);
      expect(shell.contactsChanged, 1);
      expect(chatList.refreshes, 1);
      expect(repaints, 1);
    });

    test('of a friend that is not newer than the photo held changes nothing '
        'and tells nobody', () async {
      await shell.offer(
        shell.inboundOf(E2eEnvelope.buildProfile(await photo(2)), from: bob),
      );
      await shell.settle();
      repaints = 0;

      final older = E2eEnvelope.buildProfile(await photo(1));
      expect(await shell.offer(shell.inboundOf(older, from: bob)), isTrue);
      await shell.settle();

      expect(bobsPhoto()?.rev, 2);
      expect(shell.contactsChanged, 1);
      expect(repaints, 0);
    });

    test("of our own account, from our other device, is the account's newest "
        'photo, and the screen hears of it', () async {
      final frame = E2eEnvelope.buildProfile(await photo(3));

      expect(await shell.offer(shell.inboundOf(frame, from: 1)), isTrue);
      await shell.settle();

      expect(photos.own?.rev, 3);
      expect(repaints, 1);
    });

    test('of our own account through the public request queue, which anybody '
        'can fill, changes nothing', () async {
      final frame = E2eEnvelope.buildProfile(await photo(3));

      expect(await shell.offer(shell.ownOnRequestQueue(frame)), isTrue);
      await shell.settle();

      expect(photos.own, isNull);
      expect(repaints, 0);
    });
  });
}

/// A chat list that counts how often it is told to read the chats again.
class _ChatList extends ConversationsProvider {
  int refreshes = 0;

  @override
  void refreshChats() {
    refreshes++;
    super.refreshChats();
  }
}

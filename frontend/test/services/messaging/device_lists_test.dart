import 'dart:async';

import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart'
    show CarriedListOutcome;
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/messaging/account_scope.dart';
import 'package:fireplace/services/messaging/box_link_holder.dart';
import 'package:fireplace/services/messaging/box_link_slot.dart';
import 'package:fireplace/services/messaging/chat_directory.dart';
import 'package:fireplace/services/messaging/device_lists.dart';
import 'package:fireplace/services/messaging/signal_port.dart';
import 'package:fireplace/utils/e2e_persistent_diag.dart';
import 'package:flutter_test/flutter_test.dart';
import '../../support/box_send_fakes.dart';
import '../../support/contact_seed.dart';
import '../../support/device_module_fakes.dart';

/// The device lists' rules (PR 2.4-1 of the messaging refactor, release-4
/// design §3): what a list says about a frame's origin, when a connect asks
/// the server, and the lists devices carry to each other (slice (e)). Each
/// test is red under a recorded mutant (`scripts/messaging-mutants.mjs`, ids
/// DL01 to DL41, U08 to U10, E08, S14, FE39 and FE40).
///
/// This device is device 1 of account 1. Bob is account 2.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const own = 1;
  const bob = 2;

  late DeviceEncryption encryption;
  late DeviceBox box;
  late DeviceFriendLink link;
  late DeviceLists lists;

  /// The same lists while the encryption layer is not wired yet.
  late DeviceLists unwired;

  setUp(() {
    encryption = DeviceEncryption(EncryptionService());
    box = DeviceBox();
    link = DeviceFriendLink()
      ..contacts[bob] = contactRecord(bob, 'bob', ContactState.friend);
    BoxDeviceLists over(EncryptionSignalPort signal) => BoxDeviceLists(
      account: AccountScope()..userId = own,
      signal: signal,
      source: signal,
      box: BoxLinkHolder()
        ..attach(
          BoxLinks(
            outbox: box,
            friends: link,
            firstContact: DeviceFirstContactLink(link),
          ),
          alive: null,
        ),
      chats: ConversationsChatDirectory()
        ..provider = (ConversationsProvider()..setCurrentUserId(own)),
    );
    lists = over(EncryptionSignalPort()..provider = encryption);
    unwired = over(EncryptionSignalPort());
    addTearDown(() => lists.reset(ListReset.dispose));
  });

  Future<void> settle() async {
    for (var i = 0; i < 60; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  /// A connect of the same account.
  Future<void> connect() async {
    lists
      ..reset(ListReset.reconnect)
      ..refresh();
    await settle();
  }

  void covers(List<int> devices) =>
      box.addresses[bob] = {for (final d in devices) d: boxAddress(d)};

  MessageModel frameOf(int device) => MessageModel(
    id: 7,
    content: '',
    senderId: bob,
    senderUsername: 'bob',
    conversationId: 10,
    createdAt: DateTime.utc(2026),
    originDeviceId: device,
  );

  group("a frame's origin", () {
    test('a held list decides and nothing is looked up: a named device is '
        'read, a revoked one finished, an absent one waits (E50f)', () async {
      encryption.lists[bob] = deviceList(3, [4], revoked: [5]);

      expect(await lists.judgeOrigin(frameOf(4)), OriginVerdict.live);
      expect(await lists.judgeOrigin(frameOf(5)), OriginVerdict.revoked);
      expect(await lists.judgeOrigin(frameOf(6)), OriginVerdict.undecided);
      expect(encryption.fetches, isEmpty);
    });

    test('with no list held, one lookup decides by the same rule', () async {
      encryption.served[bob] = deviceList(3, [4], revoked: [5]);

      expect(await lists.judgeOrigin(frameOf(5)), OriginVerdict.revoked);
      encryption.lists.clear();
      expect(await lists.judgeOrigin(frameOf(6)), OriginVerdict.undecided);
      expect(encryption.fetches, [bob, bob]);
    });

    test('a list that cannot be verified lets device 1 through and holds back '
        'every other', () async {
      encryption.unverifiable.add(bob);

      expect(await lists.judgeOrigin(frameOf(1)), OriginVerdict.live);
      expect(await lists.judgeOrigin(frameOf(2)), OriginVerdict.undecided);
    });

    test('a revoke learned while the lookup was failing still finishes the '
        'frame', () async {
      encryption.unverifiable.add(bob);
      final hold = encryption.holdFor[bob] = Completer<void>();
      final verdict = lists.judgeOrigin(frameOf(5));
      encryption.lists[bob] = deviceList(3, [4], revoked: [5]);
      hold.complete();

      expect(await verdict, OriginVerdict.revoked);
    });
  });

  group('who is live', () {
    test('a frame never looks up a friend whom only a search finds: made over '
        'the box, or found by handle (E114e)', () async {
      encryption.served[bob] = deviceList(3, [4]);
      encryption.byHandle.add(bob);
      expect(await lists.friendDeviceIsLive(bob, 4), isFalse);

      encryption.byHandle.clear();
      link.contacts[bob] = contactRecord(
        bob,
        'bob',
        ContactState.friend,
      ).copyWith(boxOrigin: ContactBoxOrigin(at: DateTime.utc(2026)));
      expect(await lists.friendDeviceIsLive(bob, 4), isFalse);
      expect(encryption.fetches, isEmpty);

      link.contacts[bob] = contactRecord(bob, 'bob', ContactState.friend);
      expect(await lists.friendDeviceIsLive(bob, 4), isTrue);
      expect(encryption.fetches, [bob]);
    });

    test('reading a frame starts no search of its own: one timed by a frame '
        'would tell the server whose frame it was, and spend a key of each of '
        "the friend's devices (E114e)", () async {
      var searches = 0;
      lists.lookupHandle = (_) async {
        searches++;
        return null;
      };
      encryption.byHandle.add(bob);

      await lists.friendDeviceIsLive(bob, 4);
      await lists.judgeOrigin(frameOf(4));

      expect(searches, 0);
    });

    test('our own live devices are known only once the server confirmed this '
        "device's id: a guess would let it prune the real one", () async {
      encryption
        ..lists[own] = deviceList(3, [1, 3], revoked: [2])
        ..idConfirmed = false;
      expect(await lists.ownLive(), isNull);

      encryption.idConfirmed = true;
      final mine = await lists.ownLive();
      expect(mine?.self, 1);
      expect(mine?.live, {1, 3});
    });

    test('the held list alone names who was revoked and who is live for the '
        'quiet pass: neither ever looks one up', () async {
      encryption.served[bob] = deviceList(3, [4], revoked: [5]);
      expect(await lists.friendRevoked(bob), isNull);
      expect(await lists.cachedFriendLive(bob), isNull);
      expect(encryption.fetches, isEmpty);

      expect(await lists.friendLive(bob), {4});
      expect(await lists.friendRevoked(bob), {5});
      expect(await lists.cachedFriendLive(bob), {4});
      expect(encryption.fetches, [bob]);
    });

    test('a handoff can go with no fetch only to a live device whose session '
        'waits for no rebuild', () async {
      encryption
        ..lists[bob] = deviceList(3, [4, 5], revoked: [6])
        ..sessions.addAll({(bob, 4), (bob, 5), (bob, 6)})
        ..markSessionRebuild(bob, deviceId: 5);

      expect(await lists.friendSessionUsable(bob, 4), isTrue);
      expect(await lists.friendSessionUsable(bob, 5), isFalse);
      expect(await lists.friendSessionUsable(bob, 6), isFalse);
    });

    test('the older-app notice shows only on the box, for a friend with a live '
        'device that handed us no queue; with no list held it is covered as '
        'far as we know', () async {
      covers([4]);
      expect(lists.friendPending(bob), isFalse);

      encryption.lists[bob] = deviceList(3, [4, 5]);
      expect(lists.friendPending(bob), isTrue);

      link.onBox = false;
      expect(lists.friendPending(bob), isFalse);

      link
        ..onBox = true
        ..contacts[bob] = contactRecord(bob, 'bob', ContactState.blocked);
      expect(lists.friendPending(bob), isFalse);
    });

    test('before the encryption layer is wired a chat can open and a handoff '
        'pass can ask: no notice, nobody revoked, nothing thrown', () async {
      covers([4]);

      expect(unwired.friendPending(bob), isFalse);
      expect(await unwired.friendRevoked(bob), isNull);
      expect(await unwired.judgeOrigin(frameOf(1)), OriginVerdict.undecided);
    });
  });

  group("a connect's lookups", () {
    setUp(() {
      encryption
        ..lists[own] = deviceList(1, [1, 3])
        ..lists[bob] = deviceList(1, [4, 5]);
      covers([4, 5]);
    });

    test('our own list is asked every time; a list held for a friend only '
        'when the server owes it (decision 51)', () async {
      await connect();
      expect(encryption.forcedFetches, [own]);

      encryption.owedByServer.add(bob);
      await connect();
      expect(encryption.forcedFetches, [own, own, bob]);
    });

    test('a session is built for every addressed live device that has none, '
        'never for this one; one that fails keeps no other from being tried '
        'and fails the pass (decision 38)', () async {
      box.siblings.addAll({1: boxAddress(1), 3: boxAddress(3)});
      encryption.unbuildable.add((bob, 4));
      lists.refresh();
      final mine = lists.readyFor(own);
      final failed = expectLater(lists.readyFor(bob), throwsStateError);
      await settle();

      expect(encryption.bundleFetches, [(own, 3), (bob, 4), (bob, 5)]);
      await mine;
      await failed;
      lists.reset(ListReset.dispose); // The retry timer.
    });

    test('the box-ready stamp is asked for only while this device is on the '
        'box', () async {
      link.onBox = false;
      await connect();
      expect(encryption.stamps, isEmpty);

      link.onBox = true;
      await connect();
      expect(encryption.stamps, isNotEmpty);
    });
  });

  group('lists the devices carry', () {
    test("a friend's list that moved is read again on this connect, so its new "
        'device gets a session; only a revoke is told to the caller', () async {
      encryption.lists[bob] = deviceList(1, [4]);
      covers([4, 5]);
      await connect();
      expect(encryption.bundleFetches, [(bob, 4)]);

      encryption.carriedList = deviceList(2, [4, 5]);
      expect(await lists.adoptCarried(bob, const {'v': 2}), isFalse);
      await settle();
      expect(encryption.bundleFetches, [(bob, 4), (bob, 5)]);

      encryption.carriedList = deviceList(3, [4], revoked: [5]);
      expect(await lists.adoptCarried(bob, '{"v": 3}'), isTrue);
    });

    test('a carried list that was refused moves nothing', () async {
      encryption.lists[bob] = deviceList(1, [4]);
      covers([4]);
      await connect();
      final before = [...encryption.fetches];

      encryption
        ..carriedOutcome = CarriedListOutcome.refused
        ..lists[bob] = deviceList(1, [4, 5]);
      expect(await lists.adoptCarried(bob, const {'v': 2}), isFalse);
      await settle();
      expect(encryption.fetches, before);
    });

    test('a revoke of our device goes to the friends until the box took every '
        'frame, and the next revoke goes too (E50d)', () async {
      covers([4]);
      encryption.lists[own] = deviceList(1, [1, 3, 5]);
      await connect();
      expect(link.announced, isEmpty, reason: 'the first list is a baseline');

      encryption.served[own] = deviceList(2, [1, 3], revoked: [5]);
      link.announceTaken = false;
      await connect();
      link.announceTaken = true;
      await connect();
      await connect();
      expect(link.announced, [2, 2], reason: 'again until taken, then done');

      encryption.served[own] = deviceList(3, [1], revoked: [3, 5]);
      await connect();
      expect(link.announced, [2, 2, 3]);
    });

    test('an announcement still running across a reset is not started a second '
        'time', () async {
      covers([4]);
      encryption.lists[own] = deviceList(1, [1, 3]);
      await connect();
      encryption.served[own] = deviceList(2, [1], revoked: [3]);
      final hold = link.announceHold = Completer<void>();
      await connect();

      lists
        ..reset(ListReset.freshConnect)
        ..refresh();
      await settle();
      expect(link.announced, [2]);

      hold.complete();
      await settle();
      expect(encryption.announcedOwnList?.version, 2);
    });

    test('a device whose view of our list is old is answered once, again if '
        'the box did not take it, and never for a view that is current '
        '(E50f)', () async {
      encryption.lists[own] = deviceList(4, [1]);
      void hears(int device, int version) => lists.heardClaim(bob, {
        'peerVersion': version,
      }, boxDevice: device);

      hears(4, 3);
      await settle();
      hears(4, 3);
      await settle();
      expect(link.updates, [(bob, 4, 4)]);

      link.updateTaken = false;
      hears(5, 3);
      await settle();
      hears(5, 3);
      await settle();
      expect(link.updates, [(bob, 4, 4), (bob, 5, 4), (bob, 5, 4)]);

      hears(6, 4);
      await settle();
      expect(link.updates, hasLength(3));
    });
  });

  test('a friend that claims an older list of its own than the one we verified '
      'is recorded once, however often it says so: a forger cannot push other '
      'evidence out of the record', () {
    encryption.lists[bob] = deviceList(4, [4]);
    int rows() => E2ePersistentDiag.entries
        .where((e) => e.contains('SENDER_LIST_INFO_FROZEN'))
        .length;
    final before = rows();

    for (final version in [3, 2, 1]) {
      lists.heardClaim(bob, {'ownVersion': version}, boxDevice: 4);
    }
    expect(rows(), before + 1);
  });

  for (final (kind, forgets) in const [
    (ListReset.freshConnect, true),
    (ListReset.signOut, true),
    (ListReset.reconnect, false),
    (ListReset.dispose, false),
  ]) {
    test('a reset for ${kind.name} forgets the lookups of the connect and '
        '${forgets ? 'forgets' : 'keeps'} which old views were '
        'answered', () async {
      encryption.lists[own] = deviceList(4, [1]);
      covers([4]);
      lists.refresh();
      expect(lists.readyFor(bob), isNotNull);
      void hears() =>
          lists.heardClaim(bob, const {'peerVersion': 3}, boxDevice: 4);
      hears();
      await settle();

      lists.reset(kind);
      expect(lists.readyFor(bob), isNull);
      hears();
      await settle();
      expect(link.updates, hasLength(forgets ? 2 : 1));
    });
  }
}

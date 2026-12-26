import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/services/box/box_device_list_refresh.dart';
import 'package:fireplace/services/box/box_frame.dart';
import 'package:fireplace/services/box/box_friend_gate.dart';
import 'package:fireplace/services/box/box_outbox.dart';
import 'package:fireplace/services/box/box_sibling_alive.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/messaging/account_scope.dart';
import 'package:fireplace/services/messaging/box_link_holder.dart';
import 'package:fireplace/services/messaging/box_link_slot.dart';
import 'package:fireplace/services/messaging/calm_holds.dart';
import 'package:fireplace/services/messaging/chat_directory.dart';
import 'package:fireplace/services/messaging/frame_sender.dart';
import 'package:fireplace/services/messaging/signal_port.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/box_send_fakes.dart';
import '../../support/chat_seed.dart';

/// The frame sender's rules (PR 2.1-3 of the messaging refactor, plan
/// appendix C): where a box frame goes, how it is sealed and handed over,
/// and which devices are paused because their queue is full. Each test is
/// red under a recorded mutant (`scripts/messaging-mutants.mjs`, ids
/// S01-S25, S30, S31 and P07).
///
/// This device is device 1 of account 1, with one sibling, device 3. Bob
/// (2) has devices 4 and 5; chat 10 is between 1 and Bob.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const own = 1;
  const bob = 2;
  const sibling = 3;

  late _Box box;
  late _Encryption encryption;
  late _Alive alive;
  late FrameSender frames;

  /// This connect's device-list lookups, finished.
  late Future<void> Function() listsReady;

  /// Bob's new-key frame waits calmly for the person's tap.
  late void Function(int peer) holdCalmly;

  ContactOutbound address(int user, int device, {bool relays = false}) =>
      ContactOutbound(
        peerDeviceId: device,
        sid: 'sid-$user-$device',
        sealPub: 'seal-$user-$device',
        idk: null,
        relays: relays,
      );

  Future<void> settle() async {
    for (var i = 0; i < 40; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final service = EncryptionService();
    await service.initialize(
      own,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    await service.markBoxListsReady(DateTime.now().millisecondsSinceEpoch);
    encryption = _Encryption(service);
    encryption.lists
      ..[own] = enrolledList([1, sibling])
      ..[bob] = enrolledList([4, 5]);
    encryption.sessions.addAll({(bob, 4), (bob, 5), (own, sibling)});
    box = _Box();
    box.addresses[bob] = {4: address(bob, 4), 5: address(bob, 5)};
    box.siblings[sibling] = address(own, sibling);
    alive = _Alive();
    final conversations = ConversationsProvider()..setCurrentUserId(own);
    seedConversations(conversations, [boxSendConversation()]);

    final holds = CalmHolds();
    final lists = BoxDeviceListRefresh(
      users: () => [own, ...box.coveredPeers()],
      fetch: (_) async {},
    );
    frames = FrameSender(
      account: AccountScope()..userId = own,
      signal: EncryptionSignalPort()..provider = encryption,
      chats: ConversationsChatDirectory()..provider = conversations,
      holds: holds,
      box: BoxLinkHolder()..attach(BoxLinks(outbox: box), alive: alive),
      lists: lists,
    );
    listsReady = () async {
      lists.refresh();
      await settle();
      box.delivered.clear();
      box.modes.clear();
    };
    holdCalmly = (peer) => holds[peer] = CalmHold(
      identity: 'seeded-identity',
      device: 1,
      firstReceivedAt: DateTime.utc(2026),
      ciphertext: '3:AAAA',
      state: CalmHoldState.waiting,
    );
  });

  Future<BoxRoute?> routeToBob({bool peerOnly = false}) =>
      frames.route(bob, box, box.addressesFor(bob), peerOnly: peerOnly);

  List<int> devices(Iterable<ContactOutbound> to) => [
    for (final t in to) t.peerDeviceId,
  ];

  String body(Uint8List frame) => utf8.decode(BoxFrame.decode(frame)!.signal);

  const json = '{"t":"msg","c":"hi"}';
  const copyJson = '{"t":"msg","c":"hi","to":2}';

  group('route', () {
    test('fails closed before this connect looked the lists up', () async {
      await expectLater(routeToBob(), throwsStateError);
    });

    test('fails closed on a list dropped since the lookup', () async {
      await listsReady();
      encryption.lists.remove(bob);

      await expectLater(routeToBob(), throwsStateError);
    });

    test('names every addressed live peer device and every sibling, in the '
        "chat with the peer, with both lists' versions", () async {
      await listsReady();

      final route = (await routeToBob())!;

      expect(devices(route.targets), [4, 5]);
      expect(devices(route.siblings), [sibling]);
      expect(route.addressed, isNull);
      expect(route.conversationId, 10);
      expect(route.senderListInfo.ownVersion, 3);
      expect(route.senderListInfo.peerVersion, 3);
    });

    test('a peer with no chat on this device has no route', () async {
      encryption.lists[7] = enrolledList([1]);
      box.addresses[7] = {1: address(7, 1)};
      await listsReady();

      expect(await frames.route(7, box, box.addressesFor(7)), isNull);
    });

    test('a live sibling with no self-queue address: no route', () async {
      box.siblings.clear();
      await listsReady();

      expect(await routeToBob(), isNull);
    });

    test('a live peer device with no address and no relaying one: no '
        'route', () async {
      box.addresses[bob] = {4: address(bob, 4)};
      await listsReady();

      expect(await routeToBob(), isNull);
    });

    test('an addressed device that relays covers the rest: the route names '
        'the addressed ones', () async {
      box.addresses[bob] = {4: address(bob, 4, relays: true)};
      await listsReady();

      final route = (await routeToBob())!;

      expect(devices(route.targets), [4]);
      expect(route.addressed, [4]);
    });

    test('receipts and typing (peer only) ask no sibling coverage and name '
        'no sibling', () async {
      box.siblings.clear();
      await listsReady();

      final route = (await routeToBob(peerOnly: true))!;

      expect(devices(route.targets), [4, 5]);
      expect(route.siblings, isEmpty);
      expect(route.addressed, isNull);
    });

    test('a paused device is left out until its probe is due, then gets '
        'one probe', () async {
      final t0 = DateTime.utc(2026, 12, 17, 12);
      await listsReady();
      withClock(
        Clock.fixed(t0),
        () => frames.noteAnswer(bob, 5, BoxSendOutcome.full),
      );

      final early = await withClock(
        Clock.fixed(t0.add(const Duration(minutes: 30))),
        routeToBob,
      );
      final probe = await withClock(
        Clock.fixed(t0.add(const Duration(hours: 2))),
        routeToBob,
      );
      final after = await withClock(
        Clock.fixed(t0.add(const Duration(hours: 2))),
        routeToBob,
      );

      expect(devices(early!.targets), [4]);
      expect(devices(probe!.targets), [4, 5]);
      expect(devices(after!.targets), [4]);
    });

    test("receipts and typing never spend a paused device's probe", () async {
      final t0 = DateTime.utc(2026, 12, 17, 12);
      await listsReady();
      withClock(
        Clock.fixed(t0),
        () => frames.noteAnswer(bob, 5, BoxSendOutcome.full),
      );
      final due = t0.add(const Duration(hours: 2));

      final signal = await withClock(
        Clock.fixed(due),
        () => routeToBob(peerOnly: true),
      );
      final message = await withClock(Clock.fixed(due), routeToBob);

      expect(devices(signal!.targets), [4]);
      expect(devices(message!.targets), [4, 5]);
    });

    test('with every peer device paused no sibling probe is spent', () async {
      final t0 = DateTime.utc(2026, 12, 17, 12);
      await listsReady();
      withClock(
        Clock.fixed(t0),
        () => frames.noteAnswer(own, sibling, BoxSendOutcome.full),
      );
      withClock(Clock.fixed(t0.add(const Duration(minutes: 90))), () {
        frames
          ..noteAnswer(bob, 4, BoxSendOutcome.full)
          ..noteAnswer(bob, 5, BoxSendOutcome.full);
      });
      // The sibling's probe is due, Bob's devices' are not.
      final at = t0.add(const Duration(hours: 2));

      final none = await withClock(Clock.fixed(at), routeToBob);
      frames.noteAnswer(bob, 4, BoxSendOutcome.taken);
      final next = await withClock(Clock.fixed(at), routeToBob);

      expect(none!.targets, isEmpty);
      expect(none.siblings, isEmpty);
      expect(devices(next!.siblings), [sibling]);
    });
  });

  group('permit and seal', () {
    test('this device says it relays only on a confirmed device id and while '
        'every live sibling reads relays', () {
      final none = frames.vouchesRelay;
      alive.relays.add(sibling);
      final all = frames.vouchesRelay;
      encryption.confirmed = false;

      expect(none, isFalse);
      expect(all, isTrue);
      expect(frames.vouchesRelay, isFalse);
    });

    test('a calm hold closes the permit', () {
      holdCalmly(bob);

      expect(frames.permitFor(bob), isNull);
    });

    test('a closed gate seals nothing', () async {
      await listsReady();
      final route = (await routeToBob())!;
      box.gateClosed = true;

      final sealed = await frames.seal(
        route,
        peer: bob,
        json: json,
        copyJson: copyJson,
      );

      expect(sealed.failure, SealFailure.calmHeld);
      expect(sealed.frames, isEmpty);
      expect(encryption.encryptCalls, isEmpty);
    });

    test('every session is checked before anything is encrypted', () async {
      await listsReady();
      final route = (await routeToBob())!;
      encryption.sessions.remove((bob, 5));

      final sealed = await frames.seal(
        route,
        peer: bob,
        json: json,
        copyJson: copyJson,
      );

      expect(sealed.failure, SealFailure.noSession);
      expect(sealed.detail, {'userId': bob, 'device': 5});
      expect(encryption.encryptCalls, isEmpty);
    });

    test('a session with a rebuild pending is not usable', () async {
      encryption.markSessionRebuild(bob, deviceId: 4);

      expect(await frames.sessionUsable(bob, 4), isFalse);
      expect(await frames.sessionUsable(bob, 5), isTrue);
      expect(await frames.sessionUsable(bob, 6), isFalse);
    });

    test('the peer frames come first and say whom the sender addressed; '
        'each sibling gets the sent copy as it is', () async {
      box.addresses[bob] = {4: address(bob, 4, relays: true)};
      await listsReady();
      final route = (await routeToBob())!;

      final sealed = await frames.seal(
        route,
        peer: bob,
        json: json,
        copyJson: copyJson,
      );

      expect(sealed.failure, isNull);
      expect(devices([for (final (to, _) in sealed.frames) to]), [
        4,
        sibling,
      ]);
      expect(body(sealed.frames[0].$2), '{"ad":[4],"t":"msg","c":"hi"}');
      expect(body(sealed.frames[1].$2), copyJson);
      expect(encryption.encryptCalls, [(bob, 4), (own, sibling)]);
    });

    test('one Signal message over one frame fails the whole send', () async {
      await listsReady();
      final route = (await routeToBob())!;
      encryption.oversize.add(5);

      final sealed = await frames.seal(
        route,
        peer: bob,
        json: json,
        copyJson: copyJson,
      );

      expect(sealed.failure, SealFailure.tooLong);
    });
  });

  group('deliver and pause', () {
    Future<Sealed> sealToBob() async {
      await listsReady();
      final route = (await routeToBob())!;
      return frames.seal(route, peer: bob, json: json, copyJson: copyJson);
    }

    test('a full queue pauses its device, ours under our own account; the '
        'answers come back in frame order', () async {
      final sealed = await sealToBob();
      box.full.addAll({5, sibling});

      final answers = await frames.deliver(
        box,
        bob,
        sealed.frames,
        peerFrames: 2,
        message: true,
        permit: sealed.permit,
      );

      expect(answers, [
        BoxSendOutcome.taken,
        BoxSendOutcome.full,
        BoxSendOutcome.full,
      ]);
      expect(frames.isPaused(bob, 5), isTrue);
      expect(frames.isPaused(own, sibling), isTrue);
      expect(frames.isPaused(bob, 4), isFalse);
      expect(frames.isPaused(bob, sibling), isFalse);
    });

    test(
      'a delivery that throws is a frame not taken; the others stand',
      () async {
        final sealed = await sealToBob();
        box.throwFor.add(4);

        final answers = await frames.deliver(
          box,
          bob,
          sealed.frames,
          peerFrames: 2,
          message: true,
          permit: sealed.permit,
        );

        expect(answers, [
          BoxSendOutcome.notSent,
          BoxSendOutcome.taken,
          BoxSendOutcome.taken,
        ]);
      },
    );

    test("a message's peer frames may wake the device; its sent copies and "
        "every action's frames are quiet", () async {
      final sealed = await sealToBob();

      await frames.deliver(
        box,
        bob,
        sealed.frames,
        peerFrames: 2,
        message: true,
        permit: sealed.permit,
      );
      await frames.deliver(
        box,
        bob,
        sealed.frames,
        peerFrames: 2,
        message: false,
        permit: sealed.permit,
      );

      expect(
        [for (final (_, mode) in box.modes) mode],
        [
          null,
          null,
          BoxSendMode.quiet,
          BoxSendMode.quiet,
          BoxSendMode.quiet,
          BoxSendMode.quiet,
        ],
      );
    });

    test("a friend's frame goes through the gate under the permit; a "
        "sibling's never does", () async {
      final sealed = await sealToBob();

      await frames.deliver(
        box,
        bob,
        sealed.frames,
        peerFrames: 2,
        message: true,
        permit: sealed.permit,
      );

      expect(box.gated, [4, 5]);
    });

    test('a frame taken ends a pause', () {
      frames
        ..noteAnswer(bob, 5, BoxSendOutcome.full)
        ..noteAnswer(bob, 5, BoxSendOutcome.taken);

      expect(frames.isPaused(bob, 5), isFalse);
      expect(frames.resume(bob, 5), isFalse);
    });

    test('an answer that never came neither pauses a device nor ends its '
        'pause (F5)', () {
      frames.noteAnswer(bob, 5, BoxSendOutcome.unknown);
      expect(frames.isPaused(bob, 5), isFalse);

      frames
        ..noteAnswer(bob, 5, BoxSendOutcome.full)
        ..noteAnswer(bob, 5, BoxSendOutcome.unknown);
      expect(frames.isPaused(bob, 5), isTrue);
    });

    test('a frame heard from a paused device ends its pause', () {
      frames.noteAnswer(bob, 5, BoxSendOutcome.full);

      expect(frames.resume(bob, 5), isTrue);
      expect(frames.isPaused(bob, 5), isFalse);
    });

    test('a sign-out and a dispose forget the pause; a fresh connect keeps '
        'it', () {
      frames
        ..noteAnswer(bob, 5, BoxSendOutcome.full)
        ..reset(SendReset.freshConnect);
      final afterFresh = frames.isPaused(bob, 5);
      frames.reset(SendReset.signOut);
      final afterSignOut = frames.isPaused(bob, 5);
      frames
        ..noteAnswer(bob, 5, BoxSendOutcome.full)
        ..reset(SendReset.dispose);

      expect(afterFresh, isTrue);
      expect(afterSignOut, isFalse);
      expect(frames.isPaused(bob, 5), isFalse);
    });
  });
}

/// Signal faked as the send harness does, with the own device id's
/// confirmation as a switch.
class _Encryption extends ScriptedSendEncryption {
  _Encryption(super.store);

  bool confirmed = true;

  @override
  bool get ownDeviceIdConfirmed => confirmed;
}

/// The siblings known to read `relay`; no `alive` pass ever starts.
class _Alive implements BoxSiblingAlive {
  final Set<int> relays = {};

  @override
  bool allReadRelays(Iterable<int> siblings) => siblings.every(relays.contains);

  @override
  bool beginPass() => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The shell's box, plus deliveries that throw and a record of the frames
/// that went through the friend gate.
class _Box extends ShellBox {
  /// Devices whose delivery throws.
  final Set<int> throwFor = {};

  /// Devices whose frame went through the gate, in order.
  final List<int> gated = [];

  @override
  Future<BoxSendOutcome> deliver(
    ContactOutbound to,
    Uint8List body, {
    BoxSendMode? mode,
  }) async {
    if (throwFor.contains(to.peerDeviceId)) {
      throw StateError('socket gone');
    }
    return super.deliver(to, body, mode: mode);
  }

  @override
  Future<BoxSendOutcome> deliverFriend(
    ContactOutbound to,
    Uint8List body, {
    BoxSendMode? mode,
    FriendPermit? permit,
  }) {
    gated.add(to.peerDeviceId);
    return super.deliverFriend(to, body, mode: mode, permit: permit);
  }
}

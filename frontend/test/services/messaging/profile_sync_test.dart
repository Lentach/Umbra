import 'dart:async';

import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/services/box/box_device_list_refresh.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/messaging/account_scope.dart';
import 'package:fireplace/services/messaging/box_link_holder.dart';
import 'package:fireplace/services/messaging/box_link_slot.dart';
import 'package:fireplace/services/messaging/calm_holds.dart';
import 'package:fireplace/services/messaging/chat_directory.dart';
import 'package:fireplace/services/messaging/frame_sender.dart';
import 'package:fireplace/services/messaging/profile_sync.dart';
import 'package:fireplace/services/messaging/signal_port.dart';
import 'package:fireplace/services/profile/profile_photos.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/box_send_fakes.dart';
import '../../support/contact_seed.dart';
import '../../support/profile_photo_fakes.dart';
import '../../support/profile_sync_fakes.dart';

/// The profile sync's rules (PR 2.2-3 of the messaging refactor, release-2
/// design §4): the own photo's change, the weekly upload and the `profile`
/// frames still owed to friends and siblings (decision 138). Each test is
/// red under a recorded mutant (`scripts/messaging-mutants.mjs`, ids Q01 to
/// Q19).
///
/// This device is device 1 of account 1, with one sibling, device 3. Bob
/// (2), a friend, has devices 4 and 5.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const own = 1;
  const sibling = 3;
  const bob = 2;

  late ProfileBox box;
  late ProfileEncryption encryption;
  late CountingPhotos photos;
  late ProfileSync profile;

  /// The shell is gone.
  late void Function() dispose;

  /// How far the photos' clock is from now: when a photo is stamped made.
  var photoClock = Duration.zero;

  ContactOutbound address(int user, int device) => ContactOutbound(
    peerDeviceId: device,
    sid: 'sid-$user-$device',
    sealPub: 'seal-$user-$device',
    idk: null,
  );

  Future<void> settle() async {
    for (var i = 0; i < 60; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  /// The devices a profile frame went to, in order.
  List<int> profileTo() => [
    for (final d in box.delivered)
      if (profileRefOf(d.$2) != null) d.$1.peerDeviceId,
  ];

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final service = EncryptionService();
    await service.initialize(
      own,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    await service.markBoxListsReady(DateTime.now().millisecondsSinceEpoch);
    encryption = ProfileEncryption(service);
    encryption.lists
      ..[own] = enrolledList([1, sibling])
      ..[bob] = enrolledList([4, 5]);
    encryption.sessions.addAll({(own, sibling), (bob, 4), (bob, 5)});
    box = ProfileBox();
    box.addresses[bob] = {4: address(bob, 4), 5: address(bob, 5)};
    box.siblings[sibling] = address(own, sibling);
    final store = await openContactStore([
      contactRecord(bob, 'bob', ContactState.friend),
    ], resetPrefs: false);
    photoClock = Duration.zero;
    photos = await profilePhotosOver(
      store,
      box,
      now: () => DateTime.now().add(photoClock),
    );

    final account = AccountScope()..userId = own;
    final links = BoxLinkHolder()
      ..attach(BoxLinks(outbox: box, profilePhotos: photos), alive: null);
    final signal = EncryptionSignalPort()..provider = encryption;
    final frames = FrameSender(
      account: account,
      signal: signal,
      chats: ConversationsChatDirectory()
        ..provider = (ConversationsProvider()..setCurrentUserId(own)),
      holds: CalmHolds(),
      box: links,
      lists: BoxDeviceListRefresh(
        users: () => [own, ...box.coveredPeers()],
        fetch: (_) async {},
      ),
    );
    final seals = ProfileSeals(
      account: account,
      signal: signal,
      frames: frames,
    );
    profile = BoxProfileSync(
      account: account,
      signal: signal,
      box: links,
      frames: frames,
      sealOwn: seals.own,
      ownDevices: seals.ownDevices,
      sealFriend: seals.friend,
    );
    dispose = account.dispose;
    profile.scale = (picked) async => picked;
  });

  tearDown(() => dispose());

  group('a change of the own photo', () {
    test(
      'goes as one quiet frame to every live friend device and sibling, '
      'and the debt is cleared: this device itself is no one to tell',
      () async {
        expect(await profile.setOwn(fakeJpeg(1)), ProfilePhotoOutcome.done);
        await settle();

        expect(profileTo()..sort(), [sibling, 4, 5]);
        expect(box.modes.map((m) => m.$2), everyElement(BoxSendMode.quiet));
        expect(photos.ownPending, isFalse);
      },
    );

    test("a sibling's frame is sealed for our own device and goes without a "
        "permit; a friend's goes under one", () async {
      await profile.setOwn(fakeJpeg(2));
      await settle();

      expect(box.handed.toSet(), {(sibling, false), (4, true), (5, true)});
    });

    test('a removal tells every device a cleared reference, and a change '
        'that lands during an announce gets one more pass', () async {
      box.hold = Completer<void>();
      await profile.setOwn(fakeJpeg(3));
      await settle();
      expect(box.delivered, hasLength(1), reason: 'held at its first frame');

      expect(await profile.removeOwn(), ProfilePhotoOutcome.done);
      await settle();
      box.hold!.complete();
      box.hold = null;
      await settle();

      final cleared = [
        for (final d in box.delivered)
          if (profileRefOf(d.$2)?.isCleared ?? false) d.$1.peerDeviceId,
      ]..sort();
      expect(cleared, [sibling, 4, 5]);
      expect(photos.ownPending, isFalse);
    });

    test('a reference nobody could be told of for 14 days is let go: no '
        'frame, no debt', () async {
      photoClock = const Duration(days: -15);

      await profile.setOwn(fakeJpeg(4));
      await settle();

      expect(profileTo(), isEmpty);
      expect(photos.ownPending, isFalse);
    });
  });

  group('the frames still owed', () {
    test('a device that took the frame is not sent it again on the next '
        'pass; one that refused it is', () async {
      box.refuse.add(5);
      await profile.setOwn(fakeJpeg(5));
      await settle();
      expect(photos.ownPending, isTrue);
      box
        ..delivered.clear()
        ..refuse.clear();

      await profile.sync();
      await settle();

      expect(profileTo(), [5]);
      expect(photos.ownPending, isFalse);
    });

    test('a device whose queue answered full is paused: the next pass skips '
        'it', () async {
      box.full.add(5);
      await profile.setOwn(fakeJpeg(6));
      await settle();
      box.delivered.clear();

      await profile.sync();
      await settle();

      expect(profileTo(), isEmpty);
      expect(photos.ownPending, isTrue);
    });

    test('a sync asked during a sync runs one more pass', () async {
      encryption.sessions.remove((bob, 4));
      box.refuse.add(5);
      await profile.setOwn(fakeJpeg(7));
      await settle();
      box
        ..refuse.clear()
        ..delivered.clear()
        ..hold = Completer<void>();

      final first = profile.sync();
      await settle();
      expect(profileTo(), [5], reason: 'held at the frame to device 5');
      encryption.sessions.add((bob, 4));
      unawaited(profile.sync());
      box.hold!.complete();
      box.hold = null;
      await first;
      await settle();

      expect(profileTo()..sort(), [4, 5]);
      expect(photos.ownPending, isFalse);
    });

    test(
      'a sync while E2E is not ready does nothing; the next one runs',
      () async {
        await profile.setOwn(fakeJpeg(8));
        await settle();
        expect(box.uploads, hasLength(1));
        photoClock = const Duration(days: 8);
        encryption.ready = false;

        await profile.sync();
        await settle();
        expect(box.uploads, hasLength(1), reason: 'no weekly upload');

        encryption.ready = true;
        await profile.sync();
        await settle();
        expect(box.uploads, hasLength(2));
      },
    );

    test('a sync after the shell is gone sends nothing', () async {
      box.refuse.addAll({sibling, 5});
      await profile.setOwn(fakeJpeg(9));
      await settle();
      box
        ..refuse.clear()
        ..delivered.clear();

      dispose();
      await profile.sync();
      await settle();

      expect(profileTo(), isEmpty);
    });

    test('the files of held references are looked for once, until a fresh '
        'connect or a sign-out', () async {
      await profile.sync();
      await settle();
      await profile.sync();
      await settle();
      expect(photos.fetchMissingCalls, 1);

      profile.reset(ProfileReset.freshConnect);
      await profile.sync();
      await settle();
      expect(photos.fetchMissingCalls, 2);

      profile.reset(ProfileReset.signOut);
      await profile.sync();
      await settle();
      expect(photos.fetchMissingCalls, 3);
    });

    test('a fresh connect and a sign-out forget which devices took the '
        'frame', () async {
      box.refuse.add(5);
      await profile.setOwn(fakeJpeg(10));
      await settle();

      for (final kind in ProfileReset.values) {
        box.delivered.clear();
        profile.reset(kind);
        await profile.sync();
        await settle();
        expect(profileTo()..sort(), [sibling, 4, 5], reason: '$kind');
      }
    });
  });

  group('before a request or an accept carries the own profile', () {
    test('a photo older than a week is made again and announced', () async {
      await profile.setOwn(fakeJpeg(11));
      await settle();
      final before = photos.own!.rev;
      photoClock = const Duration(days: 8);
      box.delivered.clear();

      await profile.refreshIfStale();
      await settle();

      expect(box.uploads, hasLength(2));
      expect(photos.own!.rev, greaterThan(before));
      expect(
        {
          for (final d in box.delivered)
            if (profileRefOf(d.$2)?.rev == photos.own!.rev) d.$1.peerDeviceId,
        },
        {sibling, 4, 5},
      );
    });

    test('a refresh that throws never fails its caller', () async {
      photos.refreshError = StateError('store closed');

      await expectLater(profile.refreshIfStale(), completes);
    });
  });
}

import 'dart:async';
import 'dart:convert';

import 'package:fireplace/services/box/box_sibling_alive.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/device_list/device_list_cache.dart';
import 'package:fireplace/services/device_list/device_list_canonical.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/messaging/account_scope.dart';
import 'package:fireplace/services/messaging/box_link_holder.dart';
import 'package:fireplace/services/messaging/box_link_slot.dart';
import 'package:fireplace/services/messaging/calm_holds.dart';
import 'package:fireplace/services/messaging/chat_directory.dart';
import 'package:fireplace/services/messaging/device_lists.dart';
import 'package:fireplace/services/messaging/device_seals.dart';
import 'package:fireplace/services/messaging/frame_sender.dart';
import 'package:fireplace/services/messaging/sibling_alive.dart';
import 'package:fireplace/services/messaging/signal_port.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/box_send_fakes.dart';
import '../../support/contact_seed.dart';
import '../../support/device_module_fakes.dart';

/// [DeviceEncryption] on the device [self], with devices whose session cannot
/// be looked at.
class _AliveEncryption extends DeviceEncryption {
  _AliveEncryption(super.store);

  int self = 1;

  @override
  int get ownDeviceId => self;

  final Set<int> unreadable = {};

  @override
  Future<bool> hasSessionWith(int peerUserId, {int deviceId = 1}) =>
      unreadable.contains(deviceId)
      ? Future.error(StateError('no session store'))
      : super.hasSessionWith(peerUserId, deviceId: deviceId);
}

/// [BoxSiblingAlive] that keeps each note that a sibling reads relays, and
/// which siblings each pass wrote down.
class _Presence extends BoxSiblingAlive {
  _Presence({required super.store, required super.now});

  final List<int> readers = [];
  final List<Set<int>> passes = [];

  @override
  Future<bool> known(Set<int> siblings) {
    passes.add(siblings);
    return super.known(siblings);
  }

  @override
  Future<bool> readsRelays(int deviceId) {
    readers.add(deviceId);
    return super.readsRelays(deviceId);
  }
}

/// The rules of the `alive` frames between this account's own devices (PR
/// 2.4-3 of the messaging refactor, release-4 design §3; owner decisions 101 B
/// and 103): who gets one and when, what is remembered of a device that was
/// heard, and whom the primary asks the person to unlink. Each test is red
/// under a recorded mutant (`scripts/messaging-mutants.mjs`, ids SA).
///
/// This device is device 1 of account 5, its primary. The others: device 2,
/// named Laptop, and device 3, without a name.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const own = 5;
  const bob = 2;
  const laptop = 2;
  const tablet = 3;
  const silence = Duration(days: 31);

  late SiblingAlive alive;
  late _AliveEncryption encryption;
  late DeviceBox box;
  late _Presence presence;
  late ContactStore store;
  late DateTime now;

  /// Whom the line asked about each time the shell was told to draw.
  late List<int?> drawn;

  /// A connect looks our own list up.
  late void Function() refresh;

  /// The shell is gone.
  late void Function() dispose;

  /// Our own list [version]: the devices [live].
  VerifiedDeviceList ownList(int version, List<int> live) =>
      VerifiedDeviceList.enrolled(
        version: version,
        listHash: 'hash-$version',
        devices: [
          for (final id in [1, laptop, tablet])
            DeviceListEntry(
              deviceId: id,
              platform: 'ios',
              addedAtMs: 0,
              name: id == laptop ? 'Laptop' : null,
              revokedAtMs: live.contains(id) ? null : 1,
            ),
        ],
      );

  Future<void> settle() async {
    for (var i = 0; i < 60; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    await store.settled;
  }

  setUp(() async {
    store = await openContactStore([], selfId: own);
    now = DateTime.utc(2026, 12, 22, 12);
    presence = _Presence(store: store, now: () => now);
    encryption = _AliveEncryption(EncryptionService())
      ..lists[own] = ownList(3, [1, laptop, tablet])
      ..lists[bob] = enrolledList([4])
      ..sessions.addAll({(own, laptop), (own, tablet), (bob, 4)});
    // A friend's address: only then a connect looks lists up.
    box = DeviceBox()
      ..addresses[bob] = {4: boxAddress(4)}
      ..siblings.addAll({
        laptop: boxAddress(laptop),
        tablet: boxAddress(tablet),
      });
    final account = AccountScope()..userId = own;
    final signal = EncryptionSignalPort()..provider = encryption;
    final chats = ConversationsChatDirectory();
    final links = BoxLinkHolder()
      ..attach(BoxLinks(outbox: box), alive: presence);
    final lists = BoxDeviceLists(
      account: account,
      signal: signal,
      source: signal,
      box: links,
      chats: chats,
    );
    final frames = FrameSender(
      account: account,
      signal: signal,
      chats: chats,
      holds: CalmHolds(),
      box: links,
      lists: lists,
    );
    final seals = SignalDeviceSeals(
      account: account,
      signal: signal,
      source: signal,
      box: links,
      frames: frames,
      lists: lists,
    );
    alive = QuietSiblingAlive(
      account: account,
      signal: signal,
      box: links,
      lists: lists,
      frames: frames,
      seals: seals,
    );
    drawn = [];
    alive.changed.listen(() => drawn.add(alive.toUnlink?.deviceId));
    refresh = lists.refresh;
    dispose = () {
      account.dispose();
      lists.reset(ListReset.dispose);
    };
  });

  tearDown(() async {
    await settle();
    dispose();
  });

  /// The devices an `alive` was handed to since the last look.
  List<int> sent() {
    final devices = [
      for (final (to, frame) in box.delivered)
        if (utf8.decode(frame.signal) == jsonEncode(E2eEnvelope.buildAlive()))
          to.peerDeviceId,
    ];
    box.delivered.clear();
    return devices;
  }

  /// One whole pass, and the devices it wrote to.
  Future<List<int>> pass() async {
    await alive.pass();
    return sent();
  }

  group('a pass', () {
    test('gives each live device of ours a quiet alive, once a day', () async {
      expect(await pass(), [laptop, tablet]);
      expect(box.modes.map((m) => m.$2), [
        BoxSendMode.quiet,
        BoxSendMode.quiet,
      ]);

      now = now.add(kSiblingAliveEvery - const Duration(minutes: 1));
      expect(await pass(), isEmpty);
      now = now.add(const Duration(minutes: 1));
      expect(await pass(), [laptop, tablet]);
    });

    test('leaves out a device with no queue, no session or revoked, and builds '
        'no session', () async {
      box.siblings.remove(laptop);
      encryption.sessions.remove((own, tablet));
      expect(await pass(), isEmpty);
      expect(encryption.bundleFetches, isEmpty);

      box.siblings[laptop] = boxAddress(laptop);
      encryption
        ..sessions.add((own, tablet))
        ..lists[own] = ownList(4, [1, laptop]);
      expect(await pass(), [laptop]);
    });

    test('runs alone, and once it ended the next one runs', () async {
      final answered = box.hold = Completer<void>();
      final first = alive.pass();
      await settle();
      await alive.pass();
      answered.complete();
      await first;
      expect(sent(), [laptop, tablet]);

      now = now.add(kSiblingAliveEvery);
      expect(await pass(), [laptop, tablet]);
    });

    test('waits for this connect to look our own list up: a device revoked '
        'meanwhile gets nothing', () async {
      encryption.served[own] = ownList(4, [1, laptop]);
      final looked = encryption.holdFor[own] = Completer<void>();
      refresh();
      final done = alive.pass();
      await settle();
      expect(sent(), isEmpty);

      looked.complete();
      await done;
      await settle();

      expect(sent(), [laptop]);
    });

    test('goes on when that lookup failed: the list held decides', () async {
      encryption.unverifiable.add(own);
      final looked = encryption.holdFor[own] = Completer<void>();
      refresh();
      final done = alive.pass();
      looked.complete();
      await done;
      await settle();

      expect(sent(), [laptop, tablet]);
    });

    test('owes it again to a device that did not take it, and leaves one whose '
        'queue was full alone', () async {
      box
        ..refuse.add(laptop)
        ..full.add(tablet);
      expect(await pass(), [laptop, tablet]);
      expect(presence.aliveDue([laptop, tablet]), [laptop]);

      box
        ..refuse.clear()
        ..full.clear();
      expect(await pass(), [laptop]);
      now = now.add(kSiblingAliveEvery);
      expect(await pass(), [laptop], reason: 'the tablet is paused');
    });

    test('goes on to the next device when one fails', () async {
      encryption.unreadable.add(laptop);

      expect(await pass(), [tablet]);
    });

    test('sends nothing while what it sent could not be remembered', () async {
      store.close();

      expect(await pass(), isEmpty);
    });

    test('that waited for the list while the shell went writes nothing '
        'down', () async {
      final looked = encryption.holdFor[own] = Completer<void>();
      refresh();
      final done = alive.pass();
      dispose();
      looked.complete();
      await done;
      await settle();

      expect(presence.passes, isEmpty);
      expect(sent(), isEmpty);
    });

    test('stops at the device it wrote to while the shell went, and draws '
        'nothing', () async {
      await pass();
      now = now.add(silence);
      final answered = box.hold = Completer<void>();
      final done = alive.pass();
      await settle();
      encryption.lists[own] = ownList(4, [1, tablet]);
      dispose();
      drawn.clear();
      answered.complete();
      await done;

      expect(sent(), [laptop]);
      expect(drawn, isEmpty);
    });

    test('has the line drawn again when it asks about another device after it, '
        'and only then', () async {
      await pass();
      now = now.add(silence);
      expect(alive.toUnlink?.deviceId, laptop);
      drawn.clear();
      await pass();
      expect(drawn, isEmpty);

      now = now.add(kSiblingAliveEvery);
      final answered = box.hold = Completer<void>();
      final done = alive.pass();
      await settle();
      encryption.lists[own] = ownList(4, [1, tablet]);
      answered.complete();
      await done;

      expect(drawn, [tablet]);
    });
  });

  group('the question whom to unlink', () {
    setUp(() async {
      await pass();
      expect(alive.toUnlink, isNull, reason: 'both were first known just now');
      now = now.add(silence);
    });

    test('names a device silent for a month as the Devices screen does; kept, '
        'it is asked about no more and the next one is', () async {
      expect(alive.toUnlink, (deviceId: laptop, name: 'Laptop'));

      drawn.clear();
      await alive.keep(laptop);

      expect(drawn, [tablet]);
      expect(alive.toUnlink, (deviceId: tablet, name: 'ios · #3'));
    });

    test('is not asked on a device that is not the primary', () {
      encryption.self = laptop;

      expect(alive.toUnlink, isNull);
    });

    test('is not asked while this device may be another one than it thinks, '
        'cannot read, or holds no list', () async {
      encryption.idConfirmed = false;
      expect(alive.toUnlink, isNull);

      encryption
        ..idConfirmed = true
        ..ready = false;
      expect(alive.toUnlink, isNull);

      encryption
        ..ready = true
        ..lists.remove(own);
      expect(alive.toUnlink, isNull);
    });

    test('ends when that device is heard; another one heard draws '
        'nothing', () async {
      drawn.clear();
      alive.heard(tablet);
      await settle();
      expect(drawn, isEmpty);
      expect(alive.lastHeard(tablet), now);

      alive.heard(laptop);
      await settle();
      expect(drawn, [null]);
      expect(alive.lastHeard(laptop), now);
    });

    test('a shell that is gone is told nothing', () async {
      final kept = alive.keep(tablet);
      alive.heard(laptop);
      dispose();
      drawn.clear();

      await kept;
      await settle();

      expect(drawn, isEmpty);
    });
  });

  test('that a device reads relays is written once', () async {
    alive.readsRelays(laptop);
    await settle();
    alive.readsRelays(laptop);
    await settle();

    expect(presence.readers, [laptop]);
  });
}

import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/services/box/box_device_pause.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/messaging/box_link_slot.dart';
import 'package:fireplace/services/messaging/read_chains.dart';
import 'package:fireplace/services/messaging/sibling_relay.dart';
import 'package:fireplace/utils/e2e_diag_log.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:fireplace/utils/e2e_persistent_diag.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/box_send_fakes.dart';
import '../../support/contact_seed.dart';
import '../../support/device_module_fakes.dart';

/// [DeviceEncryption] with devices whose seal always fails, and a look for a
/// session that can take its time.
class _RelayEncryption extends DeviceEncryption {
  _RelayEncryption(super.store);

  final Set<int> broken = {};
  Completer<void>? sessionHold;

  @override
  Future<bool> hasSessionWith(int peerUserId, {int deviceId = 1}) async {
    await sessionHold?.future;
    return super.hasSessionWith(peerUserId, deviceId: deviceId);
  }

  @override
  Future<String> encrypt(
    int recipientId,
    String plaintext, {
    int deviceId = 1,
    bool Function(String? remoteIdentity)? admit,
  }) => broken.contains(deviceId)
      ? Future.error(StateError('no seal'))
      : super.encrypt(recipientId, plaintext, deviceId: deviceId, admit: admit);
}

/// [DeviceFriendLink] that keeps what each friend device was noted to do.
class _RelayFriendLink extends DeviceFriendLink {
  /// Every note written, as (friend, device, whether it relays).
  final List<(int, int, bool)> noted = [];

  @override
  Future<void> friendRelays(
    int userId,
    int deviceId, {
    required bool relays,
  }) async => noted.add((userId, deviceId, relays));
}

/// The relay's rules (PR 2.4-3 of the messaging refactor, release-4 design §3;
/// owner decision 101 A): what a friend sent that not every device of ours was
/// addressed with goes on to the ones he missed, and what is noted of the
/// devices that do the same. Each test is red under a recorded mutant
/// (`scripts/messaging-mutants.mjs`, ids SR).
///
/// This device is device 1 of account 5, whose other live devices are 3 and 6;
/// device 7 was revoked. Bob (2) writes from his device 4.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const own = 5;
  const tablet = 3;
  const laptop = 6;
  const revoked = 7;
  const bob = 2;
  const phone = 4;

  late SiblingRelay relay;
  late ReadChains chains;
  late _RelayEncryption encryption;
  late DeviceBox box;
  late _RelayFriendLink link;

  setUp(() async {
    encryption = _RelayEncryption(EncryptionService())
      ..lists[own] = deviceList(3, [1, tablet, laptop], revoked: [revoked])
      ..sessions.addAll({
        for (final d in [tablet, laptop, revoked]) (own, d),
      });
    box = DeviceBox()
      ..siblings.addAll({
        for (final d in [tablet, laptop, revoked]) d: boxAddress(d),
      });
    link = _RelayFriendLink();
    final ground = DeviceGround(
      own: own,
      encryption: encryption,
      links: BoxLinks(outbox: box, friends: link),
    );
    relay = BoxSiblingRelay(
      account: ground.account,
      signal: ground.signal,
      box: ground.box,
      frames: ground.frames,
      seals: ground.seals,
      chains: chains = ZonedReadChains(),
    );
    E2eDiagLog.clear();
    await E2ePersistentDiag.clear();
  });

  Future<void> settle() async {
    for (var i = 0; i < 40; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  /// [envelope] as Bob's phone sealed it for us, naming the devices [to] of
  /// ours he could address (null: he could address each).
  String sealed(Map<String, dynamic> envelope, {List<int>? to}) =>
      E2eEnvelope.toFriend(jsonEncode(envelope), relays: true, addressed: to);

  final hello = E2eEnvelope.build('hello', msgId: 'wire-bob-0001');

  final frame = MessageModel(
    id: 7,
    content: '',
    senderId: bob,
    senderUsername: 'bob',
    conversationId: 10,
    createdAt: DateTime.utc(2026),
    originDeviceId: phone,
  );

  /// Bob's message was read here.
  Future<void> message({List<int>? to}) async {
    final text = sealed(hello, to: to);
    relay.message(frame, E2eEnvelope.parse(text), text);
    await settle();
  }

  /// The devices each frame went to so far.
  List<int> sentTo() => [for (final (to, _) in box.delivered) to.peerDeviceId];

  /// What the log a person can copy later says a device did not get, and why.
  List<String> missed() => [
    for (final line in E2ePersistentDiag.entries)
      if (line.contains(' BOX_RELAY_FAILED | ')) line.split(' | ').last,
  ];

  group('what a friend device says of relaying', () {
    ContactRecord bobWith(List<ContactOutbound> addresses) =>
        contactRecord(bob, 'bob', ContactState.friend).copyWith(
          outbound: addresses,
        );

    test('is written when it changes, not when it is said again', () {
      link.contacts[bob] = bobWith([boxAddress(phone)]);

      relay.noteFriend(bob, phone, relays: false);
      expect(link.noted, isEmpty);

      relay.noteFriend(bob, phone, relays: true);
      expect(link.noted, [(bob, phone, true)]);
    });

    test('is written for a device that gave us no address yet, so the queue it '
        'hands over keeps its word', () {
      link.contacts[bob] = bobWith([boxAddress(9)]);

      relay.noteFriend(bob, phone, relays: false);

      expect(link.noted, [(bob, phone, false)]);
    });

    test('is read from a handoff too; one that does not parse says '
        'nothing', () {
      relay
        ..noteFriendIn(bob, phone, 'no envelope')
        ..noteFriendIn(
          bob,
          phone,
          sealed(E2eEnvelope.buildQueueHandoff(sid: 's', sealPub: 'p')),
        );

      expect(link.noted, [(bob, phone, true)]);
    });
  });

  group("a friend's message", () {
    test('goes on, as he sealed it, to each live device of ours he did not '
        'name; it wakes none', () async {
      await message(to: [1]);

      expect(sentTo(), [tablet, laptop]);
      final text = E2eEnvelope.buildRelay(
        user: bob,
        device: phone,
        envelope: sealed(hello, to: [1]),
      );
      expect(
        [for (final (_, frame) in box.delivered) utf8.decode(frame.signal)],
        [text, text],
      );
      expect(box.modes.map((m) => m.$2), [
        BoxSendMode.quiet,
        BoxSendMode.quiet,
      ]);
      expect(missed(), isEmpty);
    });

    test('does not go to a device he named', () async {
      await message(to: [1, tablet]);

      expect(sentTo(), [laptop]);
    });

    test('goes nowhere when he could address every device', () async {
      await message();

      expect(sentTo(), isEmpty);
    });

    test('never counts this device among the ones he missed', () async {
      await message(to: [tablet, laptop]);

      expect(sentTo(), isEmpty);
      expect(
        E2eDiagLog.entries.where((line) => line.contains('BOX_RELAY')),
        isEmpty,
      );
    });

    test('goes nowhere while our own list is not held, and none is looked '
        'up: that would tell the server when this account reads', () async {
      encryption.lists.remove(own);

      await message(to: [1]);

      expect(sentTo(), isEmpty);
      expect(encryption.fetches, isEmpty);
    });
  });

  group('a device that cannot be given the message is left out and on record, '
      'the other one gets it:', () {
    void leftOut(String why, void Function() prepare) {
      test(why, () async {
        prepare();

        await message(to: [1]);

        expect(sentTo(), [laptop]);
        expect(missed(), ['{peer: 2, device: 3, why: $why}']);
        expect(
          encryption.bundleFetches,
          isEmpty,
          reason: 'no session is built',
        );
      });
    }

    leftOut('no_session', () => encryption.sessions.remove((own, tablet)));
    leftOut('encrypt', () => encryption.broken.add(tablet));
    leftOut('too_long', () => encryption.oversize.add(tablet));

    test('no_self_queue', () async {
      box.siblings.remove(tablet);

      await message(to: [1]);

      expect(sentTo(), [laptop]);
      expect(
        E2eDiagLog.entries,
        contains(endsWith('{peer: 2, why: no_self_queue, devices: 1}')),
      );
    });
  });

  test('a device whose box did not take the message is on record, one whose '
      'queue is full is not', () async {
    box
      ..refuse.add(tablet)
      ..full.add(laptop);

    await message(to: [1]);

    expect(missed(), ['{peer: 2, device: 3, why: deliver}']);
  });

  group('a device whose queue was full', () {
    final start = DateTime.utc(2026, 12, 22);

    /// Runs [body] at [after] from the start.
    Future<void> at(Duration after, Future<void> Function() body) =>
        withClock(Clock.fixed(start.add(after)), body);

    setUp(() async {
      box.full.add(tablet);
      await at(Duration.zero, () => message(to: [1]));
      box
        ..full.clear()
        ..delivered.clear();
    });

    test('is left out until its next try is due', () async {
      await at(const Duration(minutes: 1), () => message(to: [1]));
      expect(sentTo(), [laptop]);
      expect(missed(), isEmpty);

      await at(kBoxPauseFirstProbeWait, () => message(to: [1]));
      expect(sentTo(), [laptop, tablet, laptop]);
    });

    test('keeps that try while it has no session', () async {
      encryption.sessions.remove((own, tablet));
      await at(kBoxPauseFirstProbeWait, () => message(to: [1]));
      expect(sentTo(), [laptop]);

      encryption.sessions.add((own, tablet));
      await at(kBoxPauseFirstProbeWait, () => message(to: [1]));
      expect(sentTo(), [laptop, tablet, laptop]);
    });
  });

  group('a read whose session ended (program §10 row 27)', () {
    test('sends nothing on: the devices here are those of the account signed '
        'in now', () async {
      await chains.run(bob, () async {
        chains.reset(ReadReset.signOut);
        await message(to: [1]);
      });

      expect(encryption.encryptCalls, isEmpty);
      expect(sentTo(), isEmpty);
    });

    test('while a session with our device was looked for seals nothing for '
        'it', () async {
      final looked = encryption.sessionHold = Completer<void>();
      await chains.run(bob, () => message(to: [1]));

      chains.reset(ReadReset.signOut);
      looked.complete();
      await settle();

      expect(encryption.encryptCalls, isEmpty);
      expect(sentTo(), isEmpty);
    });
  });

  group("a friend's action", () {
    /// Bob's [type] on message [of] of ours or his was read here.
    Future<void> action(String type, {required int of, List<int>? to}) async {
      final text = sealed(
        E2eEnvelope.buildAction(
          type,
          targetSender: of,
          targetWire: 'wire-target-01',
          sentAt: DateTime.utc(2026),
          emoji: type == E2eEnvelope.typeReact ? '👍' : null,
          on: type == E2eEnvelope.typeReact || type == E2eEnvelope.typePin
              ? true
              : null,
        ),
        to: to,
      );
      relay.action(frame, E2eEnvelope.parse(text), text);
      await settle();
    }

    test('goes on like his message: a reaction or a pin of any message, an '
        'edit or a delete of his own', () async {
      for (final (type, of) in [
        (E2eEnvelope.typeReact, own),
        (E2eEnvelope.typePin, own),
        (E2eEnvelope.typeEdit, bob),
        (E2eEnvelope.typeDelete, bob),
      ]) {
        box.delivered.clear();
        await action(type, of: of, to: [1, tablet]);
        expect(sentTo(), [laptop], reason: type);
      }
    });

    test('does not when it was not his to take: an edit or a delete of a '
        'message of ours', () async {
      await action(E2eEnvelope.typeEdit, of: own, to: [1]);
      await action(E2eEnvelope.typeDelete, of: own, to: [1]);

      expect(sentTo(), isEmpty);
    });
  });
}

import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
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
import 'package:fireplace/services/messaging/owed_frames.dart';
import 'package:fireplace/services/messaging/signal_port.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/box_send_fakes.dart';
import '../../support/chat_seed.dart';

/// The retry ladder's rules (PR 2.2-2 of the messaging refactor, release-2
/// design §3): the frames some device took and some did not are sent again
/// to the devices still owed them, from 30 s, then 2, 10 and 30 min (the
/// last repeats), until taken, 30 d, another account, or a sign-out. Each
/// test is red under a recorded mutant (`scripts/messaging-mutants.mjs`,
/// ids L01-L10).
///
/// This device is device 1 of account 1, with one sibling, device 3. Bob
/// (2) has devices 4 and 5, in chat 10.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const own = 1;
  const sibling = 3;
  const bob = 2;

  late ShellBox box;
  late OwedFrames owed;

  /// The shell is gone.
  late void Function() dispose;

  /// Account [user] is the one signed in now.
  late void Function(int user) signInAs;

  ContactOutbound address(int user, int device) => ContactOutbound(
    peerDeviceId: device,
    sid: 'sid-$user-$device',
    sealPub: 'seal-$user-$device',
    idk: null,
  );

  Future<void> settle() async {
    for (var i = 0; i < 40; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> setUpWith() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final service = EncryptionService();
    await service.initialize(
      own,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    await service.markBoxListsReady(DateTime.now().millisecondsSinceEpoch);
    final encryption = ScriptedSendEncryption(service);
    encryption.lists
      ..[own] = enrolledList([1, sibling])
      ..[bob] = enrolledList([4, 5]);
    encryption.sessions.addAll({(bob, 4), (bob, 5), (own, sibling)});
    box = ShellBox();
    box.addresses[bob] = {4: address(bob, 4), 5: address(bob, 5)};
    box.siblings[sibling] = address(own, sibling);
    final conversations = ConversationsProvider()..setCurrentUserId(own);
    seedConversations(conversations, [boxSendConversation()]);

    final account = AccountScope()..userId = own;
    final links = BoxLinkHolder()..attach(BoxLinks(outbox: box), alive: null);
    final lists = BoxDeviceListRefresh(
      users: () => [own, ...box.coveredPeers()],
      fetch: (_) async {},
    );
    final ladder = OwedFrameLadder(
      account: account,
      box: links,
      frames: FrameSender(
        account: account,
        signal: EncryptionSignalPort()..provider = encryption,
        chats: ConversationsChatDirectory()..provider = conversations,
        holds: CalmHolds(),
        box: links,
        lists: lists,
      ),
    );
    owed = ladder;
    dispose = () {
      account.dispose();
      ladder.reset(SendReset.dispose);
    };
    signInAs = (user) => account.userId = user;
    lists.refresh();
    await settle();
    box.delivered.clear();
    box.modes.clear();
  }

  setUp(setUpWith);
  tearDown(() => dispose());

  /// [body] with the whole setup rebuilt in fake time: a future made in the
  /// real zone never completes inside `fakeAsync`.
  void inFakeTime(void Function(FakeAsync clock) body) => fakeAsync((clock) {
    dispose();
    var ready = false;
    unawaited(setUpWith().then((_) => ready = true));
    clock.elapse(const Duration(seconds: 1));
    expect(ready, isTrue);
    body(clock);
  });

  /// Bob's [peerDevices] and our [siblings] are owed the frames of a pin
  /// named [name] under [key].
  void oweBob({
    String key = 'k',
    String name = 'one',
    Set<int> peerDevices = const {5},
    Set<int> siblings = const {},
    bool message = false,
  }) => owed.owe(
    key,
    seq: owed.nextSeq(),
    peer: bob,
    message: message,
    json: jsonEncode({'t': 'pin', 'n': name}),
    copyJson: jsonEncode({'t': 'pin', 'n': name, 'to': bob}),
    peerDevices: {...peerDevices},
    siblings: {...siblings},
  );

  /// The names of the frames handed to [device] so far, in order.
  List<String> namesTo(int device) => [
    for (final (to, frame) in box.delivered)
      if (to.peerDeviceId == device)
        (jsonDecode(utf8.decode(frame.signal)) as Map<String, dynamic>)['n']
            as String,
  ];

  /// How the frames handed to [device] were kept, in order.
  List<BoxSendMode?> modesTo(int user, int device) => [
    for (final (sid, mode) in box.modes)
      if (sid == 'sid-$user-$device') mode,
  ];

  group('the wait', () {
    test('the first retry goes 30 s after the owe, not before', () {
      inFakeTime((clock) {
        oweBob();
        clock.elapse(const Duration(seconds: 29));
        expect(namesTo(5), isEmpty);

        clock.elapse(const Duration(seconds: 2));
        expect(namesTo(5), ['one']);
      });
    });

    test('after four refusals the wait stays 30 min', () {
      inFakeTime((clock) {
        box.refuse.add(5);
        oweBob();
        // 30 s, then 2, 10 and 30 min after each refusal.
        clock.elapse(const Duration(minutes: 42, seconds: 31));
        expect(namesTo(5), hasLength(4));

        clock.elapse(const Duration(minutes: 29));
        expect(namesTo(5), hasLength(4));

        clock.elapse(const Duration(minutes: 2));
        expect(namesTo(5), hasLength(5));
      });
    });

    test('the box is back after many refusals: the wait begins anew', () {
      inFakeTime((clock) {
        box.refuse.add(5);
        oweBob();
        clock.elapse(const Duration(minutes: 43));
        box.delivered.clear();
        owed.retryNow();
        clock.elapse(const Duration(seconds: 1));
        expect(namesTo(5), hasLength(1));

        clock.elapse(const Duration(minutes: 2));
        expect(namesTo(5), hasLength(2));
      });
    });

    test('given up 30 days after the owe: nothing is sent after', () {
      inFakeTime((clock) {
        box.refuse.add(5);
        oweBob();
        clock.elapse(const Duration(days: 30, minutes: 1));
        expect(namesTo(5), isNotEmpty);
        box.delivered.clear();

        clock.elapse(const Duration(days: 1));
        expect(namesTo(5), isEmpty);
      });
    });
  });

  group('who is owed', () {
    test('a retry goes to the devices still owed alone', () async {
      oweBob();
      owed.retryNow();
      await settle();

      expect(namesTo(5), ['one']);
      expect(namesTo(4), isEmpty);
      expect(namesTo(sibling), isEmpty);
    });

    test('a device that refuses again stays owed', () async {
      box.refuse.add(5);
      oweBob();
      owed.retryNow();
      await settle();
      owed.retryNow();
      await settle();

      expect(namesTo(5), ['one', 'one']);
    });

    test('a device whose answer never came stays owed (F5)', () async {
      box.unanswered.add(5);
      oweBob();
      owed.retryNow();
      await settle();
      owed.retryNow();
      await settle();

      expect(namesTo(5), ['one', 'one']);
    });

    test('a device that took it is owed nothing more', () async {
      oweBob();
      owed.retryNow();
      await settle();
      owed.retryNow();
      await settle();

      expect(namesTo(5), ['one']);
    });

    test('a retry asked for while one is in flight sends once', () async {
      final hold = box.hold = Completer<void>();
      oweBob();
      owed.retryNow();
      await settle();
      owed.retryNow();
      await settle();
      hold.complete();
      await settle();

      expect(namesTo(5), ['one']);
    });

    test("a message's frame to the peer is retried as a message, a "
        "sibling's copy quietly", () async {
      oweBob(message: true, siblings: {sibling});
      owed.retryNow();
      await settle();

      expect(modesTo(bob, 5), [null]);
      expect(modesTo(own, sibling), [BoxSendMode.quiet]);
    });

    test("an action's frames are retried quietly", () async {
      oweBob(siblings: {sibling});
      owed.retryNow();
      await settle();

      expect(modesTo(bob, 5), [BoxSendMode.quiet]);
      expect(modesTo(own, sibling), [BoxSendMode.quiet]);
    });

    test('a dropped key is owed nothing', () async {
      oweBob();
      owed
        ..drop('k')
        ..retryNow();
      await settle();

      expect(namesTo(5), isEmpty);
    });
  });

  group('resets', () {
    test('another account signed in: what the first owed is dropped unsent, '
        'even once it signs in again', () {
      inFakeTime((clock) {
        oweBob();
        signInAs(7);
        clock.elapse(const Duration(seconds: 31));
        signInAs(own);
        clock.elapse(const Duration(minutes: 3));

        expect(namesTo(5), isEmpty);
      });
    });

    test('a fresh connect keeps what is owed', () async {
      oweBob();
      owed
        ..reset(SendReset.freshConnect)
        ..retryNow();
      await settle();

      expect(namesTo(5), ['one']);
    });

    test('a sign-out forgets what is owed', () async {
      oweBob();
      owed
        ..reset(SendReset.signOut)
        ..retryNow();
      await settle();

      expect(namesTo(5), isEmpty);
    });

    test('a sign-out stops the old wait: owing the same key again waits its '
        'own 30 s', () {
      inFakeTime((clock) {
        oweBob();
        clock.elapse(const Duration(seconds: 10));
        owed.reset(SendReset.signOut);
        oweBob(name: 'two');
        clock.elapse(const Duration(seconds: 25));
        expect(namesTo(5), isEmpty);

        clock.elapse(const Duration(seconds: 6));
        expect(namesTo(5), ['two']);
      });
    });
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/services/box/box_device_list_refresh.dart';
import 'package:fireplace/services/box/box_outbox.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/messaging/account_scope.dart';
import 'package:fireplace/services/messaging/action_sender.dart';
import 'package:fireplace/services/messaging/box_action_failure.dart';
import 'package:fireplace/services/messaging/box_link_holder.dart';
import 'package:fireplace/services/messaging/box_link_slot.dart';
import 'package:fireplace/services/messaging/calm_holds.dart';
import 'package:fireplace/services/messaging/chat_directory.dart';
import 'package:fireplace/services/messaging/frame_sender.dart';
import 'package:fireplace/services/messaging/owed_frames.dart';
import 'package:fireplace/services/messaging/signal_port.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/box_send_fakes.dart';
import '../../support/chat_seed.dart';

/// The box with a gate: every frame handed over while [gate] is set waits
/// for it — a box that has not answered one send yet while the next goes.
class _GatedBox extends ShellBox {
  Completer<void>? gate;

  /// Frames waiting at a gate.
  int held = 0;

  @override
  Future<BoxSendOutcome> deliver(
    ContactOutbound to,
    Uint8List body, {
    BoxSendMode? mode,
  }) async {
    final wait = gate;
    if (wait != null) {
      held++;
      await wait.future;
    }
    return super.deliver(to, body, mode: mode);
  }
}

/// The action sender's rules (PR 2.2-2 of the messaging refactor, release-2
/// design §3): one action's frames to the chat's peer and our siblings,
/// true when any device took one, the devices that did not owed it, the
/// newest send per type and target, and the failure stream. Each test is
/// red under a recorded mutant (`scripts/messaging-mutants.mjs`, ids
/// A01-A08; F503, F505, F506 for a frame whose answer never came, F5).
///
/// This device is device 1 of account 1, with one sibling, device 3. Bob
/// (2) has devices 4 and 5, in chat 10.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const own = 1;
  const sibling = 3;
  const bob = 2;
  const chat = 10;
  const target = (senderId: own, wireId: 'wire-out-1');

  late _GatedBox box;
  late ActionSender actions;
  late OwedFrames owed;

  /// The shell is gone.
  late void Function() dispose;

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

  setUp(() async {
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
    box = _GatedBox();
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
    final chats = ConversationsChatDirectory()..provider = conversations;
    final frames = FrameSender(
      account: account,
      signal: EncryptionSignalPort()..provider = encryption,
      chats: chats,
      holds: CalmHolds(),
      box: links,
      lists: lists,
    );
    final ladder = OwedFrameLadder(
      account: account,
      box: links,
      frames: frames,
    );
    final sender = ActionSender(
      account: account,
      box: links,
      chats: chats,
      frames: frames,
      owed: ladder,
    );
    actions = sender;
    owed = ladder;
    dispose = () {
      account.dispose();
      ladder.reset(SendReset.dispose);
      sender.reset(SendReset.dispose);
    };
    lists.refresh();
    await settle();
    box.delivered.clear();
  });

  tearDown(() => dispose());

  /// A pin ([on]) or unpin of [target] in [inChat]: what it came to.
  Future<ActionDelivery> deliver({required bool on, int inChat = chat}) =>
      actions.send(
        inChat,
        E2eEnvelope.typePin,
        target,
        sentAt: DateTime.utc(2026, 12, 19, 12),
        on: on,
      );

  /// The same: whether the action stands.
  Future<bool> pin({required bool on, int inChat = chat}) async =>
      (await deliver(on: on, inChat: inChat)).stands;

  /// A delete for everyone of [target]: what it came to.
  Future<ActionDelivery> delete() => actions.send(
    chat,
    E2eEnvelope.typeDelete,
    target,
    sentAt: DateTime.utc(2026, 12, 19, 12),
  );

  /// The envelopes handed to [device] so far, in order.
  List<Map<String, dynamic>> framesTo(int device) => [
    for (final (to, frame) in box.delivered)
      if (to.peerDeviceId == device)
        jsonDecode(utf8.decode(frame.signal)) as Map<String, dynamic>,
  ];

  group('send', () {
    test("the frames go to the chat's other party", () async {
      expect(await pin(on: true), isTrue);

      expect(framesTo(4), hasLength(1));
      expect(framesTo(5), hasLength(1));
      expect(framesTo(4).single['t'], E2eEnvelope.typePin);
    });

    test(
      'each sibling copy names the peer; the peer frames name nobody',
      () async {
        await pin(on: true);

        expect(framesTo(sibling).single['to'], bob);
        expect(framesTo(4).single.containsKey('to'), isFalse);
        expect(framesTo(5).single.containsKey('to'), isFalse);
      },
    );

    test('a chat this device does not hold: false, nothing sent', () async {
      expect(await pin(on: true, inChat: 99), isFalse);

      expect(box.delivered, isEmpty);
    });

    test('no device took it: false, and nothing is owed', () async {
      box.refuse.addAll({4, 5, sibling});
      expect(await pin(on: true), isFalse);
      box.delivered.clear();

      owed.retryNow();
      await settle();
      expect(box.delivered, isEmpty);
    });

    test(
      'no device answered, but the frames went out: true — the action may '
      'have arrived, so it stands — and every device is owed it (F5)',
      () async {
        box.unanswered.addAll({4, 5, sibling});
        expect(await pin(on: true), isTrue);
        box
          ..unanswered.clear()
          ..delivered.clear();

        owed.retryNow();
        await settle();
        expect(framesTo(4).single['on'], isTrue);
        expect(framesTo(5).single['on'], isTrue);
        expect(framesTo(sibling).single['to'], bob);
      },
    );

    test(
      'a delete for everyone no device answered: failed — it stands only '
      'on a device that took it — and nothing is owed; one our sibling '
      'took stands (E19o)',
      () async {
        box.unanswered.addAll({4, 5, sibling});
        expect(await delete(), ActionDelivery.failed);
        box
          ..unanswered.clear()
          ..delivered.clear();

        owed.retryNow();
        await settle();
        expect(box.delivered, isEmpty);

        box.unanswered.addAll({4, 5});
        expect(await delete(), ActionDelivery.unconfirmed);
      },
    );

    test('what a send came to: peerTook when a device of the peer took a '
        'frame, unconfirmed when none did but our sibling took its copy or '
        'a frame went unanswered, failed when nothing can have arrived '
        '(E19n)', () async {
      box.unanswered.add(4);
      expect(
        await deliver(on: true),
        ActionDelivery.peerTook,
        reason: 'device 5 took it',
      );

      box.unanswered.add(5);
      expect(
        await deliver(on: false),
        ActionDelivery.unconfirmed,
        reason: 'only the sibling took its copy',
      );

      box.unanswered.add(sibling);
      expect(
        await deliver(on: true),
        ActionDelivery.unconfirmed,
        reason: 'no answer at all',
      );

      box
        ..unanswered.clear()
        ..refuse.addAll({4, 5, sibling});
      expect(await deliver(on: false), ActionDelivery.failed);
    });

    test('every other device refused and one frame went unanswered: true, '
        'and the refusing devices are owed it too (F5)', () async {
      box
        ..refuse.addAll({4, sibling})
        ..unanswered.add(5);
      expect(await pin(on: true), isTrue);
      box
        ..refuse.clear()
        ..unanswered.clear()
        ..delivered.clear();

      owed.retryNow();
      await settle();
      expect(framesTo(4), hasLength(1));
      expect(framesTo(5), hasLength(1));
      expect(framesTo(sibling), hasLength(1));
    });

    test('every peer device paused: false, and nothing is sealed, not even '
        "a sibling's copy", () async {
      box.full.addAll({4, 5});
      expect(await pin(on: true), isTrue);
      box
        ..full.clear()
        ..delivered.clear();

      expect(await pin(on: false), isFalse);
      expect(box.delivered, isEmpty);
    });
  });

  group('what is owed', () {
    test('a peer device that refused is owed the same frame', () async {
      box.refuse.add(5);
      expect(await pin(on: true), isTrue);
      box
        ..refuse.clear()
        ..delivered.clear();

      owed.retryNow();
      await settle();
      expect(framesTo(5), hasLength(1));
      expect(framesTo(5).single['on'], isTrue);
      expect(framesTo(4), isEmpty);
    });

    test('a sibling that refused is owed its copy', () async {
      box.refuse.add(sibling);
      expect(await pin(on: true), isTrue);
      box
        ..refuse.clear()
        ..delivered.clear();

      owed.retryNow();
      await settle();
      expect(framesTo(sibling).single['to'], bob);
      expect(framesTo(4), isEmpty);
      expect(framesTo(5), isEmpty);
    });

    test('an older send settling after a newer one on the same target owes '
        'nothing', () async {
      box.refuse.add(5);
      final gate = box.gate = Completer<void>();
      final older = pin(on: true);
      await settle();
      expect(box.held, 3);
      box.gate = null;
      expect(await pin(on: false), isTrue);
      gate.complete();
      expect(await older, isTrue);
      box.delivered.clear();

      owed.retryNow();
      await settle();
      expect([for (final f in framesTo(5)) f['on']], [false]);
    });

    test('after a sign-out, an older send settling still owes the devices '
        'that refused it', () async {
      box.refuse.add(5);
      final gate = box.gate = Completer<void>();
      final older = pin(on: true);
      await settle();
      expect(box.held, 3);
      box.gate = null;
      expect(await pin(on: false), isTrue);
      owed.reset(SendReset.signOut);
      actions.reset(SendReset.signOut);
      gate.complete();
      expect(await older, isTrue);
      box.delivered.clear();

      owed.retryNow();
      await settle();
      expect([for (final f in framesTo(5)) f['on']], [true]);
    });
  });

  group('failures', () {
    test(
      'a failure reported after a sign-out still reaches a listener',
      () async {
        final heard = <BoxActionFailure>[];
        actions.failures.listen(heard.add);
        actions
          ..reset(SendReset.signOut)
          ..reportFailure(BoxActionFailure.pin);
        await settle();

        expect(heard, [BoxActionFailure.pin]);
      },
    );

    test(
      'a failure reported after dispose goes nowhere and throws nothing',
      () {
        actions.reset(SendReset.dispose);

        expect(
          () => actions.reportFailure(BoxActionFailure.edit),
          returnsNormally,
        );
      },
    );
  });
}

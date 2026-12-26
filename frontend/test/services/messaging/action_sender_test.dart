import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/services/box/box_device_list_refresh.dart';
import 'package:fireplace/services/box/box_first_contact.dart';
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
import 'package:fireplace/services/messaging/chat_rows.dart' show wholeMsNow;
import 'package:fireplace/services/messaging/frame_sender.dart';
import 'package:fireplace/services/messaging/kept_actions.dart';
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

/// Signal, whose every seal waits for [hold] while that is set.
class _SlowSeal extends ScriptedSendEncryption {
  _SlowSeal(super.store);

  Completer<void>? hold;

  @override
  Future<String> encrypt(
    int recipientId,
    String plaintext, {
    int deviceId = 1,
    bool Function(String? remoteIdentity)? admit,
  }) async {
    await hold?.future;
    return super.encrypt(
      recipientId,
      plaintext,
      deviceId: deviceId,
      admit: admit,
    );
  }
}

/// Whether the box connection is there.
class _Line extends Fake implements BoxFirstContactLink {
  @override
  bool boxReady = true;
}

/// The friends whose new key waits for the person's yes.
class _Holds implements CalmHoldsView {
  final Set<int> peers = {};

  @override
  bool containsKey(int peer) => peers.contains(peer);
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

  late _Line line;
  late _Holds holds;
  late BoxDeviceListRefresh lookups;

  /// While set, every lookup of a list waits for it.
  Completer<void>? lookupHeld;
  late _SlowSeal encryption;
  late EncryptionService service;

  /// The shell is gone.
  late void Function() dispose;

  /// The app is started: a sender on what the device holds. Called again, it
  /// was closed in between.
  late void Function() start;

  /// Each action an earlier start left, as it was read.
  late List<KeptAction> read;

  /// Each action that stood and ended with nothing of it sent.
  late List<KeptAction> ended;

  /// The own actions that wait on the device, as they are stored.
  late Future<Map<String, Map<String, dynamic>>> Function() stored;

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
    service = EncryptionService();
    await service.initialize(
      own,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    await service.markBoxListsReady(DateTime.now().millisecondsSinceEpoch);
    encryption = _SlowSeal(service);
    encryption.lists
      ..[own] = enrolledList([1, sibling])
      ..[bob] = enrolledList([4, 5]);
    encryption.sessions.addAll({(bob, 4), (bob, 5), (own, sibling)});
    box = _GatedBox();
    box.addresses[bob] = {4: address(bob, 4), 5: address(bob, 5)};
    box.siblings[sibling] = address(own, sibling);
    final conversations = ConversationsProvider()..setCurrentUserId(own);
    seedConversations(conversations, [boxSendConversation()]);

    line = _Line();
    holds = _Holds();
    lookupHeld = null;
    read = [];
    ended = [];
    stored = () => service.boxUnsent(own, chat);
    final links = BoxLinkHolder()
      ..attach(BoxLinks(outbox: box, firstContact: line), alive: null);
    lookups = BoxDeviceListRefresh(
      users: () => [own, ...box.coveredPeers()],
      fetch: (_) async => lookupHeld?.future,
    );
    final chats = ConversationsChatDirectory()..provider = conversations;
    start = () {
      final account = AccountScope()..userId = own;
      final signal = EncryptionSignalPort()..provider = encryption;
      final frames = FrameSender(
        account: account,
        signal: signal,
        chats: chats,
        holds: holds,
        box: links,
        lists: lookups,
      );
      final ladder = OwedFrameLadder(
        account: account,
        box: links,
        frames: frames,
        kept: KeptActions(rows: signal, open: () => service.contentKv),
        onRead: read.add,
        onEnded: ended.add,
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
        sender.dispose();
      };
    };
    start();
    lookups.refresh();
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
        sentAt: wholeMsNow(),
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

    test(
      'what a send came to: failed when nothing can have arrived, peerTook '
      'when a device of the peer took a frame, unconfirmed when none did but '
      'our sibling took its copy or a frame went unanswered (E19n)',
      () async {
        box.refuse.addAll({4, 5, sibling});
        expect(await deliver(on: true), ActionDelivery.failed);
        box.refuse.clear();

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
      },
    );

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

    test('a delete is owed to the devices that did not take it, each as what '
        'it is, also when no answer came; the copy names the peer', () async {
      box.refuse.add(4);
      box.unanswered.add(sibling);
      expect(await delete(), ActionDelivery.peerTook);
      expect(framesTo(sibling).single['to'], bob);
      expect(framesTo(4).single.containsKey('to'), isFalse);
      box
        ..refuse.clear()
        ..unanswered.clear()
        ..delivered.clear();

      owed.retryNow();
      await settle();
      expect(framesTo(4), hasLength(1));
      expect(framesTo(5), isEmpty);
      expect(framesTo(sibling).single['to'], bob);
    });

    test('a delete with every peer device paused: failed, and nothing is '
        "sealed, not even a sibling's copy", () async {
      box.full.addAll({4, 5});
      expect(await delete(), ActionDelivery.unconfirmed);
      box
        ..full.clear()
        ..delivered.clear();

      expect(await delete(), ActionDelivery.failed);
      expect(box.delivered, isEmpty);
    });

    test('every peer device paused: false, and nothing is sealed, not even '
        "a sibling's copy", () async {
      box.full.addAll({4, 5});
      expect(await delete(), ActionDelivery.unconfirmed);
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

    test(
      'after a sign-out, an older send settling is owed to nobody',
      () async {
        box.refuse.add(5);
        final gate = box.gate = Completer<void>();
        final older = pin(on: true);
        await settle();
        expect(box.held, 3);
        box.gate = null;
        expect(await pin(on: false), isTrue);
        owed.reset(SendReset.signOut);
        // The outbox's part of a sign-out.
        await service.clearBoxUnsent(own);
        gate.complete();
        expect(await older, isTrue);
        box.delivered.clear();

        owed.retryNow();
        await settle();
        expect(framesTo(5), isEmpty);
      },
    );
  });

  // Decision 170 (#368).
  group('without a connection, a pin, an edit and a reaction wait on the '
      'device:', () {
    late List<BoxActionFailure> said;

    Future<bool> act(
      String type, {
      String? emoji,
      bool? on,
      String content = '',
      Object? was,
      DateTime? endsAt,
      WireKey to = target,
      int second = 0,
    }) async => (await actions.send(
      chat,
      type,
      to,
      sentAt: DateTime.now().toUtc().add(Duration(seconds: second)),
      emoji: emoji,
      on: on,
      content: content,
      was: was,
      endsAt: endsAt,
    )).stands;

    Future<bool> react(String emoji, {String? was, bool on = true}) =>
        act(E2eEnvelope.typeReact, emoji: emoji, on: on, was: was);

    Future<bool> edit(String words, {int second = 0, DateTime? endsAt}) => act(
      E2eEnvelope.typeEdit,
      content: words,
      was: {'content': 'one'},
      second: second,
      endsAt: endsAt,
    );

    void closeTheApp() {
      dispose();
      start();
      said = [];
      actions.failures.listen(said.add);
    }

    Future<void> lineBack() async {
      line.boxReady = true;
      owed.retryNow();
      await settle();
    }

    setUp(() {
      said = [];
      actions.failures.listen(said.add);
      line.boxReady = false;
      // Alone on this account, unless a test says otherwise.
      box.siblings.clear();
      encryption.lists[own] = enrolledList([1]);
    });

    for (final (kind, send) in <(String, Future<bool> Function())>[
      ('a reaction', () => react('A')),
      ('an edit', () => edit('two')),
      (
        'a pin',
        () => act(E2eEnvelope.typePin, on: true),
      ),
    ]) {
      test('$kind stands, says that it waits, and goes to each device once '
          'after the app was closed', () async {
        expect(await send(), isTrue);
        await settle();
        expect(box.delivered, isEmpty);
        expect(said, [BoxActionFailure.waits]);
        // A reader of messages that did not go out must not take it for one
        // (0.2.150 would show or send it).
        expect(
          (await stored()).values.single.keys.toSet()..remove('ttl'),
          {'c', 'at', 'act'},
        );

        closeTheApp();
        await lineBack();
        expect(framesTo(4), hasLength(1));
        expect(framesTo(5), framesTo(4));
        expect(read, hasLength(1));
        expect(await stored(), isEmpty);

        closeTheApp();
        await lineBack();
        expect(framesTo(4), hasLength(1));
        expect(said, isEmpty);
      });
    }

    test('of two edits only the newer one goes', () async {
      await edit('two');
      await edit('three', second: 1);
      closeTheApp();
      await lineBack();
      expect([for (final f in framesTo(4)) f['content']], ['three']);
    });

    test(
      'of two pins only the newer one goes, whatever message it names',
      () async {
        const other = (senderId: bob, wireId: 'wire-in-1');
        await act(E2eEnvelope.typePin, on: true);
        await act(E2eEnvelope.typePin, on: true, to: other, second: 1);
        await lineBack();
        expect(
          [for (final f in framesTo(4)) (f['tg'] as Map)['w']],
          ['wire-in-1'],
        );
      },
    );

    test('a line that dies in the middle: after the app was closed only the '
        'device that lacks it gets it, the same envelope', () async {
      line.boxReady = true;
      box.unanswered.add(5);
      expect(await edit('two'), isTrue);
      final first = framesTo(5).single;
      expect(said, isEmpty, reason: 'a device of the friend has it');

      box.unanswered.clear();
      closeTheApp();
      await lineBack();
      expect(framesTo(4), hasLength(1));
      expect(framesTo(5), [first, first]);
    });

    test('no answer at all: it says that it waits', () async {
      line.boxReady = true;
      box.unanswered.addAll([4, 5]);
      expect(await edit('two'), isTrue);
      await settle();
      expect(said, [BoxActionFailure.waits]);
    });

    test('on a message that disappears by its timer it says that it goes only '
        'before that', () async {
      final ends = DateTime.now().toUtc().add(const Duration(minutes: 5));
      await edit('two', endsAt: ends);
      await act(E2eEnvelope.typeReact, emoji: 'A', on: true, endsAt: ends);
      await settle();
      expect(said, [
        BoxActionFailure.waitsWhileThere,
        BoxActionFailure.waitsWhileThere,
      ]);
    });

    test('the box comes back while an answer is still awaited: when none '
        'comes, it goes again at once', () async {
      line.boxReady = true;
      box.unanswered.addAll([4, 5]);
      box.hold = Completer();
      final sent = edit('two');
      await settle();
      expect(framesTo(4), hasLength(1));
      owed.retryNow();
      box.hold!.complete();
      box.hold = null;
      expect(await sent, isTrue);
      await settle();
      expect(framesTo(4), hasLength(2));
    });

    test('no answer, and the try right after it is refused: it stands, for the '
        'friend may have it', () async {
      line.boxReady = true;
      box.unanswered.addAll([4, 5]);
      final holds = [Completer<void>(), Completer<void>()];
      box.hold = holds[0];
      final sent = edit('two');
      await settle();
      owed.retryNow();
      box.hold = holds[1];
      holds[0].complete();
      await settle();
      expect(framesTo(4), hasLength(2));
      box
        ..unanswered.clear()
        ..refuse.addAll([4, 5]);
      holds[1].complete();
      expect(await sent, isTrue);
      expect(await stored(), hasLength(1));
    });

    test('the encryption opens the records after the box looked: the next look '
        'of any kind finds what waits, and two at once send it one '
        'time', () async {
      await edit('two');
      closeTheApp();
      encryption.ready = false;
      await lineBack();
      expect(box.delivered, isEmpty);
      encryption.ready = true;
      owed
        ..kick()
        ..kick();
      await settle();
      expect(framesTo(4), hasLength(1));
    });

    test('the lookup of the lists fails under a try, and the next one is on '
        'its way: it goes with that one', () async {
      await edit('two');
      final fails = lookupHeld = Completer<void>();
      lookups
        ..reset()
        ..refresh();
      await lineBack();
      final works = lookupHeld = Completer<void>();
      fails.completeError(Exception('no answer'));
      lookups
        ..invalidate(own)
        ..invalidate(bob);
      owed.kick();
      await settle();
      works.complete();
      await settle();
      expect(framesTo(4), hasLength(1));
    });

    test('a device that did not take it is not asked again each time the list '
        'of somebody is there, only when the box is', () async {
      line.boxReady = true;
      box.refuse.add(5);
      await edit('two');
      await settle();
      box.delivered.clear();

      owed.kick();
      await settle();
      expect(box.delivered, isEmpty);
      owed.retryNow();
      await settle();
      expect(framesTo(5), hasLength(1));
    });

    test('refused with a connection: undone as before, and nothing of it stays '
        'on the device', () async {
      line.boxReady = true;
      box.refuse.addAll([4, 5]);
      expect(await edit('two'), isFalse);
      await settle();
      expect(await stored(), isEmpty);
      expect(said, isEmpty);
    });

    test('refused while an earlier one waits: it stands in its place, and only '
        'the newer one goes', () async {
      await edit('two');
      line.boxReady = true;
      box.refuse.addAll([4, 5]);
      expect(await edit('three', second: 1), isTrue);
      box.refuse.clear();
      box.delivered.clear();
      await lineBack();
      expect([for (final f in framesTo(4)) f['content']], ['three']);
    });

    test('the friend has another device by the time it goes: it gets it '
        'too', () async {
      await edit('two');
      encryption.lists[bob] = enrolledList([4, 5, 6]);
      encryption.sessions.add((bob, 6));
      box.addresses[bob]![6] = address(bob, 6);
      lookups
        ..reset()
        ..refresh();
      await lineBack();
      expect(framesTo(6), hasLength(1));
    });

    test('a tap at the moment the one before it is taken stays on the '
        'device', () async {
      line.boxReady = true;
      await react('A');
      line.boxReady = false;
      await react('B', was: 'A');
      await settle();
      expect(await stored(), hasLength(1));
    });

    test('no way to the friend, or a new key that waits for a yes: undone also '
        'without a connection', () async {
      final way = box.addresses.remove(bob)!;
      expect(await edit('two'), isFalse);
      box.addresses[bob] = way;
      holds.peers.add(bob);
      expect(await edit('two'), isFalse);
      await settle();
      expect(await stored(), isEmpty);
    });

    test('the lists of this connect are not there yet: it waits, and goes to '
        'every device they name by then', () async {
      line.boxReady = true;
      lookups.reset();
      expect(await edit('two'), isTrue);
      expect(box.delivered, isEmpty);
      lookups.refresh();
      await lineBack();
      expect(framesTo(4), hasLength(1));
      expect(framesTo(5), hasLength(1));
    });

    test('its message is deleted here: no edit and no reaction goes, but the '
        'pin does, or the friend keeps the one before it for good', () async {
      await edit('two');
      await react('A');
      await act(E2eEnvelope.typePin, on: true);
      expect(await stored(), hasLength(3));
      await actions.forget(chat, target);
      await settle();
      expect(await stored(), hasLength(1));
      await lineBack();
      expect([for (final f in framesTo(4)) f['t']], [E2eEnvelope.typePin]);
      expect(await stored(), isEmpty);
    });

    test('its message is deleted, or its chat cleared, while the lists of this '
        'connect are looked up: it is not written back, and does not '
        'go', () async {
      for (final gone in [target, null]) {
        await edit('two');
        final lookup = lookupHeld = Completer<void>();
        lookups
          ..reset()
          ..refresh();
        await lineBack();
        await actions.forget(chat, gone);
        lookup.complete();
        await settle();
        expect(box.delivered, isEmpty);
        expect(await stored(), isEmpty);
        lookupHeld = null;
        line.boxReady = false;
      }
    });

    test('tapped while the lists are looked up: it is on the device '
        'already', () async {
      line.boxReady = true;
      final lookup = lookupHeld = Completer<void>();
      lookups
        ..reset()
        ..refresh();
      final sent = edit('two');
      await settle();
      expect(await stored(), hasLength(1));
      lookup.complete();
      expect(await sent, isTrue);
      await settle();
      expect(framesTo(4), hasLength(1));
      expect(await stored(), isEmpty);
    });

    test('a device whose queue was full is tried again by the action '
        'itself', () async {
      final start = DateTime.now();
      var now = start;
      await withClock(Clock(() => now), () async {
        line.boxReady = true;
        box.full.addAll([4, 5]);
        expect(await edit('two'), isFalse);
        expect(await edit('three', second: 1), isFalse);
        box.full.clear();
        now = start.add(const Duration(hours: 1, minutes: 1));
        box.delivered.clear();
        await react('A');
        expect(framesTo(4), hasLength(1));
      });
    });

    test(
      'its message runs out meanwhile: nothing goes, nothing is left',
      () async {
        await edit(
          'two',
          second: -60,
          endsAt: DateTime.now().toUtc().subtract(const Duration(seconds: 30)),
        );
        closeTheApp();
        await lineBack();
        expect(box.delivered, isEmpty);
        expect(await stored(), isEmpty);
      },
    );

    test('a tap whose time lies ahead of our clock, after one of our other '
        'device, takes no other action that waits with it', () async {
      const other = (senderId: bob, wireId: 'wire-in-1');
      await edit(
        'two',
        endsAt: DateTime.now().toUtc().add(const Duration(minutes: 2)),
      );
      await act(
        E2eEnvelope.typeReact,
        to: other,
        emoji: 'A',
        on: true,
        second: 180,
      );
      closeTheApp();
      await lineBack();
      expect(
        {for (final f in framesTo(4)) f['t']},
        {E2eEnvelope.typeEdit, E2eEnvelope.typeReact},
      );
    });

    test('its message runs out while the app is open: nothing goes', () async {
      final start = DateTime.now();
      await edit(
        'two',
        endsAt: start.toUtc().add(const Duration(seconds: 60)),
      );
      await withClock(
        Clock(() => start.add(const Duration(seconds: 61))),
        lineBack,
      );
      expect(box.delivered, isEmpty);
    });

    test('its message is deleted after a frame went unanswered, while the '
        'lists of the next connect are looked up: it does not go '
        'again', () async {
      line.boxReady = true;
      box.unanswered.addAll([4, 5]);
      await edit('two');
      box
        ..unanswered.clear()
        ..delivered.clear();
      final lookup = lookupHeld = Completer<void>();
      lookups
        ..reset()
        ..refresh();
      await lineBack();
      await actions.forget(chat, target);
      lookup.complete();
      await settle();
      expect(box.delivered, isEmpty);
    });

    test('its chat is gone from the device: nothing goes', () async {
      await edit('two');
      for (final name in (await stored()).keys) {
        await service.dropBoxUnsent(own, name);
      }
      await lineBack();
      expect(box.delivered, isEmpty);
    });

    test('a sign-out sweeps the device before a write that stood in the queue: '
        'nothing is left', () async {
      final signal = EncryptionSignalPort()..provider = encryption;
      final kept = KeptActions(rows: signal, open: () => service.contentKv);
      var signedIn = true;
      kept.all(own).ignore();
      final write = kept.put(
        own,
        KeptAction(
          key: 'k',
          conversationId: chat,
          peer: bob,
          at: wholeMsNow(),
          ttl: null,
          identity: null,
          jsons: const ['{}'],
          copyJsons: const ['{}'],
        ),
        () => signedIn,
      );
      signedIn = false;
      await service.clearBoxUnsent(own);
      await write;
      expect(await stored(), isEmpty);
    });

    group('taken back', () {
      Future<bool> back(String type, Object? now) async =>
          await actions.takeBack(chat, type, target, (was) => was == now) !=
          null;

      test('a reaction put on and taken off: nothing goes', () async {
        await react('A');
        expect(await back(E2eEnvelope.typeReact, null), isTrue);
        closeTheApp();
        await lineBack();
        expect(box.delivered, isEmpty);
      });

      test('a reaction whose frame got no answer, then taken off: that goes, '
          'for the friend may have it', () async {
        line.boxReady = true;
        box.unanswered.addAll([4, 5]);
        await react('A');
        expect(await back(E2eEnvelope.typeReact, null), isFalse);
      });

      test(
        'a reaction changed and then taken off: the one the friend has comes '
        'off',
        () async {
          await react('B', was: 'A');
          expect(await back(E2eEnvelope.typeReact, null), isFalse);
          await react('B', was: 'B', on: false);
          await lineBack();
          expect(
            [for (final f in framesTo(4)) (f['e'], f['on'])],
            [('A', false)],
          );
        },
      );

      test('the same when the change may have arrived: whichever the friend '
          'has comes off', () async {
        line.boxReady = true;
        box.unanswered.addAll([4, 5]);
        await react('B', was: 'A');
        box
          ..unanswered.clear()
          ..delivered.clear();
        expect(await back(E2eEnvelope.typeReact, null), isFalse);
        await react('B', was: 'B', on: false);
        expect(
          {for (final f in framesTo(4)) (f['e'], f['on'])},
          {('A', false), ('B', false)},
        );
      });

      test('a newer one tapped while the older goes: nothing of the older '
          'after it', () async {
        line.boxReady = true;
        box.unanswered.addAll([4, 5]);
        await react('B', was: 'A');
        box
          ..unanswered.clear()
          ..delivered.clear();
        // Two envelopes to each device, the first held.
        final gate = box.gate = Completer<void>();
        final off = react('B', was: 'B', on: false);
        await settle();
        box.gate = null;
        await react('B');
        gate.complete();
        await off;
        await settle();
        expect(framesTo(4).where((f) => f['on'] == false), hasLength(1));
      });

      test('the same after the app tried to connect again, which forgets the '
          'lists', () async {
        lookups.reset();
        await react('A');
        expect(await back(E2eEnvelope.typeReact, null), isTrue);
      });

      test('with a second device of ours the way back is sent', () async {
        box.siblings[sibling] = address(own, sibling);
        encryption.lists[own] = enrolledList([1, sibling]);
        await react('A');
        expect(await back(E2eEnvelope.typeReact, null), isFalse);
      });
    });

    group("the friend's key is another one than when the person tapped:", () {
      const first = 'KEY-1';
      const later = 'KEY-2';

      setUp(() => encryption.anchors[bob] = first);

      /// It reached no device of the friend, waits no longer, and its row is to
      /// be undone.
      Future<void> endedUnsent() async {
        expect(framesTo(4), isEmpty);
        expect(framesTo(5), isEmpty);
        expect(ended.map(ActionSender.friendHas), [
          {'content': 'one'},
        ]);
        expect(await stored(), isEmpty);
        ended.clear();
        encryption.anchors[bob] = first;
        await lineBack();
        expect(framesTo(4), isEmpty);
        expect(ended, isEmpty);
      }

      test('the new key has to be confirmed first, and the line is back before '
          'that: nothing left then, and the edit ends with the yes', () async {
        await edit('two');
        box.gateClosed = true;
        await lineBack();
        expect(ended, isEmpty);
        encryption.anchors[bob] = later;
        box.gateClosed = false;
        owed.keyMoved(bob);
        await settle();
        await endedUnsent();
      });

      test('it is confirmed while the edit is on its way to the box', () async {
        await edit('two');
        lookupHeld = Completer();
        lookups
          ..reset()
          ..refresh();
        line.boxReady = true;
        owed.retryNow();
        await settle();
        encryption.anchors[bob] = later;
        lookupHeld!.complete();
        await settle();
        await endedUnsent();
      });

      /// The new key is taken now, with the app open.
      Future<void> taken() async {
        encryption.anchors[bob] = later;
        owed.keyMoved(bob);
        await settle();
      }

      for (final (answer, devices) in [
        ('refused it', () => box.refuse),
        ('was full', () => box.full),
      ]) {
        test('every device $answer before: nobody can have it, so it ends and '
            'does not stand', () async {
          await edit('two');
          devices().addAll({4, 5});
          await lineBack();
          expect(ended, isEmpty);
          await taken();
          expect(ended, hasLength(1));
          expect(await stored(), isEmpty);
        });
      }

      test('it is taken before the box answered, and the answer is a no: it '
          'ends then, not at the next try', () async {
        await edit('two');
        box.refuse.addAll({4, 5});
        final answer = box.gate = Completer<void>();
        await lineBack();
        expect(box.held, 2);
        await taken();
        expect(ended, isEmpty, reason: 'the friend may still get it');
        answer.complete();
        await settle();
        expect(ended, hasLength(1));
        expect(await stored(), isEmpty);
      });

      test('it is taken while the edit is being sealed: the box lets nothing '
          'out, and it ends then', () async {
        await edit('two');
        final sealing = encryption.hold = Completer<void>();
        await lineBack();
        await taken();
        box.gateClosed = true;
        sealing.complete();
        await settle();
        box.gateClosed = false;
        await endedUnsent();
      });

      test('nothing is left to do for one that may have arrived: its row is '
          'still shown it at the next start', () async {
        line.boxReady = true;
        box.unanswered.addAll({4, 5});
        await edit('two');
        encryption.anchors[bob] = later;
        closeTheApp();
        await lineBack();
        expect(read, hasLength(1));
        expect(ended, isEmpty);
        expect(await stored(), isEmpty);
      });

      for (final lineGoes in [false, true]) {
        test(
          'the same on its first try${lineGoes ? ', and the line goes' : ''}: '
          'it fails as one that is refused, and '
          'its sender undoes it',
          () async {
            line.boxReady = true;
            lookupHeld = Completer();
            lookups
              ..reset()
              ..refresh();
            final undone = <Object?>[];
            final sent = actions.send(
              chat,
              E2eEnvelope.typeEdit,
              target,
              sentAt: wholeMsNow(),
              content: 'two',
              was: {'content': 'one'},
              undo: undone.add,
            );
            await settle();
            encryption.anchors[bob] = later;
            line.boxReady = !lineGoes;
            lookupHeld!.complete();
            expect(await sent, ActionDelivery.failed);
            await settle();
            expect(undone, [
              {'content': 'one'},
            ]);
            expect(framesTo(4), isEmpty);
            expect(ended, isEmpty);
            expect(await stored(), isEmpty);
          },
        );
      }

      test('an edit kept by a build that did not write the key down ends: '
          'nobody can say that it is the same', () async {
        await edit('two');
        final MapEntry(key: name, value: entry) =
            (await stored()).entries.single;
        (entry['act'] as Map<String, dynamic>).remove('idk');
        await service.saveBoxUnsent(own, name, entry);
        closeTheApp();
        await lineBack();
        await endedUnsent();
      });

      test('one device has it, the other is owed it: that one gets nothing '
          'under the new key, and the edit stands', () async {
        line.boxReady = true;
        box.unanswered.add(5);
        expect(await edit('two'), isTrue);
        box
          ..unanswered.clear()
          ..delivered.clear();
        encryption.anchors[bob] = later;
        await lineBack();
        expect(box.delivered, isEmpty);
        expect(ended, isEmpty);
        expect(await stored(), isEmpty);
      });

      test('a frame of it got no answer: the friend may have it, so it stands; '
          'the new key gets nothing, our own device its copy', () async {
        box.siblings[sibling] = address(own, sibling);
        encryption.lists[own] = enrolledList([1, sibling]);
        line.boxReady = true;
        box.unanswered.addAll({4, 5, sibling});
        expect(await edit('two'), isTrue);
        box
          ..unanswered.clear()
          ..delivered.clear();
        encryption.anchors[bob] = later;
        closeTheApp();
        await lineBack();
        expect(framesTo(4), isEmpty);
        expect(framesTo(5), isEmpty);
        expect(framesTo(sibling).single['content'], 'two');
        expect(ended, isEmpty);
        expect(await stored(), isEmpty);
      });

      test('an edit that took the place of one the friend may have: our own '
          'device gets it, the new key does not', () async {
        box.siblings[sibling] = address(own, sibling);
        encryption.lists[own] = enrolledList([1, sibling]);
        line.boxReady = true;
        box.unanswered.addAll({4, 5, sibling});
        await edit('two');
        line.boxReady = false;
        await edit('three', second: 1);
        box
          ..unanswered.clear()
          ..delivered.clear();
        encryption.anchors[bob] = later;
        await lineBack();
        expect(framesTo(4), isEmpty);
        expect(framesTo(5), isEmpty);
        expect(framesTo(sibling).single['content'], 'three');
        expect(ended, isEmpty);
        expect(await stored(), isEmpty);
      });

      test('a reaction has no words of ours: it goes', () async {
        await react('A');
        encryption.anchors[bob] = later;
        await lineBack();
        expect(framesTo(4), hasLength(1));
        expect(ended, isEmpty);
      });
    });

    test('two tabs: an older reaction kept in the first does not go after the '
        'newer one of the second', () async {
      await react('A');
      final first = owed;
      final endFirst = dispose;
      start();
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await react('B', was: 'A');

      line.boxReady = true;
      first.retryNow();
      await settle();
      expect([for (final f in framesTo(4)) f['e']], ['B']);
      endFirst();
    });
  });

  group('failures', () {
    test(
      'a failure reported after dispose goes nowhere and throws nothing',
      () {
        actions.dispose();

        expect(
          () => actions.reportFailure(BoxActionFailure.edit),
          returnsNormally,
        );
      },
    );
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:fake_async/fake_async.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/services/box/box_device_list_refresh.dart';
import 'package:fireplace/services/box/box_frame.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/messaging/account_scope.dart';
import 'package:fireplace/services/messaging/box_link_holder.dart';
import 'package:fireplace/services/messaging/box_link_slot.dart';
import 'package:fireplace/services/messaging/calm_holds.dart';
import 'package:fireplace/services/messaging/chat_directory.dart';
import 'package:fireplace/services/messaging/frame_sender.dart';
import 'package:fireplace/services/messaging/signal_port.dart';
import 'package:fireplace/services/messaging/signal_sender.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/box_send_fakes.dart';
import '../../support/chat_seed.dart';

/// A `Random` that always answers [value] (capped below `max`): the wait
/// before a drain's confirmations is then exactly its shortest or longest.
class _FixedRandom implements Random {
  _FixedRandom(this.value);

  final int value;

  @override
  int nextInt(int max) => value < max ? value : max - 1;

  @override
  bool nextBool() => false;

  @override
  double nextDouble() => 0;
}

/// The signal sender's rules (PR 2.2-1 of the messaging refactor, release-2
/// design §2): the arrival confirmations this device owes and their delay,
/// the read-report dedupe, our typing and voice frames, the peer's typing
/// and voice indicator, and the resets. Each test is red under a recorded
/// mutant (`scripts/messaging-mutants.mjs`, ids G01-G15, G19, G20, I01-I04
/// and I06-I08).
///
/// This device is device 1 of account 1. Bob (2) has devices 4 and 5, in
/// chat 10; Dan (22) has device 6, in chat 11.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const own = 1;
  const bob = 2;
  const dan = 22;

  late ShellBox box;
  late ScriptedSendEncryption encryption;
  late SignalSender signals;

  /// The shell is gone: the account view says so, then the shell's dispose
  /// resets the module as a disconnect and a dispose.
  late void Function() dispose;

  /// [listener] runs at every notification of an indicator change.
  late void Function(void Function() listener) onRaise;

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
    encryption = ScriptedSendEncryption(service);
    encryption.lists
      ..[own] = enrolledList([1])
      ..[bob] = enrolledList([4, 5])
      ..[dan] = enrolledList([6]);
    encryption.sessions.addAll({(bob, 4), (bob, 5), (dan, 6)});
    box = ShellBox();
    box.addresses
      ..[bob] = {4: address(bob, 4), 5: address(bob, 5)}
      ..[dan] = {6: address(dan, 6)};
    final conversations = ConversationsProvider()..setCurrentUserId(own);
    seedConversations(conversations, [
      boxSendConversation(),
      {
        ...boxSendConversation(),
        'id': 11,
        'userTwo': {'id': dan, 'username': 'dan', 'tag': '0022'},
      },
    ]);

    final account = AccountScope()..userId = own;
    final links = BoxLinkHolder()..attach(BoxLinks(outbox: box), alive: null);
    final port = EncryptionSignalPort()..provider = encryption;
    final lists = BoxDeviceListRefresh(
      users: () => [own, ...box.coveredPeers()],
      fetch: (_) async {},
    );
    signals = SignalSender(
      account: account,
      frames: FrameSender(
        account: account,
        signal: port,
        chats: ConversationsChatDirectory()..provider = conversations,
        holds: CalmHolds(),
        box: links,
        lists: lists,
      ),
      box: links,
      owed: port,
    );
    dispose = () {
      account.dispose();
      signals
        ..reset(SignalReset.disconnect)
        ..reset(SignalReset.dispose);
    };
    onRaise = signals.indicatorsChanged.listen;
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

  /// A message of [from] in [chat] under wire id [wire], held here.
  MessageModel message(String wire, {int from = bob, int chat = 10}) =>
      MessageModel(
        id: 900000 + wire.hashCode % 1000,
        content: 'hi',
        senderId: from,
        senderUsername: 'user$from',
        conversationId: chat,
        createdAt: DateTime.utc(2026, 12, 19),
        wireId: wire,
      );

  Map<String, dynamic> envelopeOf(BoxFrame frame) =>
      jsonDecode(utf8.decode(frame.signal)) as Map<String, dynamic>;

  /// Every `rcpt d` handed to the box, as `device:wire,wire`, in order.
  List<String> confirmations() => [
    for (final (to, frame) in box.delivered)
      if (envelopeOf(frame) case {
        't': 'rcpt',
        'k': 'd',
        'w': final List<Object?> w,
      })
        '${to.peerDeviceId}:${w.join(',')}',
  ];

  /// Every `typ` handed to the box, as `device:kind on|off`, in order.
  List<String> typingFrames() => [
    for (final (to, frame) in box.delivered)
      if (E2eEnvelope.parseTyping(utf8.decode(frame.signal)) case final t?)
        '${to.peerDeviceId}:${t.kind.name} ${t.on ? 'on' : 'off'}',
  ];

  /// The wires account [own] owes [peer] in its record.
  Future<Set<String>> owedTo(int peer) async => {
    ...?(await encryption.boxOwedDelivered(own))[peer]?.keys,
  };

  group('arrival confirmations', () {
    test("a drain's confirmations never leave before 2 s", () {
      inFakeTime((clock) {
        signals
          ..random = _FixedRandom(0)
          ..owe(message('w1'))
          ..onReadsIdle();

        clock.elapse(const Duration(milliseconds: 1999));
        expect(confirmations(), isEmpty);

        clock.elapse(const Duration(milliseconds: 100));
        expect(confirmations(), ['4:w1', '5:w1']);
      });
    });

    test('each drain keeps its own moment: a later, shorter one goes '
        'first', () {
      inFakeTime((clock) {
        signals
          ..random =
              _FixedRandom(1 << 30) // 45 s
          ..owe(message('w1'))
          ..onReadsIdle()
          ..random =
              _FixedRandom(0) // 2 s
          ..owe(message('w2'))
          ..onReadsIdle();

        clock.elapse(const Duration(milliseconds: 2100));
        expect(confirmations(), ['4:w2', '5:w2']);

        clock.elapse(const Duration(seconds: 45));
        expect(confirmations(), ['4:w2', '5:w2', '4:w1', '5:w1']);
      });
    });

    test('two flushes at once send each confirmation once', () async {
      await encryption.oweBoxDelivered(own, bob, 'w1');
      final hold = box.hold = Completer<void>();
      final first = signals.flushOwed();
      await settle();
      final second = signals.flushOwed();
      await settle();

      box.hold = null;
      hold.complete();
      await Future.wait([first, second]);
      await settle();

      expect(confirmations(), ['4:w1', '5:w1']);
      expect(await owedTo(bob), isEmpty);
    });

    test('a confirmation released while its friend is being flushed goes '
        'when that flush ends', () async {
      await encryption.oweBoxDelivered(own, bob, 'w1');
      final hold = box.hold = Completer<void>();
      final first = signals.flushOwed();
      await settle();
      signals.owe(message('w2'));
      await settle();
      unawaited(signals.flushOwed(onlyPeer: bob, includeWaiting: true));
      await settle();

      box.hold = null;
      hold.complete();
      await first;
      await settle();

      expect(confirmations(), ['4:w1', '5:w1', '4:w2', '5:w2']);
    });

    test('one reported read leaves the record with no rcpt d', () async {
      await encryption.oweBoxDelivered(own, bob, 'w1');
      expect(signals.markReadReported(bob, 'w1'), isTrue);

      await signals.flushOwed();
      await settle();

      expect(confirmations(), isEmpty);
      expect(await owedTo(bob), isEmpty);
    });

    test('an own message to the friend takes the confirmations still '
        'inside their delay along, at once', () async {
      signals.owe(message('w1'));
      await settle();
      await signals.flushOwed();
      await settle();
      expect(confirmations(), isEmpty, reason: 'still inside its delay');

      await signals.flushOwed(onlyPeer: bob, includeWaiting: true);
      await settle();

      expect(confirmations(), ['4:w1', '5:w1']);
    });

    test("a sibling's sent copy is ours and owes nothing", () async {
      signals
        ..owe(message('w-own', from: own))
        ..owe(message('w1'));
      await settle();

      expect(await owedTo(own), isEmpty);
      expect(await owedTo(bob), {'w1'});
    });

    test("forgetting one friend leaves another's waiting confirmation "
        'waiting, even when one id starts the other', () async {
      signals.owe(message('w22', from: dan, chat: 11));
      await settle();

      signals.forgetPeer(bob);
      await signals.flushOwed();
      await settle();
      expect(confirmations(), isEmpty);

      signals.forgetPeer(dan);
      await signals.flushOwed();
      await settle();
      expect(confirmations(), ['6:w22']);
    });

    test('after dispose a drain arms no timer', () {
      inFakeTime((clock) {
        signals.random = _FixedRandom(0);
        dispose();
        signals
          ..owe(message('w1'))
          ..onReadsIdle();

        expect(
          clock.pendingTimers.where(
            (t) => t.duration == const Duration(seconds: 2),
          ),
          isEmpty,
        );
      });
    });
  });

  group('resets', () {
    test("a reconnect keeps a drain's moment", () {
      inFakeTime((clock) {
        signals
          ..random = _FixedRandom(0)
          ..owe(message('w1'))
          ..onReadsIdle()
          ..reset(SignalReset.reconnect);

        clock.elapse(const Duration(milliseconds: 2100));
        expect(confirmations(), ['4:w1', '5:w1']);
      });
    });

    test("a sign-out drops a drain's moment; the record keeps the debt", () {
      inFakeTime((clock) {
        signals
          ..random = _FixedRandom(0)
          ..owe(message('w1'))
          ..onReadsIdle()
          ..reset(SignalReset.signOut);

        clock.elapse(const Duration(seconds: 50));
        expect(confirmations(), isEmpty);
      });
    });

    test('a sign-out forgets which messages were reported read; a '
        'reconnect does not', () {
      expect(signals.markReadReported(bob, 'w1'), isTrue);
      expect(signals.markReadReported(bob, 'w1'), isFalse);

      signals.reset(SignalReset.reconnect);
      expect(signals.markReadReported(bob, 'w1'), isFalse);

      signals.reset(SignalReset.signOut);
      expect(signals.markReadReported(bob, 'w1'), isTrue);
    });

    test('a report no device took can be sent again', () {
      expect(signals.markReadReported(bob, 'w1'), isTrue);
      signals.unmarkReadReported(bob, 'w1');
      expect(signals.markReadReported(bob, 'w1'), isTrue);
    });
  });

  group('our typing and voice', () {
    test('typing goes at most once per 5 s per chat, live, to every peer '
        'device', () async {
      signals
        ..receiptsAndTyping = (() => true)
        ..typing(bob, 10)
        ..typing(bob, 10);
      await settle();

      expect(typingFrames(), ['4:text on', '5:text on']);
      expect(
        [for (final (_, mode) in box.modes) mode?.name],
        [
          'live',
          'live',
        ],
      );
    });

    test('the next one waits until the last was answered: on a slow line they '
        'would pile up before a message (#479)', () {
      inFakeTime((clock) {
        signals.receiptsAndTyping = () => true;
        final answer = box.hold = Completer<void>();
        signals.typing(bob, 10);
        clock.elapse(const Duration(seconds: 6));
        final went = typingFrames();
        expect(went, isNotEmpty);
        signals.typing(bob, 10);
        clock.elapse(const Duration(seconds: 6));
        expect(typingFrames(), went);

        box.hold = null;
        answer.complete();
        clock.elapse(const Duration(seconds: 1));
        signals.typing(bob, 10);
        clock.elapse(const Duration(seconds: 1));
        expect(typingFrames(), hasLength(4));
      });
    });

    test('with the switch off no typing or voice frame goes', () async {
      signals
        ..receiptsAndTyping = (() => false)
        ..typing(bob, 10)
        ..recordingVoice(bob, 10, isRecording: true);
      await settle();

      expect(box.delivered, isEmpty);
    });

    test('while recording, voice on goes again every 5 s until the switch '
        'is turned off', () {
      inFakeTime((clock) {
        var on = true;
        signals
          ..receiptsAndTyping = (() => on)
          ..recordingVoice(bob, 10, isRecording: true);
        clock.elapse(const Duration(milliseconds: 5100));
        expect(typingFrames(), [
          '4:voice on',
          '5:voice on',
          '4:voice on',
          '5:voice on',
        ]);

        on = false;
        clock.elapse(const Duration(seconds: 11));
        expect(typingFrames(), hasLength(4));
      });
    });

    test('a full answer to a typing frame pauses no device', () async {
      signals.receiptsAndTyping = () => true;
      box.full.add(4);
      signals.typing(bob, 10);
      await settle();
      box
        ..full.clear()
        ..delivered.clear();

      await encryption.oweBoxDelivered(own, bob, 'w1');
      await signals.flushOwed();
      await settle();

      expect(confirmations(), ['4:w1', '5:w1']);
    });
  });

  group("the peer's typing and voice", () {
    const textOn = (kind: E2eTypingKind.text, on: true);
    const voiceOn = (kind: E2eTypingKind.voice, on: true);
    const voiceOff = (kind: E2eTypingKind.voice, on: false);

    test('each frame taken shows and notifies once', () {
      var raised = 0;
      onRaise(() => raised++);

      signals.showTyping(10, textOn);
      expect(signals.isPeerTyping(10), isTrue);
      expect(signals.isPeerTyping(11), isFalse);
      expect(raised, 1);

      signals.showTyping(10, voiceOn);
      expect(signals.isPeerRecordingVoice(10), isTrue);
      expect(raised, 2);
    });

    test('typing shows until 6 s after its last frame, then notifies', () {
      inFakeTime((clock) {
        var raised = 0;
        onRaise(() => raised++);
        signals.showTyping(10, textOn);

        clock.elapse(const Duration(milliseconds: 5900));
        expect(signals.isPeerTyping(10), isTrue);

        clock.elapse(const Duration(milliseconds: 200));
        expect(signals.isPeerTyping(10), isFalse);
        expect(raised, 2);
      });
    });

    test('voice off ends the indicator and its expiry', () {
      inFakeTime((clock) {
        var raised = 0;
        onRaise(() => raised++);
        signals
          ..showTyping(10, voiceOn)
          ..showTyping(10, voiceOff);
        expect(signals.isPeerRecordingVoice(10), isFalse);

        clock.elapse(const Duration(seconds: 13));
        expect(raised, 2);
      });
    });

    test("the peer's message ends both indicators and their timers, and "
        'notifies nothing itself', () {
      inFakeTime((clock) {
        var raised = 0;
        signals
          ..showTyping(10, textOn)
          ..showTyping(10, voiceOn);
        onRaise(() => raised++);

        signals.messageShown(10);
        expect(signals.isPeerTyping(10), isFalse);
        expect(signals.isPeerRecordingVoice(10), isFalse);

        clock.elapse(const Duration(seconds: 13));
        expect(raised, 0);
      });
    });

    test('a disconnect stops the timers but keeps both indicators until a '
        'connect', () {
      inFakeTime((clock) {
        var raised = 0;
        signals
          ..showTyping(10, textOn)
          ..showTyping(10, voiceOn);
        onRaise(() => raised++);

        signals.reset(SignalReset.disconnect);
        clock.elapse(const Duration(seconds: 13));
        expect(signals.isPeerTyping(10), isTrue);
        expect(signals.isPeerRecordingVoice(10), isTrue);
        expect(raised, 0);

        signals.reset(SignalReset.reconnect);
        expect(signals.isPeerTyping(10), isFalse);
        expect(signals.isPeerRecordingVoice(10), isFalse);
      });
    });
  });
}

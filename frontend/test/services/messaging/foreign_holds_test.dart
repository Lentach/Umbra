import 'dart:async';
import 'dart:convert';

import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart' show CalmConfirm;
import 'package:fireplace/services/api_service.dart';
import 'package:fireplace/services/box/box_device_list_refresh.dart';
import 'package:fireplace/services/box/box_friend_gate.dart';
import 'package:fireplace/services/box_hidden_notifier.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:fireplace/services/encryption/prekey_identity.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/incoming_message_sound_service.dart';
import 'package:fireplace/services/messaging/account_scope.dart';
import 'package:fireplace/services/messaging/arrival_alerts.dart';
import 'package:fireplace/services/messaging/box_link_holder.dart';
import 'package:fireplace/services/messaging/box_link_slot.dart';
import 'package:fireplace/services/messaging/calm_holds.dart';
import 'package:fireplace/services/messaging/chat_directory.dart';
import 'package:fireplace/services/messaging/foreign_holds.dart';
import 'package:fireplace/services/messaging/frame_sender.dart';
import 'package:fireplace/services/messaging/message_outbox.dart';
import 'package:fireplace/services/messaging/open_chat_timeline.dart';
import 'package:fireplace/services/messaging/owed_frames.dart';
import 'package:fireplace/services/messaging/read_chains.dart';
import 'package:fireplace/services/messaging/signal_port.dart';
import 'package:fireplace/services/messaging/signal_sender.dart';
import 'package:fireplace/services/messaging/stored_records.dart';
import 'package:fireplace/utils/e2e_diag_log.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/box_send_fakes.dart';
import '../../support/chat_seed.dart';
import '../../support/contact_seed.dart';

/// The encryption layer as a hold asks it, scripted, with each call in [log].
class _HoldsEncryption extends ScriptedSendEncryption {
  _HoldsEncryption(super.store, this.log);

  final List<String> log;

  /// Whether a frame under a new key may wait calmly.
  bool eligible = true;

  /// Runs once inside the next look at [eligible], before it is answered.
  Future<void> Function()? duringLook;

  @override
  Future<bool> calmHoldEligible(int userId) async {
    final run = duringLook;
    duringLook = null;
    await run?.call();
    return eligible;
  }

  @override
  void holdCalm(int userId) => log.add('kept calm');

  @override
  void releaseCalm(int userId) => log.add('let go');

  /// The ciphertext behind each visible hold; it stands once [redHold] is done.
  final List<String> red = [];
  Completer<void>? redHold;

  @override
  Future<void> holdForeignFrame(int userId, String ciphertext) async {
    red.add(ciphertext);
    await redHold?.future;
    log.add('red');
  }

  /// What the tap's check answers, once [answerHold] is done, and what it was
  /// asked, as (friend, device, key, time of the note).
  CalmConfirm answer = CalmConfirm.confirmed;
  Completer<void>? answerHold;
  final List<(int, int, String, DateTime)> asked = [];

  @override
  Future<CalmConfirm> confirmCalmKey(
    int peerId,
    int deviceId,
    String frameIdentityBase64, {
    required int noteAtMs,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    asked.add((
      peerId,
      deviceId,
      frameIdentityBase64,
      DateTime.fromMillisecondsSinceEpoch(noteAtMs, isUtc: true),
    ));
    await answerHold?.future;
    return answer;
  }

  @override
  Future<void> drainReleasedFrames(int peerId) async => log.add('frames read');
}

/// The box with each permit to write to a friend in [log]: the send pump was
/// kicked and looks what waits for him. While a calm line holds him it asks for
/// none, so a kick before the line went leaves nothing there.
class _PumpedBox extends ShellBox {
  _PumpedBox(this.log);

  final List<String> log;

  @override
  FriendPermit? permitFor(
    int friend, {
    Iterable<ContactOutbound> to = const [],
    bool goodbye = false,
  }) {
    log.add('pump');
    return super.permitFor(friend, to: to, goodbye: goodbye);
  }
}

/// The chat list with each step of telling the person in [log].
class _ChatList extends ConversationsProvider {
  _ChatList(this.log);

  final List<String> log;
  bool muted = false;

  @override
  bool isChatMuted(int conversationId) => muted;

  @override
  void noteHeldArrival(int conversationId, DateTime receivedAt) =>
      log.add('chat $conversationId moves');

  @override
  void revealChat(int conversationId) => log.add('chat $conversationId shows');

  @override
  void incrementUnreadCount(int conversationId, {int? boxId}) =>
      log.add('chat $conversationId unread by $boxId');

  @override
  void postHiddenArrivalCard(int conversationId) =>
      log.add('page card $conversationId');
}

/// Bob's PreKey frame under [key]; [n] tells apart two frames of one key.
String _frameOf(int key, {int n = 0}) {
  final message = base64Decode(_preKeyMessage)
    ..[37] = n
    ..[72] = key;
  return '3:${base64Encode(message)}';
}

/// The holds' rules (PR 2.4-3 of the messaging refactor, release-4 design §3):
/// which frame waits calmly and which turns the red bar on, what the person is
/// told about it and how often, what the tap does, and what a hold that ends
/// takes with it. Each test is red under a recorded mutant
/// (`scripts/messaging-mutants.mjs`, ids FH).
///
/// This device is device 1 of account 5. Bob (2) has device 4 and chat 10; the
/// chat on screen is another one, 11, unless a test says so.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const own = 5;
  const bob = 2;
  const device = 4;
  const chat = 10;
  const otherChat = 11;
  final arrived = DateTime.utc(2026, 12, 22, 12);

  late ForeignHolds holds;
  late ReadChains chains;
  late _HoldsEncryption encryption;
  late _ChatList chats;
  late ContactStore store;

  /// What happened, in order: the calls above, 'card' for the native app's
  /// card, and 'drawn: …' each time the shell was told to draw, with what
  /// Bob's line showed then.
  late List<String> log;

  /// The person views this chat (null: the chat list names none).
  late void Function(int? chat) view;

  /// The rows of this chat are the open chat's.
  late Future<void> Function(int chat) open;

  /// How many times the sound was asked for.
  late int Function() sounds;

  Future<void> settle([int turns = 40]) async {
    for (var i = 0; i < turns; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    store = await openContactStore([
      contactRecord(bob, 'bob', ContactState.friend, chatId: chat),
    ], selfId: own);
    final service = EncryptionService();
    await service.initialize(
      own,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    log = [];
    encryption = _HoldsEncryption(service, log)
      ..lists[bob] = enrolledList([device]);
    chats = _ChatList(log)
      ..contactStore = store
      ..setCurrentUserId(own);
    seedConversations(chats, [
      {
        ...boxSendConversation(),
        'id': chat,
        'userOne': {'id': own, 'username': 'alice', 'tag': '0005'},
      },
    ]);
    final box = _PumpedBox(log)..addresses[bob] = {device: boxAddress(device)};
    var minute = 0;
    final alerts = DeviceArrivalAlerts(
      sound: IncomingMessageSoundService(),
      hiddenNotifier: BoxHiddenNotifier(
        isHidden: () => true,
        post: () async => log.add('card'),
        // Moves on at every look: the notifier's own window hides none.
        now: () => arrived.add(Duration(minutes: minute++)),
      ),
    )..enableSoundForTest(on: false);
    addTearDown(alerts.dispose);
    final account = AccountScope()..userId = own;
    final signal = EncryptionSignalPort()..provider = encryption;
    final directory = ConversationsChatDirectory()..provider = chats;
    final links = BoxLinkHolder()..attach(BoxLinks(outbox: box), alive: null);
    final timeline = OpenChatTimeline();
    final calm = CalmHolds();
    final frames = FrameSender(
      account: account,
      signal: signal,
      chats: directory,
      holds: calm,
      box: links,
      lists: BoxDeviceListRefresh(users: () => const [], fetch: (_) async {}),
    );
    chains = ZonedReadChains();
    holds = BoxForeignHolds(
      account: account,
      keys: signal,
      chats: directory,
      timeline: timeline,
      calm: calm,
      chains: chains,
      alerts: alerts,
      outbox: BoxMessageOutbox(
        account: account,
        signal: signal,
        rows: signal,
        box: links,
        chats: directory,
        timeline: timeline,
        frames: frames,
        owed: OwedFrameLadder(account: account, box: links, frames: frames),
        signals: SignalSender(
          account: account,
          frames: frames,
          box: links,
          owed: signal,
        ),
        api: ApiService(baseUrl: 'http://localhost:3000'),
        records: BoxStoredRecords(
          account: account,
          signal: signal,
          rows: signal,
          chats: directory,
        ),
        sendTimer: (peer, seconds, at) async {},
        mediaCrypto: ReversingMediaCrypto(),
      ),
    );
    view = (c) => directory.activeConversationIdOverride = c;
    open = (c) async => timeline.openChat(c, const [], DateTime.now());
    sounds = () => alerts.soundRequestsForTest;
    holds.changed.listen(
      () => log.add('drawn: ${holds.stateOf(bob)?.name ?? 'no line'}'),
    );
    view(otherChat);
    await settle();
    log.clear();
  });

  /// Bob's frame number [n] under [key], as the journal holds it.
  Future<MessageModel> frame(int n, {int key = 1, int at = chat}) async {
    final row = await store.journalDelivery(
      rid: 'rid-bob',
      id: 'm$n',
      peerUserId: bob,
      senderDeviceId: device,
      signal: _frameOf(key, n: n),
      receivedAt: arrived,
    );
    return MessageModel(
      id: row!.localId,
      content: '',
      senderId: bob,
      senderUsername: 'bob',
      conversationId: at,
      createdAt: arrived,
      encryptedContent: row.signal,
      originDeviceId: device,
    );
  }

  ContactRecord bobAs(ContactState state) =>
      contactRecord(bob, 'bob', state, chatId: chat);

  Future<bool> hold(
    MessageModel msg, {
    ContactState bobIs = ContactState.friend,
    bool remint = false,
    DateTime? at,
  }) => holds.hold(
    msg,
    bobAs(bobIs),
    remint: remint,
    receivedAt: at ?? arrived,
  );

  /// Bob's frame waits calmly; the log starts again after it.
  Future<MessageModel> waitingFrame() async {
    final msg = await frame(1);
    expect(await hold(msg), isFalse);
    expect(holds.stateOf(bob), CalmHoldState.waiting);
    await settle();
    log.clear();
    return msg;
  }

  group('a frame under a key the person has not confirmed', () {
    test('waits calmly for a friend who may: it is not finished, its line is '
        'drawn, and only then the person is told', () async {
      final msg = await frame(1);

      expect(await hold(msg), isFalse);

      expect(holds.stateOf(bob), CalmHoldState.waiting);
      expect(log, [
        'kept calm',
        'drawn: waiting',
        'chat 10 moves',
        'card',
        'chat 10 shows',
        'chat 10 unread by ${msg.id}',
        'page card 10',
      ]);
    });

    test('turns the red bar on for any other friend, and the person is told '
        'once it is up', () async {
      encryption.eligible = false;
      final msg = await frame(1);

      expect(await hold(msg), isFalse);

      expect(holds.stateOf(bob), isNull);
      expect(encryption.red, [msg.encryptedContent]);
      expect(log.take(3), ['red', 'chat 10 moves', 'card']);
    });

    test('is finished when it names no key', () async {
      final msg = (await frame(1)).copyWith(encryptedContent: '3:AAAA');

      expect(await hold(msg), isTrue);

      expect(holds.stateOf(bob), isNull);
      expect(log, isEmpty);
    });

    test('is finished when Bob is no friend any more, and the line that waited '
        'goes with it', () async {
      await waitingFrame();
      final late = await frame(2);

      expect(await hold(late, bobIs: ContactState.former), isTrue);

      expect(holds.stateOf(bob), isNull);
      expect(log, ['let go', 'drawn: no line']);
      expect(encryption.red, isEmpty);
    });

    test('of a second key never waits calmly: the line holds what is sent '
        'until the red bar is up, then goes', () async {
      await waitingFrame();
      final barUp = encryption.redHold = Completer<void>();
      final second = hold(await frame(2, key: 2));
      await settle();
      expect(holds.stateOf(bob), CalmHoldState.waiting);
      expect(log, isEmpty);

      barUp.complete();

      expect(await second, isFalse);
      await settle();
      expect(holds.stateOf(bob), isNull);
      expect(log.first, 'red');
      expect(log.last, 'pump');
    });

    test('is named in the diagnostic log once, however often the box hands it '
        'over', () async {
      Iterable<String> logged(String step) =>
          E2eDiagLog.entries.where((line) => line.contains(' $step | '));
      E2eDiagLog.clear();
      final calm = await frame(1);
      await hold(calm);
      await hold(calm);
      expect(logged('BOX_FOREIGN_IDENTITY_CALM'), hasLength(1));

      encryption.eligible = false;
      final red = await frame(2, key: 2);
      await hold(red);
      await hold(red);
      expect(logged('BOX_FOREIGN_IDENTITY_HELD'), hasLength(1));

      final behind = await frame(3);
      await holds.holdBehind(behind, bobAs(ContactState.friend));
      await holds.holdBehind(behind, bobAs(ContactState.friend));
      expect(logged('BOX_FOREIGN_IDENTITY_HELD'), hasLength(2));
    });
  });

  group('the person is told', () {
    test('once per frame, however often the box hands it over; the chat takes '
        'its time again on every one', () async {
      final msg = await waitingFrame();

      await hold(msg);

      expect(log, ['kept calm', 'drawn: waiting', 'chat 10 moves']);
    });

    test('by a sound and no unread mark in the chat on screen, by the mark '
        'alone in any other', () async {
      view(chat);
      await hold(await frame(1));
      expect(sounds(), 1);
      expect(log.where((line) => line.contains('unread')), isEmpty);
      expect(log.last, 'page card 10');

      view(otherChat);
      final msg = await frame(2);
      await hold(msg);
      expect(sounds(), 1);
      expect(log, contains('chat 10 unread by ${msg.id}'));
    });

    test('by a sound too when the chat just opened is not named by the chat '
        'list yet', () async {
      view(null);
      await open(chat);

      await hold(await frame(1));

      expect(sounds(), 1);
    });

    test('without the native card in a muted chat', () async {
      chats.muted = true;
      final msg = await frame(1);

      await hold(msg);

      expect(log, isNot(contains('card')));
      expect(log, contains('chat 10 unread by ${msg.id}'));
    });

    test('by the native card alone while Bob has no chat here', () async {
      await hold(await frame(1, at: 0));

      expect(log, ['kept calm', 'drawn: waiting', 'card']);
    });

    test('nothing about a frame whose read outlived its session', () async {
      final msg = await frame(1);
      final read = chains.run(bob, () => hold(msg));
      chains.reset(ReadReset.freshConnect);

      await read;

      expect(log, ['kept calm', 'drawn: waiting']);
    });

    test("nothing once another account signed in while the frame's row was "
        'being marked as announced', () async {
      final marked = Completer<void>();
      Completer<void>? release;
      store = ContactStore(
        open: PrefsContentKv.open,
        // The row is written; the lock around it is given back late.
        lock: <T>(_, action) async {
          final done = await action();
          await release?.future;
          return done;
        },
        accepts: (_) => true,
      );
      await store.open(own);
      chats.contactStore = store;
      final msg = await frame(1);
      release = marked;
      final read = chains.run(bob, () => hold(msg));
      await settle();
      log.clear();

      chains.reset(ReadReset.signOut);
      await store.open(own + 1);
      marked.complete();
      await read;

      expect(log, isEmpty);
      expect(sounds(), 0);
    });
  });

  group("the tap on Bob's line", () {
    test('checks the key that waits; confirmed, the line goes, the held frames '
        'are read, then what waited to be sent goes', () async {
      final msg = await waitingFrame();

      await holds.confirm(bob);

      expect(encryption.asked, [
        (
          bob,
          device,
          preKeyIdentityOf(msg.encryptedContent!)!,
          arrived.subtract(const Duration(milliseconds: 1)),
        ),
      ]);
      expect(holds.stateOf(bob), isNull);
      expect(log, ['drawn: checking', 'drawn: no line', 'frames read', 'pump']);
      expect(encryption.red, isEmpty);
    });

    test('dates the key change just before the earliest frame held, whatever '
        'order they came in', () async {
      final earliest = arrived.subtract(const Duration(hours: 1));
      await hold(await frame(1));
      await hold(await frame(2), at: earliest);
      await hold(await frame(3), at: arrived.add(const Duration(hours: 1)));

      await holds.confirm(bob);

      expect(
        encryption.asked.single.$4,
        earliest.subtract(const Duration(milliseconds: 1)),
      );
    });

    test('runs once at a time', () async {
      await waitingFrame();
      final answered = encryption.answerHold = Completer<void>();
      final first = holds.confirm(bob);
      await settle();

      // Not awaited: a second run would wait for the same answer.
      unawaited(holds.confirm(bob));
      await settle();
      expect(encryption.asked, hasLength(1));

      answered.complete();
      await first;
      expect(holds.stateOf(bob), isNull);
    });

    test('with no answer keeps the line, to be tapped again; nothing is sent '
        'and no bar shows', () async {
      await waitingFrame();
      encryption.answer = CalmConfirm.transient;

      await holds.confirm(bob);
      await settle();
      expect(log, ['drawn: checking', 'drawn: failed']);
      expect(encryption.red, isEmpty);

      await holds.confirm(bob);
      expect(encryption.asked, hasLength(2));
    });

    test('settles the line it was made on, though another frame of that key '
        'came meanwhile', () async {
      await waitingFrame();
      encryption.answer = CalmConfirm.transient;
      final answered = encryption.answerHold = Completer<void>();
      final tap = holds.confirm(bob);
      await settle();
      await hold(await frame(2));
      expect(holds.stateOf(bob), CalmHoldState.checking);

      answered.complete();
      await tap;

      expect(holds.stateOf(bob), CalmHoldState.failed);
    });

    test('asks the server nothing once Bob may not wait calmly any more: the '
        'red bar, then the line goes', () async {
      final msg = await waitingFrame();
      encryption.eligible = false;
      final barUp = encryption.redHold = Completer<void>();
      final tap = holds.confirm(bob);
      await settle();
      expect(encryption.red, [msg.encryptedContent]);
      expect(holds.stateOf(bob), CalmHoldState.checking);
      expect(log, ['drawn: checking']);

      barUp.complete();
      await tap;

      expect(encryption.asked, isEmpty);
      expect(log, ['drawn: checking', 'red', 'pump', 'drawn: no line']);
    });

    test('refused is the red bar, then the line goes', () async {
      final msg = await waitingFrame();
      encryption.answer = CalmConfirm.refused;
      final barUp = encryption.redHold = Completer<void>();
      final tap = holds.confirm(bob);
      await settle();
      expect(encryption.red, [msg.encryptedContent]);
      expect(holds.stateOf(bob), CalmHoldState.checking);
      expect(log, ['drawn: checking']);

      barUp.complete();
      await tap;

      expect(log, ['drawn: checking', 'red', 'pump', 'drawn: no line']);
    });

    group('leaves the line that took its place while it', () {
      /// Bob's line ends and a later frame of his makes a new one.
      Future<void> replaceLine() async {
        holds.end(bob);
        encryption.eligible = true;
        await hold(await frame(2));
        expect(holds.stateOf(bob), CalmHoldState.waiting);
      }

      setUp(waitingFrame);

      tearDown(() => expect(holds.stateOf(bob), CalmHoldState.waiting));

      test('looked whether Bob may wait calmly', () async {
        encryption.duringLook = () async {
          await replaceLine();
          encryption.eligible = false;
        };

        await holds.confirm(bob);

        expect(encryption.red, isEmpty);
      });

      for (final answer in [CalmConfirm.confirmed, CalmConfirm.refused]) {
        test('checked the key: ${answer.name}', () async {
          encryption.answer = answer;
          final answered = encryption.answerHold = Completer<void>();
          final tap = holds.confirm(bob);
          await settle();
          await replaceLine();

          answered.complete();
          await tap;

          expect(encryption.red, isEmpty);
          expect(log, isNot(contains('frames read')));
        });
      }

      for (final refused in [true, false]) {
        test(
          'put the red bar up, ${refused ? 'refused' : 'no longer '
                    'eligible'}',
          () async {
            encryption
              ..answer = CalmConfirm.refused
              ..eligible = refused;
            final barUp = encryption.redHold = Completer<void>();
            final tap = holds.confirm(bob);
            await settle();
            expect(encryption.red, hasLength(1));
            await replaceLine();

            barUp.complete();
            await tap;
          },
        );
      }
    });
  });

  group("the line of a key Bob's identity reached another way", () {
    test('goes with the first frame of that key, and what waited to be sent '
        'goes; a frame of another key leaves it', () async {
      final msg = await waitingFrame();

      holds.settle(await frame(2, key: 2));
      await settle();
      expect(holds.stateOf(bob), CalmHoldState.waiting);
      expect(log, isEmpty);

      holds.settle(msg);
      await settle();
      expect(holds.stateOf(bob), isNull);
      expect(log, ['pump']);
    });
  });

  group('a frame held as the first of a new install', () {
    test('is known as one when its key is accepted, once', () async {
      final msg = await frame(1);
      await hold(msg, remint: true);

      expect(holds.settle(msg), isTrue);
      expect(holds.settle(msg), isFalse);
    });

    test('is known as one behind the red bar too', () async {
      encryption.eligible = false;
      final msg = await frame(1);
      await hold(msg, remint: true);

      expect(holds.settle(msg), isTrue);
    });

    test('is not once it was opened, nor once Bob was no friend', () async {
      final opened = await frame(1);
      await hold(opened, remint: true);
      holds.opened(opened.id);
      expect(holds.settle(opened), isFalse);

      final dropped = await frame(2);
      await hold(dropped, remint: true);
      await hold(dropped, bobIs: ContactState.former);
      expect(holds.settle(dropped), isFalse);
    });
  });

  test('a message that cannot be read waits behind the held frame, and is '
      'finished once Bob is no friend, his line with it', () async {
    await waitingFrame();
    final behind = await frame(2);

    expect(
      await holds.holdBehind(behind, bobAs(ContactState.friend)),
      isFalse,
    );
    expect(holds.stateOf(bob), CalmHoldState.waiting);

    expect(await holds.holdBehind(behind, bobAs(ContactState.former)), isTrue);
    expect(holds.stateOf(bob), isNull);
  });

  group('the friendship with Bob ends:', () {
    setUp(() async {
      await encryption.saveBoxUnsent(own, 'temp_1_1_5', {
        'c': chat,
        'at': DateTime.now().millisecondsSinceEpoch,
      });
      await encryption.setBoxUnsentWaiting(own, 'temp_1_1_5', waiting: true);
    });

    /// What waits to be sent, as the next start finds it.
    Future<Iterable<String>> waiting() async {
      await settle();
      return (await encryption.boxUnsentWaiting(own)).keys;
    }

    test('his line goes and is drawn no more, the encryption layer lets his '
        'frames go, and what waited is an ordinary failed send', () async {
      await waitingFrame();
      expect(await waiting(), ['temp_1_1_5']);

      holds.end(bob);

      expect(holds.stateOf(bob), isNull);
      expect(log, ['let go', 'drawn: no line']);
      expect(await waiting(), isEmpty);
    });

    test('with no line nothing happens', () async {
      holds.end(bob);

      expect(log, isEmpty);
      expect(await waiting(), ['temp_1_1_5']);
    });
  });

  for (final kind in HoldReset.values) {
    test('a ${kind.name} reset forgets the line and which frame was held as '
        "a new install's", () async {
      final msg = await frame(1);
      await hold(msg, remint: true);

      holds.reset(kind);

      expect(holds.stateOf(bob), isNull);
      expect(holds.settle(msg), isFalse);
    });
  }
}

/// A well-formed PreKey message: its base key ends at byte 37, its identity
/// key at byte 72.
const String _preKeyMessage =
    'MwgBEiEF8XtNDxeg2ODSgZF9WzVljKAMi3o96BhcopC0f2ZzJA8aIQWh/Y/iTdmccK1M'
    'nZQbohLmkNKukx7hQq+GoBM91A3QOSJCMwohBWZpIX1eQ70M8lhtsgQWqySjribgVuGVTemA'
    'E6pPRc1DEAAYACIQG37J1whZWDe3BNmtRAH7JZh4RSdyY8BeKAEwAQ==';

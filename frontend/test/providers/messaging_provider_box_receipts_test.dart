import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/services/box/box_frame.dart';
import 'package:fireplace/services/box/box_friends.dart';
import 'package:fireplace/services/box/box_outbox.dart';
import 'package:fireplace/services/box/box_siblings.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/device_list/device_list_cache.dart';
import 'package:fireplace/services/device_list/device_list_canonical.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/box_links.dart';
import '../support/chat_seed.dart';

/// The real plaintext store; Signal and the device lists are faked. An
/// outbound "ciphertext" is `3:` + base64(plaintext), so every frame handed
/// to the box can be read back; an inbound one decrypts to [inbound].
class _Encryption extends EncryptionProvider {
  _Encryption(this.store) : super(service: store);

  final EncryptionService store;
  final Map<int, VerifiedDeviceList> lists = {};
  final Set<(int, int)> sessions = {};
  String inbound = '{}';

  /// While set, the drop of a kept send waits for it: a sent message is being
  /// filed.
  Completer<void>? dropHold;

  @override
  Future<void> dropBoxUnsent(int userId, String tempId) async {
    await super.dropBoxUnsent(userId, tempId);
    await dropHold?.future;
  }

  @override
  bool get isE2EReady => true;

  @override
  bool get hadIdentityReset => false;

  @override
  int get ownDeviceId => 1;

  @override
  bool get ownDeviceIdConfirmed => true;

  @override
  VerifiedDeviceList? cachedDeviceList(int userId) => lists[userId];

  @override
  Future<VerifiedDeviceList> getVerifiedDeviceList(
    int userId, {
    bool forceRefresh = false,
    bool batched = false,
    Duration timeout = const Duration(seconds: 10),
  }) async => lists[userId] ?? const VerifiedDeviceList.notEnrolled();

  @override
  Future<bool> hasSessionWith(int peerUserId, {int deviceId = 1}) async =>
      sessions.contains((peerUserId, deviceId));

  @override
  Future<void> ensureSession(int recipientId, {int deviceId = 1}) async {
    clearSessionRebuild(recipientId, deviceId: deviceId);
    sessions.add((recipientId, deviceId));
  }

  @override
  Future<String> encrypt(
    int recipientId,
    String plaintext, {
    int deviceId = 1,
    bool Function(String? remoteIdentity)? admit,
  }) async => '3:${base64Encode(utf8.encode(plaintext))}';

  @override
  Future<String> decrypt(
    int senderId,
    String ciphertext, {
    int? messageId,
    int deviceId = 1,
    void Function(String? remoteIdentity)? onIdentity,
  }) async => inbound;

  @override
  Future<bool> carriesOwnIdentity(String ciphertext) async => true;

  @override
  Future<bool> preKeyWouldReplaceSession(
    int userId,
    int deviceId,
    String ciphertext,
  ) async => false;
}

/// One frame the box took: where, what, and how it is kept (E61a).
typedef _Sent = ({ContactOutbound to, BoxFrame frame, BoxSendMode? mode});

class _Outbox implements BoxOutbox {
  final Map<int, Map<int, ContactOutbound>> addresses = {};
  final Map<int, ContactOutbound> siblings = {};
  final List<_Sent> delivered = [];

  /// While set, the box refuses every `send`.
  bool refuseAll = false;

  /// While set, no `send` is answered.
  bool silent = false;

  /// While set, a `send` is recorded and then waits for it: a slow box.
  Completer<void>? hold;
  int _next = kFirstLocalMessageId + 500;

  @override
  Map<int, ContactOutbound> addressesFor(int peerUserId) =>
      addresses[peerUserId] ?? const {};

  @override
  Map<int, ContactOutbound> siblingAddresses() => siblings;

  @override
  Iterable<int> coveredPeers() => [
    for (final MapEntry(:key, :value) in addresses.entries)
      if (value.isNotEmpty) key,
  ];

  @override
  Future<BoxSendOutcome> deliver(
    ContactOutbound to,
    Uint8List body, {
    BoxSendMode? mode,
  }) async {
    delivered.add((to: to, frame: BoxFrame.decode(body)!, mode: mode));
    await hold?.future;
    if (silent) return BoxSendOutcome.unknown;
    return refuseAll ? BoxSendOutcome.failed : BoxSendOutcome.taken;
  }

  @override
  Future<int?> nextLocalId() async => _next++;

  @override
  Future<BoxResult<void>> deleteMedia(Uint8List id, Uint8List secret) async =>
      const BoxOk(null);

  @override
  Future<BoxResult<BoxMediaRef>> uploadMedia(
    ContactOutbound to,
    Uint8List framed,
  ) async => throw UnimplementedError();

  @override
  Future<BoxResult<Uint8List>> downloadMedia(Uint8List id) async =>
      throw UnimplementedError();
}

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

class _Link implements BoxSiblingLink {
  final Map<int, ContactRecord> contacts = {};

  @override
  ContactRecord? contactOf(int userId) => contacts[userId];

  @override
  Future<void> rekeySibling(int deviceId) async {}

  @override
  bool awaitingRekeyFrom(int deviceId) => false;

  @override
  void rekeyAnswered(int deviceId) {}

  @override
  Future<SiblingWrite> takeSiblingHandoff(
    int deviceId, {
    required String sid,
    required String sealPub,
  }) async => SiblingWrite.stored;

  @override
  Future<SiblingWrite> siblingAcked(int deviceId, String sid) async =>
      SiblingWrite.stored;
}

/// The friend side: whether this device is on the box, and the records.
class _Friends implements BoxFriendLink {
  final Map<int, ContactRecord> contacts = {};

  @override
  bool get onBox => true;

  @override
  ContactRecord? contactOf(int userId) => contacts[userId];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

VerifiedDeviceList _enrolled(List<int> live) => VerifiedDeviceList.enrolled(
  version: 3,
  listHash: 'H' * 44,
  devices: [
    for (final id in live)
      DeviceListEntry(deviceId: id, platform: 'test', addedAtMs: 0),
  ],
);

ContactOutbound _address(int device) => ContactOutbound(
  peerDeviceId: device,
  sid: 'sid-$device',
  sealPub: 'seal',
  idk: null,
);

ContactOutbound _selfQueue(int device) => ContactOutbound(
  peerDeviceId: device,
  sid: 'self-$device',
  sealPub: 'seal',
  idk: null,
);

const Map<String, dynamic> _bobConv = {
  'id': 10,
  'userOne': {'id': 1, 'username': 'alice', 'tag': '0001'},
  'userTwo': {'id': 2, 'username': 'bob', 'tag': '0002'},
  'createdAt': '2026-01-01T00:00:00.000Z',
  'unreadCount': 0,
  'lastMessage': null,
};

const Map<String, dynamic> _carolConv = {
  'id': 11,
  'userOne': {'id': 1, 'username': 'alice', 'tag': '0001'},
  'userTwo': {'id': 3, 'username': 'carol', 'tag': '0003'},
  'createdAt': '2026-01-01T00:00:00.000Z',
  'unreadCount': 0,
  'lastMessage': null,
};

const _bob = ContactRecord(
  userId: 2,
  username: 'bob',
  tag: '0002',
  state: ContactState.friend,
  legacy: ContactLegacy(conversationId: 10),
);

String _wire(int n) => 'wire-bob-${n.toString().padLeft(4, '0')}';

/// Receipts and typing over the box (metadata-privacy slice (g), decisions
/// 61–62, E61a–E61f): Alice (user 1, device 1; sibling device 3) and Bob
/// (user 2, devices 1 and 2) in box chat 10.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MessagingProvider provider;
  late ConversationsProvider conversations;
  late _Encryption encryption;
  late _Outbox outbox;
  late _Link link;
  late ContactStore store;
  late List<(String, Object?)> emitted;
  var switchOn = false;
  var nextLocal = kFirstLocalMessageId;

  MessagingProvider newProvider() => MessagingProvider()
    ..setConversationsProvider(conversations)
    ..setEncryptionProvider(encryption)
    ..setCurrentUserId(1)
    ..setToken('tok')
    ..setIncomingMessageSoundEnabledForTest(false)
    ..onConnect(false)
    ..setEmitCallback((event, data) => emitted.add((event, data)))
    ..boxLinks.wire(outbox: outbox, siblings: link)
    ..receiptsAndTyping = (() => switchOn);

  ConversationsProvider newConversations() {
    final convs = ConversationsProvider()
      ..contactStore = store
      ..setCurrentUserId(1);
    seedConversations(convs, [_bobConv, _carolConv]);
    return convs..openConversation(10);
  }

  Future<void> pump([int turns = 60]) async {
    for (var i = 0; i < turns; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> setUpWith() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    switchOn = false;
    final service = EncryptionService();
    await service.initialize(
      1,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    encryption = _Encryption(service)
      ..lists[2] = _enrolled([1, 2])
      ..lists[1] = _enrolled([1, 3]);
    final kv = await PrefsContentKv.open();
    store = ContactStore(
      open: () async => kv,
      lock: <T>(_, action) => action(),
      accepts: (_) => true,
    );
    await store.open(1);
    outbox = _Outbox()
      ..addresses[2] = {1: _address(1), 2: _address(2)}
      ..siblings[3] = _selfQueue(3);
    link = _Link()..contacts[2] = _bob;
    emitted = [];
    conversations = newConversations();
    await store.settled;
    provider = newProvider()..refreshBoxDeviceLists();
    await pump();
  }

  setUp(setUpWith);
  tearDown(() {
    if (!provider.isDisposed) provider.dispose();
  });

  List<String> events() => [for (final (e, _) in emitted) e];

  Map<String, dynamic> envelopeOf(_Sent sent) =>
      jsonDecode(utf8.decode(sent.frame.signal)) as Map<String, dynamic>;

  /// The frames handed to the box that are `rcpt` of [kind] (`d` or `r`).
  List<_Sent> receiptFrames(String kind) => [
    for (final sent in outbox.delivered)
      if (envelopeOf(sent)['t'] == 'rcpt' && envelopeOf(sent)['k'] == kind)
        sent,
  ];

  BoxInboxEntry entry({int peer = 2, int device = 1, bool viaSelf = false}) =>
      BoxInboxEntry(
        rid: viaSelf ? 'self-rid' : 'rid',
        id: 'm${nextLocal - kFirstLocalMessageId}',
        localId: nextLocal++,
        peerUserId: peer,
        senderDeviceId: device,
        signal: '2:AQID',
        receivedAt: DateTime.now().toUtc(),
        acked: true,
        viaSelfQueue: viaSelf,
      );

  /// Bob's box message [text] under wire id [wire]; its local id.
  Future<int> fromBob(
    String text, {
    required String wire,
    int turns = 60,
  }) async {
    encryption.inbound = jsonEncode(
      E2eEnvelope.build(
        text,
        msgId: wire,
        sentAt: DateTime.now().toUtc().subtract(const Duration(minutes: 1)),
      ),
    );
    final e = entry();
    expect(await provider.consumeBoxEntry(e, _bob), isTrue);
    await pump(turns);
    return e.localId;
  }

  /// Our own box message, sent from this device over the box.
  Future<MessageModel> mine(String text) async {
    provider.sendMessage(text);
    await pump();
    final row = provider.messages.last;
    expect(isLocalMessageId(row.id), isTrue, reason: 'went over the box');
    outbox.delivered.clear();
    emitted.clear();
    return row;
  }

  /// A frame from Bob's device 1. True when it is finished with.
  Future<bool> bobDoes(Map<String, dynamic> envelope) async {
    encryption.inbound = jsonEncode(envelope);
    final done = await provider.consumeBoxEntry(entry(), _bob);
    await pump();
    return done;
  }

  /// A frame from our sibling device 3, on our self-queue.
  Future<bool> siblingDoes(Map<String, dynamic> envelope) async {
    encryption.inbound = jsonEncode(envelope);
    final done = await provider.consumeBoxEntry(
      entry(peer: 1, device: 3, viaSelf: true),
      null,
    );
    await pump();
    return done;
  }

  Map<String, dynamic> receipt(E2eReceiptKind kind, List<String> wires) =>
      E2eEnvelope.buildReceipt(kind, wires);

  Map<String, dynamic> typing(E2eTypingKind kind, {required bool on}) =>
      E2eEnvelope.buildTyping(kind, on: on);

  MessageModel? row(int id) =>
      provider.messages.where((m) => m.id == id).firstOrNull;

  /// A fresh app on the same disk.
  /// [open]: with Bob's chat opened, as the app shows it.
  Future<void> restart({bool open = true}) async {
    provider.dispose();
    final service = EncryptionService();
    await service.initialize(
      1,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    final lists = encryption.lists;
    final sessions = encryption.sessions;
    encryption = _Encryption(service)
      ..lists.addAll(lists)
      ..sessions.addAll(sessions);
    conversations = newConversations();
    await store.settled;
    provider = newProvider()..refreshBoxDeviceLists();
    if (open) provider.getMessages(10);
    await pump(120);
  }

  /// Shows Carol's chat instead of Bob's: nothing of Bob's is read here.
  void showCarol() {
    conversations.openConversation(11);
    provider.setActiveConversationIdForTest(11);
  }

  /// Every frame handed to the box went to one of Bob's devices, [mode].
  void expectPeerFramesOnly(BoxSendMode mode) {
    expect(outbox.delivered, isNotEmpty);
    for (final sent in outbox.delivered) {
      expect(sent.to.sid, startsWith('sid-'), reason: 'never a sent copy');
      expect(sent.mode, mode);
    }
  }

  /// [body] with the whole setup rebuilt in fake time: a future made in
  /// the real zone never completes inside `fakeAsync`.
  void inFakeTime(void Function(FakeAsync clock) body) => fakeAsync((clock) {
    var ready = false;
    unawaited(setUpWith().then((_) => ready = true));
    clock.elapse(const Duration(seconds: 1));
    expect(ready, isTrue);
    switchOn = true;
    body(clock);
  });

  /// Runs [step] to completion in fake time, [taking] that long.
  void settle(
    FakeAsync clock,
    Future<Object?> Function() step, {
    Duration taking = const Duration(milliseconds: 50),
  }) {
    var done = false;
    unawaited(step().then((_) => done = true));
    clock.elapse(taking);
    expect(done, isTrue);
  }

  group('with the switch OFF (E61c)', () {
    test(
      'no read receipt and no typing is sent, every rcpt r and typ received '
      'is ignored, and a rcpt d received is honoured',
      () async {
        await fromBob('hi', wire: _wire(1));
        provider
          ..onBoxReadsIdle()
          ..markConversationRead(10)
          ..emitTyping()
          ..sendRecordingVoiceIndicator(2, 10, isRecording: true);
        await pump();
        expect(outbox.delivered, isEmpty);
        expect(
          events(),
          isNot(anyOf(contains('typing'), contains('recordingVoice'))),
        );

        final own = await mine('yo');
        expect(
          await bobDoes(receipt(E2eReceiptKind.read, [own.wireId!])),
          isTrue,
        );
        expect(row(own.id)!.deliveryStatus, MessageDeliveryStatus.sent);
        expect(await bobDoes(typing(E2eTypingKind.text, on: true)), isTrue);
        expect(await bobDoes(typing(E2eTypingKind.voice, on: true)), isTrue);
        expect(provider.isPartnerTyping(10), isFalse);
        expect(provider.isPartnerRecordingVoice(10), isFalse);

        // The arrival tick is for everyone: honoured with the switch off.
        expect(
          await bobDoes(receipt(E2eReceiptKind.delivered, [own.wireId!])),
          isTrue,
        );
        expect(row(own.id)!.deliveryStatus, MessageDeliveryStatus.delivered);
        await bobDoes(receipt(E2eReceiptKind.read, [own.wireId!]));
        expect(row(own.id)!.deliveryStatus, MessageDeliveryStatus.delivered);
      },
    );

    test(
      'with the switch off on both sides exactly the delivered receipts '
      'flow, naming only the messages this device stored',
      () {
        inFakeTime((clock) {
          switchOn = false;
          provider.boxOwedRandom = _FixedRandom(0);
          clock.elapse(const Duration(milliseconds: 500));
          provider.sendMessage('ours');
          clock.elapse(const Duration(milliseconds: 500));
          final ours = provider.messages.last;
          expect(isLocalMessageId(ours.id), isTrue, reason: 'went over the box');
          outbox.delivered.clear();

          settle(clock, () => fromBob('hi', wire: _wire(1)));
          settle(clock, () => fromBob('yo', wire: _wire(2)));
          provider
            ..markConversationRead(10)
            ..emitTyping()
            ..sendRecordingVoiceIndicator(2, 10, isRecording: true);
          clock.elapse(const Duration(seconds: 60));
          expect(outbox.delivered, isEmpty, reason: 'no drain has ended yet');

          provider.onBoxReadsIdle();
          clock.elapse(const Duration(seconds: 3));
          expectPeerFramesOnly(BoxSendMode.quiet);
          expect(
            outbox.delivered.map((s) => s.to.sid),
            unorderedEquals(['sid-1', 'sid-2']),
          );
          for (final sent in outbox.delivered) {
            expect(envelopeOf(sent), {
              't': 'rcpt',
              'k': 'd',
              'w': [_wire(1), _wire(2)],
            });
            expect(envelopeOf(sent)['w'], isNot(contains(ours.wireId)));
          }
          expect(events(), isNot(contains('typing')));
        });
      },
    );
  });

  group('delivered (E61d)', () {
    setUp(() {
      switchOn = true;
      showCarol();
    });

    test(
      "one quiet rcpt d per drain to each of Bob's live devices, batching "
      'his box messages this device took; each wire id reported once',
      () {
        inFakeTime((clock) {
          showCarol();
          provider.boxOwedRandom = _FixedRandom(0);
          for (final n in [1, 2, 3]) {
            settle(clock, () => fromBob('m$n', wire: _wire(n)));
          }
          expect(outbox.delivered, isEmpty, reason: 'not before the drain ends');

          provider.onBoxReadsIdle();
          clock.elapse(const Duration(seconds: 3));
          expectPeerFramesOnly(BoxSendMode.quiet);
          expect(
            outbox.delivered.map((s) => s.to.sid),
            unorderedEquals(['sid-1', 'sid-2']),
          );
          for (final sent in outbox.delivered) {
            expect(envelopeOf(sent), {
              't': 'rcpt',
              'k': 'd',
              'w': [_wire(1), _wire(2), _wire(3)],
            });
          }

          outbox.delivered.clear();
          provider.onBoxReadsIdle();
          clock.elapse(const Duration(seconds: 60));
          expect(outbox.delivered, isEmpty, reason: 'nothing new was taken');

          settle(clock, () => fromBob('m4', wire: _wire(4)));
          provider.onBoxReadsIdle();
          clock.elapse(const Duration(seconds: 3));
          expect(outbox.delivered, hasLength(2));
          for (final sent in outbox.delivered) {
            expect(envelopeOf(sent)['w'], [_wire(4)]);
          }
        });
      },
    );

    test('101 taken in one drain go as frames of 100 and 1', () {
      inFakeTime((clock) {
        showCarol();
        provider.boxOwedRandom = _FixedRandom(0);
        settle(clock, () async {
          for (var n = 1; n <= 101; n++) {
            await fromBob('m$n', wire: _wire(n), turns: 15);
          }
          return null;
        }, taking: const Duration(seconds: 5));
        provider.onBoxReadsIdle();
        clock.elapse(const Duration(seconds: 3));
        expect(outbox.delivered, hasLength(4));
        final byDevice = <String, List<int>>{};
        for (final sent in outbox.delivered) {
          (byDevice[sent.to.sid] ??= []).add(
            (envelopeOf(sent)['w'] as List).length,
          );
        }
        expect(byDevice['sid-1'], unorderedEquals([100, 1]));
        expect(byDevice['sid-2'], unorderedEquals([100, 1]));
      });
    });

    test('the confirmation goes out no sooner than 2 s after the drain', () {
      inFakeTime((clock) {
        showCarol();
        provider.boxOwedRandom = _FixedRandom(0);
        settle(clock, () => fromBob('m1', wire: _wire(1)));
        provider.onBoxReadsIdle();
        clock.elapse(const Duration(milliseconds: 1990));
        expect(outbox.delivered, isEmpty);
        clock.elapse(const Duration(milliseconds: 100));
        expect(outbox.delivered, hasLength(2));
      });
    });

    test('the confirmation goes out no later than 45 s after the drain', () {
      inFakeTime((clock) {
        showCarol();
        provider.boxOwedRandom = _FixedRandom(1 << 30);
        settle(clock, () => fromBob('m1', wire: _wire(1)));
        provider.onBoxReadsIdle();
        clock.elapse(const Duration(milliseconds: 44900));
        expect(outbox.delivered, isEmpty);
        clock.elapse(const Duration(milliseconds: 200));
        expect(outbox.delivered, hasLength(2));
      });
    });

    test(
      'a copy of a message already held is shown once and confirmed again '
      '(the first confirmation may have been lost)',
      () {
        inFakeTime((clock) {
          switchOn = false;
          provider.boxOwedRandom = _FixedRandom(0);
          settle(clock, () => fromBob('m1', wire: _wire(1)));
          provider.onBoxReadsIdle();
          clock.elapse(const Duration(seconds: 3));
          expect(outbox.delivered, hasLength(2));
          outbox.delivered.clear();

          settle(clock, () => fromBob('m1 again', wire: _wire(1)));
          expect(
            provider.messages.where((m) => m.wireId == _wire(1)),
            hasLength(1),
            reason: 'not shown twice',
          );
          provider.onBoxReadsIdle();
          clock.elapse(const Duration(seconds: 3));
          expect(outbox.delivered, hasLength(2));
          for (final sent in outbox.delivered) {
            expect(envelopeOf(sent), {
              't': 'rcpt',
              'k': 'd',
              'w': [_wire(1)],
            });
          }
        });
      },
    );

    test("a sibling's sent copy of our own message owes nothing", () {
      inFakeTime((clock) {
        switchOn = false;
        provider.boxOwedRandom = _FixedRandom(0);
        clock.elapse(const Duration(milliseconds: 500));
        provider.sendMessage('ours');
        clock.elapse(const Duration(milliseconds: 500));
        final ours = provider.messages.last;
        outbox.delivered.clear();

        settle(
          clock,
          () => siblingDoes(
            E2eEnvelope.build(
              'ours',
              msgId: ours.wireId,
              sentAt: DateTime.now().toUtc(),
              sentTo: 2,
            ),
          ),
        );
        provider.onBoxReadsIdle();
        clock.elapse(const Duration(seconds: 60));
        expect(outbox.delivered, isEmpty);
        var owed = <int, Map<String, int>>{};
        settle(clock, () async => owed = await encryption.store.boxOwedDelivered(1));
        expect(owed, isEmpty);
      });
    });

    test('a copy of a message deleted for everyone is dropped and owes nothing',
        () {
      inFakeTime((clock) {
        switchOn = false;
        provider.boxOwedRandom = _FixedRandom(0);
        settle(
          clock,
          () => encryption.addBoxTombstone((senderId: 2, wireId: _wire(1))),
        );
        settle(clock, () => fromBob('late copy', wire: _wire(1)));
        expect(provider.messages.where((m) => m.wireId == _wire(1)), isEmpty);
        provider.onBoxReadsIdle();
        clock.elapse(const Duration(seconds: 60));
        expect(outbox.delivered, isEmpty);
        var owed = <int, Map<String, int>>{};
        settle(clock, () async => owed = await encryption.store.boxOwedDelivered(1));
        expect(owed, isEmpty);
      });
    });

    for (final (name, destroy) in <(String, void Function(int id))>[
      (
        'deleted for me',
        (id) => provider.deleteMessage(id, forEveryone: false),
      ),
      ('in a chat cleared on this device', (_) => provider.clearChatHistory(10)),
    ]) {
      test('a copy of a message $name does not come back and is still '
          'confirmed: it did arrive here', () {
        inFakeTime((clock) {
          switchOn = false;
          provider.boxOwedRandom = _FixedRandom(0);
          late int id;
          settle(clock, () async => id = await fromBob('m1', wire: _wire(1)));
          provider.onBoxReadsIdle();
          clock.elapse(const Duration(seconds: 3));
          expect(outbox.delivered, hasLength(2));
          outbox.delivered.clear();

          destroy(id);
          clock.elapse(const Duration(seconds: 1));
          // The app starts again: the wire-id claims of the destroyed record
          // are gone with it, so only the tombstone can drop the late copy.
          settle(clock, restart, taking: const Duration(seconds: 5));
          provider.boxOwedRandom = _FixedRandom(0);
          expect(provider.messages.where((m) => m.wireId == _wire(1)), isEmpty);

          settle(clock, () => fromBob('m1 again', wire: _wire(1)));
          expect(
            provider.messages.where((m) => m.wireId == _wire(1)),
            isEmpty,
            reason: 'dropped, not shown again',
          );
          provider.onBoxReadsIdle();
          clock.elapse(const Duration(seconds: 3));
          expect(outbox.delivered, hasLength(2));
          for (final sent in outbox.delivered) {
            expect(envelopeOf(sent), {
              't': 'rcpt',
              'k': 'd',
              'w': [_wire(1)],
            });
          }
        });
      });
    }

    test(
      'what is owed survives a restart: the new app sends it once its box is '
      'ready, and the record empties when a device took the frame',
      () {
        inFakeTime((clock) {
          switchOn = false;
          settle(clock, () => fromBob('hi', wire: _wire(1)));
          expect(outbox.delivered, isEmpty);

          settle(clock, restart, taking: const Duration(seconds: 5));
          expect(outbox.delivered, hasLength(2));
          for (final sent in outbox.delivered) {
            expect(envelopeOf(sent), {
              't': 'rcpt',
              'k': 'd',
              'w': [_wire(1)],
            });
          }
          var owed = <int, Map<String, int>>{};
          settle(clock, () async => owed = await encryption.store.boxOwedDelivered(1));
          expect(owed, isEmpty);
        });
      },
    );

    test(
      'a confirmation no device took stays owed and goes again when the send '
      'pump for that friend is kicked',
      () {
        inFakeTime((clock) {
          showCarol();
          provider.boxOwedRandom = _FixedRandom(0);
          outbox.refuseAll = true;
          settle(clock, () => fromBob('m1', wire: _wire(1)));
          provider.onBoxReadsIdle();
          clock.elapse(const Duration(seconds: 3));
          expect(outbox.delivered, hasLength(2), reason: 'tried');
          var owed = <int, Map<String, int>>{};
          settle(clock, () async => owed = await encryption.store.boxOwedDelivered(1));
          expect(owed[2]!.keys, [_wire(1)]);

          outbox
            ..refuseAll = false
            ..delivered.clear();
          provider.kickSendPump(2);
          clock.elapse(const Duration(milliseconds: 200));
          expect(outbox.delivered, hasLength(2));
          for (final sent in outbox.delivered) {
            expect(envelopeOf(sent)['w'], [_wire(1)]);
          }
          settle(clock, () async => owed = await encryption.store.boxOwedDelivered(1));
          expect(owed, isEmpty);
        });
      },
    );

    test(
      'a message to the friend before the wait ends carries the owed '
      'confirmation right after it, and nothing goes at the end of the wait',
      () {
        inFakeTime((clock) {
          switchOn = false;
          provider.boxOwedRandom = _FixedRandom(1 << 30);
          settle(clock, () => fromBob('hi', wire: _wire(1)));
          provider.onBoxReadsIdle();
          clock.elapse(const Duration(seconds: 5));
          expect(outbox.delivered, isEmpty);

          provider.sendMessage('reply');
          clock.elapse(const Duration(milliseconds: 500));
          final kinds = [
            for (final sent in outbox.delivered)
              if (sent.to.sid.startsWith('sid-'))
                envelopeOf(sent)['t'] == 'rcpt' ? 'rcpt' : 'msg',
          ];
          expect(kinds.where((k) => k == 'msg'), hasLength(2));
          expect(kinds.where((k) => k == 'rcpt'), hasLength(2));
          expect(
            kinds.indexOf('rcpt'),
            greaterThan(kinds.indexOf('msg')),
            reason: 'right after the message',
          );

          outbox.delivered.clear();
          clock.elapse(const Duration(seconds: 60));
          expect(outbox.delivered, isEmpty);
        });
      },
    );

    test('sign-out keeps what was owed: its neighbours stay too, the record '
        'belongs to the account, and the next sign-in sends it', () {
      inFakeTime((clock) {
        switchOn = false;
        settle(clock, () => fromBob('hi', wire: _wire(1)));
        provider.clearAll();
        clock.elapse(const Duration(seconds: 1));
        var owed = <int, Map<String, int>>{};
        settle(clock, () async => owed = await encryption.store.boxOwedDelivered(1));
        expect(owed[2]!.keys, [_wire(1)]);
      });
    });

    test('a later drain keeps its own delay: the timer of an earlier one '
        'does not release it', () {
      inFakeTime((clock) {
        showCarol();
        provider.boxOwedRandom = _FixedRandom(1 << 30); // 45 s
        settle(clock, () => fromBob('m1', wire: _wire(1)));
        provider.onBoxReadsIdle(); // due 45 s from now
        clock.elapse(const Duration(seconds: 43));
        provider.boxOwedRandom = _FixedRandom(0); // 2 s
        settle(clock, () => fromBob('m2', wire: _wire(2)));
        provider.onBoxReadsIdle(); // due about 45.05 s after the first
        clock.elapse(const Duration(milliseconds: 1970));

        expect(outbox.delivered, hasLength(2), reason: 'the first batch only');
        for (final sent in outbox.delivered) {
          expect(envelopeOf(sent)['w'], [_wire(1)]);
        }

        outbox.delivered.clear();
        clock.elapse(const Duration(milliseconds: 200));
        expect(outbox.delivered, hasLength(2), reason: 'then its own moment');
        for (final sent in outbox.delivered) {
          expect(envelopeOf(sent)['w'], [_wire(2)]);
        }
      });
    });

    test('a confirmation released while a flush for that friend is running '
        'goes when that flush ends, not at the next trigger', () {
      inFakeTime((clock) {
        showCarol();
        provider.boxOwedRandom = _FixedRandom(0); // 2 s
        settle(clock, () => fromBob('m1', wire: _wire(1)));
        provider.onBoxReadsIdle();
        outbox.hold = Completer<void>(); // a slow box
        provider.boxOwedRandom = _FixedRandom(8000); // 10 s
        settle(clock, () => fromBob('m2', wire: _wire(2)));
        provider.onBoxReadsIdle();

        clock.elapse(const Duration(seconds: 3));
        expect(outbox.delivered, hasLength(2), reason: 'the first flush runs');
        clock.elapse(const Duration(seconds: 12)); // the second is released
        expect(outbox.delivered, hasLength(2), reason: 'still waiting');

        outbox.delivered.clear();
        outbox.hold!.complete();
        outbox.hold = null;
        clock.elapse(const Duration(seconds: 1));

        expect(outbox.delivered, hasLength(2));
        for (final sent in outbox.delivered) {
          expect(envelopeOf(sent)['w'], [_wire(2)]);
        }
        var owed = <int, Map<String, int>>{};
        settle(clock, () async => owed = await encryption.store.boxOwedDelivered(1));
        expect(owed, isEmpty);
      });
    });

    test('the friendship ending drops what was owed to that friend: nothing '
        'is sent to him later', () {
      inFakeTime((clock) {
        showCarol();
        provider.boxOwedRandom = _FixedRandom(0);
        settle(clock, () => fromBob('m1', wire: _wire(1)));
        provider
          ..onBoxReadsIdle()
          ..onFriendshipEnded(2);
        clock.elapse(const Duration(seconds: 60));

        expect(outbox.delivered, isEmpty);
        var owed = <int, Map<String, int>>{};
        settle(clock, () async => owed = await encryption.store.boxOwedDelivered(1));
        expect(owed, isEmpty);
      });
    });
  });

  group('read (E61d)', () {
    setUp(() => switchOn = true);

    test(
      'a message shown while the switch was OFF is never reported, even '
      'after it is turned on and across a restart; one arriving after is',
      () async {
        switchOn = false;
        final early = await fromBob('m1', wire: _wire(1));
        expect(outbox.delivered, isEmpty);
        expect(row(early)!.deliveryStatus, MessageDeliveryStatus.read);

        switchOn = true;
        provider.markConversationRead(10);
        await pump();
        expect(outbox.delivered, isEmpty);
        await restart();
        expect(row(early)!.deliveryStatus, MessageDeliveryStatus.read);
        expect(receiptFrames('r'), isEmpty, reason: 'never reported read');
        outbox.delivered.clear();

        await fromBob('m2', wire: _wire(2));
        expect(outbox.delivered, hasLength(2));
        for (final sent in outbox.delivered) {
          expect(envelopeOf(sent), {
            't': 'rcpt',
            'k': 'r',
            'w': [_wire(2)],
          });
        }
      },
    );

    test(
      'a chat shown before this connect looked its lists up sends its read '
      'receipt once they are ready — once',
      () async {
        provider.dispose();
        provider = newProvider();
        final bobs = await fromBob('m1', wire: _wire(1));
        expect(outbox.delivered, isEmpty, reason: 'no route yet');

        provider.refreshBoxDeviceLists();
        await pump();
        expect(outbox.delivered, hasLength(2));
        for (final sent in outbox.delivered) {
          expect(envelopeOf(sent)['w'], [_wire(1)]);
        }
        expect(row(bobs)!.deliveryStatus, MessageDeliveryStatus.read);

        outbox.delivered.clear();
        provider.onDeviceListInvalidated(2);
        await pump();
        expect(outbox.delivered, isEmpty);
      },
    );

    // Program §10 row 51: the list and the chat side by side.
    test('a chat deleted from the list while it is open is closed: what comes '
        'in it next is unread, its time does not start, nothing is reported',
        () async {
      conversations.openConversation(10);
      provider
        ..setActiveConversationIdForTest(null)
        ..getMessages(10);
      await pump();
      // As `ConversationsScreen` deletes a chat.
      provider.onConversationsRemovedForUser([10]);
      conversations.deleteConversation(10);
      await pump();
      outbox.delivered.clear();

      encryption.inbound = jsonEncode(
        E2eEnvelope.build(
          'unseen',
          msgId: _wire(1),
          sentAt: DateTime.now().toUtc(),
          ttl: 60,
        ),
      );
      final unseen = entry();
      expect(await provider.consumeBoxEntry(unseen, _bob), isTrue);
      await pump();

      expect(conversations.getUnreadCount(10), 1);
      expect(receiptFrames('r'), isEmpty);
      expect(
        await encryption.store.getDecryptedContent(unseen.localId),
        isNot(contains('ttlFrom')),
      );
    });

    test('a chat deleted from the list leaves the other one, which is open, '
        'on screen', () async {
      conversations.openConversation(10);
      provider
        ..setActiveConversationIdForTest(null)
        ..getMessages(10);
      final shown = await fromBob('still here', wire: _wire(1));
      provider.onConversationsRemovedForUser([11]);
      conversations.deleteConversation(11);
      await pump();
      expect([for (final m in provider.messages) m.id], [shown]);

      final next = await fromBob('and the next', wire: _wire(2));
      expect([for (final m in provider.messages) m.id], [shown, next]);
      expect(conversations.getUnreadCount(10), 0);
    });

    test('a chat on screen while the app was hidden is reported once the '
        'app is visible again', () async {
      conversations.setClientVisible(false);
      final bobs = await fromBob('m1', wire: _wire(1));
      expect(outbox.delivered, isEmpty);
      expect(row(bobs)!.deliveryStatus, MessageDeliveryStatus.delivered);

      conversations.setClientVisible(true);
      await pump();
      expect(outbox.delivered, hasLength(2));
      expect(row(bobs)!.deliveryStatus, MessageDeliveryStatus.read);
    });

    test(
      "showing Bob's chat sends one quiet rcpt r naming his box messages not "
      'yet reported read; a later drain sends no d for them',
      () async {
        final own = await mine('mine, never named');
        await fromBob('m1', wire: _wire(1));
        expectPeerFramesOnly(BoxSendMode.quiet);
        expect(
          outbox.delivered.map((s) => s.to.sid),
          unorderedEquals(['sid-1', 'sid-2']),
        );
        for (final sent in outbox.delivered) {
          expect(envelopeOf(sent), {
            't': 'rcpt',
            'k': 'r',
            'w': [_wire(1)],
          });
        }

        outbox.delivered.clear();
        provider.markConversationRead(10);
        await pump();
        expect(outbox.delivered, isEmpty, reason: 'already reported read');

        await fromBob('m2', wire: _wire(2));
        expect(outbox.delivered, hasLength(2));
        for (final sent in outbox.delivered) {
          expect(envelopeOf(sent)['w'], [_wire(2)]);
          expect(envelopeOf(sent)['w'], isNot(contains(own.wireId)));
        }

        outbox.delivered.clear();
        provider.onBoxReadsIdle();
        await pump();
        expect(outbox.delivered, isEmpty, reason: 'read already said it');
      },
    );

    test(
      "Bob's messages stored while his chat was not shown are reported read "
      'when it opens after a restart (the stored rows merge in last)',
      () async {
        showCarol();
        await fromBob('m1', wire: _wire(1));
        expect(outbox.delivered, isEmpty);

        await restart();
        expectPeerFramesOnly(BoxSendMode.quiet);
        // Arrived at the box's ready, read once the chat is shown.
        expect(receiptFrames('d'), hasLength(2));
        expect(receiptFrames('r'), hasLength(2));
        for (final sent in receiptFrames('r')) {
          expect(envelopeOf(sent), {
            't': 'rcpt',
            'k': 'r',
            'w': [_wire(1)],
          });
        }
      },
    );

    test(
      'a message reported read comes back read after a restart, and its '
      'receipt is never sent again',
      () async {
        final bobs = await fromBob('m1', wire: _wire(1));
        expect(outbox.delivered, hasLength(2));
        expect(row(bobs)!.deliveryStatus, MessageDeliveryStatus.read);

        outbox.delivered.clear();
        await restart();
        expect(row(bobs)!.deliveryStatus, MessageDeliveryStatus.read);
        provider.markConversationRead(10);
        await pump();
        expect(outbox.delivered, isEmpty);
      },
    );

    test(
      'a read receipt no device took leaves the message unreported, and the '
      'next time the chat is shown it is sent again',
      () async {
        outbox.refuseAll = true;
        final bobs = await fromBob('m1', wire: _wire(1));
        expect(outbox.delivered, hasLength(2));
        expect(row(bobs)!.deliveryStatus, MessageDeliveryStatus.delivered);

        outbox
          ..refuseAll = false
          ..delivered.clear();
        provider.markConversationRead(10);
        await pump();
        expect(outbox.delivered, hasLength(2));
        for (final sent in outbox.delivered) {
          expect(envelopeOf(sent), {
            't': 'rcpt',
            'k': 'r',
            'w': [_wire(1)],
          });
        }
        expect(row(bobs)!.deliveryStatus, MessageDeliveryStatus.read);
      },
    );
  });

  group('typing sent (E61e)', () {
    test(
      "typing goes live to each of Bob's devices at most once per 5 s per "
      'chat, and never on the account socket',
      () {
        inFakeTime((clock) {
          provider.emitTyping();
          clock.elapse(const Duration(milliseconds: 100));
          expectPeerFramesOnly(BoxSendMode.live);
          expect(outbox.delivered, hasLength(2));
          for (final sent in outbox.delivered) {
            expect(envelopeOf(sent), {
              't': 'typ',
              'k': 't',
              'on': true,
            });
          }

          outbox.delivered.clear();
          clock.elapse(const Duration(seconds: 1));
          provider.emitTyping();
          clock.elapse(const Duration(seconds: 3));
          provider.emitTyping();
          clock.elapse(const Duration(milliseconds: 100));
          expect(outbox.delivered, isEmpty, reason: 'inside 5 s');

          clock.elapse(const Duration(milliseconds: 900));
          provider.emitTyping();
          clock.elapse(const Duration(milliseconds: 100));
          expect(outbox.delivered, hasLength(2), reason: '5 s after the first');
          expect(events(), isNot(contains('typing')));
        });
      },
    );

    test('the voice indicator goes live on each recording change', () {
      inFakeTime((clock) {
        for (final on in [true, false, true]) {
          provider.sendRecordingVoiceIndicator(2, 10, isRecording: on);
          clock.elapse(const Duration(milliseconds: 100));
        }
        expectPeerFramesOnly(BoxSendMode.live);
        expect(
          [for (final sent in outbox.delivered) envelopeOf(sent)],
          [
            for (final on in [true, false, true])
              for (var i = 0; i < 2; i++)
                {'t': 'typ', 'k': 'v', 'on': on},
          ],
        );
        expect(events(), isNot(contains('recordingVoice')));
      });
    });

    test(
      'while recording, voice on goes again every 5 s; off stops it',
      () {
        inFakeTime((clock) {
          List<bool> ons() => [
            for (final sent in outbox.delivered) envelopeOf(sent)['on'] as bool,
          ];
          provider.sendRecordingVoiceIndicator(2, 10, isRecording: true);
          clock.elapse(const Duration(milliseconds: 100));
          expect(ons(), [true, true]);
          clock.elapse(const Duration(seconds: 5));
          expect(ons(), [true, true, true, true]);
          clock.elapse(const Duration(seconds: 5));
          expect(ons(), hasLength(6));

          outbox.delivered.clear();
          provider.sendRecordingVoiceIndicator(2, 10, isRecording: false);
          clock.elapse(const Duration(seconds: 20));
          expect(ons(), [false, false]);
        });
      },
    );

    test(
      'a friend one of whose live devices handed us no queue gets no typing '
      'at all: nothing on the account socket, nothing to the box, and the '
      'older-app notice shows (decision 48)',
      () {
        inFakeTime((clock) {
          outbox.addresses[2] = {1: _address(1)};
          provider
            ..boxLinks.wire(friends: _Friends()..contacts[2] = _bob)
            ..emitTyping()
            ..sendRecordingVoiceIndicator(2, 10, isRecording: true);
          clock.elapse(const Duration(milliseconds: 100));
          expect(
            events(),
            isNot(anyOf(contains('typing'), contains('recordingVoice'))),
          );
          expect(outbox.delivered, isEmpty);
          expect(provider.boxFriendPending(2), isTrue);

          outbox.addresses[2] = {1: _address(1), 2: _address(2)};
          expect(provider.boxFriendPending(2), isFalse);
        });
      },
    );

    test(
      'a friend made over the box keeps typing off the account socket even '
      'while one of its live devices has no address (decision 52)',
      () {
        inFakeTime((clock) {
          outbox.addresses[2] = {1: _address(1)};
          provider
            ..boxLinks.wire(
              friends: _Friends()
                ..contacts[2] = ContactRecord(
                  userId: 2,
                  username: 'bob',
                  tag: '0002',
                  state: ContactState.friend,
                  legacy: const ContactLegacy(conversationId: 10),
                  boxOrigin: ContactBoxOrigin(at: DateTime.utc(2026)),
                ),
            )
            ..emitTyping()
            ..sendRecordingVoiceIndicator(2, 10, isRecording: true);
          clock.elapse(const Duration(milliseconds: 100));
          expect(
            events(),
            isNot(anyOf(contains('typing'), contains('recordingVoice'))),
          );
        });
      },
    );
  });

  group('rcpt received (E61f)', () {
    setUp(() => switchOn = true);

    test(
      'moves our own box message forward only — a d after r never '
      'downgrades — and the step survives a restart',
      () async {
        final own = await mine('hello');
        expect(row(own.id)!.deliveryStatus, MessageDeliveryStatus.sent);

        await bobDoes(receipt(E2eReceiptKind.delivered, [own.wireId!]));
        expect(row(own.id)!.deliveryStatus, MessageDeliveryStatus.delivered);
        await bobDoes(receipt(E2eReceiptKind.read, [own.wireId!]));
        expect(row(own.id)!.deliveryStatus, MessageDeliveryStatus.read);
        await bobDoes(receipt(E2eReceiptKind.delivered, [own.wireId!]));
        expect(row(own.id)!.deliveryStatus, MessageDeliveryStatus.read);

        await restart();
        expect(row(own.id)!.deliveryStatus, MessageDeliveryStatus.read);
      },
    );

    test('a delivered tick is kept across a restart too', () async {
      final own = await mine('hello');
      await bobDoes(receipt(E2eReceiptKind.delivered, [own.wireId!]));
      await restart();
      expect(row(own.id)!.deliveryStatus, MessageDeliveryStatus.delivered);
    });

    test(
      'a receipt naming a message we do not hold, or one Bob sent, changes '
      'nothing and is finished',
      () async {
        final own = await mine('ours');
        showCarol();
        final bobs = await fromBob('his', wire: _wire(1));
        expect(
          await bobDoes(
            receipt(E2eReceiptKind.read, [_wire(1), 'wire-unknown-01']),
          ),
          isTrue,
        );
        for (final id in [bobs, own.id]) {
          final record = await encryption.store.getDecryptedContent(id);
          expect(record, containsPair('senderId', anything));
          expect(record, isNot(containsPair('tick', anything)));
        }
      },
    );

    test(
      'an arrival receipt for a send that failed here shows it went out: '
      'one row, delivered, no kept copy, and so after a restart (F1)',
      () async {
        // The box answered nothing in time, yet the frame reached Bob.
        outbox.refuseAll = true;
        provider.sendMessage('late ack');
        await pump();
        expect(
          provider.messages.last,
          isA<MessageModel>()
              .having((m) => m.content, 'content', 'late ack')
              .having(
                (m) => m.deliveryStatus,
                'deliveryStatus',
                MessageDeliveryStatus.failed,
              ),
        );
        final kept = await encryption.store.boxUnsent(1, 10);
        final wire = kept.values.single['w'] as String;
        outbox
          ..refuseAll = false
          ..delivered.clear();

        await bobDoes(receipt(E2eReceiptKind.delivered, [wire]));

        Matcher deliveredOnce() => equals([
          isA<MessageModel>()
              .having((m) => m.wireId, 'wireId', wire)
              .having(
                (m) => m.deliveryStatus,
                'deliveryStatus',
                MessageDeliveryStatus.delivered,
              )
              .having((m) => isLocalMessageId(m.id), 'stored', isTrue),
        ]);
        List<MessageModel> rows() => [
          for (final m in provider.messages)
            if (m.content == 'late ack') m,
        ];
        expect(rows(), deliveredOnce());
        expect(await encryption.store.boxUnsent(1, 10), isEmpty);
        expect(outbox.delivered, isEmpty, reason: 'nothing sent again');

        await restart();
        expect(rows(), deliveredOnce());
      },
    );

    for (final (what, begin) in [
      ('sent message', () async => provider.sendMessage('late ack')),
      ('confirmed message', () async {
        outbox.silent = true;
        provider.sendMessage('late ack');
        await pump();
        outbox.silent = false;
        final wire =
            (await encryption.store.boxUnsent(1, 10)).values.single['w'];
        unawaited(bobDoes(receipt(E2eReceiptKind.delivered, ['$wire'])));
      }),
      ('message confirmed while it was tried', () async {
        final answer = Completer<void>();
        outbox
          ..silent = true
          ..hold = answer;
        provider.sendMessage('late ack');
        await pump();
        final wire =
            (await encryption.store.boxUnsent(1, 10)).values.single['w'];
        await bobDoes(receipt(E2eReceiptKind.delivered, ['$wire']));
        answer.complete();
        await pump();
        outbox
          ..silent = false
          ..hold = null;
      }),
    ]) {
      test('read by Bob while the $what is being filed here: it is read '
          '(#479)', () async {
        switchOn = true;
        final filed = Completer<void>();
        outbox.silent = false;
        encryption.dropHold = filed;
        await begin();
        await pump();
        final record =
            (await encryption.store.localMessageRecords(10)).values.single;
        final wire = record['_wid'] as String;
        // Not through [bobDoes]: the reading may wait for the filing.
        encryption.inbound = jsonEncode(receipt(E2eReceiptKind.read, [wire]));
        unawaited(provider.consumeBoxEntry(entry(), _bob));
        await pump();
        filed.complete();
        encryption.dropHold = null;
        await pump(120);

        List<MessageDeliveryStatus> statuses() => [
          for (final m in provider.messages)
            if (m.content == 'late ack') m.deliveryStatus,
        ];
        expect(statuses(), [MessageDeliveryStatus.read]);
        await restart();
        expect(statuses(), [MessageDeliveryStatus.read]);
      });
    }

    test('an arrival receipt for a photo that is not on the box, as far as its '
        'entry knows: no sent message that names no file (#455)', () async {
      await encryption.store.saveBoxUnsent(1, 'm1', {
        'c': 10,
        'at': DateTime.now().millisecondsSinceEpoch,
        'file': {
          'w': 'wire-of-photo-m1',
          'type': 'IMAGE',
          'content': '',
          'mediaUrl': 'wait:m1',
          'mediaKey': 'key',
          'mediaIv': 'iv',
        },
      });
      await restart();
      expect(provider.messages.last.mediaUrl, 'wait:m1');

      await bobDoes(receipt(E2eReceiptKind.delivered, ['wire-of-photo-m1']));
      expect(
        provider.messages.last.deliveryStatus,
        MessageDeliveryStatus.failed,
      );
      expect(await encryption.store.boxUnsent(1, 10), hasLength(1));
    });

    test('its chat is cleared while a confirmed message is being filed here: '
        'nothing of it stays (#479)', () async {
      outbox.silent = true;
      provider.sendMessage('late ack');
      await pump();
      final wire = (await encryption.store.boxUnsent(1, 10)).values.single['w'];
      outbox.silent = false;
      // The chat is not opened again: no row of it says which one it is.
      await restart(open: false);
      final filed = encryption.dropHold = Completer<void>();
      unawaited(bobDoes(receipt(E2eReceiptKind.delivered, ['$wire'])));
      await pump();
      expect(await encryption.store.boxUnsent(1, 10), isEmpty);

      provider.clearChatHistory(10);
      await pump();
      encryption.dropHold = null;
      filed.complete();
      await pump(120);
      expect(conversations.lastMessages[10], isNull);
      expect(await encryption.store.localMessageRecords(10), isEmpty);
      await restart();
      expect(provider.messages, isEmpty);
    });

    group('deleted for everyone on our other device while it is unsent here '
        '(#479)', () {
      /// Our other device deletes for everyone what this one could not file as
      /// sent: no answer came for it.
      Future<String> deletedElsewhere({Completer<void>? answer}) async {
        outbox
          ..silent = answer == null
          ..hold = answer;
        provider.sendMessage('take it back');
        await pump();
        final wire =
            (await encryption.store.boxUnsent(1, 10)).values.single['w']
                as String;
        await siblingDoes(
          E2eEnvelope.buildAction(
            'del',
            targetSender: 1,
            targetWire: wire,
            sentAt: DateTime.now().toUtc(),
            sentTo: 2,
          ),
        );
        return wire;
      }

      Future<void> nothingIsLeft() async {
        for (final again in [pump, restart]) {
          await again();
          expect(provider.messages, isEmpty);
          expect(await encryption.store.boxUnsent(1, 10), isEmpty);
          expect(await encryption.store.localMessageRecords(10), isEmpty);
        }
      }

      test('it goes from here, and Bob\'s receipt does not bring it back', () async {
        final wire = await deletedElsewhere();
        expect(provider.messages, isEmpty);
        outbox.silent = false;
        await bobDoes(receipt(E2eReceiptKind.delivered, [wire]));
        await nothingIsLeft();
      });

      test('no reply is written to it any more, its chat closed meanwhile or '
          'not', () async {
        outbox.silent = true;
        provider.sendMessage('take it back');
        await pump();
        provider
          ..setReplyingTo(provider.messages.single)
          ..clearMessages();
        final wire =
            (await encryption.store.boxUnsent(1, 10)).values.single['w']
                as String;
        await siblingDoes(
          E2eEnvelope.buildAction(
            'del',
            targetSender: 1,
            targetWire: wire,
            sentAt: DateTime.now().toUtc(),
            sentTo: 2,
          ),
        );
        expect(provider.replyingToMessage, isNull);
        outbox.silent = false;
        provider.getMessages(10);
        await nothingIsLeft();
      });

      test('the answer of the box does not bring it back', () async {
        final answer = Completer<void>();
        await deletedElsewhere(answer: answer);
        outbox.hold = null;
        answer.complete();
        await nothingIsLeft();
      });

      test('one deleted there before this app was started is gone here', () async {
        outbox.silent = true;
        provider.sendMessage('take it back');
        await pump();
        final wire = (await encryption.store.boxUnsent(1, 10)).values.single['w'];
        await encryption.store.addBoxTombstone((
          senderId: 1,
          wireId: wire as String,
        ));
        outbox.silent = false;
        await restart();
        await nothingIsLeft();
      });

      test('one deleted there, told to another tab, does not go from this one', () async {
        outbox.refuseAll = true;
        provider.sendMessage('take it back');
        await pump();
        final tempId = provider.messages.single.tempId!;
        final wire = (await encryption.store.boxUnsent(1, 10)).values.single['w'];
        await encryption.store.addBoxTombstone((
          senderId: 1,
          wireId: wire as String,
        ));
        outbox
          ..refuseAll = false
          ..delivered.clear();
        conversations.updateLastMessage(10, provider.messages.single);
        await provider.retryFailedMessage(tempId);
        await pump();
        expect(outbox.delivered, isEmpty);
        expect(conversations.lastMessages[10], isNull);
        await nothingIsLeft();
      });

      test('one deleted there, told to another tab, is not brought back by '
          "Bob's receipt", () async {
        outbox.silent = true;
        provider.sendMessage('take it back');
        await pump();
        final wire =
            (await encryption.store.boxUnsent(1, 10)).values.single['w']
                as String;
        await encryption.store.addBoxTombstone((senderId: 1, wireId: wire));
        outbox.silent = false;
        await bobDoes(receipt(E2eReceiptKind.delivered, [wire]));
        await nothingIsLeft();
      });
    });

    test('read by Bob before the box answered: it is read, once, also after a '
        'restart (#479)', () async {
      switchOn = true;
      final box = outbox.hold = Completer<void>();
      provider.sendMessage('late ack');
      await pump();
      final kept = await encryption.store.boxUnsent(1, 10);
      final wire = kept.values.single['w'] as String;

      await bobDoes(receipt(E2eReceiptKind.delivered, [wire]));
      await bobDoes(receipt(E2eReceiptKind.read, [wire]));
      box.complete();
      outbox.hold = null;
      await pump(120);

      List<MessageDeliveryStatus> statuses() => [
        for (final m in provider.messages)
          if (m.content == 'late ack') m.deliveryStatus,
      ];
      expect(statuses(), [MessageDeliveryStatus.read]);
      await restart();
      expect(statuses(), [MessageDeliveryStatus.read]);
    });

    test('a warm cache of the chat takes the promoted row too: a resume '
        'shows it once, not red beside the stored record', () async {
      outbox.refuseAll = true;
      provider.sendMessage('late ack');
      await pump();
      // What a chat on screen leaves in its cache (`_installChat`).
      provider.seedCacheForTest(10, provider.messages);
      final kept = await encryption.store.boxUnsent(1, 10);
      final wire = kept.values.single['w'] as String;
      outbox.refuseAll = false;

      await bobDoes(receipt(E2eReceiptKind.delivered, [wire]));
      // A resume: the cache first, then the records.
      provider
        ..loadCachedMessages(10)
        ..getMessages(10);
      await pump(120);

      expect(
        [
          for (final m in provider.messages)
            if (m.content == 'late ack') m.deliveryStatus,
        ],
        [MessageDeliveryStatus.delivered],
      );
    });

    test('a receipt while a Retry of that send is on its way changes '
        'nothing: the Retry decides, and the message is stored once', () async {
      outbox.refuseAll = true;
      provider.sendMessage('late ack');
      await pump();
      final tempId = provider.messages.last.tempId!;
      final kept = await encryption.store.boxUnsent(1, 10);
      final wire = kept.values.single['w'] as String;
      final box = Completer<void>();
      outbox
        ..refuseAll = false
        ..hold = box;

      unawaited(provider.retryFailedMessage(tempId));
      await pump();
      await bobDoes(receipt(E2eReceiptKind.delivered, [wire]));
      box.complete();
      outbox.hold = null;
      await pump();

      await restart();
      expect(
        [
          for (final m in provider.messages)
            if (m.content == 'late ack') m.wireId,
        ],
        [wire],
      );
    });

    test(
      'a receipt never touches a send that is waiting in line: it has not '
      'gone out',
      () async {
        outbox.refuseAll = true;
        provider.sendMessage('queued');
        await pump();
        final kept = await encryption.store.boxUnsent(1, 10);
        final tempId = kept.keys.single;
        final wire = kept.values.single['w'] as String;
        await encryption.store.setBoxUnsentWaiting(1, tempId, waiting: true);

        await bobDoes(receipt(E2eReceiptKind.delivered, [wire]));

        expect(await encryption.store.boxUnsent(1, 10), hasLength(1));
        expect(
          provider.messages.where((m) => m.content == 'queued'),
          everyElement(
            isA<MessageModel>().having(
              (m) => isLocalMessageId(m.id),
              'stored',
              isFalse,
            ),
          ),
        );
      },
    );
  });

  group('typ received (E61e)', () {
    test('text typing shows until 6 s after the last frame', () {
      inFakeTime((clock) {
        settle(clock, () => bobDoes(typing(E2eTypingKind.text, on: true)));
        expect(provider.isPartnerTyping(10), isTrue);
        clock.elapse(const Duration(seconds: 5));
        settle(clock, () => bobDoes(typing(E2eTypingKind.text, on: true)));
        clock.elapse(const Duration(milliseconds: 5800));
        expect(provider.isPartnerTyping(10), isTrue, reason: 'renewed');
        clock.elapse(const Duration(milliseconds: 300));
        expect(provider.isPartnerTyping(10), isFalse);
      });
    });

    test(
      'voice shows until 12 s after the last on, with no off needed',
      () {
        inFakeTime((clock) {
          settle(clock, () => bobDoes(typing(E2eTypingKind.voice, on: true)));
          clock.elapse(const Duration(seconds: 10));
          settle(clock, () => bobDoes(typing(E2eTypingKind.voice, on: true)));
          clock.elapse(const Duration(milliseconds: 11800));
          expect(
            provider.isPartnerRecordingVoice(10),
            isTrue,
            reason: 'renewed',
          );
          clock.elapse(const Duration(milliseconds: 300));
          expect(provider.isPartnerRecordingVoice(10), isFalse);
        });
      },
    );

    test(
      'voice shows from on to off, and any message from Bob clears both',
      () async {
        switchOn = true;
        await bobDoes(typing(E2eTypingKind.voice, on: true));
        expect(provider.isPartnerRecordingVoice(10), isTrue);
        await bobDoes(typing(E2eTypingKind.voice, on: false));
        expect(provider.isPartnerRecordingVoice(10), isFalse);

        await bobDoes(typing(E2eTypingKind.text, on: true));
        await bobDoes(typing(E2eTypingKind.voice, on: true));
        expect(provider.isPartnerTyping(10), isTrue);
        await fromBob('here', wire: _wire(1));
        expect(provider.isPartnerTyping(10), isFalse);
        expect(provider.isPartnerRecordingVoice(10), isFalse);
      },
    );
  });

  group('dropped', () {
    setUp(() => switchOn = true);

    test('a malformed rcpt or typ is dropped whole and finished', () async {
      final own = await mine('hello');
      expect(
        await bobDoes({
          't': 'rcpt',
          'k': 'r',
          'w': [own.wireId, 'bad'],
        }),
        isTrue,
      );
      expect(row(own.id)!.deliveryStatus, MessageDeliveryStatus.sent);
      expect(
        await bobDoes({'t': 'typ', 'k': 't', 'on': 'yes'}),
        isTrue,
      );
      expect(provider.isPartnerTyping(10), isFalse);
    });

    test('a sibling self-queue copy of rcpt or typ is dropped', () async {
      final own = await mine('hello');
      expect(
        await siblingDoes({
          ...receipt(E2eReceiptKind.read, [own.wireId!]),
          'to': 2,
        }),
        isTrue,
      );
      expect(row(own.id)!.deliveryStatus, MessageDeliveryStatus.sent);
      expect(
        await siblingDoes({...typing(E2eTypingKind.text, on: true), 'to': 2}),
        isTrue,
      );
      expect(provider.isPartnerTyping(10), isFalse);
    });
  });
}

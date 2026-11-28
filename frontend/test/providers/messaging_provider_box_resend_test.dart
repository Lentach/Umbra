import 'dart:convert';
import 'dart:typed_data';

import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/services/box/box_friend_gate.dart';
import 'package:fireplace/services/box/box_outbox.dart';
import 'package:fireplace/services/box/box_siblings.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/box_send_harness.dart';

/// Honest ticks, C3 (0.2.113): when the friend's address changes under his
/// pinned identity, the own rows his app never confirmed are sent again,
/// through the same pump and gate, once. Rows are seeded straight into the
/// record store so their age, writer and timer are exact; the G8 test goes
/// the whole way through a real send and a real receipt.

/// The friend's gate as a switch, over the scripted box.
class _GateOutbox extends ScriptedSendOutbox implements BoxFriendGateOutbox {
  bool closed = false;

  @override
  FriendPermit? permitFor(
    int friend, {
    Iterable<ContactOutbound> to = const [],
    bool goodbye = false,
  }) => closed ? null : FriendPermit.ungated(friend);

  @override
  Future<BoxSendOutcome> deliverFriend(
    ContactOutbound to,
    Uint8List body, {
    BoxSendMode? mode,
    FriendPermit? permit,
  }) async => closed ? BoxSendOutcome.failed : deliver(to, body, mode: mode);

  @override
  Future<BoxResult<BoxMediaRef>> uploadMediaFriend(
    ContactOutbound to,
    Uint8List framed, {
    FriendPermit? permit,
  }) => uploadMedia(to, framed);
}

/// Inbound frames decrypt to [inbound] (a receipt from Bob).
class _Enc extends ScriptedSendEncryption {
  _Enc(super.store);

  String inbound = '{}';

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

class _Link implements BoxSiblingLink {
  @override
  ContactRecord? contactOf(int userId) => null;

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

const _bob = ContactRecord(
  userId: 2,
  username: 'bob',
  tag: '0002',
  state: ContactState.friend,
  legacy: ContactLegacy(conversationId: 10),
);

const _newAddress = ContactOutbound(
  peerDeviceId: 1,
  sid: 'sid-new',
  sealPub: 'seal-new',
  idk: null,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late BoxSendHarness h;
  late _Enc encryption;
  late _GateOutbox outbox;
  late MessagingProvider provider;
  var nextRecord = kFirstLocalMessageId + 1000;
  var nextInbound = kFirstLocalMessageId + 9000;
  var wires = 0;

  setUp(() async {
    outbox = _GateOutbox();
    h = await BoxSendHarness.create(
      encryption: (store) => encryption = _Enc(store),
      outbox: outbox,
    );
    provider = h.provider..boxSiblings = _Link();
    h.bob([1]);
    await h.pump();
  });

  tearDown(() => h.dispose());

  /// Waits until the box has been handed nothing new for a while.
  Future<void> settle() async {
    var quiet = 0;
    var seen = outbox.delivered.length;
    for (var i = 0; i < 20000 && quiet < 60; i++) {
      await Future<void>.delayed(Duration.zero);
      if (outbox.delivered.length == seen) {
        quiet++;
      } else {
        seen = outbox.delivered.length;
        quiet = 0;
      }
    }
  }

  /// The messages handed to the box, as envelopes, in order.
  List<Map<String, dynamic>> sentEnvelopes() => [
    for (final (_, frame) in outbox.delivered)
      jsonDecode(utf8.decode(frame.signal)) as Map<String, dynamic>,
  ];

  List<String> sentWords() => [
    for (final e in sentEnvelopes()) e['content'] as String,
  ];

  /// A box message record, as the store holds it. [wh]: the device that
  /// wrote it (our own is 1); [tick]: how far a receipt moved it.
  Future<int> seed(
    String content, {
    required DateTime at,
    int sender = 1,
    int? wh,
    String? tick,
    int? ttl,
    String? wire,
    Map<String, dynamic> extra = const {},
  }) async {
    final id = nextRecord++;
    await h.encryption.store.saveDecryptedContent(
      id,
      {
        'content': content,
        'senderId': sender,
        'wh': ?wh,
        'tick': ?tick,
        ...extra,
      },
      conversationId: 10,
      createdAt: at,
      disappearAfterSeconds: ttl,
      wire: (senderId: sender, wireId: wire ?? 'wire-${wires++}'),
    );
    return id;
  }

  DateTime ago(Duration d) => DateTime.now().subtract(d);

  /// The friend's address changed: the pump looks again, as the wiring does.
  Future<void> addressChanged() async {
    provider.kickSendPump(2, addressChanged: true);
    await settle();
  }

  Future<void> typed(String text) async {
    provider.sendMessage(text);
    await h.pump();
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }

  MessageModel rowOf(String text) =>
      provider.messages.lastWhere((m) => m.content == text);

  test('G8: a row the friend never got goes again once, to his NEW address, '
      'with the same wire id and time and no sent copy for our sibling; a '
      'receipt turns it delivered and the next address change leaves it',
      () async {
    h.encryption.lists[1] = enrolledList([1, 3]);
    encryption.sessions.addAll({(1, 3), (2, 1)});
    h.outbox.siblings[3] = const ContactOutbound(
      peerDeviceId: 3,
      sid: 'self-3',
      sealPub: 'seal-3',
      idk: null,
    );
    provider.refreshBoxDeviceLists();
    await h.pump();
    await typed('hello');
    final first = sentEnvelopes();
    expect(first, hasLength(2), reason: 'a peer frame and a sent copy');
    expect(
      outbox.delivered.map((d) => d.$1.sid),
      containsAll(['sid-1', 'self-3']),
    );
    final lookups = [...encryption.forcedFetches, ...encryption.fetches];
    final bundles = [...encryption.bundleFetches];
    final emitted = [...h.emitted];
    outbox.delivered.clear();

    // The friend's app was wiped: his handoff brings a new queue.
    h.outbox.addresses[2] = {1: _newAddress};
    await addressChanged();

    final again = sentEnvelopes();
    expect(again, hasLength(1), reason: 'once, to his devices only');
    expect(outbox.delivered.single.$1.sid, 'sid-new');
    expect(again.single['msgId'], first.first['msgId']);
    expect(again.single['ts'], first.first['ts']);
    expect(again.single['content'], 'hello');
    expect(rowOf('hello').deliveryStatus, MessageDeliveryStatus.sent);

    // Nothing was looked up or asked of the server.
    expect([...encryption.forcedFetches, ...encryption.fetches], lookups);
    expect(encryption.bundleFetches, bundles);
    expect(h.emitted, emitted);

    // Not on every kick: only an address change re-sends.
    outbox.delivered.clear();
    provider
      ..kickSendPump(2)
      ..kickSendPumps();
    await settle();
    expect(outbox.delivered, isEmpty);

    // His app takes it and confirms: the row turns delivered.
    encryption.inbound = jsonEncode(
      E2eEnvelope.buildReceipt(E2eReceiptKind.delivered, [
        again.single['msgId'] as String,
      ]),
    );
    await provider.consumeBoxEntry(
      BoxInboxEntry(
        rid: 'rid',
        id: 'm1',
        localId: nextInbound++,
        peerUserId: 2,
        senderDeviceId: 1,
        signal: '2:AQID',
        receivedAt: DateTime.now().toUtc(),
        acked: true,
      ),
      _bob,
    );
    await h.pump();
    expect(rowOf('hello').deliveryStatus, MessageDeliveryStatus.delivered);

    await addressChanged();
    expect(outbox.delivered, isEmpty, reason: 'a confirmed row stays put');
  });

  test('only an address change re-sends: a plain kick, a finished list '
      'refresh and box ready send nothing', () async {
    await seed('quiet', at: ago(const Duration(hours: 1)), wh: 1);
    provider
      ..kickSendPump(2)
      ..refreshBoxDeviceLists()
      ..onBoxReady()
      ..kickSendPumps();
    await settle();
    expect(outbox.delivered, isEmpty);

    await addressChanged();
    expect(sentWords(), ['quiet']);
  });

  test("a sibling's sent copy, a row with no writer and a row another device "
      'wrote are never re-sent', () async {
    final at = ago(const Duration(hours: 1));
    await seed('copy from my other device', at: at, wh: 3);
    await seed('written before 0.2.113', at: at);
    await seed('mine', at: at, wh: 1);
    await addressChanged();
    expect(sentWords(), ['mine']);
  });

  test('a row with a disappearing timer is never re-sent', () async {
    final at = ago(const Duration(hours: 1));
    await seed('fleeting', at: at, wh: 1, ttl: 3600);
    await seed('lasting', at: at, wh: 1);
    await addressChanged();
    expect(sentWords(), ['lasting']);
  });

  test('at most 200 rows go: the NEWEST 200, oldest first', () async {
    for (var i = 0; i < 205; i++) {
      await seed(
        'm$i',
        at: ago(const Duration(hours: 5)).add(Duration(minutes: i)),
        wh: 1,
      );
    }
    await addressChanged();
    final words = sentWords();
    expect(words, hasLength(200));
    expect(words.first, 'm5');
    expect(words.last, 'm204');
    expect(words, [for (var i = 5; i < 205; i++) 'm$i']);
  });

  group('only rows newer than the last proof his app was alive', () {
    test('the newest own row he confirmed', () async {
      await seed('old', at: ago(const Duration(hours: 5)), wh: 1);
      await seed(
        'confirmed',
        at: ago(const Duration(hours: 4)),
        wh: 1,
        tick: 'delivered',
      );
      await seed('after', at: ago(const Duration(hours: 3)), wh: 1);
      await addressChanged();
      expect(sentWords(), ['after']);
    });

    test('else the newest message he sent us', () async {
      await seed('old', at: ago(const Duration(hours: 5)), wh: 1);
      await seed('from bob', at: ago(const Duration(hours: 4)), sender: 2);
      await seed('after', at: ago(const Duration(hours: 3)), wh: 1);
      await addressChanged();
      expect(sentWords(), ['after']);
    });

    test('with neither, nothing older than 30 days', () async {
      await seed('ancient', at: ago(const Duration(days: 31)), wh: 1);
      await seed('recent', at: ago(const Duration(days: 29)), wh: 1);
      await addressChanged();
      expect(sentWords(), ['recent']);
    });
  });

  test('an edited row goes with its words as the record holds them now',
      () async {
    await seed(
      'the edited words',
      at: ago(const Duration(minutes: 20)),
      wh: 1,
      extra: {'editedAt': DateTime.now().toUtc().toIso8601String()},
    );
    await addressChanged();
    expect(sentWords(), ['the edited words']);
  });

  test('media goes again as frames only, while its blob lives; an expired, '
      'key-less or foreign one stays untouched and nothing is uploaded',
      () async {
    final aliveId = boxB64(Uint8List(kBoxMediaIdBytes)..[0] = 7);
    Map<String, dynamic> media(String url, {String? key = 'k'}) => {
      'messageType': 'IMAGE',
      'mediaUrl': url,
      'mediaKey': ?key,
      'mediaIv': 'iv',
    };
    await seed(
      '',
      at: ago(const Duration(days: 20)),
      wh: 1,
      extra: media('box:expired'),
    );
    await seed(
      '',
      at: ago(const Duration(days: 2)),
      wh: 1,
      extra: media('box:nokey', key: null),
    );
    await seed(
      '',
      at: ago(const Duration(days: 2)),
      wh: 1,
      extra: media('https://example.test/old.jpg'),
    );
    await seed(
      '',
      at: ago(const Duration(days: 1)),
      wh: 1,
      extra: media('box:$aliveId'),
    );
    await addressChanged();

    final envelopes = sentEnvelopes();
    expect(envelopes, hasLength(1));
    final json = jsonEncode(envelopes.single);
    expect(json, contains(aliveId));
    expect(json, contains('"k"'));
    expect(outbox.uploads, isEmpty);
  });

  test('a failed re-send changes nothing visible; the next address change '
      'tries again', () async {
    await typed('hello');
    final before = [...provider.messages];
    outbox.delivered.clear();

    outbox.refuse.add(1);
    await addressChanged();
    expect(provider.messages, before, reason: 'no row moved or flipped');
    expect(rowOf('hello').deliveryStatus, MessageDeliveryStatus.sent);
    expect(rowOf('hello').waitingToSend, isFalse);

    outbox.refuse.clear();
    outbox.delivered.clear();
    await addressChanged();
    expect(sentWords(), ['hello']);
  });

  test('the gate closed: nothing is written, and the one re-send goes when '
      'it opens (no lookup)', () async {
    await seed('held', at: ago(const Duration(hours: 1)), wh: 1);
    final lookups = [...encryption.forcedFetches, ...encryption.fetches];
    final emitted = [...h.emitted];
    outbox.closed = true;
    await addressChanged();
    expect(outbox.delivered, isEmpty);

    outbox.closed = false;
    provider.kickSendPump(2);
    await settle();
    expect(sentWords(), ['held'], reason: 'the mark waited for the gate');

    outbox.delivered.clear();
    provider.kickSendPump(2);
    await settle();
    expect(outbox.delivered, isEmpty, reason: 'once');
    expect([...encryption.forcedFetches, ...encryption.fetches], lookups);
    expect(h.emitted, emitted);
  });

  test('nothing overtakes a waiting row: it goes first, then the re-send',
      () async {
    outbox.closed = true;
    await typed('waiting');
    expect(rowOf('waiting').waitingToSend, isTrue);
    await seed('unconfirmed', at: ago(const Duration(hours: 1)), wh: 1);

    outbox.closed = false;
    await addressChanged();

    expect(sentWords(), ['waiting', 'unconfirmed']);
  });
}

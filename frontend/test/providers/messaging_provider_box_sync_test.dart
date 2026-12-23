import 'dart:convert';
import 'dart:typed_data';

import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/services/backup/history_backup_service.dart';
import 'package:fireplace/services/box/box_catch_up.dart';
import 'package:fireplace/services/box/box_frame.dart';
import 'package:fireplace/services/box/box_friends.dart';
import 'package:fireplace/services/box/box_media_fetcher.dart';
import 'package:fireplace/services/box/box_media_frame.dart';
import 'package:fireplace/services/box/box_media_url.dart';
import 'package:fireplace/services/box/box_outbox.dart';
import 'package:fireplace/services/box/box_siblings.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/box_hidden_notifier.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/device_list/device_list_cache.dart';
import 'package:fireplace/services/device_list/device_list_canonical.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/media_crypto_service.dart';
import 'package:fireplace/services/plaintext_record_codec.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/box_links.dart';
import '../support/chat_seed.dart';

/// Decision 102 catch-up sync between own devices 1 (this one) and 3. The
/// real plaintext store and contact store; Signal is faked: an outbound
/// "ciphertext" is `3:` + base64(plaintext), an inbound one decrypts to
/// [inbound].
class _Encryption extends EncryptionProvider {
  _Encryption(this.store) : super(service: store);

  final EncryptionService store;
  final Map<int, VerifiedDeviceList> lists = {};
  String inbound = '{}';

  /// Runs once, after the next message record was found stored and before its
  /// writer goes on.
  Future<void> Function()? onStored;

  @override
  Future<bool?> recordExists(int messageId) async {
    final there = await super.recordExists(messageId);
    final then = onStored;
    onStored = null;
    await then?.call();
    return there;
  }

  /// Runs once, after the seen marks were read and before their reader goes
  /// on.
  Future<void> Function()? onSeenMarks;

  @override
  Future<BoxSeenMarks?> boxSeenMarks() async {
    final marks = await super.boxSeenMarks();
    final then = onSeenMarks;
    onSeenMarks = null;
    await then?.call();
    return marks;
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
  Future<bool> hasSessionWith(int peerUserId, {int deviceId = 1}) async => true;

  @override
  Future<void> ensureSession(int recipientId, {int deviceId = 1}) async {}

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

class _Outbox implements BoxOutbox {
  final Map<int, ContactOutbound> siblings = {};
  final List<(ContactOutbound, BoxFrame, BoxSendMode?)> delivered = [];
  BoxSendOutcome answer = BoxSendOutcome.taken;

  /// True: the box's media route refuses every upload (a failed answer).
  bool refuseUploads = false;

  /// True: the media route throws on every upload.
  bool uploadThrows = false;

  /// What the box's media route holds, by base64url id.
  final Map<String, Uint8List> media = {};

  /// Each upload: the sid it was paid by and the framed body.
  final List<(String, Uint8List)> uploads = [];

  @override
  Map<int, ContactOutbound> addressesFor(int peerUserId) => const {};

  @override
  Map<int, ContactOutbound> siblingAddresses() => siblings;

  @override
  Iterable<int> coveredPeers() => const [];

  @override
  Future<BoxSendOutcome> deliver(
    ContactOutbound to,
    Uint8List body, {
    BoxSendMode? mode,
  }) async {
    delivered.add((to, BoxFrame.decode(body)!, mode));
    return answer;
  }

  @override
  Future<int?> nextLocalId() async => null;

  @override
  Future<BoxResult<void>> deleteMedia(Uint8List id, Uint8List secret) async =>
      const BoxOk(null);

  @override
  Future<BoxResult<BoxMediaRef>> uploadMedia(
    ContactOutbound to,
    Uint8List framed,
  ) async {
    if (uploadThrows) throw StateError('upload failed');
    if (refuseUploads) return const BoxRefused(BoxCode.rateLimited);
    uploads.add((to.sid, framed));
    final id = Uint8List(kBoxMediaIdBytes)..[0] = 100 + uploads.length;
    media[boxB64(id)] = framed;
    return BoxOk(
      BoxMediaRef(id: id, bucket: 'd14', expiresAt: DateTime.utc(2026, 11)),
    );
  }

  @override
  Future<BoxResult<Uint8List>> downloadMedia(Uint8List id) async {
    final body = media[boxB64(id)];
    return body == null ? const BoxRefused(BoxCode.notFound) : BoxOk(body);
  }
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

/// The box attachments asked for, as (for which account, media id).
class _Media extends Fake implements BoxMediaFetcher {
  final Set<(int, String)> asked = {};

  @override
  void prefetch(
    int userId,
    Uint8List id, {
    required DateTime receivedAt,
    int? maxBytes,
    void Function(Uint8List ciphertext)? onKept,
  }) => asked.add((userId, boxB64(id)));

  @override
  Future<void> prefetchIfMissing(
    int userId,
    Uint8List id, {
    required DateTime receivedAt,
    int? maxBytes,
    void Function(Uint8List ciphertext)? onKept,
  }) async => asked.add((userId, boxB64(id)));
}

/// On the box; nothing else of the friend side is read here.
class _Friends implements BoxFriendLink {
  @override
  bool get onBox => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A keyed stand-in for AES-256-GCM (webcrypto does not load under `flutter
/// test` here): the body is the plaintext XORed with the key, then a 16-byte
/// tag holding the IV; a wrong key or IV throws.
class _XorCrypto extends MediaCryptoService {
  static final Uint8List _key = Uint8List.fromList(List.filled(32, 7));
  static final Uint8List _iv = Uint8List.fromList(List.filled(12, 5));

  @override
  Future<EncryptedMedia> encrypt(Uint8List bytes) async {
    final out = Uint8List(bytes.length + 16);
    for (var i = 0; i < bytes.length; i++) {
      out[i] = bytes[i] ^ _key[i % 32];
    }
    out.setRange(bytes.length, bytes.length + 12, _iv);
    return EncryptedMedia(
      ciphertext: out,
      keyBase64: base64Encode(_key),
      ivBase64: base64Encode(_iv),
    );
  }

  @override
  Future<EncryptedMedia> encryptFilled(Uint8List filled) => encrypt(filled);

  @override
  Future<Uint8List> decrypt(
    Uint8List ciphertext,
    String keyB64,
    String ivB64,
  ) async {
    final key = base64Decode(keyB64);
    final iv = base64Decode(ivB64);
    final length = ciphertext.length - 16;
    for (var i = 0; i < iv.length; i++) {
      if (ciphertext[length + i] != iv[i]) throw StateError('bad tag');
    }
    return Uint8List.fromList([
      for (var i = 0; i < length; i++) ciphertext[i] ^ key[i % key.length],
    ]);
  }
}

VerifiedDeviceList _enrolled(List<int> live) => VerifiedDeviceList.enrolled(
  version: 3,
  listHash: 'H' * 44,
  devices: [
    for (final id in live)
      DeviceListEntry(deviceId: id, platform: 'test', addedAtMs: 0),
  ],
);

const ContactOutbound _selfQueue3 = ContactOutbound(
  peerDeviceId: 3,
  sid: 'self-3',
  sealPub: 'seal',
  idk: null,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MessagingProvider provider;
  late ConversationsProvider conversations;
  late _Encryption encryption;
  late _Outbox outbox;
  late ContactStore store;
  late int cards;
  var nextEntry = kFirstLocalMessageId + 9000;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final service = EncryptionService();
    await service.initialize(
      1,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    encryption = _Encryption(service)..lists[1] = _enrolled([1, 3]);
    final kv = await PrefsContentKv.open();
    store = ContactStore(
      open: () async => kv,
      lock: <T>(_, action) => action(),
      accepts: (_) => true,
    );
    await store.open(1);
    outbox = _Outbox()..siblings[3] = _selfQueue3;
    cards = 0;
    conversations = ConversationsProvider()
      ..contactStore = store
      ..setCurrentUserId(1);
    seedConversations(conversations, [
      {
        'id': 10,
        'userOne': {'id': 1, 'username': 'alice', 'tag': '0001'},
        'userTwo': {'id': 2, 'username': 'bob', 'tag': '0002'},
        'createdAt': '2026-01-01T00:00:00.000Z',
        'unreadCount': 0,
        'lastMessage': null,
      },
    ]);
    conversations.openConversation(10);
    await store.settled;
    provider = MessagingProvider()
      ..setConversationsProvider(conversations)
      ..setEncryptionProvider(encryption)
      ..setCurrentUserId(1)
      ..setToken('tok')
      ..setIncomingMessageSoundEnabledForTest(false)
      ..onConnect(false)
      ..setActiveConversationIdForTest(10)
      ..setEmitCallback((_, _) {})
      ..boxLinks.wire(outbox: outbox, siblings: _Link(), friends: _Friends())
      ..boxCatchUp = BoxCatchUp(crypto: _XorCrypto())
      ..boxHiddenNotifier = BoxHiddenNotifier(
        isHidden: () => true,
        post: () async => cards++,
      );
  });

  tearDown(() => provider.dispose());

  Future<void> pump([int turns = 60]) async {
    for (var i = 0; i < turns; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  DateTime nowMs() => DateTime.fromMillisecondsSinceEpoch(
    DateTime.now().millisecondsSinceEpoch,
    isUtc: true,
  );

  Map<String, dynamic> envelopeOf(BoxFrame frame) =>
      jsonDecode(utf8.decode(frame.signal)) as Map<String, dynamic>;

  /// Own device 3's frame on our self-queue, decrypting to [envelope].
  Future<bool> fromSibling(Map<String, dynamic> envelope) {
    encryption.inbound = jsonEncode(envelope);
    final localId = nextEntry++;
    return provider.consumeBoxEntry(
      BoxInboxEntry(
        rid: 'self-rid',
        id: 'm$localId',
        localId: localId,
        peerUserId: 1,
        senderDeviceId: 3,
        signal: '2:AQID',
        receivedAt: DateTime.now().toUtc(),
        acked: true,
        viaSelfQueue: true,
      ),
      null,
    );
  }

  /// A box message record as the store keeps it, sent [ago] before now.
  Map<String, dynamic> record(
    String text, {
    required int sender,
    required String wire,
    required Duration ago,
  }) => {
    'content': text,
    'senderId': sender,
    PlaintextRecordCodec.conversationIdKey: 10,
    PlaintextRecordCodec.createdAtKey: nowMs()
        .subtract(ago)
        .millisecondsSinceEpoch,
    PlaintextRecordCodec.wireIdKey: wire,
    PlaintextRecordCodec.wireSenderKey: sender,
  };

  /// Stores [text] here as box message [id].
  Future<void> hold(
    int id,
    String text, {
    required int sender,
    required String wire,
    required Duration ago,
  }) => encryption.saveDecryptedContent(
    id,
    {'content': text, 'senderId': sender},
    conversationId: 10,
    createdAt: nowMs().subtract(ago),
    wire: (senderId: sender, wireId: wire),
  );

  /// [records] (responder id → record) sealed and uploaded as sibling 3's
  /// answer would be; the `sync_resp` envelope pointing at it.
  Future<Map<String, dynamic>> answer(
    Map<int, Map<String, dynamic>> records,
  ) async {
    final prefix = HistoryBackupService.recordPrefix(1);
    final sealed = await _XorCrypto().encrypt(
      encodeCatchUpPayload(1, {
        for (final MapEntry(:key, :value) in records.entries)
          '$prefix$key': jsonEncode(value),
      }),
    );
    final ref = await outbox.uploadMedia(
      _selfQueue3,
      frameMediaToRung(sealed.ciphertext),
    );
    return BoxCatchUpEnvelope.response(
      media: boxB64((ref as BoxOk<BoxMediaRef>).value.id),
      key: sealed.keyBase64,
      iv: sealed.ivBase64,
      since: nowMs().subtract(const Duration(hours: 3)),
      count: records.length,
    );
  }

  Future<void> stampedAgo(Duration ago) => provider.boxCatchUp.save(1, (
    at: nowMs().subtract(ago),
    owed: null,
  ));

  group('request', () {
    test('goes quiet to one live sibling after an absence, once', () async {
      final away = nowMs().subtract(const Duration(hours: 2));
      await provider.boxCatchUp.save(1, (at: away, owed: null));

      await provider.catchUpTick();
      await provider.catchUpTick();

      expect(outbox.delivered, hasLength(1));
      final (to, frame, mode) = outbox.delivered.single;
      expect(to.peerDeviceId, 3);
      expect(mode, BoxSendMode.quiet);
      expect(envelopeOf(frame), {
        't': E2eEnvelope.typeSyncRequest,
        'since': away.subtract(kCatchUpMargin).millisecondsSinceEpoch,
      });
      final mark = await provider.boxCatchUp.load(1);
      expect(mark.owed, isNull);
      expect(mark.at!.isAfter(away), isTrue);
    });

    test('is not sent after a short reconnect', () async {
      await stampedAgo(const Duration(minutes: 3));

      await provider.catchUpTick();

      expect(outbox.delivered, isEmpty);
      final mark = await provider.boxCatchUp.load(1);
      expect(mark.owed, isNull);
      expect(
        nowMs().difference(mark.at!),
        lessThan(const Duration(minutes: 1)),
      );
    });

    test('stays owed until a sibling has a self-queue address', () async {
      await stampedAgo(const Duration(hours: 5));
      outbox.siblings.clear();

      await provider.catchUpTick();

      expect(outbox.delivered, isEmpty);
      expect((await provider.boxCatchUp.load(1)).owed, isNotNull);

      outbox.siblings[3] = _selfQueue3;
      await provider.catchUpTick();

      expect(outbox.delivered, hasLength(1));
      expect((await provider.boxCatchUp.load(1)).owed, isNull);
    });

    test('stays owed while the only sibling is full, sealing nothing more '
        'to it, and asks it once it is heard again', () async {
      await stampedAgo(const Duration(hours: 5));
      outbox.answer = BoxSendOutcome.full;

      await provider.catchUpTick();
      await provider.catchUpTick();

      expect(outbox.delivered, hasLength(1), reason: 'paused (E93a)');
      expect((await provider.boxCatchUp.load(1)).owed, isNotNull);

      outbox.answer = BoxSendOutcome.taken;
      await fromSibling({'t': 'alive'});
      await provider.catchUpTick();

      expect(outbox.delivered, hasLength(2));
      expect((await provider.boxCatchUp.load(1)).owed, isNull);
    });

    test('stays owed after a request whose answer never came, and asks '
        'again (F5)', () async {
      await stampedAgo(const Duration(hours: 5));
      outbox.answer = BoxSendOutcome.unknown;

      await provider.catchUpTick();

      expect(outbox.delivered, hasLength(1));
      expect((await provider.boxCatchUp.load(1)).owed, isNotNull);

      outbox.answer = BoxSendOutcome.taken;
      await provider.catchUpTick();

      expect(outbox.delivered, hasLength(2));
      expect((await provider.boxCatchUp.load(1)).owed, isNull);
    });
  });

  test('the responder sends only the box messages since `since`', () async {
    const old = kFirstLocalMessageId + 1;
    const bobs = kFirstLocalMessageId + 2;
    const mine = kFirstLocalMessageId + 3;
    await hold(
      old,
      'before',
      sender: 2,
      wire: 'wire-old-0001',
      ago: const Duration(hours: 3),
    );
    await hold(
      bobs,
      'from bob',
      sender: 2,
      wire: 'wire-bob-0001',
      ago: const Duration(hours: 1),
    );
    await hold(
      mine,
      'from me',
      sender: 1,
      wire: 'wire-me-00001',
      ago: const Duration(minutes: 30),
    );
    final since = nowMs().subtract(const Duration(hours: 2));

    expect(await fromSibling(BoxCatchUpEnvelope.request(since)), isTrue);
    await pump();

    final (sid, framed) = outbox.uploads.single;
    expect(sid, 'self-3');
    final payload = decodeCatchUpPayload(
      1,
      await _XorCrypto().decrypt(
        Uint8List.fromList(unframeMedia(framed)!),
        base64Encode(List.filled(32, 7)),
        base64Encode(List.filled(12, 5)),
      ),
    )!;
    expect([for (final r in payload) r.id], [bobs, mine]);
    expect(
      [for (final r in payload) r.record['content']],
      [
        'from bob',
        'from me',
      ],
    );
    final (to, frame, mode) = outbox.delivered.single;
    expect(to.peerDeviceId, 3);
    expect(mode, BoxSendMode.quiet);
    expect(
      BoxCatchUpEnvelope.parseResponse(jsonEncode(envelopeOf(frame))),
      isA<BoxCatchUpResponse>()
          .having((r) => r.count, 'count', 2)
          .having((r) => r.since, 'since', since),
    );
  });

  // BOX-15: the answer is recorded when the request is taken, before it is
  // built. A failed answer must not keep that record, or the requester's
  // repeat request is dropped as "answered" and its catch-up is lost.
  group('a repeat request', () {
    final since = nowMs().subtract(const Duration(hours: 2));

    Future<void> holdOne() => hold(
      kFirstLocalMessageId + 1,
      'from bob',
      sender: 2,
      wire: 'wire-bob-0001',
      ago: const Duration(hours: 1),
    );

    Future<void> ask() async {
      expect(await fromSibling(BoxCatchUpEnvelope.request(since)), isTrue);
      await pump();
    }

    test('is answered after an upload the box refused', () async {
      await holdOne();
      outbox.refuseUploads = true;
      await ask();
      expect(outbox.delivered, isEmpty);

      outbox.refuseUploads = false;
      await ask();

      expect(outbox.uploads, hasLength(1));
      expect(outbox.delivered, hasLength(1));
    });

    test('is answered after an upload that threw', () async {
      await holdOne();
      outbox.uploadThrows = true;
      await ask();
      expect(outbox.delivered, isEmpty);

      outbox.uploadThrows = false;
      await ask();

      expect(outbox.delivered, hasLength(1));
    });

    test('is answered after a pointer the box failed to take', () async {
      await holdOne();
      outbox.answer = BoxSendOutcome.failed;
      await ask();
      expect(outbox.delivered, hasLength(1));

      outbox.answer = BoxSendOutcome.taken;
      await ask();

      expect(outbox.delivered, hasLength(2));
    });

    test('is answered after a pointer whose answer never came (F5)', () async {
      await holdOne();
      outbox.answer = BoxSendOutcome.unknown;
      await ask();
      expect(outbox.delivered, hasLength(1));

      outbox.answer = BoxSendOutcome.taken;
      await ask();

      expect(outbox.delivered, hasLength(2));
    });

    // A queue the box just reported full would end the same: a repeat must
    // not re-seal and re-upload a blob into it (the 10 min window applies).
    test(
      'is still dropped after a pointer the box answered queue-full',
      () async {
        await holdOne();
        outbox.answer = BoxSendOutcome.full;
        await ask();
        expect(outbox.uploads, hasLength(1));
        expect(outbox.delivered, hasLength(1));

        outbox.answer = BoxSendOutcome.taken;
        await ask();

        expect(outbox.uploads, hasLength(1));
        expect(outbox.delivered, hasLength(1));
      },
    );

    test(
      'is answered after a request that found no route to the sibling',
      () async {
        await holdOne();
        outbox.siblings.clear();
        await ask();
        expect(outbox.uploads, isEmpty);

        outbox.siblings[3] = _selfQueue3;
        await ask();

        expect(outbox.delivered, hasLength(1));
      },
    );

    test('is still dropped after an answer the box took', () async {
      await holdOne();
      await ask();
      expect(outbox.delivered, hasLength(1));

      await ask();

      expect(outbox.uploads, hasLength(1));
      expect(outbox.delivered, hasLength(1));
    });

    test('is still dropped after a same-account reconnect', () async {
      await holdOne();
      await ask();

      provider
        ..onConnect(true)
        ..setCurrentUserId(1);
      await ask();

      expect(outbox.delivered, hasLength(1));
    });

    test('is answered in the session after a sign-out: another life of this '
        'install, or another account, owes it', () async {
      await holdOne();
      await ask();
      expect(outbox.delivered, hasLength(1));

      provider
        ..clearAll()
        ..onConnect(true)
        ..setCurrentUserId(1);
      await ask();

      expect(outbox.delivered, hasLength(2));
    });
  });

  group('import', () {
    const held = kFirstLocalMessageId + 1;

    /// Sibling 3's records, under ITS ids — the first one this device's id
    /// for another message.
    late Map<int, Map<String, dynamic>> theirs;

    setUp(() async {
      await hold(
        held,
        'held here',
        sender: 2,
        wire: 'wire-held-001',
        ago: const Duration(hours: 2),
      );
      await encryption.addBoxTombstone((
        senderId: 2,
        wireId: 'wire-gone-001',
      ));
      theirs = {
        held: record(
          'held here',
          sender: 2,
          wire: 'wire-held-001',
          ago: const Duration(hours: 2),
        ),
        held + 1: record(
          'deleted for everyone',
          sender: 2,
          wire: 'wire-gone-001',
          ago: const Duration(hours: 2),
        ),
        held + 2: record(
          'missed',
          sender: 2,
          wire: 'wire-new-0001',
          ago: const Duration(hours: 1),
        ),
        held + 3: record(
          'sent from 3',
          sender: 1,
          wire: 'wire-mine-001',
          ago: const Duration(minutes: 50),
        ),
        held + 4: {
          ...record(
            'gone by now',
            sender: 2,
            wire: 'wire-dead-001',
            ago: const Duration(days: 2),
          ),
          PlaintextRecordCodec.expiresAtKey: nowMs()
              .subtract(const Duration(minutes: 1))
              .millisecondsSinceEpoch,
        },
      };
    });

    Future<Map<String, int>> idsByWire() async => {
      for (final MapEntry(:key, :value)
          in (await encryption.allLocalMessageRecords()).entries)
        value[PlaintextRecordCodec.wireIdKey] as String: key,
    };

    test('stores what is not held, tombstoned or expired, quietly', () async {
      expect(await fromSibling(await answer(theirs)), isTrue);
      await pump();

      expect(await encryption.allLocalMessageRecords(), hasLength(3));
      final ids = await idsByWire();
      expect(
        ids.keys,
        unorderedEquals(['wire-held-001', 'wire-new-0001', 'wire-mine-001']),
      );
      // The held message keeps its record; the sibling's id for it (the
      // same number) was never written over.
      expect(ids['wire-held-001'], held);
      expect(
        (await encryption.getDecryptedContent(held))?['content'],
        'held here',
      );
      expect(ids['wire-new-0001'], isNot(held));
      expect(
        [for (final m in provider.messages) m.content],
        containsAll(['missed', 'sent from 3']),
      );
      expect(conversations.lastMessages[10]?.content, 'sent from 3');
      expect(cards, 0);
    });

    test('what this device missed counts in the badge of a chat that is not '
        'on screen', () async {
      const nowhere = 99;
      conversations.openConversation(nowhere);
      provider.setActiveConversationIdForTest(nowhere);
      await encryption.markBoxChatSeen(
        10,
        nowMs().subtract(const Duration(hours: 2)),
      );

      expect(await fromSibling(await answer(theirs)), isTrue);
      await pump();

      expect(conversations.getUnreadCount(10), 1, reason: '"missed" alone');
    });

    /// Account 7 signs in here. It knows Bob too, so the same chat is in its
    /// list, with nothing in it.
    Future<void> anotherSignsIn() async {
      provider.clearAll();
      conversations
        ..clearAll()
        ..onConnect(false)
        ..setCurrentUserId(7);
      seedConversations(conversations, [
        {
          'id': 10,
          'userOne': {'id': 7, 'username': 'grace', 'tag': '0007'},
          'userTwo': {'id': 2, 'username': 'bob', 'tag': '0002'},
          'createdAt': '2026-01-01T00:00:00.000Z',
          'unreadCount': 0,
          'lastMessage': null,
        },
      ]);
      provider
        ..onConnect(false)
        ..setCurrentUserId(7);
      await encryption.store.initialize(
        7,
        checkServerIdentity: () async =>
            const ServerIdentityGuard(exists: false),
      );
    }

    test('a second response with the same records imports nothing', () async {
      expect(await fromSibling(await answer(theirs)), isTrue);
      await pump();
      final first = await idsByWire();

      // Another blob of the same records: deduped record by record.
      expect(await fromSibling(await answer(theirs)), isTrue);
      await pump();

      expect(await encryption.allLocalMessageRecords(), hasLength(3));
      expect(await idsByWire(), first);
      expect(
        provider.messages.where((m) => m.content == 'missed'),
        hasLength(1),
      );
    });

    group('that another account signed in during (program §10 row 27)', () {
      setUp(() => encryption.onStored = anotherSignsIn);

      test('stores nothing more there, and waits for its own', () async {
        expect(await fromSibling(await answer(theirs)), isFalse);
        await pump();

        expect(await encryption.allLocalMessageRecords(), isEmpty);
      });

      test('shows nothing there once the last message was stored', () async {
        theirs.remove(held + 3);

        expect(await fromSibling(await answer(theirs)), isFalse);
        await pump();

        expect(conversations.lastMessages, isEmpty);
        expect(provider.messages, isEmpty);
      });
    });

    group('of a picture', () {
      final picture = boxB64(Uint8List(kBoxMediaIdBytes)..[0] = 9);
      late _Media media;

      setUp(() {
        provider.boxLinks.wire(media: media = _Media());
        theirs = {
          held + 2: {
            ...record(
              '',
              sender: 2,
              wire: 'wire-photo-01',
              ago: const Duration(hours: 1),
            ),
            'messageType': 'IMAGE',
            'mediaUrl': boxMediaUrl(picture),
            'mediaKey': 'key',
            'mediaIv': 'iv',
          },
        };
      });

      test('has it fetched for its account', () async {
        expect(await fromSibling(await answer(theirs)), isTrue);
        await pump();

        expect(media.asked, {(1, picture)});
      });

      test('has nothing fetched for another account that signed in right after '
          'it was stored (program §10 row 33)', () async {
        encryption.onStored = anotherSignsIn;
        await fromSibling(await answer(theirs));
        await pump();

        expect(media.asked, isEmpty);
      });
    });

    test('shows nothing in the list of another account that signed in while '
        'the seen marks were read (program §10 row 33)', () async {
      encryption.onSeenMarks = anotherSignsIn;
      await fromSibling(await answer(theirs));
      await pump();

      expect(conversations.lastMessages, isEmpty);
      expect(conversations.getUnreadCount(10), 0);
      expect(provider.messages, isEmpty);
    });
  });
}

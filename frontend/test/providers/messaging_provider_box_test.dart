import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fireplace/models/message_labels.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/services/box_hidden_notifier.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/device_list/device_list_cache.dart';
import 'package:fireplace/services/device_list/device_list_canonical.dart';
import 'package:fireplace/services/encryption/signal_stores.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/messaging/calm_holds.dart';
import 'package:fireplace/services/push_sw_channel_stub.dart';
import 'package:fireplace/utils/e2e_diag_log.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:fireplace/utils/message_expiry.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/chat_seed.dart';
import '../support/contact_seed.dart';

import '../support/verify_pinned.dart';
class _RecordingPushSw implements PushSwChannel {
  final List<Map<String, Object?>> messages = [];
  @override
  Future<bool> postMessage(Map<String, Object?> message) async {
    messages.add(message);
    return true;
  }
}

/// The real store behind [EncryptionProvider]; only Signal and the device
/// list round trip are faked.
class _BoxEncryption extends EncryptionProvider {
  _BoxEncryption(this.store) : super(service: store);

  final EncryptionService store;

  /// What the next decrypt answers, or throws.
  Object inbound = jsonEncode(E2eEnvelope.build('hello'));
  final List<int?> decryptedIds = [];

  /// Plaintext writes that silently do not commit (quota, a locked vault):
  /// the save path reports nothing either way.
  bool dropSaves = false;

  @override
  Future<void> saveDecryptedContent(
    int messageId,
    Map<String, dynamic> data, {
    int? conversationId,
    DateTime? createdAt,
    DateTime? expiresAt,
    int? disappearAfterSeconds,
    WireKey? wire,
  }) async {
    if (dropSaves) return;
    await super.saveDecryptedContent(
      messageId,
      data,
      conversationId: conversationId,
      createdAt: createdAt,
      expiresAt: expiresAt,
      disappearAfterSeconds: disappearAfterSeconds,
      wire: wire,
    );
  }

  bool e2eReady = true;

  /// While set, the read of every stored message waits for it.
  Completer<void>? recordsHeld;

  @override
  Future<Map<int, Map<String, dynamic>>> allLocalMessageRecords() async {
    final records = await super.allLocalMessageRecords();
    await recordsHeld?.future;
    return records;
  }

  @override
  bool get isE2EReady => e2eReady;

  @override
  bool get hadIdentityReset => false;

  /// The verified list of friend 2 this device HOLDS; null: none is held.
  VerifiedDeviceList? heldList;

  @override
  VerifiedDeviceList? cachedDeviceList(int userId) =>
      userId == 2 ? heldList : null;

  /// No list reachable: device 1 decrypts, a device >= 2 is withheld (§12 (e)).
  @override
  Future<VerifiedDeviceList> getVerifiedDeviceList(
    int userId, {
    bool forceRefresh = false,
    bool batched = false,
    Duration timeout = const Duration(seconds: 10),
  }) async => throw StateError('no list in this test');

  @override
  Future<String> decrypt(
    int senderId,
    String ciphertext, {
    int? messageId,
    int deviceId = 1,
    void Function(String? remoteIdentity)? onIdentity,
  }) async {
    decryptedIds.add(messageId);
    final answer = inbound;
    if (answer is Exception) throw answer;
    return answer as String;
  }
}

Map<String, dynamic> _conv(int id, int peerId, String peerName) => {
  'id': id,
  'userOne': {'id': 1, 'username': 'alice', 'tag': '0001'},
  'userTwo': {'id': peerId, 'username': peerName, 'tag': '0002'},
  'createdAt': '2026-01-01T00:00:00.000Z',
  'disappearingTimer': null,
  'unreadCount': 0,
  'lastMessage': null,
};

ContactRecord _peer(
  int userId, {
  int? conversationId,
  ContactState state = ContactState.friend,
}) => ContactRecord(
  userId: userId,
  username: 'peer$userId',
  tag: '0002',
  state: state,
  legacy: ContactLegacy(conversationId: conversationId),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MessagingProvider provider;
  late ConversationsProvider conversations;
  late _BoxEncryption encryption;
  late List<String> emitted;
  var nextLocal = kFirstLocalMessageId;

  final receivedAt = DateTime.utc(2026, 9, 24, 12);

  MessagingProvider newProvider() => MessagingProvider()
    ..setConversationsProvider(conversations)
    ..setEncryptionProvider(encryption)
    ..setCurrentUserId(1)
    ..setToken('tok')
    ..setIncomingMessageSoundEnabledForTest(false)
    ..onConnect(false)
    ..setActiveConversationIdForTest(10)
    ..setEmitCallback((event, data) => emitted.add(event));

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final service = EncryptionService();
    await service.initialize(
      1,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    encryption = _BoxEncryption(service);
    conversations = ConversationsProvider()..setCurrentUserId(1);
    seedConversations(conversations, [
      _conv(10, 2, 'bob'),
      _conv(11, 3, 'carol'),
    ]);
    conversations.openConversation(10);
    emitted = [];
    E2eDiagLog.clear();
    provider = newProvider();
  });

  Future<void> pump([int turns = 40]) async {
    for (var i = 0; i < turns; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  BoxInboxEntry entry({int peer = 2, int device = 1}) => BoxInboxEntry(
    rid: 'rid',
    id: 'm${nextLocal - kFirstLocalMessageId}',
    localId: nextLocal++,
    peerUserId: peer,
    senderDeviceId: device,
    signal: '2:AQID',
    receivedAt: receivedAt,
    acked: true,
  );

  void envelope(String text, {DateTime? sentAt, String? msgId, String? type}) {
    encryption.inbound = jsonEncode(
      E2eEnvelope.build(text, sentAt: sentAt, msgId: msgId, type: type),
    );
  }

  Future<bool> deliver(BoxInboxEntry e, ContactRecord? peer) async {
    final done = provider.consumeBoxEntry(e, peer);
    await pump();
    return done;
  }

  test(
    'a box message for the chat on screen is decrypted, stored under its '
    'local id, shown and sounded — and never named to the server',
    () async {
      final sentAt = receivedAt.subtract(const Duration(minutes: 5));
      envelope('hi from the box', sentAt: sentAt, msgId: 'wire-0000001');
      final e = entry();
      // What the real decrypt leaves behind: the replay row for this id.
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'e2e_1_decrypt_raw_v1_${e.localId}',
        '{"ciphertext":"2:AQID","plaintext":"x"}',
      );

      expect(await deliver(e, _peer(2, conversationId: 10)), isTrue);

      final shown = provider.messages.singleWhere((m) => m.id == e.localId);
      expect(shown.content, 'hi from the box');
      expect(shown.senderId, 2);
      expect(shown.createdAt, sentAt, reason: "the sender's clock");
      expect(encryption.decryptedIds, [e.localId], reason: 'replay-cache key');
      final record = await encryption.store.getDecryptedContent(e.localId);
      expect(record?['content'], 'hi from the box');
      expect(
        await encryption.store.rawReplayExists(e.localId),
        isFalse,
        reason: 'the record answers now; the replay row would crowd the cache',
      );
      expect(provider.incomingSoundRequestsForTest, 1);
      expect(emitted, isNot(contains('messageDelivered')));
    },
  );

  group('hidden native app (H1, decision R81)', () {
    var posts = 0;
    var clockNow = DateTime.utc(2026, 9, 30, 12);

    void hiddenNotifier({bool hidden = true}) {
      posts = 0;
      provider.boxHiddenNotifier = BoxHiddenNotifier(
        isHidden: () => hidden,
        post: () async => posts++,
        now: () => clockNow,
      );
    }

    Future<void> deliverWhile({required bool hidden}) async {
      hiddenNotifier(hidden: hidden);
      envelope('while you were away');
      expect(await deliver(entry(), _peer(2, conversationId: 10)), isTrue);
    }

    test('a peer message journaled while hidden posts exactly one card',
        () async {
      await deliverWhile(hidden: true);
      expect(posts, 1);
    });

    test('a peer message while the app is visible posts none', () async {
      await deliverWhile(hidden: false);
      expect(posts, 0);
    });

    test('a message offered again after an unproven store alerts once',
        () async {
      hiddenNotifier();
      // Outside the alert window the second offer would post again if the
      // hook sat on the whole store instead of the first show.
      envelope('unproven first');
      final e = entry();
      encryption.dropSaves = true;
      expect(await deliver(e, _peer(2, conversationId: 10)), isFalse);
      expect(posts, 1);

      encryption.dropSaves = false;
      clockNow = clockNow.add(const Duration(minutes: 5));
      expect(await deliver(e, _peer(2, conversationId: 10)), isTrue);
      expect(posts, 1, reason: 'the same message, shown once');
    });

    test('a backlog drained while hidden alerts once', () async {
      hiddenNotifier();
      for (var i = 0; i < 5; i++) {
        envelope('queued $i');
        expect(await deliver(entry(), _peer(2, conversationId: 10)), isTrue);
      }
      expect(posts, 1);
    });

    test('a muted chat stays silent', () async {
      seedConversations(conversations, [
        {..._conv(10, 2, 'bob'), 'muted': true, 'mutedUntil': null},
        _conv(11, 3, 'carol'),
      ]);
      await deliverWhile(hidden: true);
      expect(posts, 0);
    });

    test('a mute that has run out no longer silences the chat', () async {
      seedConversations(conversations, [
        {
          ..._conv(10, 2, 'bob'),
          'muted': true,
          'mutedUntil': DateTime.now()
              .subtract(const Duration(minutes: 1))
              .toUtc()
              .toIso8601String(),
        },
        _conv(11, 3, 'carol'),
      ]);
      await deliverWhile(hidden: true);
      expect(posts, 1);
    });

    // Issue #274: a chat deleted on this device has no row, yet its record
    // keeps the mute, and its next message is told before the row is back.
    Future<void> chatTenDeletedHere({required bool muted}) async {
      conversations.contactStore = await openContactStore([
        contactRecord(
          2,
          'bob',
          ContactState.friend,
          chatId: 10,
          settings: ContactSettings(muted: muted, chatHidden: true),
        ),
      ], resetPrefs: false);
      seedConversations(conversations, [_conv(11, 3, 'carol')]);
      expect(conversations.getConversationById(10), isNull);
    }

    test('a muted chat deleted here stays silent', () async {
      await chatTenDeletedHere(muted: true);
      await deliverWhile(hidden: true);
      expect(posts, 0);
    });

    test('a chat deleted here that is not muted posts its card', () async {
      await chatTenDeletedHere(muted: false);
      await deliverWhile(hidden: true);
      expect(posts, 1);
    });
  });

  /// The friend's identity as this device pinned it (a first PreKey message
  /// would), and a PreKey frame an attacker built from OUR public bundle
  /// under another one. Returns the attacker's identity (base64).
  late String attackerIdentity;

  Future<BoxInboxEntry> pinFriendAndForge({
    bool verified = true,
    int device = 1,
    bool underPinnedKey = false,
  }) async {
    final attackerKeys = generateIdentityKeyPair();
    final real = underPinnedKey ? attackerKeys : generateIdentityKeyPair();
    await SecureIdentityKeyStore(
      DualStorage(const FlutterSecureStorage()),
      'e2e_1_',
    ).saveIdentity(const SignalProtocolAddress('2', 1), real.getPublicKey());

    // Decision 152: only a VERIFIED friend (or warnings ON) keeps the hold.
    if (verified) await encryption.store.verifyPinned(2);
    final b = (await encryption.store.getKeyBundleForReupload())!;
    attackerIdentity = base64Encode(attackerKeys.getPublicKey().serialize());
    final attacker = InMemorySignalProtocolStore(
      attackerKeys,
      generateRegistrationId(false),
    );
    const to = SignalProtocolAddress('1', 1);
    await SessionBuilder.fromSignalStore(attacker, to).processPreKeyBundle(
      PreKeyBundle(
        b['registrationId'] as int,
        1,
        null,
        null,
        b['signedPreKeyId'] as int,
        Curve.decodePoint(base64Decode(b['signedPreKeyPublic'] as String), 0),
        base64Decode(b['signedPreKeySignature'] as String),
        IdentityKey.fromBytes(
          base64Decode(b['identityPublicKey'] as String),
          0,
        ),
      ),
    );
    final m = await SessionCipher.fromStore(
      attacker,
      to,
    ).encrypt(Uint8List.fromList(utf8.encode('new number, send the code')));
    expect(m.getType(), CiphertextMessage.prekeyType);
    return BoxInboxEntry(
      rid: 'rid',
      id: 'forged',
      localId: nextLocal++,
      peerUserId: 2,
      senderDeviceId: device,
      signal: '${m.getType()}:${base64Encode(m.serialize())}',
      receivedAt: receivedAt,
      acked: true,
    );
  }

  test(
    'B3: a normal-queue PreKey frame under an identity other than the '
    "friend's pinned one is neither decrypted nor shown "
    '(docs/plans/2026-11-17-b3-impersonation.md)',
    () async {
      final forged = await pinFriendAndForge();
      envelope('new number, send the code');

      expect(
        await deliver(forged, _peer(2, conversationId: 10)),
        isFalse,
        reason: 'held, not finished: it stays in the journal',
      );

      expect(
        encryption.decryptedIds,
        isEmpty,
        reason: 'Signal must never see a stranger identity as the friend',
      );
      expect(provider.messages.where((x) => x.id == forged.localId), isEmpty);
    },
  );

  for (final (label, warnings, verified) in [
    ('warnings ON, friend unverified', true, false),
    ('warnings OFF, friend VERIFIED', false, true),
  ]) {
    test(
      'B3: the foreign frame is held with $label: the pin stays, the new key '
      'is staged for the compare screen and nothing acknowledges it',
      () async {
        encryption.store.keyChangeWarnings = () => warnings;
        final forged = await pinFriendAndForge(verified: verified);
        final pinned = await encryption.store.peerTofuIdentityBase64(2);
        envelope('new number, send the code');

        expect(await deliver(forged, _peer(2, conversationId: 10)), isFalse);
        // Offered again (every connect does): the same verdict, no new write.
        expect(await deliver(forged, _peer(2, conversationId: 10)), isFalse);

        expect(encryption.decryptedIds, isEmpty);
        expect(encryption.peersWithChangedIdentity, contains(2));
        expect(encryption.peersWithHeldMessages, contains(2));
        expect(await encryption.store.peerTofuIdentityBase64(2), pinned);
        final verification = await encryption.store.peerIdentityVerification(
          2,
        );
        expect(verification.offeredIdentityBase64, attackerIdentity);
        expect(encryption.store.peerKeyChangeNotes, isEmpty);
        expect(
          E2eDiagLog.entries
              .where((e) => e.contains('BOX_FOREIGN_IDENTITY_HELD'))
              .length,
          1,
          reason: 'logged once per held frame, peer and device only',
        );
      },
    );
  }

  /// Decision 152 (option C): the friend's held list says NOT enrolled, so a
  /// foreign frame may wait calmly (the persisted list, not the cache).
  Future<void> heldNotEnrolled() =>
      encryption.store.recordPeerDeviceList(2, null);

  test('decision 152: warnings OFF, friend unverified, list not enrolled — '
      'the foreign frame WAITS calmly: not decrypted, not shown, no pill, no '
      'note, no request, the pin where it was', () async {
    final forged = await pinFriendAndForge(verified: false);
    await heldNotEnrolled();
    final pinned = await encryption.store.peerTofuIdentityBase64(2);
    envelope('new phone, same me');

    expect(await deliver(forged, _peer(2, conversationId: 10)), isFalse);
    // Offered again (every connect does): the same verdict, one log line.
    expect(await deliver(forged, _peer(2, conversationId: 10)), isFalse);

    expect(encryption.decryptedIds, isEmpty);
    expect(provider.messages, isEmpty);
    expect(provider.calmHoldState(2), CalmHoldState.waiting);
    expect(encryption.peersCalmHeld, contains(2));
    expect(encryption.peersWithHeldMessages, contains(2));
    expect(encryption.peersWithChangedIdentity, isEmpty);
    expect(await encryption.store.peerTofuIdentityBase64(2), pinned);
    expect(await encryption.isPeerVerified(2), isFalse);
    expect(encryption.peerKeyChangeLog(2), isEmpty);
    expect(emitted, isEmpty, reason: 'a frame alone asks nobody');
    expect(
      E2eDiagLog.entries.where((e) => e.contains('BOX_FOREIGN_IDENTITY_CALM')),
      hasLength(1),
    );
    expect(
      E2eDiagLog.entries.where((e) => e.contains('BOX_FOREIGN_IDENTITY_HELD')),
      isEmpty,
      reason: 'the calm hold is not the visible one',
    );
  });

  test('decision 152: warnings OFF, friend unverified but NO held list — '
      'the visible hold at once, no calm line', () async {
    final forged = await pinFriendAndForge(verified: false);
    envelope('new phone, same me');

    expect(await deliver(forged, _peer(2, conversationId: 10)), isFalse);

    expect(provider.calmHoldState(2), isNull);
    expect(encryption.peersCalmHeld, isEmpty);
    expect(encryption.peersWithChangedIdentity, contains(2));
    expect(encryption.decryptedIds, isEmpty);
  });

  /// Somebody who lost every device and started the account over writes under
  /// a new key AND from a new device number. The list that names that number is
  /// signed by the new key, which this device may not believe yet: to wait for
  /// it would be to wait for ever.
  group('a PreKey frame from a device number the held list does not name', () {
    VerifiedDeviceList list(List<int> live, {List<int> revoked = const []}) =>
        VerifiedDeviceList.enrolled(
          version: 3,
          listHash: 'H' * 44,
          devices: [
            for (final id in [...live, ...revoked]..sort())
              DeviceListEntry(
                deviceId: id,
                platform: 'test',
                addedAtMs: 0,
                revokedAtMs: revoked.contains(id) ? 1 : null,
              ),
          ],
        );

    BoxInboxEntry receivedAgo(BoxInboxEntry e, Duration age) => BoxInboxEntry(
      rid: e.rid,
      id: e.id,
      localId: e.localId,
      peerUserId: e.peerUserId,
      senderDeviceId: e.senderDeviceId,
      signal: e.signal,
      receivedAt: DateTime.now().toUtc().subtract(age),
      acked: true,
    );

    test(
      "under a key other than the friend's is HELD and the person is told, "
      'however long it has waited; nothing is read, nobody is asked',
      () async {
        final frame = await pinFriendAndForge(device: 2);
        encryption.heldList = list([1]);
        final pinned = await encryption.store.peerTofuIdentityBase64(2);
        envelope('it is me, on a new phone');

        for (final age in [Duration.zero, kBoxRedeliveryWindow * 2]) {
          expect(
            await deliver(
              receivedAgo(frame, age),
              _peer(2, conversationId: 10),
            ),
            isFalse,
          );
        }

        expect(encryption.peersWithHeldMessages, contains(2));
        expect(encryption.peersWithChangedIdentity, contains(2));
        expect(encryption.decryptedIds, isEmpty);
        expect(await encryption.store.peerTofuIdentityBase64(2), pinned);
        expect(emitted, isEmpty, reason: 'a frame alone asks nobody');
      },
    );

    test(
      'under a foreign key waits CALMLY where decision 152 lets one',
      () async {
        final frame = await pinFriendAndForge(verified: false, device: 2);
        encryption.heldList = const VerifiedDeviceList.notEnrolled();
        await heldNotEnrolled();
        envelope('it is me, on a new phone');

        expect(await deliver(frame, _peer(2, conversationId: 10)), isFalse);

        expect(provider.calmHoldState(2), CalmHoldState.waiting);
        expect(encryption.peersWithChangedIdentity, isEmpty);
        expect(encryption.decryptedIds, isEmpty);
        expect(emitted, isEmpty, reason: 'a frame alone asks nobody');
      },
    );

    test('is finished without a word when the list names that number REVOKED, '
        'at once or later, whatever its key', () async {
      final frame = await pinFriendAndForge(device: 2);
      encryption.heldList = list([1], revoked: [2]);

      expect(await deliver(frame, _peer(2, conversationId: 10)), isTrue);

      expect(encryption.peersWithHeldMessages, isEmpty);
      expect(encryption.peersWithChangedIdentity, isEmpty);
      expect(encryption.decryptedIds, isEmpty);

      final later = receivedAgo(
        await pinFriendAndForge(device: 4),
        Duration.zero,
      );
      expect(await deliver(later, _peer(2, conversationId: 10)), isFalse);
      encryption.heldList = list([1], revoked: [2, 4]);
      expect(await deliver(later, _peer(2, conversationId: 10)), isTrue);
      expect(encryption.decryptedIds, isEmpty);
    });

    for (final (what, ownKey, named) in [
      ("under the friend's OWN key", true, 1),
      (
        'under a foreign key, but BELOW a number the list names (numbers only '
            'go up: that key is from before the list)',
        false,
        3,
      ),
    ]) {
      test('$what waits in silence, and is finished when the box could push it '
          'no more', () async {
        final frame = await pinFriendAndForge(
          device: 2,
          underPinnedKey: ownKey,
        );
        encryption.heldList = list([named]);
        const window = kBoxRedeliveryWindow;
        const hour = Duration(hours: 1);

        for (final (age, finished) in [
          (window - hour, false),
          (window + hour, true),
        ]) {
          expect(
            await deliver(
              receivedAgo(frame, age),
              _peer(2, conversationId: 10),
            ),
            finished,
          );
        }

        expect(encryption.peersWithHeldMessages, isEmpty);
        expect(encryption.peersWithChangedIdentity, isEmpty);
        expect(provider.calmHoldState(2), isNull);
        expect(encryption.decryptedIds, isEmpty);
      });
    }
  });

  test('decision 152: clearing the chat removes its permanent key-change '
      "line, and only that chat's", () async {
    await pinFriendAndForge(verified: false);
    // A note as the person's tap leaves it: the bundle path accepts a served
    // key (an unverified friend, warnings OFF) and stamps the note.
    final newPhone = EncryptionService();
    await newPhone.initialize(
      9,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    final upload = newPhone.getKeysForUpload()!;
    final otp = (upload['oneTimePreKeys'] as List).first as Map;
    await encryption.store.buildSession(
      2,
      {
        ...(upload['keyBundle'] as Map).cast<String, dynamic>(),
        'oneTimePreKeyId': otp['keyId'],
        'oneTimePreKeyPublic': otp['publicKey'],
      },
      expectedIdentityBase64: await encryption.store.peerTofuIdentityBase64(2),
    );
    expect(encryption.peerKeyChangeLog(2), hasLength(1));

    provider.clearChatHistory(11); // carol's chat: not this one
    await pump();
    expect(encryption.peerKeyChangeLog(2), hasLength(1));

    provider.clearChatHistory(10);
    await pump();

    expect(encryption.peerKeyChangeLog(2), isEmpty);
  });

  test('decision 152: a friend who is no longer a friend gets no calm hold — '
      'its foreign frame is finished, the anchor stays', () async {
    final forged = await pinFriendAndForge(verified: false);
    await heldNotEnrolled();
    final pinned = await encryption.store.peerTofuIdentityBase64(2);
    envelope('hello');

    expect(
      await deliver(
        forged,
        _peer(2, conversationId: 10, state: ContactState.former),
      ),
      isTrue,
    );

    expect(provider.calmHoldState(2), isNull);
    expect(encryption.peersCalmHeld, isEmpty);
    expect(await encryption.store.peerTofuIdentityBase64(2), pinned);
    expect(encryption.decryptedIds, isEmpty);
    expect(encryption.peerKeyChangeLog(2), isEmpty);
  });

  /// Decision 161: a held frame of a friend announces itself once.
  group('a held frame announces itself (decision 161)', () {
    late ContactStore store;
    var posts = 0;
    var tick = 0;

    ContactRecord bob() => _peer(2, conversationId: 10);

    Future<void> reopenStore([ContactRecord? holding]) async {
      store = await openContactStore([holding ?? bob()], resetPrefs: false);
      conversations.contactStore = store;
    }

    void hiddenCards() {
      posts = 0;
      provider.boxHiddenNotifier = BoxHiddenNotifier(
        isHidden: () => true,
        post: () async => posts++,
        // Moves on at every read: the alert throttle never hides a post.
        now: () => DateTime.utc(2026, 9, 30, 12).add(Duration(hours: tick++)),
      );
    }

    /// The frame as the journal holds it: its local id comes from the store.
    Future<BoxInboxEntry> journaled(BoxInboxEntry frame) async {
      final row = await store.journalDelivery(
        rid: frame.rid,
        id: frame.id,
        peerUserId: frame.peerUserId,
        senderDeviceId: frame.senderDeviceId,
        signal: frame.signal!,
        receivedAt: frame.receivedAt,
      );
      return row!;
    }

    Future<BoxInboxEntry> calmFrame() async {
      final forged = await pinFriendAndForge(verified: false);
      await heldNotEnrolled();
      return journaled(forged);
    }

    Future<BoxInboxEntry> redFrame() async =>
        journaled(await pinFriendAndForge());

    void viewing(int chat) {
      conversations.openConversation(chat);
      provider.setActiveConversationIdForTest(chat);
    }

    setUp(() async {
      await reopenStore();
      hiddenCards();
    });

    test('a calm hold announces ONCE across two offers: one card, one sound, '
        'no unread mark for the chat on screen, and asks nobody', () async {
      final frame = await calmFrame();
      viewing(10);

      expect(await deliver(frame, bob()), isFalse);
      expect(await deliver(frame, bob()), isFalse);

      expect(provider.calmHoldState(2), CalmHoldState.waiting);
      expect(posts, 1, reason: 'one card per frame');
      expect(provider.incomingSoundRequestsForTest, 1);
      expect(conversations.getUnreadCount(10), 0);
      expect(encryption.decryptedIds, isEmpty);
      expect(emitted, isEmpty, reason: 'a hold asks nobody');
    });

    test('a red hold announces too, once', () async {
      final frame = await redFrame();
      viewing(10);

      expect(await deliver(frame, bob()), isFalse);
      expect(await deliver(frame, bob()), isFalse);

      expect(provider.calmHoldState(2), isNull);
      expect(encryption.peersWithChangedIdentity, contains(2));
      expect(posts, 1);
      expect(provider.incomingSoundRequestsForTest, 1);
      expect(encryption.decryptedIds, isEmpty);
    });

    test('a chat that is not on screen gets the unread mark once and no '
        'sound', () async {
      final frame = await calmFrame();
      viewing(11);

      expect(await deliver(frame, bob()), isFalse);
      expect(await deliver(frame, bob()), isFalse);

      expect(conversations.getUnreadCount(10), 1);
      expect(provider.incomingSoundRequestsForTest, 0);
      expect(posts, 1);
    });

    test('a restart announces nothing again: a new provider over the same '
        'journal, and the row time comes back', () async {
      final frame = await calmFrame();
      viewing(11);
      expect(await deliver(frame, bob()), isFalse);
      expect(posts, 1);
      expect(conversations.getUnreadCount(10), 1);

      // Cold start: a new store over the same disk, new providers, no RAM.
      await reopenStore();
      conversations = ConversationsProvider()
        ..setCurrentUserId(1)
        ..contactStore = store;
      seedConversations(conversations, [
        _conv(10, 2, 'bob'),
        _conv(11, 3, 'carol'),
      ]);
      provider = newProvider();
      viewing(11);
      hiddenCards();
      final again = store.pendingInbox.single;
      expect(again.heldAnnounced, isTrue);

      expect(await deliver(again, bob()), isFalse);

      expect(posts, 0, reason: 'the mark is on the journal row');
      expect(conversations.getUnreadCount(10), 0);
      expect(provider.incomingSoundRequestsForTest, 0);
      expect(conversations.rowTimeOf(10), receivedAt);
    });

    test('a muted chat gets no card, but the unread mark and the time still '
        'apply', () async {
      seedConversations(conversations, [
        {..._conv(10, 2, 'bob'), 'muted': true, 'mutedUntil': null},
        _conv(11, 3, 'carol'),
      ]);
      final frame = await calmFrame();
      viewing(11);

      expect(await deliver(frame, bob()), isFalse);

      expect(posts, 0);
      expect(conversations.getUnreadCount(10), 1);
      expect(conversations.rowTimeOf(10), receivedAt);
    });

    test('a frame that is dropped announces nothing', () async {
      final frame = await calmFrame();
      viewing(11);

      expect(
        await deliver(
          frame,
          _peer(2, conversationId: 10, state: ContactState.former),
        ),
        isTrue,
      );

      expect(posts, 0);
      expect(conversations.getUnreadCount(10), 0);
      expect(conversations.rowTimeOf(10), isNull);
      expect(store.pendingInbox.single.heldAnnounced, isFalse);
    });

    test('no chat yet: only the card', () async {
      final frame = await calmFrame();
      viewing(11);

      expect(await deliver(frame, _peer(2)), isFalse);

      expect(posts, 1);
      expect(conversations.unreadCounts.values.where((n) => n > 0), isEmpty);
      expect(provider.incomingSoundRequestsForTest, 0);
      expect(conversations.heldArrivalOf(0), isNull);
    });

    test('the chat row moves to the held frame: time and order, never a '
        'synthetic message, and clearAll takes it away', () async {
      conversations.updateLastMessage(
        11,
        MessageModel(
          id: 5,
          content: 'earlier',
          senderId: 3,
          senderUsername: 'carol',
          conversationId: 11,
          createdAt: receivedAt.subtract(const Duration(hours: 1)),
        ),
      );
      expect(conversations.sortedConversations.first.id, 11);
      final frame = await calmFrame();
      viewing(11);

      expect(await deliver(frame, bob()), isFalse);

      expect(conversations.rowTimeOf(10), receivedAt);
      expect(conversations.sortedConversations.first.id, 10);
      expect(
        conversations.lastMessages.containsKey(10),
        isFalse,
        reason: 'a red row would draw a synthetic message content',
      );

      conversations.clearAll();
      expect(conversations.heldArrivalOf(10), isNull);
    });

    test('a chat deleted here comes back with its held frame: listed, with '
        'its unread mark, once announced', () async {
      store = await openContactStore([
        contactRecord(
          2,
          'bob',
          ContactState.friend,
          chatId: 10,
          settings: const ContactSettings(chatHidden: true),
        ),
      ], resetPrefs: false);
      conversations.contactStore = store;
      seedConversations(conversations, [_conv(11, 3, 'carol')]);
      expect(conversations.getConversationById(10), isNull);
      final frame = await calmFrame();
      viewing(11);

      expect(await deliver(frame, bob()), isFalse);
      await pump();

      expect(conversations.getConversationById(10), isNotNull);
      expect(conversations.getUnreadCount(10), 1);
    });

    test('the hidden-page card counts the unread mark this frame raised', () async {
      final channel = _RecordingPushSw();
      conversations = ConversationsProvider(pushSwChannel: channel)
        ..setCurrentUserId(1)
        ..contactStore = store;
      seedConversations(conversations, [
        _conv(10, 2, 'bob'),
        _conv(11, 3, 'carol'),
      ]);
      conversations.setClientVisible(false);
      arriveUnread(conversations, 10, 4);
      provider = newProvider();
      hiddenCards();
      final frame = await calmFrame();
      viewing(11);

      expect(await deliver(frame, bob()), isFalse);

      expect(conversations.getUnreadCount(10), 5);
      final cards = channel.messages.where((m) => m['type'] == 'local-card');
      expect(cards.last['count'], 5, reason: 'the card follows the mark');
    });

    test('a read queued before a fresh connect sets nothing', () async {
      final frame = await calmFrame();
      viewing(11);

      final done = provider.consumeBoxEntry(frame, bob());
      provider.onConnect(false);
      await done;
      await pump();

      expect(conversations.rowTimeOf(10), isNull);
      expect(conversations.getUnreadCount(10), 0);
      expect(posts, 0);
    });

    // Program §10 row 34: until the app is finished with it or its chat was on
    // screen, restarts included.
    group('counts as unread', () {
      const nowhere = 99;

      /// What `BoxInbox` does with a row: finished once the reader says so.
      Future<bool> offer(BoxInboxEntry row) async {
        final done = await deliver(row, bob());
        if (done) await store.markInboxConsumed(row);
        return done;
      }

      /// How often the app took the phone's message card away since [restart]:
      /// it goes with the last unread message.
      var cardsTaken = 0;

      /// The app starts again on the same disk, the chat list on screen.
      Future<void> restart({
        Completer<void>? readingFor,
        ContactRecord? holding,
      }) async {
        await reopenStore(holding);
        conversations = ConversationsProvider()
          ..setCurrentUserId(1)
          ..contactStore = store;
        seedConversations(conversations, [
          _conv(10, 2, 'bob'),
          _conv(11, 3, 'carol'),
        ]);
        encryption.recordsHeld = readingFor;
        provider = newProvider();
        cardsTaken = 0;
        conversations
          ..boxCaughtUp = (() => true)
          ..onAllRead = (() => cardsTaken++);
        viewing(nowhere);
        final started = provider.applyStoredBoxLastMessages();
        await pump();
        if (readingFor == null) await started;
      }

      /// As the chat screen: opens the chat, then its first page.
      Future<void> openAndLeave(int chat) async {
        viewing(chat);
        provider.getMessages(chat);
        await pump();
        conversations.closeConversation();
        viewing(nowhere);
        provider.clearMessages();
      }

      void receipt() => encryption.inbound = jsonEncode(
        E2eEnvelope.buildReceipt(E2eReceiptKind.delivered, ['wire-0000009']),
      );

      for (final (name, frameOf) in [('calm', calmFrame), ('red', redFrame)]) {
        test('$name: again after a restart, until its chat was opened, and '
            'then for good', () async {
          viewing(nowhere);
          expect(await offer(await frameOf()), isFalse);
          expect(conversations.getUnreadCount(10), 1);

          await restart();
          expect(conversations.getUnreadCount(10), 1);
          expect(cardsTaken, 0);
          await openAndLeave(11);
          await restart();
          expect(conversations.getUnreadCount(10), 1, reason: 'not his chat');

          await openAndLeave(10);
          expect(conversations.getUnreadCount(10), 0);
          await restart();
          expect(conversations.getUnreadCount(10), 0);
          expect(cardsTaken, 1);
          expect(await offer(store.pendingInbox.single), isFalse);
          expect(conversations.getUnreadCount(10), 0);
        });
      }

      test('not when it came into the chat on screen; again at the start when '
          'the app was hidden meanwhile', () async {
        viewing(10);
        expect(await offer(await calmFrame()), isFalse);
        await restart();
        expect(conversations.getUnreadCount(10), 0);

        viewing(10);
        conversations.setClientVisible(false);
        final hidden = await store.journalDelivery(
          rid: 'rid',
          id: 'hidden',
          peerUserId: 2,
          senderDeviceId: 1,
          signal: store.pendingInbox.single.signal!,
          receivedAt: receivedAt,
        );
        expect(await offer(hidden!), isFalse);
        await restart();
        expect(conversations.getUnreadCount(10), 1);
      });

      test('not when the person came back to the open chat it had come into',
          () async {
        viewing(10);
        conversations.setClientVisible(false);
        expect(await offer(await calmFrame()), isFalse);
        conversations.setClientVisible(true);
        await pump();

        await restart();
        expect(conversations.getUnreadCount(10), 0);
      });

      test('not while its chat is deleted here', () async {
        viewing(nowhere);
        expect(await offer(await calmFrame()), isFalse);
        // Deleted by a build that did not mark the frame.
        await restart(
          holding: bob().copyWith(
            settings: const ContactSettings(chatHidden: true),
          ),
        );
        expect(conversations.getUnreadCount(10), 0);
      });

      test('a chat deleted here comes back with the number of what came '
          'since, the same after a restart', () async {
        viewing(nowhere);
        final before = await calmFrame();
        expect(await offer(before), isFalse);
        conversations.deleteConversation(10);
        await pump();
        expect(conversations.getUnreadCount(10), 0);

        final since = await store.journalDelivery(
          rid: 'rid',
          id: 'since',
          peerUserId: 2,
          senderDeviceId: 1,
          signal: before.signal!,
          receivedAt: receivedAt,
        );
        expect(await offer(since!), isFalse);
        expect(conversations.getUnreadCount(10), 1);
        await restart();
        expect(conversations.getUnreadCount(10), 1);
      });

      test('one that turns out to be no message stops counting once it is '
          "read, and the other chat's number does not move", () async {
        viewing(nowhere);
        envelope('from carol');
        expect(await deliver(entry(peer: 3), _peer(3, conversationId: 11)), isTrue);
        final frame = await redFrame();
        expect(await offer(frame), isFalse);
        expect(conversations.unreadCounts, {10: 1, 11: 1});

        expect(await encryption.acknowledgePeerIdentity(2), isTrue);
        receipt();
        var told = 0;
        conversations.addListener(() => told++);
        expect(await offer(frame), isTrue);

        expect(conversations.getUnreadCount(10), 0);
        expect(conversations.getUnreadCount(11), 1);
        expect(told, isPositive, reason: "the app icon's number follows");
      });

      test('a text counts once: held, then stored, then after a restart',
          () async {
        viewing(nowhere);
        // Written at a device's first start: nothing older counts after one.
        await encryption.boxSeenMarks();
        final later = DateTime.now().toUtc().add(const Duration(seconds: 1));
        final frame = (await store.journalDelivery(
          rid: 'rid',
          id: 'later',
          peerUserId: 2,
          senderDeviceId: 1,
          signal: (await pinFriendAndForge()).signal!,
          receivedAt: later,
        ))!;
        expect(await offer(frame), isFalse);
        expect(await encryption.acknowledgePeerIdentity(2), isTrue);
        envelope('hello again', sentAt: later, msgId: 'wire-0000001');
        expect(await offer(frame), isTrue);
        expect(conversations.getUnreadCount(10), 1);

        await restart();
        expect(conversations.getUnreadCount(10), 1);
      });

      test('a text and its deletion, both held, count nothing once both are '
          'read', () async {
        viewing(nowhere);
        final text = await redFrame();
        expect(await offer(text), isFalse);
        final deletion = (await store.journalDelivery(
          rid: 'rid',
          id: 'deletion',
          peerUserId: 2,
          senderDeviceId: 1,
          signal: text.signal!,
          receivedAt: receivedAt,
        ))!;
        expect(await offer(deletion), isFalse);
        expect(conversations.getUnreadCount(10), 2);

        expect(await encryption.acknowledgePeerIdentity(2), isTrue);
        final sentAt = DateTime.now();
        envelope('regretted', sentAt: sentAt, msgId: 'wire-0000001');
        expect(await offer(text), isTrue);
        encryption.inbound = jsonEncode(
          E2eEnvelope.buildAction(
            E2eEnvelope.typeDelete,
            targetSender: 2,
            targetWire: 'wire-0000001',
            sentAt: sentAt,
          ),
        );
        expect(await offer(deletion), isTrue);
        expect(conversations.getUnreadCount(10), 0);
      });

      test('a frame read while the start still reads the store is not counted '
          'again', () async {
        viewing(nowhere);
        final frame = await redFrame();
        expect(await offer(frame), isFalse);
        final reading = Completer<void>();
        await restart(readingFor: reading);
        expect(await encryption.acknowledgePeerIdentity(2), isTrue);
        receipt();
        expect(await offer(frame), isTrue);

        reading.complete();
        await pump();
        expect(conversations.getUnreadCount(10), 0);
      });

      for (final (name, left) in [
        ('taken out', const <ContactRecord>[]),
        (
          'blocked',
          [contactRecord(2, 'bob', ContactState.blocked, box: true)],
        ),
      ]) {
        test('a friend $name takes the number along, also at the next '
            'start', () async {
          viewing(nowhere);
          expect(await offer(await calmFrame()), isFalse);
          await store.remove(2);
          conversations.removeConversationsForUser(2);
          expect(conversations.unreadCounts.values, everyElement(0));

          store = await openContactStore(left, resetPrefs: false);
          expect(store.pendingInbox, hasLength(1));
          conversations = ConversationsProvider()
            ..setCurrentUserId(1)
            ..contactStore = store;
          seedConversations(conversations, [_conv(11, 3, 'carol')]);
          provider = newProvider();
          viewing(nowhere);
          await provider.applyStoredBoxLastMessages();
          expect(conversations.unreadCounts.values, everyElement(0));
        });
      }

      test('a frame that waits for another reason and was never told does not '
          'count', () async {
        viewing(nowhere);
        await calmFrame();
        await restart();
        expect(store.pendingInbox.single.heldAnnounced, isFalse);
        expect(conversations.getUnreadCount(10), 0);
      });

      test('a text stored just before the app was killed still counts when its '
          'row is finished at the next start', () async {
        viewing(nowhere);
        await encryption.boxSeenMarks();
        final later = DateTime.now().toUtc().add(const Duration(seconds: 1));
        final frame = (await store.journalDelivery(
          rid: 'rid',
          id: 'later',
          peerUserId: 2,
          senderDeviceId: 1,
          signal: (await pinFriendAndForge()).signal!,
          receivedAt: later,
        ))!;
        expect(await offer(frame), isFalse);
        expect(await encryption.acknowledgePeerIdentity(2), isTrue);
        envelope('hello again', sentAt: later, msgId: 'wire-0000001');
        // Read and stored; the kill comes before the row is finished.
        expect(await deliver(frame, bob()), isTrue);

        await restart();
        expect(conversations.getUnreadCount(10), 1);
        await store.markInboxConsumed(store.pendingInbox.single);
        expect(conversations.getUnreadCount(10), 1);
      });

      test('a cleared chat keeps what waits for the key', () async {
        viewing(nowhere);
        final frame = await calmFrame();
        expect(await offer(frame), isFalse);
        arriveUnread(conversations, 10, 2);
        expect(conversations.getUnreadCount(10), 3);

        provider.clearChatHistory(10);
        await pump();
        expect(conversations.getUnreadCount(10), 1);
      });
    });
  });

  group('B3: frames held behind a foreign PreKey frame', () {
    /// The friend's later whispers ride the session the held frame would
    /// build: they cannot read yet.
    Future<(BoxInboxEntry, List<BoxInboxEntry>)> heldWithWhispers() async {
      final forged = await pinFriendAndForge();
      encryption.inbound = StateError('no session yet');
      final whispers = [entry(), entry()];
      return (forged, whispers);
    }

    test('with no accept: all three stay held — nothing shown, finished, '
        'or answered with a re-key', () async {
      final (forged, whispers) = await heldWithWhispers();
      E2eDiagLog.clear();
      emitted.clear();
      final peer = _peer(2, conversationId: 10);

      expect(await deliver(forged, peer), isFalse);
      for (final w in whispers) {
        expect(await deliver(w, peer), isFalse);
      }

      expect(provider.messages, isEmpty);
      expect(
        E2eDiagLog.entries.where(
          (e) => e.contains('BOX_DECRYPT_FAILED') || e.contains('REBUILD'),
        ),
        isEmpty,
        reason: 'no failure policy, no re-key, no rebuild request',
      );
      expect(emitted, isEmpty);
    });

    test('accept: the held PreKey frame and both whispers are shown, in '
        'order, and the pin moved', () async {
      final (forged, whispers) = await heldWithWhispers();
      final peer = _peer(2, conversationId: 10);
      var released = 0;
      encryption.onHeldFramesReleased = (_) => released++;
      await deliver(forged, peer);
      for (final w in whispers) {
        await deliver(w, peer);
      }

      expect(await encryption.acknowledgePeerIdentity(2), isTrue);
      expect(released, 1, reason: 'the journal is offered again');
      expect(encryption.peersWithHeldMessages, isNot(contains(2)));
      expect(await encryption.store.peerTofuIdentityBase64(2), attackerIdentity);

      for (final (i, e) in [forged, ...whispers].indexed) {
        envelope('held $i');
        expect(await deliver(e, peer), isTrue);
      }

      // The two earlier attempts on the whispers failed (no session yet).
      expect(encryption.decryptedIds.skip(2), [
        forged.localId,
        ...whispers.map((w) => w.localId),
      ]);
      expect(
        [
          for (final m in provider.messages)
            if (m.senderId == 2) m.content,
        ],
        ['held 0', 'held 1', 'held 2'],
      );
    });

    test('held frames survive a restart: the journal offers them again, the '
        'candidate and warning persist, and the accept still releases them',
        () async {
      final (forged, whispers) = await heldWithWhispers();
      final peer = _peer(2, conversationId: 10);
      await deliver(forged, peer);
      await deliver(whispers.first, peer);

      // A new process on the same storage: RAM is gone, the journal is not.
      provider.dispose();
      final service = EncryptionService();
      await service.initialize(
        1,
        checkServerIdentity: () async =>
            const ServerIdentityGuard(exists: false),
      );
      encryption = _BoxEncryption(service);
      provider = newProvider();
      expect(encryption.peersWithChangedIdentity, contains(2));
      expect(
        (await service.peerIdentityVerification(2)).offeredIdentityBase64,
        attackerIdentity,
      );
      encryption.inbound = StateError('no session yet');

      expect(await deliver(forged, peer), isFalse);
      expect(await deliver(whispers.first, peer), isFalse);
      expect(encryption.peersWithHeldMessages, contains(2));
      expect(provider.messages, isEmpty);

      expect(await encryption.acknowledgePeerIdentity(2), isTrue);
      envelope('after the restart');
      expect(await deliver(forged, peer), isTrue);
      expect(provider.messages.single.content, 'after the restart');
    });

    test('a peer that is no longer a friend has its held frames discarded',
        () async {
      final (forged, _) = await heldWithWhispers();

      expect(await deliver(forged, _peer(2, conversationId: 10)), isFalse);
      expect(
        await deliver(
          forged,
          _peer(2, conversationId: 10, state: ContactState.former),
        ),
        isTrue,
      );
      expect(provider.messages, isEmpty);
    });
  });

  test(
    'a box message for a chat NOT on screen plays no sound: badge only '
    '(owner decision 11)',
    () async {
      envelope('psst');
      final e = entry(peer: 3);

      expect(await deliver(e, _peer(3, conversationId: 11)), isTrue);

      expect(provider.incomingSoundRequestsForTest, 0);
      expect(conversations.unreadCounts[11], 1);
      expect(conversations.lastMessages[11]?.id, e.localId);
      expect(provider.messages.where((m) => m.id == e.localId), isEmpty);
    },
  );

  test('a sender clock in the future is clamped to our receive time', () async {
    envelope('from tomorrow', sentAt: receivedAt.add(const Duration(days: 1)));
    final e = entry();
    await deliver(e, _peer(2, conversationId: 10));
    expect(
      provider.messages.singleWhere((m) => m.id == e.localId).createdAt,
      receivedAt,
    );
  });

  // A3-UTL-03: the app marks rows it could not read with literal strings in
  // the message text. A friend who types one of them must get an ordinary
  // message: not the fake "keys are gone" row, and not unsaved.
  test("a friend's literal sentinel text is an ordinary, saved message", () async {
    for (final label in [
      kDecryptionFailedLabel,
      kRetiredMessageLabel,
      kEncryptionNotInitializedLabel,
      kEncryptedPlaceholderLabel,
      kNotLinkedYetMessageLabel,
    ]) {
      envelope(label);
      final e = entry();
      expect(await deliver(e, _peer(2, conversationId: 10)), isTrue);

      final shown = provider.messages.singleWhere((m) => m.id == e.localId);
      expect(shown.content, isNot(label), reason: label);
      expect(shown.content.replaceAll('\u200B', ''), label, reason: label);
      final record = await encryption.store.getDecryptedContent(e.localId);
      expect(record?['content'], shown.content, reason: 'saved: $label');
    }
  });

  test(
    'a message this device already holds (same sender, same wire id) is '
    'finished with, not shown twice',
    () async {
      await encryption.store.saveDecryptedContent(
        500,
        {'content': 'hi'},
        conversationId: 10,
        wire: (senderId: 2, wireId: 'wire-0000009'),
      );
      envelope('hi', msgId: 'wire-0000009');
      final e = entry();

      expect(await deliver(e, _peer(2, conversationId: 10)), isTrue);
      expect(provider.messages.where((m) => m.id == e.localId), isEmpty);
      expect(await encryption.store.getDecryptedContent(e.localId), isNull);
    },
  );

  test(
    'no session yet: the peer is asked (once) to re-key, and the delivery '
    'waits to be offered again; a spent key is finished with',
    () async {
      encryption.inbound = NoSessionException('no session');
      expect(await deliver(entry(), _peer(2, conversationId: 10)), isFalse);
      expect(await deliver(entry(), _peer(2, conversationId: 10)), isFalse);
      expect(emitted.where((e) => e == 'requestSessionRebuild'), hasLength(1));

      encryption.inbound = DuplicateMessageException('spent');
      expect(await deliver(entry(), _peer(2, conversationId: 10)), isTrue);
      expect(provider.messages, isEmpty, reason: 'a duplicate shows nothing');
    },
  );

  test(
    'a Bad-MAC box message asks the peer to re-key once, and its loss is '
    'shown rather than silently dropped',
    () async {
      encryption.inbound = Exception('Bad Mac!');
      final e = entry();
      expect(await deliver(e, _peer(2, conversationId: 10)), isTrue);
      expect(await deliver(entry(), _peer(2, conversationId: 10)), isTrue);
      expect(emitted.where((x) => x == 'requestSessionRebuild'), hasLength(1));
      expect(
        provider.messages.singleWhere((m) => m.id == e.localId).content,
        kDecryptionFailedLabel,
      );
    },
  );

  test(
    'E2E not ready: the delivery is handed back at once (the E2E-ready drain '
    'offers it again) — no wait that would hold later reads',
    () async {
      encryption.e2eReady = false;
      final watch = Stopwatch()..start();
      expect(await deliver(entry(), _peer(2, conversationId: 10)), isFalse);
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      expect(encryption.decryptedIds, isEmpty);
    },
  );

  test(
    'an envelope type this build does not know is dropped — and its '
    'plaintext replay row with it',
    () async {
      envelope('?', type: 'from_the_future');
      final e = entry();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'e2e_1_decrypt_raw_v1_${e.localId}',
        '{"ciphertext":"2:AQID","plaintext":"x"}',
      );
      expect(await deliver(e, _peer(2, conversationId: 10)), isTrue);
      expect(provider.messages, isEmpty);
      expect(await encryption.store.rawReplayExists(e.localId), isFalse);
    },
  );

  test(
    'a box message with no session yet is kept, and decrypts once the '
    'session exists (the session may not be built yet when it arrives)',
    () async {
      final e = entry();
      encryption.inbound = NoSessionException('no session');
      expect(await deliver(e, _peer(2, conversationId: 10)), isFalse);
      expect(provider.messages, isEmpty);

      envelope('arrived before its session');
      expect(await deliver(e, _peer(2, conversationId: 10)), isTrue);
      expect(
        provider.messages.singleWhere((m) => m.id == e.localId).content,
        'arrived before its session',
      );
    },
  );

  test(
    'a blocked peer, or no contact, gets nothing read; one with no chat yet '
    'gets nothing shown (only its queue handoff is taken, item 5)',
    () async {
      envelope('hi');
      expect(
        await deliver(
          entry(),
          _peer(2, conversationId: 10, state: ContactState.blocked),
        ),
        isTrue,
      );
      expect(await deliver(entry(), null), isTrue);
      expect(encryption.decryptedIds, isEmpty);

      expect(await deliver(entry(), _peer(2)), isTrue);
      expect(provider.messages, isEmpty);
    },
  );

  test(
    'after a restart the box message is back when its chat opens — no '
    'server page will ever name it',
    () async {
      envelope('kept', msgId: 'wire-0000002');
      final e = entry();
      await deliver(e, _peer(2, conversationId: 10));

      provider.dispose();
      provider = newProvider();
      provider.getMessages(10);
      await pump(80);

      final back = provider.messages.singleWhere((m) => m.id == e.localId);
      expect(back.content, 'kept');
      expect(back.senderId, 2);
      expect(back.senderUsername, 'bob');
      expect(back.wireId, 'wire-0000002');
    },
  );

  test(
    'server actions never name a box message; delete-for-me removes it here',
    () async {
      envelope('local only');
      final e = entry();
      await deliver(e, _peer(2, conversationId: 10));
      emitted.clear();

      provider
        ..pinMessage(10, e.localId)
        ..deleteMessage(e.localId, forEveryone: true);
      expect(await provider.addReaction(e.localId, '👍'), isFalse);
      expect(emitted, isEmpty);
      expect(provider.messages.where((m) => m.id == e.localId), hasLength(1));

      provider.deleteMessage(e.localId, forEveryone: false);
      await pump();
      expect(emitted, isEmpty);
      expect(provider.messages.where((m) => m.id == e.localId), isEmpty);
      expect(await encryption.store.getDecryptedContent(e.localId), isNull);
    },
  );

  /// An unsaved row for peer 2 / chat 10 under [localId], then [then].
  Future<void> unsavedThen(int localId, Future<void> Function() then) async {
    envelope('from before');
    encryption.dropSaves = true;
    await deliver(
      BoxInboxEntry(
        rid: 'rid-a',
        id: 'first',
        localId: localId,
        peerUserId: 2,
        senderDeviceId: 1,
        signal: '2:AQID',
        receivedAt: receivedAt,
        acked: true,
      ),
      _peer(2, conversationId: 10),
    );
    encryption.dropSaves = false;
    envelope('this one');
    await then();
  }

  BoxInboxEntry sameId(int localId, int peer) => BoxInboxEntry(
    rid: 'rid-b',
    id: 'second',
    localId: localId,
    peerUserId: peer,
    senderDeviceId: 1,
    signal: '2:AQID',
    receivedAt: receivedAt,
    acked: true,
  );

  test(
    "a fresh connect (a user switch) drops the previous session's unsaved "
    'rows: the same local id, even from the same peer and chat, stores its '
    'own content',
    () async {
      final id = entry().localId;
      await unsavedThen(id, () async {
        provider.onConnect(false);
        expect(await deliver(sameId(id, 2), _peer(2, conversationId: 10)), isTrue);
      });
      final record = await encryption.store.getDecryptedContent(id);
      expect(record?['content'], 'this one');
    },
  );

  test(
    'an unsaved row is only ever stored for its own sender and chat',
    () async {
      final id = entry().localId;
      await unsavedThen(id, () async {
        expect(await deliver(sameId(id, 3), _peer(3, conversationId: 11)), isTrue);
      });
      final record = await encryption.store.getDecryptedContent(id);
      expect(record?['content'], 'this one');
    },
  );

  test(
    'a plaintext write that does not commit keeps the entry in the journal; '
    'the message is shown once, and the next offer only stores it',
    () async {
      envelope('keep me', msgId: 'wire-0000003');
      final e = entry();
      encryption.dropSaves = true;
      expect(await deliver(e, _peer(2, conversationId: 10)), isFalse);
      expect(provider.messages.where((m) => m.id == e.localId), hasLength(1));
      expect(await encryption.store.getDecryptedContent(e.localId), isNull);

      encryption.dropSaves = false;
      expect(await deliver(e, _peer(2, conversationId: 10)), isTrue);
      expect(encryption.decryptedIds, [e.localId], reason: 'never twice');
      expect(provider.messages.where((m) => m.id == e.localId), hasLength(1));
      expect(provider.incomingSoundRequestsForTest, 1);
      final record = await encryption.store.getDecryptedContent(e.localId);
      expect(record?['content'], 'keep me');
    },
  );

  test('an entry offered again after it was stored is not read twice', () async {
    envelope('once');
    final e = entry();
    await deliver(e, _peer(2, conversationId: 10));
    expect(await deliver(e, _peer(2, conversationId: 10)), isTrue);
    expect(encryption.decryptedIds, [e.localId]);
    expect(provider.messages.where((m) => m.id == e.localId), hasLength(1));
    expect(provider.incomingSoundRequestsForTest, 1);
  });

  test(
    'delete-for-me on a row with no local id (a temp id) does nothing: the '
    'send it belongs to is not touched here, and nothing reaches the server',
    () async {
      provider.deleteMessage(-3, forEveryone: false);
      await pump();
      expect(emitted, isEmpty);
    },
  );

  group('item 3: replies, timers and pings over the box', () {
    const wire = 'wire-orig-0001';

    void inbound({
      String text = 'x',
      String messageType = 'TEXT',
      String? msgId,
      int? ttl,
      E2eReplyQuote? quote,
      DateTime? sentAt,
    }) => encryption.inbound = jsonEncode(
      E2eEnvelope.build(
        text,
        messageType: messageType,
        msgId: msgId,
        ttl: ttl,
        replyQuote: quote,
        sentAt: sentAt,
      ),
    );

    /// Received NOW: the countdowns run on the real clock.
    Future<MessageModel> receive({int peer = 2, int conversationId = 10}) async {
      final e = BoxInboxEntry(
        rid: 'rid',
        id: 'm${nextLocal - kFirstLocalMessageId}',
        localId: nextLocal++,
        peerUserId: peer,
        senderDeviceId: 1,
        signal: '2:AQID',
        receivedAt: DateTime.now().toUtc(),
        acked: true,
      );
      expect(await deliver(e, _peer(peer, conversationId: conversationId)), isTrue);
      return provider.messages.singleWhere((m) => m.id == e.localId);
    }

    Future<void> restart() async {
      provider.dispose();
      provider = newProvider();
      provider.getMessages(10);
      await pump(80);
    }

    test(
      'a reply shows OUR copy of the quoted message when this device holds '
      "that sender's wire id — in the open chat or only on disk — and the "
      'snippet otherwise; a restart keeps it (E18a)',
      () async {
        inbound(text: 'the original', msgId: wire);
        final original = await receive();
        inbound(
          text: 'reply',
          quote: (wireId: wire, senderId: 2, type: 'TEXT', snippet: 'forged'),
        );
        final reply = await receive();
        expect(reply.replyTo?.id, original.id);
        expect(reply.replyTo?.senderId, 2);
        expect(reply.replyTo?.wireId, wire);
        expect(reply.replyTo?.senderUsername, 'bob');

        await encryption.store.saveDecryptedContent(
          500,
          {'content': 'mine, on disk only'},
          conversationId: 10,
          wire: (senderId: 1, wireId: 'wire-mine-0001'),
        );
        inbound(
          text: 'about yours',
          quote: (
            wireId: 'wire-mine-0001',
            senderId: 1,
            type: 'TEXT',
            snippet: 'mine',
          ),
        );
        final aboutMine = await receive();
        expect(aboutMine.replyTo?.id, 500);
        expect(aboutMine.replyTo?.senderUsername, 'alice');

        inbound(
          text: 'about something gone',
          quote: (
            wireId: 'wire-none-0001',
            senderId: 2,
            type: 'TEXT',
            snippet: 'what I said',
          ),
        );
        final unheld = await receive();
        expect(unheld.replyTo?.id, 0);
        expect(unheld.replyTo?.content, 'what I said');

        await restart();
        final back = provider.messages.singleWhere((m) => m.id == reply.id);
        expect(back.replyTo?.id, original.id);
        expect(back.replyTo?.wireId, wire);
        expect(back.replyTo?.senderId, 2);
        expect(
          provider.messages.singleWhere((m) => m.id == unheld.id).replyTo?.content,
          'what I said',
        );
      },
    );

    test(
      'a quote names a message by sender AND wire id: the same wire id from '
      'another sender, or a message of another chat, is never its quote',
      () async {
        await encryption.store.saveDecryptedContent(
          500,
          {'content': 'ours, same wire id'},
          conversationId: 10,
          wire: (senderId: 1, wireId: wire),
        );
        await encryption.store.saveDecryptedContent(
          501,
          {'content': "carol's"},
          conversationId: 11,
          wire: (senderId: 3, wireId: 'wire-carol-001'),
        );
        inbound(
          text: 'reply',
          quote: (wireId: wire, senderId: 2, type: 'TEXT', snippet: 'bob said'),
        );
        final reply = await receive();
        expect(reply.replyTo?.id, 0);
        expect(reply.replyTo?.content, 'bob said');

        inbound(
          text: 'reply',
          quote: (
            wireId: 'wire-carol-001',
            senderId: 3,
            type: 'TEXT',
            snippet: 'x',
          ),
        );
        expect((await receive()).replyTo?.id, 0);
      },
    );

    test(
      "a received message's timer starts only when it is SHOWN, days after "
      'the send too: until then no deadline, on the row or in the record; '
      'shown, it goes at now + its timer, once — a second show never restarts '
      'it (E18b, decision 41, #532)',
      () async {
        conversations.setClientVisible(false);
        final sentAt = DateTime.now().toUtc().subtract(
          const Duration(days: 6),
        );
        inbound(text: 'vanishing', ttl: 60, sentAt: sentAt);
        final row = await receive();

        expect(row.createdAt.millisecondsSinceEpoch, sentAt.millisecondsSinceEpoch);
        expect(row.disappearAfterSeconds, 60);
        expect(row.expiresAt, isNull, reason: 'in a hidden app: not shown');
        final unread = await encryption.store.getDecryptedContent(row.id);
        expect(unread, containsPair('_disappearAfter', 60));
        expect(unread, isNot(contains('_expiresAt')));
        expect(unread, isNot(contains('ttlFrom')));
        provider.removeExpiredMessages();
        expect(
          provider.messages.map((m) => m.id),
          contains(row.id),
          reason: "the chat list's tick leaves it alone",
        );

        // The app looked at again shows it; the reload that follows is one
        // more show.
        final before = DateTime.now();
        conversations.setClientVisible(true);
        final after = DateTime.now();
        provider.markConversationRead(10);
        await pump();

        final shown = provider.messages.singleWhere((m) => m.id == row.id);
        final deadline = shown.expiresAt!;
        expect(
          deadline.millisecondsSinceEpoch,
          inInclusiveRange(
            before.millisecondsSinceEpoch + 60000,
            after.millisecondsSinceEpoch + 60000,
          ),
        );
        final started = await encryption.store.getDecryptedContent(row.id);
        expect(started?['_expiresAt'], deadline.millisecondsSinceEpoch);
        expect(started?['ttlFrom'], deadline.millisecondsSinceEpoch - 60000);

        await Future<void>.delayed(const Duration(milliseconds: 5));
        provider.markConversationRead(10);
        await pump();
        expect(
          provider.messages.singleWhere((m) => m.id == row.id).expiresAt,
          deadline,
        );
        final again = await encryption.store.getDecryptedContent(row.id);
        expect(again?['_expiresAt'], deadline.millisecondsSinceEpoch);
      },
    );

    test(
      'an unread box message is never destroyed by its timer, only by the '
      'retention of every message; opened, it is, once its time is over '
      '(decision 41, #532, `_recordExpiryDeadlineMs`)',
      () async {
        conversations.setClientVisible(false);
        inbound(
          text: 'unread',
          ttl: 60,
          sentAt: DateTime.now().toUtc().subtract(const Duration(hours: 20)),
        );
        final row = await receive();

        Future<({Set<int> expired, Set<int> retired})> at(DateTime serverNow) =>
            encryption.store.destroyableMessageIds(
              serverNow: serverNow,
              expiryGrace: kExpiryPurgeGrace,
            );

        final kept = DateTime.now().toUtc().add(
          EncryptionService.retentionWindow,
        );
        final before = await at(kept.subtract(const Duration(minutes: 1)));
        expect(before.expired, isEmpty);
        expect(before.retired, isEmpty);
        final past = await at(kept.add(const Duration(minutes: 1)));
        expect(past.expired, isEmpty);
        expect(past.retired, {row.id});

        conversations.setClientVisible(true);
        provider.markConversationRead(10);
        await pump();
        final end = provider.messages
            .singleWhere((m) => m.id == row.id)
            .expiresAt!
            .add(kExpiryPurgeGrace);
        expect(
          (await at(end.subtract(const Duration(seconds: 1)))).expired,
          isEmpty,
        );
        expect(
          (await at(end.add(const Duration(seconds: 1)))).expired,
          {row.id},
        );
      },
    );

    test(
      'a message arriving in the chat on screen starts counting at once',
      () async {
        inbound(text: 'seen', ttl: 30);
        final before = DateTime.now();
        final row = await receive();
        expect(row.expiresAt, isNotNull);
        expect(
          row.expiresAt!.millisecondsSinceEpoch,
          greaterThanOrEqualTo(before.millisecondsSinceEpoch + 30000),
        );
      },
    );

    test(
      'a restart keeps an unstarted countdown unstarted and a started one at '
      'the deadline it started with — never restarted',
      () async {
        conversations.setClientVisible(false);
        inbound(text: 'unread one', ttl: 60);
        final unread = await receive();
        await restart();
        final stillUnread = provider.messages.singleWhere(
          (m) => m.id == unread.id,
        );
        expect(stillUnread.disappearAfterSeconds, 60);
        expect(stillUnread.expiresAt, isNull);

        conversations.setClientVisible(true);
        provider.markConversationRead(10);
        await pump();
        final deadline = provider.messages
            .singleWhere((m) => m.id == unread.id)
            .expiresAt;
        expect(deadline, isNotNull);
        await Future<void>.delayed(const Duration(milliseconds: 5));

        await restart();
        final back = provider.messages.singleWhere((m) => m.id == unread.id);
        expect(back.disappearAfterSeconds, 60);
        expect(back.expiresAt, deadline);
      },
    );

    test(
      'a timer outside 5 s..30 d, a malformed quote and a malformed media id '
      'are dropped — the message is not',
      () async {
        encryption.inbound = jsonEncode({
          'content': 'still here',
          'ttl': 4,
          're': {'s': 'bob', 'k': 'TEXT', 'x': 'x'},
          'boxMedia': 'short',
        });
        final row = await receive();
        expect(row.content, 'still here');
        expect(row.disappearAfterSeconds, isNull);
        expect(row.expiresAt, isNull);
        expect(row.replyTo, isNull);
        final record = await encryption.store.getDecryptedContent(row.id);
        expect(record, isNot(contains('_expiresAt')));
      },
    );

    test(
      'a ping plays its effect (no sound) in the chat on screen and comes '
      'back after a restart as a consumed ping (decision 43)',
      () async {
        inbound(text: '', messageType: 'PING');
        final ping = await receive();
        expect(ping.messageType, MessageType.ping);
        expect(provider.showPingEffect, isTrue);
        expect(provider.incomingSoundRequestsForTest, 0);

        await restart();
        final back = provider.messages.singleWhere((m) => m.id == ping.id);
        expect(back.messageType, MessageType.ping);
        expect(back.content, isEmpty);
        expect(provider.showPingEffect, isFalse);
      },
    );

    test(
      'a reply to a message this device holds but has not loaded shows OUR '
      "copy's words, never the peer's snippet — on screen, in its record and "
      'after a restart; a held message that disappears lends no words (E18a)',
      () async {
        await encryption.store.saveDecryptedContent(
          500,
          {'content': 'what bob really said', 'senderId': 2},
          conversationId: 10,
          wire: (senderId: 2, wireId: wire),
        );
        await encryption.store.saveDecryptedContent(
          501,
          {'content': 'fleeting words', 'senderId': 2},
          conversationId: 10,
          disappearAfterSeconds: 60,
          wire: (senderId: 2, wireId: 'wire-fleet-001'),
        );
        expect(provider.messages.where((m) => m.id >= 500), isEmpty);

        inbound(
          text: 'reply',
          quote: (wireId: wire, senderId: 2, type: 'TEXT', snippet: 'forged'),
        );
        final reply = await receive();
        expect(reply.replyTo?.id, 500);
        expect(reply.replyTo?.content, 'what bob really said');
        final record = await encryption.store.getDecryptedContent(reply.id);
        expect(
          record?['replyTo'],
          containsPair('content', 'what bob really said'),
        );

        inbound(
          text: 'reply 2',
          quote: (
            wireId: 'wire-fleet-001',
            senderId: 2,
            type: 'TEXT',
            snippet: 'fleeting words',
          ),
        );
        final toFleeting = await receive();
        expect(toFleeting.replyTo?.id, 501);
        expect(toFleeting.replyTo?.content, isEmpty);
        expect(toFleeting.replyTo?.quotedDisappears, isTrue);

        await restart();
        expect(
          provider.messages.singleWhere((m) => m.id == reply.id).replyTo?.content,
          'what bob really said',
        );
        expect(
          provider.messages
              .singleWhere((m) => m.id == toFleeting.id)
              .replyTo
              ?.content,
          isEmpty,
        );
      },
    );

    test(
      'a message whose first store is unproven keeps the countdown its show '
      'started: the store retried on the next offer records that start, and '
      'a restart keeps the same deadline (decision 41)',
      () async {
        encryption.dropSaves = true;
        inbound(text: 'seen once', ttl: 60);
        final e = BoxInboxEntry(
          rid: 'rid',
          id: 'm${nextLocal - kFirstLocalMessageId}',
          localId: nextLocal++,
          peerUserId: 2,
          senderDeviceId: 1,
          signal: '2:AQID',
          receivedAt: DateTime.now().toUtc(),
          acked: true,
        );
        expect(await deliver(e, _peer(2, conversationId: 10)), isFalse);
        final deadline = provider.messages
            .singleWhere((m) => m.id == e.localId)
            .expiresAt;
        expect(deadline, isNotNull, reason: 'shown in the open chat');

        encryption.dropSaves = false;
        expect(await deliver(e, _peer(2, conversationId: 10)), isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await restart();
        expect(
          provider.messages.singleWhere((m) => m.id == e.localId).expiresAt,
          deadline,
        );
      },
    );
  });
}

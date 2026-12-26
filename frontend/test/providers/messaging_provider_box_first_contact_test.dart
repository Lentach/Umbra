import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fireplace/models/profile_photo.dart';
import 'package:fireplace/models/user_model.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/providers/messaging_box_wiring.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/services/box/box_client.dart';
import 'package:fireplace/services/box/box_first_contact.dart';
import 'package:fireplace/services/box/box_frame.dart';
import 'package:fireplace/services/box/box_friends.dart';
import 'package:fireplace/services/box/box_outbox.dart';
import 'package:fireplace/services/box/box_session.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/box/queue_seal.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/device_list/device_authority_engine.dart';
import 'package:fireplace/services/device_list/device_list_cache.dart';
import 'package:fireplace/services/device_list/device_list_canonical.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:fireplace/services/encryption/prekey_identity.dart';
import 'package:fireplace/services/profile/profile_photos.dart';
import 'package:fireplace/utils/e2e_diag_log.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:fireplace/utils/e2e_persistent_diag.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/box_fakes.dart';
import '../support/box_links.dart';
import '../support/profile_photo_fakes.dart';

/// Metadata-privacy slice (f), first contact, on REAL Signal and the real
/// client chain: two strangers' `BoxSession`s over one routing box, each
/// read by the shipped `MessagingProvider` over a real
/// `EncryptionProvider`. Nothing is stood in but the box server (it routes
/// a `send` to whoever subscribed the sid) and the account socket (it
/// answers the own-list lookup — and a friend from before the box its
/// bundle fetch, where a test serves one (`_Side.bundleOf`, E114f) — and
/// records every other emit: the server must never hear of the pair).
class _Enc extends EncryptionProvider {
  bool ready = true;

  @override
  bool get isE2EReady => ready;

  @override
  bool get hadIdentityReset => false;

  /// Which device of its account this one is.
  int device = 1;

  @override
  int get ownDeviceId => device;

  @override
  bool get ownDeviceIdConfirmed => true;

  /// When set, a played frame (its Signal bytes are `AQID`) opens to this: one
  /// from a device that this test does not run (a sibling of ours).
  String? plaintextOf;

  /// Set: the next decrypt waits here after completing [decryptParked].
  Completer<void>? decryptGate;
  final Completer<void> decryptParked = Completer<void>();

  /// Set: the identity every decrypt reports as its session's remote
  /// identity (what libsignal's session state says for a whisper).
  String? reportIdentity;

  @override
  Future<String> decrypt(
    int senderId,
    String ciphertext, {
    int? messageId,
    int deviceId = 1,
    void Function(String? remoteIdentity)? onIdentity,
  }) async {
    decryptedFrom.add(senderId);
    final gate = decryptGate;
    if (gate != null) {
      decryptGate = null;
      decryptParked.complete();
      await gate.future;
    }
    final plain = await _decrypt(senderId, ciphertext, messageId, deviceId);
    // The reader of the session's remote identity, as a whisper's decrypt
    // hands it back in its serialized step (a test sets what it says).
    if (reportIdentity case final identity?) onIdentity?.call(identity);
    return plain;
  }

  Future<String> _decrypt(
    int senderId,
    String ciphertext,
    int? messageId,
    int deviceId,
  ) async =>
      (ciphertext.endsWith(':AQID') ? plaintextOf : null) ??
      await super.decrypt(
        senderId,
        ciphertext,
        messageId: messageId,
        deviceId: deviceId,
      );

  @override
  Future<bool> carriesOwnIdentity(String ciphertext) async =>
      plaintextOf != null || await super.carriesOwnIdentity(ciphertext);

  List<int>? ownLive;
  int? ownId;

  /// Set: the next frame for another device of ours is sealed only after it.
  Completer<void>? ownSealGate;

  /// Another device of ours is run by no test: a frame for it is its
  /// plaintext, under a session that always stands.
  @override
  Future<String> encrypt(
    int recipientId,
    String plaintext, {
    int deviceId = 1,
    bool Function(String? remoteIdentity)? admit,
  }) async {
    if (recipientId != ownId) {
      return super.encrypt(
        recipientId,
        plaintext,
        deviceId: deviceId,
        admit: admit,
      );
    }
    final gate = ownSealGate;
    ownSealGate = null;
    await gate?.future;
    return '2:${base64Encode(utf8.encode(plaintext))}';
  }

  @override
  Future<void> ensureSession(int recipientId, {int deviceId = 1}) async {
    if (recipientId == ownId) return;
    await super.ensureSession(recipientId, deviceId: deviceId);
  }

  @override
  Future<bool> hasSessionWith(int peerUserId, {int deviceId = 1}) async =>
      peerUserId == ownId ||
      await super.hasSessionWith(peerUserId, deviceId: deviceId);
  final Set<int> extraChanged = {};
  VerifiedDeviceList? servedList;

  /// Every sender a decrypt was asked for, in order.
  final List<int> decryptedFrom = [];

  /// Every raw replay row a caller asked to remove, in order.
  final List<int> replaysRemoved = [];

  /// Runs once, when the next raw replay row was removed.
  Future<void> Function()? onReplayRemoved;

  @override
  Future<void> removeRawReplay(int messageId) async {
    replaysRemoved.add(messageId);
    await super.removeRawReplay(messageId);
    final then = onReplayRemoved;
    onReplayRemoved = null;
    await then?.call();
  }

  /// Runs once, when the next friend frame's identity was judged and before
  /// its caller goes on.
  Future<void> Function()? onFrameJudged;

  @override
  Future<FriendFrameIdentity> friendFrameIdentity(
    int userId,
    String ciphertext,
  ) async {
    final verdict = await super.friendFrameIdentity(userId, ciphertext);
    final then = onFrameJudged;
    onFrameJudged = null;
    await then?.call();
    return verdict;
  }

  /// Set: the next session from a served bundle cannot be built.
  bool refuseBuild = false;

  @override
  Future<void> buildSessionFromServedBundle(
    int userId,
    int deviceId,
    Map<String, dynamic> bundle,
  ) {
    if (refuseBuild) {
      refuseBuild = false;
      return Future.error(StateError('the store takes nothing now'));
    }
    return super.buildSessionFromServedBundle(userId, deviceId, bundle);
  }

  /// Runs once, when the next served account was adopted and before its
  /// caller goes on.
  Future<void> Function()? onAdopted;

  @override
  Future<VerifiedDeviceList> adoptServedAccount(
    int userId, {
    required String identityKey,
    required Map<String, dynamic>? authorization,
    bool replaceStaleAnchor = false,
  }) async {
    final real = await super.adoptServedAccount(
      userId,
      identityKey: identityKey,
      authorization: authorization,
      replaceStaleAnchor: replaceStaleAnchor,
    );
    final then = onAdopted;
    onAdopted = null;
    await then?.call();
    return servedList ?? real;
  }

  @override
  Set<int> get peersWithChangedIdentity => {
    ...super.peersWithChangedIdentity,
    ...extraChanged,
  };

  @override
  VerifiedDeviceList? cachedDeviceList(int userId) =>
      ownLive != null && userId == ownId
      ? VerifiedDeviceList.enrolled(
          version: 1,
          listHash: 'H' * 44,
          devices: [
            for (final d in ownLive!)
              DeviceListEntry(deviceId: d, platform: 'test', addedAtMs: 0),
          ],
        )
      : super.cachedDeviceList(userId);
}

class _MemKv implements ContentKv {
  final Map<String, Object> _rows = {};

  /// Runs once, inside the next write, before its caller hears of it.
  Future<void> Function()? onWritten;

  /// Set: the next write that makes somebody a friend is refused.
  bool refusesFriend = false;

  /// Hears of every write that went through.
  void Function()? onEvery;

  /// What lies here now, for a store that starts from it.
  _MemKv copy() => _MemKv().._rows.addAll(_rows);

  @override
  Future<void> reload() async {}

  /// Set: the next snapshot shows what lies here now, and comes only after it.
  Completer<void>? snapshotGate;

  @override
  Future<Map<String, Object>?> authoritativeSnapshot() async {
    final gate = snapshotGate;
    if (gate == null) return null;
    snapshotGate = null;
    final rows = {..._rows};
    await gate.future;
    return rows;
  }

  @override
  String? getString(String key) => _rows[key] as String?;

  @override
  int? getInt(String key) => _rows[key] as int?;

  @override
  bool containsKey(String key) => _rows.containsKey(key);

  @override
  Set<String> getKeys() => _rows.keys.toSet();

  @override
  Future<bool> setString(String key, String value) async {
    if (refusesFriend && value.contains('"state":"friend"')) {
      return refusesFriend = false;
    }
    _rows[key] = value;
    onEvery?.call();
    final then = onWritten;
    onWritten = null;
    await then?.call();
    return true;
  }

  @override
  Future<bool> setInt(String key, int value) async {
    _rows[key] = value;
    return true;
  }

  @override
  Future<bool> remove(String key) async {
    _rows.remove(key);
    onEvery?.call();
    return true;
  }
}

/// A box that routes a `send` to whichever socket subscribed that sid, and
/// keeps it for that queue's next `subscribe` while the socket is gone.
class _RoutingBox {
  _RoutingBox() {
    sockets.respond = (socket, f) {
      switch (f.event) {
        case 'createQueue':
          final n = ++_queues;
          final rid = boxB64(_bytes(n));
          final sid = boxB64(_bytes(0x80 + n));
          _ridOfSid[sid] = rid;
          return {
            'ok': true,
            'rid': rid,
            'sid': sid,
            'nid': boxB64(_bytes(0x40 + n).sublist(0, 16)),
          };
        case 'subscribe':
          for (final s in f.frame['subs']! as List<Object?>) {
            final rid = (s! as Map)['rid']! as String;
            _reader[rid] = socket;
            for (final kept in _kept.remove(rid) ?? const <Object?>[]) {
              Timer.run(() => socket.push(kept));
            }
          }
          return {'ok': true, 'refused': <Object?>[]};
        case 'send':
          final sid = f.frame['sid'];
          final refusal = full.contains(sid) ? 'queue_full' : refuseSends;
          if (refusal != null) return {'ok': false, 'code': refusal};
          final rid = _ridOfSid[sid];
          final reader = rid == null ? null : _reader[rid];
          if (reader != null) {
            final id = boxB64(_bytes(++_messages).sublist(0, 16));
            final msg = {'rid': rid, 'id': id, 'blob': f.frame['blob']};
            if (reader.connected) {
              Timer.run(() => reader.push(msg));
            } else {
              (_kept[rid!] ??= []).add(msg);
            }
          }
          return {'ok': true};
        default:
          return {'ok': true};
      }
    };
  }

  static List<int> _bytes(int n) => List.generate(32, (i) => (n + i) & 0xff);

  final FakeBoxSockets sockets = FakeBoxSockets();

  /// Set: every `send` is refused with this code.
  String? refuseSends;

  /// The queues, by sid, that take nothing more.
  final Set<String> full = {};
  final Map<String, String> _ridOfSid = {};
  final Map<String, FakeBoxSocket> _reader = {};
  final Map<String, List<Object?>> _kept = {};
  int _queues = 0;
  int _messages = 0;
}

/// A queue of a device that the test plays: it opens what is sealed to it.
class _PlayedQueue {
  _PlayedQueue(int fill) : sid = boxB64(List.filled(32, fill));

  final String sid;
  final QueueSealKeyPair keys = QueueSeal.mintKeyPair();

  String get sealPub => boxB64(keys.publicKey);

  /// Every frame that left for it, by whom and on which connection ever, in
  /// order.
  Future<List<BoxFrame>> frames(_RoutingBox box) async {
    final seal = QueueSeal(cipher: PointyGcmSealer(), away: hereAway);
    final sent = [
      for (final socket in box.sockets.sockets)
        for (final f in socket.emitted)
          if (f.event == 'send' && f.frame['sid'] == sid) f.frame['blob'],
    ];
    return [
      for (final blob in sent)
        if (await seal.open(
              keys.privateKey,
              keys.publicKey,
              boxB64Decode(blob, kBoxBlobBytes)!,
            )
            case final body?)
          BoxFrame.decode(body)!,
    ];
  }
}

/// One account with one device (device 1, never enrolled: the default
/// population), its store, box session and reader.
class _Side {
  _Side(this.userId, this.name, this.box, {int device = 1}) {
    enc.device = device;
  }

  final int userId;
  final String name;
  final _RoutingBox box;
  final _Enc enc = _Enc();
  late final ContactStore store;
  late final BoxSession session;
  late final MessagingProvider reader;
  final ConversationsProvider chats = ConversationsProvider();

  /// Every account-socket event this device emitted, with its payload.
  final List<(String, Object?)> emitted = [];

  /// Every handle this device looked up (the accept-time check).
  final List<String> lookups = [];

  /// Set: the next lookup is answered only after it.
  Completer<void>? lookupGate;

  /// What a lookup of [lookups] answers.
  List<Object?>? Function(String handle)? answer;

  /// What a `fetchPreKeyBundle` this device emits is answered with, by peer
  /// id: that peer's bundle as the server serves it (a fresh one-time pre-key
  /// each time). Null: left unanswered, as every other test leaves it.
  Map<String, dynamic>? Function(int userId)? bundleOf;

  /// The rows the store has open, and the ones its next open finds.
  late _MemKv kv;
  _MemKv? nextKv;

  /// This device's own box socket: every box command of it goes out on it.
  late FakeBoxSocket socket;

  int _otp = 0;

  String get tag => '000$userId';

  Future<void> start() async {
    enc.setEmitCallback((event, data) {
      emitted.add((event, data));
      if (event == 'checkOwnKeyBundle') {
        enc.onOwnKeyBundleStatus({'exists': false});
      }
      if (event == 'getDeviceList' && data is Map && data['userId'] == userId) {
        Timer.run(
          () => enc.onDeviceList({'userId': userId, 'authorization': null}),
        );
      }
      if (event == 'fetchPreKeyBundle' && data is Map) {
        final peer = data['userId'] as int;
        final bundle = bundleOf?.call(peer);
        if (bundle != null) {
          Timer.run(
            () =>
                enc.onPreKeyBundleResponse({'userId': peer, 'bundle': bundle}),
          );
        }
      }
    });
    await enc.initializeE2E(userId);
    store = ContactStore(
      open: () async => kv = nextKv ?? _MemKv(),
      lock: <T>(_, action) => action(),
      accepts: (_) => true,
    );
    await store.open(userId);
    await store.setSelf(UserModel(id: userId, username: name, tag: tag));
    enc
      ..keepsDeviceListFor = ((peer) => store.byUserId(peer) != null)
      // Decision 114, as `ConnectionProvider` wires it: a friend's list is
      // one handle lookup, never asked of the server by id.
      ..listsByHandle = ((peer) =>
          store.byUserId(peer)?.state == ContactState.friend)
      // The wiring itself: `connection_provider_box_test.dart`.
      ..isBoxOnlyPeer = ((peer) =>
          store.byUserId(peer)?.boxOrigin != null || session.isParting(peer))
      ..servedBundleFor = ((peer, device) =>
          store.byUserId(peer)?.boxOrigin?.bundles[device]);
    session = BoxSession(
      box: BoxClient(
        signer: hereSigner,
        baseUrl: 'http://box.test',
        socketFactory: box.sockets.call,
      ),
      store: store,
      emit: (event, data) {
        emitted.add((event, data));
        if (event == 'setRequestQueue') {
          Timer.run(() => session.onRequestQueueSet({'success': true}));
        }
      },
      seal: QueueSeal(cipher: PointyGcmSealer(), away: hereAway),
    )..start();
    chats
      ..contactStore = store
      ..setCurrentUserId(userId);
    reader = MessagingProvider()
      ..setConversationsProvider(chats)
      ..setEncryptionProvider(enc)
      ..setCurrentUserId(userId)
      ..setToken('tok')
      ..setIncomingMessageSoundEnabledForTest(false)
      ..onConnect(false)
      ..setEmitCallback((event, data) => emitted.add((event, data)))
      ..boxLinks.wire(
        outbox: session,
        siblings: session,
        friends: session,
        firstContact: session,
      )
      ..lookupHandle = (handle) async {
        lookups.add(handle);
        await lookupGate?.future;
        return answer?.call(handle);
      }
      // What `FriendsProvider.onBoxFriendshipEnded` reaches through
      // `ConnectionProvider`: the chat goes, and its history with it.
      ..onBoxFriendshipEnded = removeChatWith;
    enc.lookupBoxPeerList = reader.lookupBoxPeerList;
    wireMessagingToBox(session, reader, store);
    session.e2eReady();
    box.sockets.last.serverConnect('S$userId');
    socket = box.sockets.last;
    await settle();
    session.accountReady(enc.device);
    await settle();
    expect(session.onBox, isTrue, reason: '$name publishes its request queue');
  }

  /// This account has a second device, [device], which the test plays: its
  /// self-queue is [queue].
  Future<void> alsoOn(int device, _PlayedQueue queue) async {
    enc
      ..ownId = userId
      ..ownLive = ([enc.device, device]..sort());
    await store.learnSibling(device, sid: queue.sid, sealPub: queue.sealPub);
  }

  /// What the box held when the connection came up is read (a few seconds).
  Future<void> inboxRead() async {
    final end = DateTime.now().add(const Duration(seconds: 20));
    while (session.line != BoxLine.open && DateTime.now().isBefore(end)) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    await settle();
  }

  /// The box connection breaks.
  void boxGoes() => socket.serverDrop();

  /// The box connection is up again, without the wait of its backoff.
  Future<void> boxComes() async {
    session.resume();
    socket = box.sockets.last..serverConnect('S$userId again');
    await settle();
  }

  /// `ConnectionProvider`'s `onRemoveConversationsForUser` for [peer].
  void removeChatWith(int peer) => reader.onConversationsRemovedForUser(
    chats.removeConversationsForUser(peer),
  );

  /// `FriendsProvider.unfriend` / `blockUser` for a friend made over the box.
  Future<void> endWith(int peer, {required bool block}) async {
    await reader.endBoxFriendship(peer, block: block);
    removeChatWith(peer);
  }

  /// This account as `searchUsersResult` serves it: its one device with a
  /// claimed bundle (a fresh one-time pre-key per search) and its request
  /// queue; never enrolled, so no `authorization`.
  Map<String, dynamic> get searchEntry {
    final upload = enc.encryptionService.getKeysForUpload()!;
    final otp = (upload['oneTimePreKeys'] as List)
        .cast<Map<String, dynamic>>()[_otp++];
    return {
      'id': userId,
      'username': name,
      'tag': tag,
      'authorization': null,
      'devices': [
        {
          'deviceId': enc.device,
          'bundle': {
            ...(upload['keyBundle'] as Map).cast<String, dynamic>(),
            'oneTimePreKeyId': otp['keyId'],
            'oneTimePreKeyPublic': otp['publicKey'],
          },
          'requestSid': store.requestQueue!.sid,
          'sealPub': store.requestQueue!.sealPub,
        },
      ],
    };
  }

  /// The request queue [searchEntry] names, as an address.
  ContactOutbound get searchEntryAddress => ContactOutbound(
    peerDeviceId: enc.device,
    sid: store.requestQueue!.sid,
    sealPub: store.requestQueue!.sealPub,
    idk: null,
  );

  /// [searchEntry] once the account has a second device, [device], and its
  /// signed list: the test plays that one, [queue] is its request queue. Each
  /// device is served with a one-time pre-key of its own.
  /// [alone]: the device this side runs was removed from the list since.
  Future<Map<String, dynamic>> searchEntryWith(
    int device,
    _PlayedQueue queue, {
    bool alone = false,
  }) async {
    final entry = searchEntry;
    final devices = [
      if (!alone) ...entry['devices'] as List<Map<String, dynamic>>,
      {
        ...(searchEntry['devices'] as List<Map<String, dynamic>>).single,
        'deviceId': device,
        'requestSid': queue.sid,
        'sealPub': queue.sealPub,
      },
    ]..sort((a, b) => (a['deviceId'] as int).compareTo(b['deviceId'] as int));
    final dak = DeviceAuthorityEngine();
    final enrollment = dak.mintEnrollment(
      userId: userId,
      identity: await enc.encryptionService.identityKeyPairForLinking(),
      createdAtMs: 1,
    );
    final list = dak.signList(
      DeviceList(
        userId: userId,
        version: 1,
        devices: [
          for (final d in devices)
            DeviceListEntry(
              deviceId: d['deviceId'] as int,
              platform: 'web',
              addedAtMs: 1000,
            ),
        ],
      ),
    );
    return {
      ...entry,
      'authorization': {
        'dakPub': enrollment['dakPub'],
        'enrollmentSig': enrollment['enrollmentSig'],
        'enrollmentCreatedAt': enrollment['createdAt'],
        'listVersion': 1,
        'listSignature': list['listSignature'],
        'listCanonical': list['listCanonical'],
      },
      'devices': devices,
    };
  }

  /// The bundle `fetchPreKeyBundle` serves for this account's one device.
  Map<String, dynamic> get servedBundle =>
      ((searchEntry['devices'] as List).first as Map<String, dynamic>)['bundle']
          as Map<String, dynamic>;

  ContactRecord? recordOf(int peer) => store.byUserId(peer);

  /// Any event that would tell the server this device knows [peer].
  List<String> namedToServer(int peer) => [
    for (final (event, data) in emitted)
      if (event != 'setRequestQueue' &&
          event != 'checkOwnKeyBundle' &&
          event != 'uploadKeyBundle' &&
          event != 'uploadOneTimePreKeys' &&
          (jsonEncode(data).contains('$peer') ||
              event.contains('Friend') ||
              event == 'fetchPreKeyBundle'))
        event,
  ];

  /// Every by-id device-list request this device emitted that named [peer]:
  /// a friend's list is a handle lookup, never one of these (decision 114).
  List<String> listsAskedFor(int peer) => [
    for (final (event, data) in emitted)
      if (data is Map &&
          ((event == 'getDeviceList' && data['userId'] == peer) ||
              (event == 'getDeviceLists' &&
                  (data['userIds'] as List).contains(peer))))
        event,
  ];

  /// A chat message from this device to [peer] over the box, the way a
  /// box send frames it (the routing is under test here, not the composer).
  /// [addressed]: the peer's devices it could address, when one was left out.
  Future<void> sendText(int peer, String text, {List<int>? addressed}) async {
    final to = store.byUserId(peer)!.outbound.single;
    final permit = session.permitFor(peer, to: [to]);
    expect(permit, isNotNull, reason: '$name: the gate is open for $peer');
    final frame = await reader.encryptForFriend(
      peer,
      to.peerDeviceId,
      E2eEnvelope.toFriend(
        jsonEncode(
          E2eEnvelope.build(
            text,
            msgId: 'wire${text.hashCode.abs()}',
            sentAt: DateTime.now().toUtc(),
          ),
        ),
        relays: false,
        addressed: addressed,
      ),
      permit: permit,
    );
    expect(frame, isNotNull, reason: '$name encrypts to $peer');
    expect(
      await session.deliverFriend(to, frame!.encode(), permit: permit),
      BoxSendOutcome.taken,
    );
  }

  /// The texts [peer] sent this device, as their stored records hold them,
  /// oldest first.
  Future<List<String>> textsFrom(int peer) async {
    final chat = recordOf(peer)?.chatId ?? localConversationIdFor(peer);
    final records = await enc.localMessageRecords(chat);
    final ids = records.keys.toList()..sort();
    return [
      for (final id in ids)
        if (records[id]!['senderId'] == peer) records[id]!['content'] as String,
    ];
  }
}

/// The real session as the messaging side's first-contact link, recording
/// which accounts it was asked to retire.
class _RetireSpy implements BoxFirstContactLink {
  _RetireSpy(this._inner);

  final BoxFirstContactLink _inner;
  final List<int> retired = [];

  @override
  BoxFirstContact get firstContact => _inner.firstContact;

  @override
  Future<BoxRequestSend> deliverRequest(ContactOutbound to, Uint8List body) =>
      _inner.deliverRequest(to, body);

  @override
  bool get boxReady => _inner.boxReady;

  @override
  Future<bool> whenBoxReady() => _inner.whenBoxReady();

  @override
  Future<ContactQueue?> firstContactQueue(int userId) =>
      _inner.firstContactQueue(userId);

  @override
  void firstContactFriend(int userId) => _inner.firstContactFriend(userId);

  @override
  Future<FriendWrite> acceptFirstContact(
    int userId,
    int deviceId, {
    required String sid,
    required String sealPub,
    required E2eProfile profile,
    required String? learnedUnder,
  }) => _inner.acceptFirstContact(
    userId,
    deviceId,
    sid: sid,
    sealPub: sealPub,
    profile: profile,
    learnedUnder: learnedUnder,
  );

  @override
  Future<void> retireFirstContact(int userId) {
    retired.add(userId);
    return _inner.retireFirstContact(userId);
  }

  @override
  Future<void> endBoxFriendship(
    int userId, {
    required bool block,
    ContactRecord? began,
    ContactName? name,
  }) => _inner.endBoxFriendship(userId, block: block, began: began, name: name);

  @override
  Future<T> whileParting<T>(
    int userId,
    ContactOutbound to,
    Future<T> Function() send,
  ) => _inner.whileParting(userId, to, send);

  @override
  void offerAgain(int userId, {bool requests = false}) =>
      _inner.offerAgain(userId, requests: requests);

  @override
  void takeServedAddresses(int userId, List<ContactOutbound> addresses) =>
      _inner.takeServedAddresses(userId, addresses);

  @override
  Future<void> retireAccountQueues() => _inner.retireAccountQueues();
}

/// A link whose request frames wait at the box until [release], which then
/// fails them: a request that was slow to go out and did not go.
class _ParkedRequest extends _RetireSpy {
  _ParkedRequest(super._inner);

  /// Completes when the first request frame reaches the box.
  final Completer<void> parked = Completer<void>();
  final Completer<void> _gate = Completer<void>();

  void release() => _gate.complete();

  @override
  Future<BoxRequestSend> deliverRequest(
    ContactOutbound to,
    Uint8List body,
  ) async {
    if (!parked.isCompleted) parked.complete();
    await _gate.future;
    return BoxRequestSend.failed;
  }
}

/// The first-contact link, running a test's switch after the contact write,
/// the handed-over queue or the ended friendship, before its caller goes on.
class _SwitchingLink extends _RetireSpy {
  _SwitchingLink(
    super._inner, {
    this.afterContactWrite,
    this.afterQueueTaken,
    this.afterEnded,
  });

  Future<void> Function()? afterContactWrite;
  Future<void> Function()? afterQueueTaken;
  Future<void> Function()? afterEnded;

  @override
  Future<void> endBoxFriendship(
    int userId, {
    required bool block,
    ContactRecord? began,
    ContactName? name,
  }) async {
    await super.endBoxFriendship(
      userId,
      block: block,
      began: began,
      name: name,
    );
    await afterEnded?.call();
  }

  final List<int> queuesTakenFrom = [];

  @override
  late final BoxFirstContact firstContact = _SwitchingContacts(
    super.firstContact,
    () async => afterContactWrite?.call(),
  );

  @override
  Future<FriendWrite> acceptFirstContact(
    int userId,
    int deviceId, {
    required String sid,
    required String sealPub,
    required E2eProfile profile,
    required String? learnedUnder,
  }) async {
    queuesTakenFrom.add(deviceId);
    await afterQueueTaken?.call();
    return FriendWrite.stored;
  }
}

class _SwitchingContacts implements BoxFirstContact {
  _SwitchingContacts(this._inner, this._then);

  final BoxFirstContact _inner;
  final Future<void> Function() _then;

  @override
  E2eProfile? get ownProfile => _inner.ownProfile;

  @override
  ContactRecord? contactOf(int userId) => _inner.contactOf(userId);

  @override
  List<BoxInboxEntry> waiting([int? userId]) => _inner.waiting(userId);

  @override
  bool isOver(int userId, String name) => _inner.isOver(userId, name);

  @override
  Future<bool> decline(int userId) async {
    final done = await _inner.decline(userId);
    await _then();
    return done;
  }

  @override
  Future<bool> asked({
    required int userId,
    required FirstContactClaim profile,
    required List<ContactOutbound> addresses,
    Map<int, Map<String, dynamic>> bundles = const {},
    String? offered,
  }) async {
    // The switch first: the store then refuses the write (false).
    await _then();
    return false;
  }

  @override
  Future<bool> befriend(
    int userId, {
    FirstContactClaim? profile,
    ProfilePhotoRef? avatar,
    List<ContactOutbound>? addresses,
    Map<int, Map<String, dynamic>>? bundles,
    String? offered,
  }) async {
    final done = await _inner.befriend(
      userId,
      profile: profile,
      avatar: avatar,
      addresses: addresses,
      bundles: bundles,
      offered: offered,
    );
    await _then();
    return done;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Own-photo upkeep that runs [onRefresh] while its caller waits.
class _SlowPhotos implements ProfilePhotos {
  _SlowPhotos(this.onRefresh);

  final Future<void> Function() onRefresh;

  /// The photos of others whose file was asked for, in order.
  final List<ProfilePhotoRef> fetched = [];

  @override
  void fetch(ProfilePhotoRef ref) => fetched.add(ref);

  @override
  Future<ProfilePhotoOutcome?> refreshIfDue() async {
    await onRefresh();
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The profile photo of account [user].
ProfilePhotoRef photoOf(int user) => ProfilePhotoRef(
  rev: user,
  mediaId: mediaIdOf(user),
  key: base64Encode(List.filled(32, user)),
  iv: base64Encode(List.filled(12, user)),
);

Future<void> settle() async {
  for (var i = 0; i < 12; i++) {
    await pumpEventQueue();
    await Future<void>.delayed(Duration.zero);
  }
}

/// Settles until [done] holds — a handoff is several box round trips, and a
/// fixed number of turns is a flake — or a bounded number of rounds passed.
Future<void> settleUntil(bool Function() done) async {
  for (var i = 0; i < 40 && !done(); i++) {
    await settle();
  }
}

/// Every queue [side] holds on the box: one inbound queue per contact, its
/// self-queue and its request queue — what an account delete must retire.
Set<String> _queuesHeldBy(_Side side) => {
  for (final record in side.store.all)
    for (final queue in record.queues) queue.rid,
  ?side.store.selfQueue?.rid,
  ?side.store.requestQueue?.rid,
};

/// The queues [side] still owes the box a delete for: that row holds the only
/// key such a queue can be deleted with.
Future<List<String>> _queuesOwedBy(_Side side) async => [
  for (final queue in await side.store.owedQueueDeletes()) queue.rid,
];

/// The queues [side] asked the box to delete so far.
Set<String> _queuesDeletedBy(_Side side) => {
  for (final sent in side.socket.emitted)
    if (sent.event == 'deleteQueue') sent.frame['rid']! as String,
};

/// Runs [body] in a zone that records every timer started in it, with its
/// duration, into [started].
Future<T> recordingTimers<T>(
  Future<T> Function() body,
  List<(Duration, Timer)> started,
) => runZoned(
  body,
  zoneSpecification: ZoneSpecification(
    createTimer: (self, parent, zone, duration, callback) {
      final timer = parent.createTimer(zone, duration, callback);
      started.add((duration, timer));
      return timer;
    },
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _RoutingBox box;
  late _Side alice;
  late _Side bob;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    box = _RoutingBox();
    alice = _Side(1, 'alice', box);
    bob = _Side(5, 'bob', box);
    await alice.start();
    await bob.start();
  });

  // Every test's last step may leave a delivery in flight (an accept's
  // handoff into the requester's queue): it must be read before the next
  // setUp resets the secure-storage mock under its decrypt.
  tearDown(() async {
    await settle();
    alice.session.dispose();
    bob.session.dispose();
    await settle();
  });

  /// Alice asks, Bob accepts: both friends over the box.
  Future<void> befriend() async {
    await alice.reader.sendBoxFriendRequest(bob.searchEntry);
    await settle();
    bob.answer = (_) => [alice.searchEntry];
    await bob.reader.acceptBoxFriendRequest(1);
    await settle();
    expect(alice.recordOf(5)?.state, ContactState.friend);
    expect(bob.recordOf(1)?.state, ContactState.friend);
  }

  /// Alice and Bob ask each other before either heard of it.
  Future<void> askEachOther() async {
    final (toBob, toAlice) = (bob.searchEntry, alice.searchEntry);
    await alice.reader.sendBoxFriendRequest(toBob);
    await bob.reader.sendBoxFriendRequest(toAlice);
    await settle();
    expect(alice.recordOf(5)?.state, ContactState.friend);
    expect(bob.recordOf(1)?.state, ContactState.friend);
  }

  test(
    "an unfriend over the box says goodbye: the friend's record goes on "
    'both sides and our queue for it is deleted, with no server event',
    () async {
      await befriend();
      final bobQueue = bob.recordOf(1)!.queues.single.rid;
      await alice.sendText(5, 'before');
      await bob.sendText(1, 'before too');
      await settle();
      expect(await bob.textsFrom(1), ['before']);

      await alice.endWith(5, block: false);
      await settle();

      expect(alice.recordOf(5), isNull);
      expect(bob.recordOf(1), isNull);
      // The chat goes with its history on both sides: a later friendship
      // keyed by the same local chat id must not show it again.
      expect(
        await alice.enc.localMessageRecords(localConversationIdFor(5)),
        isEmpty,
      );
      expect(
        await bob.enc.localMessageRecords(localConversationIdFor(1)),
        isEmpty,
      );
      expect(
        box.sockets.sockets
            .expand((s) => s.emitted)
            .where((f) => f.event == 'deleteQueue')
            .map((f) => f.frame['rid']),
        contains(bobQueue),
        reason: 'bob deletes his queue for alice on her goodbye',
      );
      expect(alice.namedToServer(5), isEmpty);
      expect(bob.namedToServer(1), isEmpty);
    },
  );

  test(
    'a block over the box keeps the account blocked, so its next request '
    'is dropped unread',
    () async {
      await befriend();
      await alice.sendText(5, 'kept?');
      await settle();
      await bob.endWith(1, block: true);
      await settle();
      expect(bob.recordOf(1)?.state, ContactState.blocked);
      expect(alice.recordOf(5), isNull);
      expect(
        await bob.enc.localMessageRecords(localConversationIdFor(1)),
        isEmpty,
      );

      await alice.reader.sendBoxFriendRequest(bob.searchEntry);
      await settle();
      expect(bob.recordOf(1)?.state, ContactState.blocked);
      expect(bob.recordOf(1)?.boxOrigin?.kept, isEmpty);
    },
  );

  test(
    'a chat timer set on one side reaches the other, and an older setting '
    'arriving later does not undo a newer one (E15k)',
    () async {
      await befriend();
      final at = DateTime.now().toUtc();

      await alice.reader.sendBoxChatTimer(5, 3600, at);
      await settle();
      expect(bob.recordOf(1)!.settings.disappearingTimer, 3600);

      await alice.reader.sendBoxChatTimer(
        5,
        60,
        at.subtract(const Duration(minutes: 1)),
      );
      await settle();
      expect(bob.recordOf(1)!.settings.disappearingTimer, 3600);

      await alice.reader.sendBoxChatTimer(
        5,
        null,
        at.add(const Duration(minutes: 1)),
      );
      await settle();
      expect(bob.recordOf(1)!.settings.disappearingTimer, isNull);
      expect(alice.namedToServer(5), isEmpty);
    },
  );

  test(
    'a chat timer during the closed gate is not written; the next one, '
    'after it opens, is',
    () async {
      await befriend();
      var held = true;
      alice.session.calmHeld = (_) => held;
      final at = DateTime.now().toUtc();

      await alice.reader.sendBoxChatTimer(5, 3600, at);
      await settle();
      expect(
        bob.recordOf(1)!.settings.disappearingTimer,
        isNull,
        reason: 'nothing written while the gate is closed',
      );

      held = false;
      await alice.reader.sendBoxChatTimer(
        5,
        3600,
        at.add(const Duration(minutes: 1)),
      );
      await settle();
      expect(bob.recordOf(1)!.settings.disappearingTimer, 3600);
    },
  );

  test(
    'a chat timer refused while the gate was closed is sent as it stands '
    'when the gate opens, with no further timer change and no timer',
    () async {
      await befriend();
      var held = true;
      alice.session.calmHeld = (_) => held;
      final at = DateTime.now().toUtc();
      await alice.chats.applyLocalChatTimer(5, 3600, at);

      await alice.reader.sendBoxChatTimer(5, 3600, at);
      await settle();
      expect(bob.recordOf(1)!.settings.disappearingTimer, isNull);

      held = false;
      alice.reader.kickSendPump(5); // the state change that opens the gate
      await alice.inboxRead();

      expect(bob.recordOf(1)!.settings.disappearingTimer, 3600);
    },
  );

  test(
    'and is not used up by a wake-up while the box is away (#479): it is sent '
    'once it is back and what it held is read',
    () async {
      await befriend();
      var held = true;
      alice.session.calmHeld = (_) => held;
      final at = DateTime.now().toUtc();
      await alice.chats.applyLocalChatTimer(5, 3600, at);
      await alice.reader.sendBoxChatTimer(5, 3600, at);
      await settle();

      alice.boxGoes();
      held = false;
      alice.reader.kickSendPump(5);
      await settle();
      await alice.boxComes();
      alice.reader.kickSendPump(5);
      await alice.inboxRead();

      expect(bob.recordOf(1)!.settings.disappearingTimer, 3600);
    },
  );

  test(
    'a message written while the box is away goes by itself, once, when it is '
    'back and what it held is read: nobody else wakes it (#479)',
    () async {
      await befriend();
      await alice.inboxRead(); // nothing noted before is made good later
      final chat = localConversationIdFor(5);
      alice.chats.openConversation(chat);
      alice.boxGoes();
      alice.reader
        ..setActiveConversationIdForTest(chat)
        ..sendMessage('by itself');
      await settle();
      expect(alice.reader.messages.single.waitingToSend, isTrue);

      await alice.boxComes();
      await alice.inboxRead();
      expect(await bob.textsFrom(1), ['by itself']);
      expect(alice.reader.messages.single.waitingToSend, isFalse);
    },
  );

  /// Both records turned into a friendship the SERVER also knows (made
  /// before the box, chat 10) that later got a box route (item 5): the
  /// shape of every prod pair (Phase 4 step 1, decision 107).
  Future<void> befriendBeforeTheBox() async {
    await befriend();
    ContactRecord preBox(ContactRecord? r) => r!.copyWith(
      clearBoxOrigin: true,
      legacy: r.legacy.copyWith(conversationId: 10),
    );
    await alice.store.update(5, preBox);
    await bob.store.update(1, preBox);
    expect(alice.recordOf(5)!.onBoxRoute, isTrue);
    expect(bob.recordOf(1)!.onBoxRoute, isTrue);
  }

  test(
    'a friend from before the box ends over the box too: a goodbye reaches '
    'the other side, so the end survives the server going silent',
    () async {
      await befriendBeforeTheBox();

      await alice.endWith(5, block: false);
      await settle();

      expect(alice.recordOf(5), isNull);
      expect(bob.recordOf(1), isNull, reason: "bob took alice's goodbye");
    },
  );

  test(
    'a friend from before the box gets the chat timer over the box',
    () async {
      await befriendBeforeTheBox();

      await alice.reader.sendBoxChatTimer(5, 3600, DateTime.now().toUtc());
      await settle();

      expect(bob.recordOf(1)!.settings.disappearingTimer, 3600);
    },
  );

  test(
    'a request is kept undecrypted, the accept looks the handle up once and '
    'verifies the key before decrypting, and both become friends on local '
    'chats with a message each way — the server never hears of the pair',
    () async {
      expect(
        await alice.reader.sendBoxFriendRequest(bob.searchEntry),
        FirstContactSend.sent,
      );
      expect(alice.recordOf(5)?.state, ContactState.pendingOut);
      await settle();

      // Kept, not read: libsignal would have pinned whatever key it carries.
      final kept = bob.recordOf(1)!;
      expect(kept.state, ContactState.pendingIn);
      expect(kept.boxOrigin!.kept, hasLength(1));
      expect(kept.username, 'alice');
      expect(await bob.enc.hasSessionWith(1), isFalse);
      expect(bob.lookups, isEmpty, reason: 'no lookup before the accept');

      bob.answer = (_) => [alice.searchEntry];
      expect(
        await bob.reader.acceptBoxFriendRequest(1),
        FirstContactAccept.accepted,
      );
      expect(bob.lookups, ['alice#0001']);
      await settle();

      for (final (side, peer) in [(alice, 5), (bob, 1)]) {
        final record = side.recordOf(peer)!;
        expect(record.state, ContactState.friend, reason: side.name);
        expect(record.legacy.conversationId, localConversationIdFor(peer));
        expect(record.outbound, hasLength(1), reason: '${side.name} address');
      }

      await alice.sendText(5, 'hi bob');
      await bob.sendText(1, 'hi alice');
      await settle();
      expect(await bob.textsFrom(1), ['hi bob']);
      expect(await alice.textsFrom(5), ['hi alice']);

      expect(alice.namedToServer(5), isEmpty);
      expect(bob.namedToServer(1), isEmpty);
    },
  );

  test(
    'an accept whose lookup serves another key drops the request unread',
    () async {
      expect(
        await alice.reader.sendBoxFriendRequest(bob.searchEntry),
        FirstContactSend.sent,
      );
      await settle();

      // The server (or whoever answers the handle) serves a different
      // identity for alice's account: the kept frame is not hers to open.
      final mallory = _Side(9, 'alice', _RoutingBox());
      await mallory.start();
      bob.answer = (_) => [
        {...mallory.searchEntry, 'id': 1, 'tag': alice.tag},
      ];

      expect(
        await bob.reader.acceptBoxFriendRequest(1),
        FirstContactAccept.unverified,
      );
      expect(bob.recordOf(1), isNull);
      expect(await bob.enc.hasSessionWith(1), isFalse);
      expect(alice.recordOf(5)?.state, ContactState.pendingOut);
    },
  );

  test(
    'foreign-identity handoff does not befriend a pendingOut: the friend '
    'frame decrypted on a session of another identity than the pinned '
    'anchor is refused BEFORE the record becomes a friend',
    () async {
      expect(
        await alice.reader.sendBoxFriendRequest(bob.searchEntry),
        FirstContactSend.sent,
      );
      await settle();
      expect(alice.recordOf(5)?.state, ContactState.pendingOut);

      alice.enc.reportIdentity = base64Encode(List.filled(33, 7));
      bob.answer = (_) => [alice.searchEntry];
      expect(
        await bob.reader.acceptBoxFriendRequest(1),
        FirstContactAccept.accepted,
      );
      await settle();

      expect(
        alice.recordOf(5)?.state,
        ContactState.pendingOut,
        reason: 'a handoff learned under another identity befriends nobody',
      );
      expect(alice.recordOf(5)?.outbound, isEmpty);
    },
  );

  test(
    'an accept whose lookup answers nothing keeps the request and decrypts '
    'nothing, so the next accept still can',
    () async {
      await alice.reader.sendBoxFriendRequest(bob.searchEntry);
      await settle();

      bob.answer = (_) => [];
      expect(
        await bob.reader.acceptBoxFriendRequest(1),
        FirstContactAccept.failed,
      );
      expect(bob.recordOf(1)?.state, ContactState.pendingIn);
      expect(await bob.enc.hasSessionWith(1), isFalse);

      bob.answer = (_) => [alice.searchEntry];
      expect(
        await bob.reader.acceptBoxFriendRequest(1),
        FirstContactAccept.accepted,
      );
    },
  );

  /// An end cut off by the end of the app leaves such a record. A request of
  /// that person must neither be refused by it nor take over what it holds.
  test('a request of somebody whose end was cut off is shown, unread: the '
      'queue of that friendship is owed its delete first (#381)', () async {
    final queue = ContactQueue(
      rid: boxB64(List.filled(kBoxRidBytes, 1)),
      sid: boxB64(List.filled(32, 2)),
      nid: 'n',
      authPriv: boxB64(List.filled(64, 3)),
      sealPriv: 'sp',
      sealPub: 'p',
    );
    await bob.store.update(
      1,
      (_) => ContactRecord(
        userId: 1,
        username: 'alice',
        tag: '0001',
        state: ContactState.former,
        queues: [queue],
      ),
    );

    await alice.reader.sendBoxFriendRequest(bob.searchEntry);
    await settle();

    final asked = bob.recordOf(1)!;
    expect(asked.state, ContactState.pendingIn);
    expect(asked.queues, isEmpty);
    expect(asked.boxOrigin!.kept, hasLength(1));
    expect(
      [for (final q in await bob.store.owedQueueDeletes()) q.rid],
      [queue.rid],
    );
    expect(await bob.enc.hasSessionWith(1), isFalse, reason: 'nothing read');
  });

  test('both sides of an ended friendship stay out of a restore of an older '
      'contact backup, and either can ask again (program row 47)', () async {
    await befriend();
    final aliceHad = alice.recordOf(5)!;
    final bobHad = bob.recordOf(1)!;
    await alice.endWith(5, block: false);
    await settle();

    // What `ContactBackupService.applyRestore` asks and does at the start.
    expect(alice.store.lost(aliceHad), isFalse);
    expect(bob.store.lost(bobHad), isFalse, reason: 'the goodbye he read');
    await alice.store.restore([aliceHad]);
    await bob.store.restore([bobHad]);
    expect(alice.recordOf(5), isNull);
    expect(bob.recordOf(1), isNull);

    expect(
      await alice.reader.sendBoxFriendRequest(bob.searchEntry),
      FirstContactSend.sent,
    );
    await settle();
    expect(bob.recordOf(1)?.state, ContactState.pendingIn);
    expect(bob.recordOf(1)?.username, 'alice');
    expect(
      await bob.reader.acceptBoxFriendRequest(1),
      FirstContactAccept.accepted,
    );
    await settle();
    expect(alice.recordOf(5)?.state, ContactState.friend);
  });

  test(
    'both asking at once is an accept on each side (E15f): the sessions '
    'cross, each side reads the other, and three messages each way read',
    () async {
      final toBob = bob.searchEntry;
      final toAlice = alice.searchEntry;
      expect(
        await alice.reader.sendBoxFriendRequest(toBob),
        FirstContactSend.sent,
      );
      expect(
        await bob.reader.sendBoxFriendRequest(toAlice),
        FirstContactSend.sent,
      );
      await settle();

      for (final (side, peer) in [(alice, 5), (bob, 1)]) {
        expect(
          side.recordOf(peer)?.state,
          ContactState.friend,
          reason: side.name,
        );
        expect(side.lookups, isEmpty, reason: 'its own search pinned the key');
      }
      for (var i = 0; i < 3; i++) {
        await alice.sendText(5, 'a$i');
        await bob.sendText(1, 'b$i');
        await settle();
      }
      expect(await bob.textsFrom(1), ['a0', 'a1', 'a2']);
      expect(await alice.textsFrom(5), ['b0', 'b1', 'b2']);
      expect(alice.namedToServer(5), isEmpty);
      expect(bob.namedToServer(1), isEmpty);
    },
  );

  test(
    "a request of ours that fails after the account's own crossing request "
    'made us friends keeps the friendship and its queue: the friend still '
    'reaches us',
    () async {
      final toBob = bob.searchEntry;
      final toAlice = alice.searchEntry;
      final link = _ParkedRequest(alice.session);
      alice.reader.boxLinks.wire(firstContact: link);

      final asking = alice.reader.sendBoxFriendRequest(toBob);
      await link.parked.future;
      expect(alice.recordOf(5)?.state, ContactState.pendingOut);

      // Bob asks at the same moment: his request is the accept of ours.
      expect(
        await bob.reader.sendBoxFriendRequest(toAlice),
        FirstContactSend.sent,
      );
      await settleUntil(
        () =>
            alice.recordOf(5)?.state == ContactState.friend &&
            bob.recordOf(1)?.state == ContactState.friend,
      );
      expect(alice.recordOf(5)?.state, ContactState.friend);
      expect(bob.recordOf(1)?.state, ContactState.friend);
      final queue = alice.recordOf(5)!.queues.single.rid;

      link.release();
      await asking;
      await settle();

      expect(alice.recordOf(5)?.state, ContactState.friend);
      expect(alice.recordOf(5)?.queues.map((q) => q.rid), [queue]);
      expect(_queuesDeletedBy(alice), isNot(contains(queue)));
      expect(link.retired, isEmpty);
      await bob.sendText(1, 'still here?');
      await settle();
      expect(await alice.textsFrom(5), ['still here?']);
    },
  );

  test(
    'a request of ours that fails while the crossing request is still being '
    'taken waits for it: they end friends with a live queue',
    () async {
      final toBob = bob.searchEntry;
      final toAlice = alice.searchEntry;
      final link = _ParkedRequest(alice.session);
      alice.reader.boxLinks.wire(firstContact: link);

      final asking = alice.reader.sendBoxFriendRequest(toBob);
      await link.parked.future;
      final gate = Completer<void>();
      alice.enc.decryptGate = gate;

      expect(
        await bob.reader.sendBoxFriendRequest(toAlice),
        FirstContactSend.sent,
      );
      await alice.enc.decryptParked.future;
      expect(alice.recordOf(5)?.state, ContactState.pendingOut);

      link.release();
      await settle();
      gate.complete();
      await asking;
      await settleUntil(
        () =>
            alice.recordOf(5)?.state == ContactState.friend &&
            bob.recordOf(1)?.state == ContactState.friend,
      );

      expect(alice.recordOf(5)?.state, ContactState.friend);
      expect(bob.recordOf(1)?.state, ContactState.friend);
      final queue = alice.recordOf(5)!.queues.single.rid;
      expect(_queuesDeletedBy(alice), isNot(contains(queue)));
      await bob.sendText(1, 'still here?');
      await settle();
      expect(await alice.textsFrom(5), ['still here?']);
    },
  );

  test(
    'a request of ours that fails in the very step the crossing request '
    'starts being read waits for it too: nothing is retired',
    () async {
      final toBob = bob.searchEntry;
      final toAlice = alice.searchEntry;
      final link = _ParkedRequest(alice.session);
      alice.reader.boxLinks.wire(firstContact: link);
      final asking = alice.reader.sendBoxFriendRequest(toBob);
      await link.parked.future;
      // The failure is heard right behind the read's first step: a crossing
      // the read notes only after an await is noted too late.
      final read = alice.session.consumer!;
      var released = false;
      alice.session.consumer = (entry) {
        final finished = read(entry);
        if (!released) link.release();
        released = true;
        return finished;
      };

      expect(
        await bob.reader.sendBoxFriendRequest(toAlice),
        FirstContactSend.sent,
      );
      await settleUntil(
        () =>
            alice.recordOf(5)?.state == ContactState.friend &&
            bob.recordOf(1)?.state == ContactState.friend,
      );

      expect(link.retired, isEmpty);
      expect(alice.recordOf(5)?.state, ContactState.friend);
      expect(await asking, FirstContactSend.failed);
    },
  );

  test('an accept whose lookup names another account drops the request '
      'undecrypted', () async {
    await alice.reader.sendBoxFriendRequest(bob.searchEntry);
    await settle();
    bob.answer = (_) => [
      {...alice.searchEntry, 'id': 9},
    ];
    expect(
      await bob.reader.acceptBoxFriendRequest(1),
      FirstContactAccept.unverified,
    );
    expect(bob.recordOf(1), isNull);
    expect(await bob.enc.hasSessionWith(1), isFalse);
  });

  test('an accept whose lookup serves a key other than the one already pinned '
      'for that account drops the request', () async {
    final real = alice.searchEntry;
    final key =
        (((real['devices'] as List).first as Map)['bundle']
                as Map)['identityPublicKey']
            as String;
    await bob.enc.adoptServedAccount(1, identityKey: key, authorization: null);
    await alice.reader.sendBoxFriendRequest(bob.searchEntry);
    await settle();
    final mallory = _Side(9, 'alice', _RoutingBox());
    await mallory.start();
    bob.answer = (_) => [
      {...mallory.searchEntry, 'id': 1, 'tag': alice.tag},
    ];
    expect(
      await bob.reader.acceptBoxFriendRequest(1),
      FirstContactAccept.unverified,
    );
    expect(bob.recordOf(1), isNull);
    expect(await bob.enc.encryptionService.peerTofuIdentityBase64(1), key);
  });

  test('a request forged under another name takes nothing of the real one '
      'with it when its name is looked up', () async {
    await bob.session.firstContact.keep(
      userId: 1,
      deviceId: 1,
      signal: '3:AQID',
      claim: (username: 'mallory', tag: '0009'),
    );
    await alice.reader.sendBoxFriendRequest(bob.searchEntry);
    await settle();
    bob.answer = (handle) => [
      {...alice.searchEntry, if (handle == 'mallory#0009') 'id': 9},
    ];

    expect(
      await bob.reader.acceptBoxFriendRequest(1),
      FirstContactAccept.unverified,
    );
    expect(bob.recordOf(1)?.username, 'alice');
    expect(
      await bob.reader.acceptBoxFriendRequest(1),
      FirstContactAccept.accepted,
    );
  });

  test(
    'a request from a device its account has removed since is not opened',
    () async {
      await alice.reader.sendBoxFriendRequest(bob.searchEntry);
      await settle();
      bob
        ..answer = ((_) => [alice.searchEntry])
        ..enc.servedList = VerifiedDeviceList.enrolled(
          version: 2,
          listHash: 'H' * 44,
          devices: const [
            DeviceListEntry(deviceId: 2, platform: 'test', addedAtMs: 0),
          ],
        );

      expect(
        await bob.reader.acceptBoxFriendRequest(1),
        FirstContactAccept.unverified,
      );
      expect(await bob.enc.hasSessionWith(1), isFalse);
    },
  );

  test(
    'a request from a device its account has removed is no answer to ours',
    () async {
      final toAlice = await alice.searchEntryWith(
        2,
        _PlayedQueue(7),
        alone: true,
      );
      await bob.reader.sendBoxFriendRequest(toAlice);

      await alice.reader.sendBoxFriendRequest(bob.searchEntry);
      await settle();

      expect(bob.recordOf(1)?.state, ContactState.pendingOut);
      expect(bob.enc.decryptedFrom, isEmpty);
    },
  );

  test(
    'a request under her name, but not under her keys, is no answer to ours',
    () async {
      final toBob = bob.searchEntry;
      await bob.reader.sendBoxFriendRequest(alice.searchEntry);
      await settle();
      bob.boxGoes();
      // The sides of a test share one key store, by account: whoever forges
      // needs one of their own.
      final keys = FlutterSecureStoragePlatform.instance;
      FlutterSecureStorage.setMockInitialValues({});
      final forger = _Side(1, 'alice', box);
      await forger.start();
      addTearDown(forger.session.dispose);
      expect(
        await forger.reader.sendBoxFriendRequest(toBob),
        FirstContactSend.sent,
      );
      FlutterSecureStoragePlatform.instance = keys;

      await bob.boxComes();

      expect(bob.recordOf(1)?.state, ContactState.pendingOut);
      expect(bob.recordOf(1)?.outbound, isEmpty);
    },
  );

  /// What a search says of Bob's account under a key that is none of his. The
  /// sides of a test share one key store, by account: this one has its own.
  Future<Map<String, dynamic>> bobUnderAnotherKey() async {
    final keys = FlutterSecureStoragePlatform.instance;
    FlutterSecureStorage.setMockInitialValues({});
    final other = _Side(5, 'bob', _RoutingBox());
    await other.start();
    addTearDown(other.session.dispose);
    FlutterSecureStoragePlatform.instance = keys;
    return other.searchEntry;
  }

  /// [writes] to Alice in Bob's name, on a device of somebody else, under a key
  /// of their own. She reads it when her box comes again.
  Future<void> asBob(Future<void> Function(_Side forger) writes) async {
    final toAlice = alice.searchEntry;
    alice.boxGoes();
    // The sides of a test share one key store, by account: whoever forges needs
    // one of their own.
    final keys = FlutterSecureStoragePlatform.instance;
    FlutterSecureStorage.setMockInitialValues({});
    final forger = _Side(5, 'bob', box)..answer = (_) => [toAlice];
    await forger.start();
    addTearDown(forger.session.dispose);
    await writes(forger);
    await settle();
    await settle();
    FlutterSecureStoragePlatform.instance = keys;
    await alice.boxComes();
    await settle();
  }

  /// The identity key a search answer serves for its one device.
  String servedKey(Map<String, dynamic> entry) =>
      (((entry['devices'] as List).first as Map)['bundle']
              as Map)['identityPublicKey']
          as String;

  test('an account met again after its key changed (decision 112): the '
      'accept pins the key its request carries over the stale one, and both '
      'read each other', () async {
    // Bob still holds the key of alice's install from an ended friendship.
    final before = _Side(9, 'alice', _RoutingBox());
    await before.start();
    await bob.enc.adoptServedAccount(
      1,
      identityKey: servedKey(before.searchEntry),
      authorization: null,
    );
    expect(
      await alice.reader.sendBoxFriendRequest(bob.searchEntry),
      FirstContactSend.sent,
    );
    await settle();
    bob.answer = (_) => [alice.searchEntry];
    expect(
      await bob.reader.acceptBoxFriendRequest(1),
      FirstContactAccept.accepted,
    );
    await settle();
    expect(alice.recordOf(5)?.state, ContactState.friend);
    await alice.sendText(5, 'again');
    await bob.sendText(1, 'welcome back');
    await settle();
    expect(await bob.textsFrom(1), ['again']);
    expect(await alice.textsFrom(5), ['welcome back']);
    before.session.dispose();
  });

  test(
    'a request to an account met again after its key changed (decision '
    '112) goes under the key the search serves, and its accept lands',
    () async {
      final before = _Side(9, 'alice', _RoutingBox());
      await before.start();
      await bob.enc.adoptServedAccount(
        1,
        identityKey: servedKey(before.searchEntry),
        authorization: null,
      );
      expect(
        await bob.reader.sendBoxFriendRequest(alice.searchEntry),
        FirstContactSend.sent,
      );
      await settle();
      alice.answer = (_) => [bob.searchEntry];
      expect(
        await alice.reader.acceptBoxFriendRequest(5),
        FirstContactAccept.accepted,
      );
      await settle();
      expect(bob.recordOf(1)?.state, ContactState.friend);
      before.session.dispose();
    },
  );

  /// Bob on a new install, as a search serves him: every key made anew under
  /// [identity].
  Map<String, dynamic> bobStartedOver(IdentityKeyPair identity) {
    final signed = generateSignedPreKey(identity, 9);
    final entry = bob.searchEntry;
    final device = (entry['devices'] as List).single as Map<String, dynamic>;
    return {
      ...entry,
      'devices': [
        {
          ...device,
          'bundle': {
            'registrationId': 4242,
            'identityPublicKey': base64Encode(
              identity.getPublicKey().serialize(),
            ),
            'signedPreKeyId': signed.id,
            'signedPreKeyPublic': base64Encode(
              signed.getKeyPair().publicKey.serialize(),
            ),
            'signedPreKeySignature': base64Encode(signed.signature),
          },
        },
      ],
    };
  }

  test('a friend who started over is taken back by one tap: the lookup behind '
      'it finds their new key', () async {
    await befriend();
    final anew = generateIdentityKeyPair();
    alice.answer = (_) => [bobStartedOver(anew)];

    expect(
      await alice.enc.confirmCalmKey(
        5,
        1,
        base64Encode(anew.getPublicKey().serialize()),
        noteAtMs: 1,
      ),
      CalmConfirm.confirmed,
    );
  });

  test('a friend to be looked up while the app is locked is asked later: '
      'nothing leaves, and it does not count as asked', () async {
    await befriend();
    alice.enc.ready = false;

    expect(await alice.reader.lookupFriendAddresses(5), isFalse);
    expect(alice.lookups, isEmpty);
  });

  test('a search that answers with another account says nothing of the friend: '
      'no address and no key of it is kept', () async {
    await befriend();
    final restored = _Side(7, 'carol', box);
    await restored.start();
    await restored.store.update(
      5,
      (_) => ContactRecord.fromJson(alice.recordOf(5)!.toBackupJson()),
    );
    restored.answer = (_) => [
      {...bob.searchEntry, 'id': 6},
    ];

    await expectLater(restored.reader.lookupBoxPeerList(5), throwsStateError);
    await settle();

    expect(restored.store.friendLookedUpAt(5), isNull, reason: 'addresses');
    expect(
      await restored.enc.encryptionService.peerTofuIdentityBase64(5),
      isNull,
      reason: 'the key',
    );
    restored.session.dispose();
  });

  // The real `MessagingProvider.lookupBoxPeerList` is what pins the anchor
  // (mutation: drop its `adoptServedAccount`, and the lookup's own list is
  // refused `no_tofu_identity`); a friend from before the box (no
  // `boxOrigin`, every prod friendship) takes the same path (E114a).
  for (final boxMade in [true, false]) {
    test('a ${boxMade ? 'box-made' : 'pre-box'} friend restored from the '
        'backup, which carries no keys, has its list verified and its account '
        'anchor pinned under the key one handle lookup serves '
        '(E38d, E114a)', () async {
      await befriend();
      final dak = DeviceAuthorityEngine();
      final enrollment = dak.mintEnrollment(
        userId: 5,
        identity: await bob.enc.encryptionService.identityKeyPairForLinking(),
        createdAtMs: 1,
      );
      final list = dak.signList(
        const DeviceList(
          userId: 5,
          version: 1,
          devices: [
            DeviceListEntry(deviceId: 1, platform: 'web', addedAtMs: 1000),
          ],
        ),
      );
      final authorization = {
        'dakPub': enrollment['dakPub'],
        'enrollmentSig': enrollment['enrollmentSig'],
        'enrollmentCreatedAt': enrollment['createdAt'],
        'listVersion': 1,
        'listSignature': list['listSignature'],
        'listCanonical': list['listCanonical'],
      };
      // A new install of an account whose only contact came back from the
      // backup: the record, and no anchor for it.
      final restored = _Side(7, 'carol', box);
      await restored.start();
      await restored.store.update(
        5,
        (_) => ContactRecord.fromJson(
          alice.recordOf(5)!.toBackupJson(),
        ).copyWith(clearBoxOrigin: !boxMade),
      );
      restored.answer = (_) => [
        {...bob.searchEntry, 'authorization': authorization},
      ];
      expect(
        await restored.enc.encryptionService.peerTofuIdentityBase64(5),
        isNull,
      );

      final verified = await restored.enc.getVerifiedDeviceList(5);

      expect(verified.liveDeviceIds, [1]);
      expect(restored.lookups, ['bob#0005']);
      expect(
        await restored.enc.encryptionService.peerTofuIdentityBase64(5),
        base64Encode(
          (await bob.enc.encryptionService.identityKeyPairForLinking())
              .getPublicKey()
              .serialize(),
        ),
        reason: 'the served identity is the account anchor',
      );
      restored.session.dispose();
    });
  }

  // A2-ENC-A-1: the anchor is pinned BEFORE the list is adopted, so the pin
  // must wait for the list's own checks. Mutation: replace the
  // `_listPassesAdoptChecks(...)` guard in `adoptServedAccount` with `true`
  // and this goes red (the served key is pinned under a list that is refused).
  test('a first-contact answer whose list FAILS verification pins nothing '
      'and caches nothing', () async {
    await befriend();
    final dak = DeviceAuthorityEngine();
    final enrollment = dak.mintEnrollment(
      userId: 5,
      identity: await bob.enc.encryptionService.identityKeyPairForLinking(),
      createdAtMs: 1,
    );
    DeviceList listAt(int version) => DeviceList(
      userId: 5,
      version: version,
      devices: const [
        DeviceListEntry(deviceId: 1, platform: 'web', addedAtMs: 1000),
      ],
    );
    final list = dak.signList(listAt(1));
    // A signature over a DIFFERENT list: well formed, never verifies.
    final foreign = dak.signList(listAt(2));
    final authorization = {
      'dakPub': enrollment['dakPub'],
      'enrollmentSig': enrollment['enrollmentSig'],
      'enrollmentCreatedAt': enrollment['createdAt'],
      'listVersion': 1,
      'listSignature': foreign['listSignature'],
      'listCanonical': list['listCanonical'],
    };
    final restored = _Side(7, 'carol', box);
    await restored.start();
    await restored.store.update(
      5,
      (_) => ContactRecord.fromJson(
        alice.recordOf(5)!.toBackupJson(),
      ),
    );
    restored.answer = (_) => [
      {...bob.searchEntry, 'authorization': authorization},
    ];

    await expectLater(
      restored.enc.getVerifiedDeviceList(5),
      throwsA(isA<DeviceListVerificationException>()),
    );

    expect(
      await restored.enc.encryptionService.peerTofuIdentityBase64(5),
      isNull,
      reason: 'a refused list must not pin the served key',
    );
    expect(restored.enc.cachedDeviceList(5), isNull);
    expect(restored.enc.encryptionService.deviceListPins, isEmpty);
    restored.session.dispose();
  });

  test('a request the box refuses at its global ceiling is BUSY, any other '
      'refusal FAILED, and neither leaves a record (plan D2)', () async {
    for (final (code, outcome) in [
      ('quota_exceeded', FirstContactSend.busy),
      ('queue_full', FirstContactSend.failed),
    ]) {
      box.refuseSends = code;
      expect(
        await alice.reader.sendBoxFriendRequest(bob.searchEntry),
        outcome,
        reason: code,
      );
      await settle();
      expect(alice.recordOf(5), isNull, reason: code);
    }
    box.refuseSends = null;
    expect(
      await alice.reader.sendBoxFriendRequest(bob.searchEntry),
      FirstContactSend.sent,
      reason: 'the request goes once the box has room',
    );
  });

  test('a request to an account one of whose devices publishes no request '
      'address FAILS and leaves no record on either side (E15a)', () async {
    final entry = bob.searchEntry;
    final d1 = (entry['devices'] as List).first as Map<String, dynamic>;
    final partial = {
      ...entry,
      'devices': [
        d1,
        {'deviceId': 2, 'bundle': d1['bundle']},
      ],
    };
    expect(
      await alice.reader.sendBoxFriendRequest(partial),
      FirstContactSend.failed,
    );
    await settle();
    expect(alice.recordOf(5), isNull);
    expect(bob.recordOf(1), isNull);
  });

  test(
    'with E2E not ready, a request to an account not all on the box FAILS, '
    'as does one the box would carry (neither leaves a record)',
    () async {
      final entry = bob.searchEntry;
      final d1 = (entry['devices'] as List).first as Map<String, dynamic>;
      final partial = {
        ...entry,
        'devices': [
          d1,
          {'deviceId': 2, 'bundle': d1['bundle']},
        ],
      };
      alice.enc.ready = false;
      expect(
        await alice.reader.sendBoxFriendRequest(partial),
        FirstContactSend.failed,
      );
      expect(
        await alice.reader.sendBoxFriendRequest(bob.searchEntry),
        FirstContactSend.failed,
      );
      await settle();
      expect(alice.recordOf(5), isNull);
      expect(bob.recordOf(1), isNull);
    },
  );

  test('a request from an account with a live sibling this device holds no '
      'self-queue address for FAILS and leaves no record on either side '
      '(E15a)', () async {
    alice.enc
      ..ownId = 1
      ..ownLive = [1, 2];
    expect(
      await alice.reader.sendBoxFriendRequest(bob.searchEntry),
      FirstContactSend.failed,
    );
    await settle();
    expect(alice.recordOf(5), isNull);
    expect(bob.recordOf(1), isNull);
  });

  test('a first contact whose queue the box would not delete goes, and the '
      'queue with the next box that is ready', () async {
    await alice.reader.sendBoxFriendRequest(bob.searchEntry);
    await settle();
    final queue = alice.recordOf(5)!.queues.single;
    final inner = box.sockets.respond!;
    box.sockets.respond = (s, f) => f.event == 'deleteQueue'
        ? {'ok': false, 'code': 'internal'}
        : inner(s, f);
    final asked = alice.recordOf(5)!;
    await alice.session.retireFirstContact(5);
    expect(alice.recordOf(5), isNull);
    expect(await _queuesOwedBy(alice), [queue.rid]);
    box.sockets.respond = inner;
    alice.boxGoes();
    await alice.boxComes();
    expect(await _queuesOwedBy(alice), isEmpty);
    expect(
      alice.store.lost(asked),
      isTrue,
      reason: 'it ended by age: our other device may have been accepted',
    );
  });

  test('an unfriend whose queue the box would not delete keeps the person out '
      'of a restore all the same (program row 47)', () async {
    await befriend();
    final friend = alice.recordOf(5)!;
    final inner = box.sockets.respond!;
    box.sockets.respond = (s, f) => f.event == 'deleteQueue'
        ? {'ok': false, 'code': 'internal'}
        : inner(s, f);
    await alice.endWith(5, block: false);
    expect(alice.recordOf(5), isNull);
    expect(alice.store.lost(friend), isFalse);
  });

  test('of several queues only the undeleted one is owed', () async {
    await alice.reader.sendBoxFriendRequest(bob.searchEntry);
    await settle();
    final real = alice.recordOf(5)!.queues.single;
    final other = ContactQueue.fromJson({
      ...real.toJson(),
      'rid': boxB64(List.filled(32, 7)),
    });
    await alice.store.update(5, (r) => r!.copyWith(queues: [real, other]));
    final inner = box.sockets.respond!;
    box.sockets.respond = (s, f) =>
        f.event == 'deleteQueue' && f.frame['rid'] == real.rid
        ? {'ok': false, 'code': 'internal'}
        : inner(s, f);
    await alice.session.retireFirstContact(5);
    expect(await _queuesOwedBy(alice), [real.rid]);
  });

  test("a box friend's list refresh is one handle lookup, never "
      'getDeviceList (E15h)', () async {
    await befriend();
    alice.answer = (_) => [bob.searchEntry];
    try {
      await alice.enc.getVerifiedDeviceList(
        5,
        forceRefresh: true,
        timeout: const Duration(seconds: 1),
      );
    } on Object catch (_) {}
    expect(alice.lookups, ['bob#0005']);
    expect(alice.namedToServer(5), isEmpty);
  });

  test(
    "a box friend's identity dialog never fetches a pre-key bundle",
    () async {
      await befriend();
      alice.answer = (_) => [bob.searchEntry];
      alice.enc.extraChanged.add(5);
      await alice.enc.loadPeerIdentityVerification(
        5,
        timeout: const Duration(seconds: 1),
      );
      expect(alice.namedToServer(5), isEmpty);
    },
  );

  test('a lost session with a box friend is rebuilt from the served bundle, '
      'never fetchPreKeyBundle', () async {
    await befriend();
    await alice.enc.encryptionService.deleteSession(5);
    expect(await alice.enc.hasSessionWith(5), isFalse);
    await alice.enc.ensureSession(5);
    expect(await alice.enc.hasSessionWith(5), isTrue);
    expect(alice.namedToServer(5), isEmpty);
  });

  test('a request whose verified list names a live device the answer did not '
      'serve FAILS and leaves no record on either side (E15a)', () async {
    alice.enc.servedList = VerifiedDeviceList.enrolled(
      version: 1,
      listHash: 'H' * 44,
      devices: const [
        DeviceListEntry(deviceId: 1, platform: 'test', addedAtMs: 0),
        DeviceListEntry(deviceId: 2, platform: 'test', addedAtMs: 0),
      ],
    );
    expect(
      await alice.reader.sendBoxFriendRequest(bob.searchEntry),
      FirstContactSend.failed,
    );
    await settle();
    expect(alice.recordOf(5), isNull);
    expect(bob.recordOf(1), isNull);
  });

  test('an unfriend whose sibling copy cannot go throws before any goodbye: '
      'both sides stay friends', () async {
    await befriend();
    alice.enc
      ..ownId = 1
      ..ownLive = [1, 2];
    await expectLater(
      alice.reader.endBoxFriendship(5, block: false),
      throwsStateError,
    );
    await settle();
    expect(alice.recordOf(5)?.state, ContactState.friend);
    expect(bob.recordOf(1)?.state, ContactState.friend);
  });

  test('an unfriend whose queue the box would not delete owes that queue and '
      'keeps nobody', () async {
    await befriend();
    final rid = alice.recordOf(5)!.queues.single.rid;
    final inner = box.sockets.respond!;
    box.sockets.respond = (s, f) =>
        f.event == 'deleteQueue' && f.frame['rid'] == rid
        ? {'ok': false, 'code': 'internal'}
        : inner(s, f);
    await alice.endWith(5, block: false);
    await settle();
    expect(alice.recordOf(5), isNull);
    expect(await _queuesOwedBy(alice), [rid]);
  });

  test('a block whose queue the box would not delete owes that queue and keeps '
      'the record blocked', () async {
    await befriend();
    final rid = alice.recordOf(5)!.queues.single.rid;
    final inner = box.sockets.respond!;
    box.sockets.respond = (s, f) =>
        f.event == 'deleteQueue' && f.frame['rid'] == rid
        ? {'ok': false, 'code': 'internal'}
        : inner(s, f);
    await alice.endWith(5, block: true);
    await settle();
    final record = alice.recordOf(5);
    expect(record?.state, ContactState.blocked);
    expect(record?.queues, isEmpty);
    expect(await _queuesOwedBy(alice), [rid]);
  });

  /// Alice asked Bob over the box and the ask lapsed (decision 54: shown for
  /// 30 d), then Bob — who knows nothing of it — asked Alice. Returns the rid
  /// of the queue Alice's lapsed ask still holds.
  Future<String> aliceHoldsALapsedAsk() async {
    await alice.reader.sendBoxFriendRequest(bob.searchEntry);
    await settle();
    final held = alice.recordOf(5)!;
    expect(held.state, ContactState.pendingOut);
    final origin = held.boxOrigin!;
    await alice.store.update(
      5,
      (r) => r!.copyWith(
        boxOrigin: ContactBoxOrigin(
          at: origin.at.subtract(BoxFirstContact.lifetime * 2),
          addresses: origin.addresses,
          kept: origin.kept,
          bundles: origin.bundles,
        ),
      ),
    );
    expect(
      BoxFirstContact.shownPending(alice.recordOf(5)!, DateTime.now().toUtc()),
      isFalse,
      reason: 'the ask is past its lifetime',
    );
    await bob.store.remove(1);
    await bob.reader.sendBoxFriendRequest(alice.searchEntry);
    await settle();
    return held.queues.single.rid;
  }

  // Mutation: `FriendshipStart.readRequest` reads a lapsed own ask as shown, so the
  // request is taken as its accept (the `shownPending` guard dropped).
  test('a request from an account whose request of ours lapsed is a new '
      'request, not its accept: kept undecrypted, no friendship, our old '
      'queue still held', () async {
    final rid = await aliceHoldsALapsedAsk();

    final record = alice.recordOf(5);
    expect(record?.state, ContactState.pendingIn);
    expect(record?.boxOrigin?.kept, hasLength(1));
    expect(record?.queues.map((q) => q.rid), [rid]);
    expect(record?.outbound, isEmpty);
    expect(bob.recordOf(1)?.state, ContactState.pendingOut);
    expect(await alice.textsFrom(5), isEmpty);
  });

  // Mutation: `_dropBoxRequest` does not retire the queue a declined request
  // still holds (the retire condition negated).
  test('declining a request whose record holds a queue of ours retires that '
      'queue now: deleted on the box, the record gone', () async {
    final rid = await aliceHoldsALapsedAsk();
    final link = _RetireSpy(alice.session);
    alice.reader.boxLinks.wire(firstContact: link);

    await alice.reader.declineBoxFriendRequest(5);
    await settle();

    expect(link.retired, [5]);
    expect(_queuesDeletedBy(alice), contains(rid));
    expect(alice.recordOf(5), isNull);
  });

  test('declining a request that holds no queue of ours retires nothing: the '
      'record goes and the box is asked to delete nothing', () async {
    await alice.reader.sendBoxFriendRequest(bob.searchEntry);
    await settle();
    expect(bob.recordOf(1)?.state, ContactState.pendingIn);
    expect(bob.recordOf(1)?.queues, isEmpty);
    final link = _RetireSpy(bob.session);
    bob.reader.boxLinks.wire(firstContact: link);

    await bob.reader.declineBoxFriendRequest(1);
    await settle();

    expect(link.retired, isEmpty);
    expect(_queuesDeletedBy(bob), isEmpty);
    expect(bob.recordOf(1), isNull);
  });

  group('a goodbye from a sibling of ours (E15j)', () {
    var localId = 9000;
    late List<int> ended;

    setUp(() {
      alice.enc
        ..ownId = 1
        ..ownLive = [1, 3];
      ended = [];
      alice.reader.onBoxFriendshipEnded = ended.add;
    });

    /// A `goodbye` for [peer] read on Alice's self-queue from her device 3.
    Future<bool> goodbyeCopy(
      int peer, {
      bool block = false,
      ContactName? name,
    }) {
      alice.enc.plaintextOf = jsonEncode(
        E2eEnvelope.buildGoodbye(sentTo: peer, block: block, name: name),
      );
      return alice.reader.consumeBoxEntry(
        BoxInboxEntry(
          rid: 'self-rid',
          id: 'm$localId',
          localId: localId++,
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

    // Mutation: `takeGoodbye` ends a friendship for any user id that has a
    // record (the route check reduced to a null check).
    test('for a user this device holds no record of changes nothing', () async {
      expect(await goodbyeCopy(9), isTrue);
      await settle();

      expect(alice.recordOf(9), isNull);
      expect(ended, isEmpty);
      expect(_queuesDeletedBy(alice), isEmpty);
    });

    group('that is a block, heard after the removal beside it (#468),', () {
      const name = (username: 'bob', tag: '0005');

      setUp(() async {
        // The other device joins once they are friends.
        alice.enc.ownLive = [1];
        await befriend();
        alice.enc.ownLive = [1, 3];
        expect(await goodbyeCopy(5), isTrue);
        await settle();
        expect(alice.recordOf(5), isNull);
      });

      test('blocks them here too, by the name it brings', () async {
        expect(await goodbyeCopy(5, block: true, name: name), isTrue);
        await settle();

        expect(alice.recordOf(5)?.state, ContactState.blocked);
        expect(alice.recordOf(5)?.name, name);
      });

      test('blocks them also when they have asked again by then', () async {
        await bob.endWith(1, block: false);
        await bob.reader.sendBoxFriendRequest(alice.searchEntry);
        await settle();
        expect(alice.recordOf(5)?.state, ContactState.pendingIn);

        expect(await goodbyeCopy(5, block: true, name: name), isTrue);
        await settle();

        expect(alice.recordOf(5)?.state, ContactState.blocked);
      });

      test('changes nothing when an app that brings no name sent it', () async {
        expect(await goodbyeCopy(5, block: true), isTrue);
        await settle();

        expect(alice.recordOf(5), isNull);
      });
    });

    test('that is a removal takes no block of ours back: that device had not '
        'heard of the block yet (#468)', () async {
      alice.enc.ownLive = [1];
      await befriend();
      await alice.endWith(5, block: true);
      await settle();
      alice.enc.ownLive = [1, 3];

      expect(await goodbyeCopy(5), isTrue);
      await settle();

      expect(alice.recordOf(5)?.state, ContactState.blocked);
    });

    test('for a friend this device holds no box route for changes nothing, '
        'and ends it once a route exists', () async {
      await alice.store.update(
        5,
        (_) => const ContactRecord(
          userId: 5,
          username: 'bob',
          tag: '0005',
          state: ContactState.friend,
          legacy: ContactLegacy(conversationId: 10),
        ),
      );
      expect(alice.recordOf(5)!.onBoxRoute, isFalse);

      expect(await goodbyeCopy(5), isTrue);
      await settle();

      expect(alice.recordOf(5)?.state, ContactState.friend);
      expect(ended, isEmpty);

      // The control: the same frame ends it once the friend has a route.
      await alice.store.update(
        5,
        (r) => r!.copyWith(
          boxOrigin: ContactBoxOrigin(at: DateTime.now().toUtc()),
        ),
      );
      expect(await goodbyeCopy(5), isTrue);
      await settle();

      expect(alice.recordOf(5), isNull);
      expect(ended, [5]);
    });
  });

  /// Alice's device 3 did something to her friendship with Bob; this device
  /// reads its copy.
  group('a step taken on another device of ours', () {
    var localId = 9100;

    setUp(() async {
      await befriend();
      alice.enc
        ..ownId = 1
        ..ownLive = [1, 3];
    });

    /// This device reads the copy [step] at [at].
    Future<void> heard(Map<String, dynamic> step, {DateTime? at}) async {
      alice.enc.plaintextOf = jsonEncode(step);
      final finished = await alice.reader.consumeBoxEntry(
        BoxInboxEntry(
          rid: 'self-rid',
          id: 'm$localId',
          localId: localId++,
          peerUserId: 1,
          senderDeviceId: 3,
          signal: '2:AQID',
          receivedAt: at ?? DateTime.now().toUtc(),
          acked: true,
          viaSelfQueue: true,
        ),
        null,
      );
      expect(finished, isTrue);
      await settle();
    }

    test('a block blocks the person here too', () async {
      await heard(E2eEnvelope.buildGoodbye(sentTo: 5, block: true));

      expect(alice.recordOf(5)?.state, ContactState.blocked);
    });

    test("a chat's timer counts here too", () async {
      await heard(
        E2eEnvelope.buildTimer(
          ttl: 3600,
          sentAt: DateTime.now().toUtc(),
          sentTo: 5,
        ),
      );

      expect(alice.recordOf(5)!.settings.disappearingTimer, 3600);
    });

    test("a chat's timer set after the friend's wins, although his clock runs "
        'ahead', () async {
      final now = DateTime.now().toUtc();
      await bob.reader.sendBoxChatTimer(
        1,
        3600,
        now.add(const Duration(minutes: 10)),
      );
      await settle();
      expect(alice.recordOf(5)!.settings.disappearingTimer, 3600);

      final later = now.add(const Duration(minutes: 2));
      await heard(
        E2eEnvelope.buildTimer(ttl: 60, sentAt: later, sentTo: 5),
        at: later,
      );

      expect(alice.recordOf(5)!.settings.disappearingTimer, 60);
    });
  });

  // ---------- Account delete (decisions 113 and 163, E114h, E114i) ----------

  /// What [side]'s box socket was asked since [mark]: the commands that tell a
  /// friend (`send`) or retire a queue (`deleteQueue`).
  List<String> leftSince(_Side side, int mark) => [
    for (final sent in side.socket.emitted.skip(mark))
      if (sent.event == 'send' || sent.event == 'deleteQueue') sent.event,
  ];

  // Mutation: the seal step sends or retires (the old order), or the send step
  // retires before it tells.
  test(
    'an account delete seals the goodbye with nothing leaving, then the send '
    'step tells the friend and deletes every queue the account holds, naming '
    'nothing to the server',
    () async {
      await befriend();
      await alice.sendText(5, 'before');
      await bob.sendText(1, 'before too');
      await settle();
      expect(await bob.textsFrom(1), ['before']);
      final held = _queuesHeldBy(alice);
      expect(
        held,
        hasLength(3),
        reason: "bob's queue, the self-queue and the request queue",
      );
      final mark = alice.socket.emitted.length;

      final send = await alice.reader.sealAccountGoodbyes();
      await settle();

      expect(leftSince(alice, mark), isEmpty, reason: 'sealed, nothing left');
      expect(bob.recordOf(1)?.state, ContactState.friend);
      expect(_queuesDeletedBy(alice), isEmpty);

      await send();
      await settle();

      expect(bob.recordOf(1), isNull, reason: "bob took alice's goodbye");
      // Its chat and history go, as for an unfriend.
      expect(
        await bob.enc.localMessageRecords(localConversationIdFor(1)),
        isEmpty,
      );
      expect(_queuesDeletedBy(alice), unorderedEquals(held));
      final commands = leftSince(alice, mark);
      expect(commands, contains('send'));
      expect(
        commands.lastIndexOf('send'),
        lessThan(commands.indexOf('deleteQueue')),
        reason: 'the goodbyes go first, then the queues',
      );
      expect(alice.namedToServer(5), isEmpty);
      expect(bob.namedToServer(1), isEmpty);
      expect(
        [for (final (event, _) in alice.emitted) event],
        isNot(anyOf(contains('unfriend'), contains('blockUser'))),
      );
    },
  );

  // Mutation: the goodbye is sent or the gate / journal / record is marked at
  // seal time, so a refused delete leaves a trace.
  test(
    'a delete the server refused leaves the friendship usable: the sealed '
    'goodbye is dropped, the next message is delivered and read, and a second '
    'attempt still tells the friend',
    () async {
      await befriend();
      await alice.sendText(5, 'before');
      await bob.sendText(1, 'before too');
      await settle();
      final held = _queuesHeldBy(alice);
      final outbound = alice.recordOf(5)!.outbound;
      final mark = alice.socket.emitted.length;

      // Sealed, then the DELETE is refused: the send step is never called.
      await alice.reader.sealAccountGoodbyes();
      await settle();

      expect(leftSince(alice, mark), isEmpty);
      expect(_queuesHeldBy(alice), held);
      expect(alice.recordOf(5)?.state, ContactState.friend);
      expect(alice.recordOf(5)!.outbound, outbound);

      // The sealed frame was one skipped message number: the next ordinary
      // message seals, is delivered and decrypts.
      await alice.sendText(5, 'after');
      await settle();
      expect(await bob.textsFrom(1), ['before', 'after']);
      expect(bob.recordOf(1)?.state, ContactState.friend);

      // A second delete attempt works.
      final send = await alice.reader.sealAccountGoodbyes();
      await send();
      await settle();
      expect(bob.recordOf(1), isNull, reason: "bob took alice's goodbye");
      expect(_queuesDeletedBy(alice), unorderedEquals(held));
    },
  );

  // Mutation: the friends told are picked by `boxOrigin != null`.
  test(
    'an account delete says goodbye to a friend from before the box too',
    () async {
      await befriendBeforeTheBox();
      final held = _queuesHeldBy(alice);

      await (await alice.reader.sealAccountGoodbyes())();
      await settle();

      expect(bob.recordOf(1), isNull, reason: "bob took alice's goodbye");
      expect(_queuesDeletedBy(alice), unorderedEquals(held));
      expect(alice.namedToServer(5), isEmpty);
      expect(bob.namedToServer(1), isEmpty);
    },
  );

  // Mutation: only the first friend is told (`take(1)` on the covered peers).
  test('an account delete tells every friend, not only the first', () async {
    final carol = _Side(7, 'carol', box);
    await carol.start();
    addTearDown(carol.session.dispose);
    await befriend();
    await alice.reader.sendBoxFriendRequest(carol.searchEntry);
    await settle();
    carol.answer = (_) => [alice.searchEntry];
    await carol.reader.acceptBoxFriendRequest(1);
    await settle();
    expect(alice.recordOf(7)?.state, ContactState.friend);
    final held = _queuesHeldBy(alice);
    expect(held, hasLength(4), reason: "two friends' queues, self, request");

    await (await alice.reader.sealAccountGoodbyes())();
    await settle();

    expect(bob.recordOf(1), isNull, reason: "bob took alice's goodbye");
    expect(carol.recordOf(1), isNull, reason: "carol took alice's goodbye");
    expect(_queuesDeletedBy(alice), unorderedEquals(held));
  });

  // Mutation: no `timer.cancel()`, a `Future.delayed` raced against the work,
  // or no budget timer at all (either step).
  test(
    'a goodbye done inside its budgets leaves no budget timer running',
    () async {
      await befriend();
      const sealBudget = Duration(seconds: 7);
      const sendBudget = Duration(seconds: 8);
      final started = <(Duration, Timer)>[];

      await recordingTimers(() async {
        final send = await alice.reader.sealAccountGoodbyes(
          budget: sealBudget,
          sendBudget: sendBudget,
        );
        await send();
      }, started);
      await settle();

      expect(bob.recordOf(1), isNull, reason: 'the goodbye did go out');
      for (final budget in [sealBudget, sendBudget]) {
        final timers = [
          for (final (duration, timer) in started)
            if (duration == budget) timer,
        ];
        expect(timers, hasLength(1), reason: '$budget is one real Timer');
        expect(timers.single.isActive, isFalse);
      }
    },
  );

  // Mutation: await the send work with no budget, so the call waits for the
  // box.
  test(
    'a box that never answers a send cannot hold the send step past its '
    'budget, and the work goes on once it answers',
    () async {
      await befriend();
      final held = _queuesHeldBy(alice);
      final inner = box.sockets.respond!;
      box.sockets.respond = (s, f) => f.event == 'send' ? null : inner(s, f);
      const budget = Duration(milliseconds: 100);
      final started = <(Duration, Timer)>[];

      await recordingTimers(() async {
        final send = await alice.reader.sealAccountGoodbyes(sendBudget: budget);
        await send().timeout(const Duration(seconds: 5));
      }, started);

      expect(
        bob.recordOf(1)?.state,
        ContactState.friend,
        reason: 'the box swallowed the goodbye',
      );
      expect(_queuesDeletedBy(alice), isEmpty, reason: 'still behind it');
      expect([
        for (final (duration, timer) in started)
          if (duration == budget && timer.isActive) timer,
      ], isEmpty);

      // The box answers at last: the work was not abandoned with the call.
      for (final sent in alice.socket.emitted.where((f) => f.event == 'send')) {
        sent.answer({'ok': true});
      }
      await settleUntil(() => _queuesDeletedBy(alice).length == held.length);
      expect(_queuesDeletedBy(alice), unorderedEquals(held));
    },
  );

  // ---------- Pre-box friends move to the box (decision 114) ----------

  /// Both sides hold the other as a friend from before the box and NOTHING
  /// else: a server chat id, no queue, no address, no box origin — a pair no
  /// device ever made a route for. Each side's handle lookup serves the
  /// other's search entry; a `fetchPreKeyBundle` (a pre-box friend's bundle
  /// stays by id, E114f) is answered with the other's bundle. [listsHeld]:
  /// each side also holds the other's verified list and pinned key, as after
  /// a restart (a friend's list is kept, decision 51) — the addresses are RAM.
  Future<void> befriendBeforeTheBoxWithNoRoute({bool listsHeld = false}) async {
    for (final (side, peer) in [(alice, bob), (bob, alice)]) {
      await side.store.update(
        peer.userId,
        (_) => ContactRecord(
          userId: peer.userId,
          username: peer.name,
          tag: peer.tag,
          state: ContactState.friend,
          legacy: const ContactLegacy(conversationId: 10),
        ),
      );
      side
        ..answer = ((_) => [peer.searchEntry])
        ..bundleOf = ((_) => peer.servedBundle);
      if (listsHeld) {
        await side.enc.adoptServedAccount(
          peer.userId,
          identityKey: servedKey(peer.searchEntry),
          authorization: null,
        );
      }
    }
  }

  /// The connect's pass on both devices of a pair with no route: each gets an
  /// address for the other and one acked queue, one handle lookup per side
  /// and no list asked by id, no friends list — and a message each way reads.
  Future<void> expectRoutedByLookupAlone({required bool listsHeld}) async {
    await befriendBeforeTheBoxWithNoRoute(listsHeld: listsHeld);
    for (final (side, peer) in [(alice, 5), (bob, 1)]) {
      final record = side.recordOf(peer)!;
      expect(record.outbound, isEmpty, reason: side.name);
      expect(record.queues, isEmpty, reason: side.name);
      expect(record.boxOrigin, isNull, reason: side.name);
      expect(
        side.enc.cachedDeviceList(peer) != null,
        listsHeld,
        reason: '${side.name} holds the list only when it was given',
      );
    }
    bool routed(_Side side, int peer) {
      final record = side.recordOf(peer);
      return record != null &&
          record.outbound.isNotEmpty &&
          (record.queues.firstOrNull?.ackedBy.contains(1) ?? false);
    }

    // The connect's pass, on both devices; no friends list is ever fed.
    alice.session.accountReady(1);
    bob.session.accountReady(1);
    await settleUntil(() => routed(alice, 5) && routed(bob, 1));

    for (final (side, peer) in [(alice, bob), (bob, alice)]) {
      final record = side.recordOf(peer.userId)!;
      expect(record.outbound, hasLength(1), reason: '${side.name} address');
      expect(record.queues, hasLength(1), reason: '${side.name} queue');
      expect(
        record.queues.single.ackedBy,
        [1],
        reason: '${peer.name} acked the queue',
      );
      expect(
        record.boxOrigin,
        isNull,
        reason: 'a friendship from before the box stays one',
      );
      expect(
        side.lookups,
        ['${peer.name}#${peer.tag}'],
        reason: 'one lookup per process',
      );
      expect(side.listsAskedFor(peer.userId), isEmpty, reason: side.name);
      expect(
        [for (final (event, _) in side.emitted) event],
        isNot(contains('getFriends')),
        reason: side.name,
      );
    }

    await alice.sendText(5, 'hi bob');
    await bob.sendText(1, 'hi alice');
    await settle();
    expect(await bob.textsFrom(1), ['hi bob']);
    expect(await alice.textsFrom(5), ['hi alice']);
  }

  // Mutation: a friend's list is asked by id (`listsByHandle` unwired), the
  // pass visits only friends that already hold an address, or the lookup's
  // addresses are not kept.
  test(
    'a pair of friends from before the box that never had a route gets one '
    'from the handle lookup alone: no list asked by id, no friends list',
    () => expectRoutedByLookupAlone(listsHeld: false),
  );

  // Mutation: the pass looks no address up for a friend whose list it holds
  // (the lookup E114c allows once per process).
  test(
    'a pair with no route whose lists are held gets its addresses from one '
    'handle lookup each',
    () => expectRoutedByLookupAlone(listsHeld: true),
  );

  // Mutation: `friendDeviceIsLive` looks the friend up again (the by-handle
  // lookup restored).
  test(
    'a handoff read from a friend whose list this device does not hold is '
    'refused not_live, with no lookup',
    () async {
      E2eDiagLog.clear();
      await befriendBeforeTheBoxWithNoRoute();
      // Alice pinned bob's key long ago (a session from before the box did)
      // but holds no list of his: a connect before its refresh landed.
      await alice.enc.adoptServedAccount(
        5,
        identityKey: servedKey(bob.searchEntry),
        authorization: null,
      );
      alice.enc.invalidateDeviceList(5);
      expect(alice.enc.cachedDeviceList(5), isNull);
      final intoRequestQueue = <EmittedFrame>[];
      final inner = box.sockets.respond!;
      box.sockets.respond = (s, f) {
        if (f.event == 'send' &&
            f.frame['sid'] == alice.store.requestQueue!.sid) {
          intoRequestQueue.add(f);
        }
        return inner(s, f);
      };
      bool refused() => E2eDiagLog.entries.any(
        (e) =>
            e.contains('BOX_FRIEND_HANDOFF_REFUSED') && e.contains('not_live'),
      );

      // Bob's pass looks alice up and hands his queue into her request queue.
      bob.session.accountReady(1);
      await settleUntil(refused);

      expect(
        intoRequestQueue,
        hasLength(1),
        reason: "bob's handoff reached her",
      );
      expect(alice.lookups, isEmpty, reason: 'a frame read looks nothing up');
      expect(alice.listsAskedFor(5), isEmpty);
      expect(alice.enc.cachedDeviceList(5), isNull);
      expect(
        alice.recordOf(5)!.outbound,
        isEmpty,
        reason: 'the refused handoff stored no address',
      );
      // The control that the branch under test is where the read ended.
      expect(refused(), isTrue, reason: 'the read ended at the liveness check');
    },
  );

  /// The copy `friend_accepted` (E15e), as Bob's device 1 sends it to his
  /// device 2.
  group('the word to our other devices that somebody is a friend', () {
    final other = _PlayedQueue(9);
    final _PlayedQueue(:keys, sid: second) = other;

    setUp(() => bob.alsoOn(2, other));

    /// What left for Bob's device 2 about a friend of his, in the order it
    /// left, on every connection he had: what it is, and whom it names.
    Future<List<(String, int?)>> told() async => [
      for (final frame in await other.frames(box))
        if (utf8.decode(frame.signal) case final json)
          if ((jsonDecode(json) as Map)['t'] case final String type
              when type == E2eEnvelope.typeFriendAccepted ||
                  type == E2eEnvelope.typeRelay)
            (
              type,
              type == E2eEnvelope.typeRelay
                  ? E2eEnvelope.parseRelay(json)?.user
                  : E2eEnvelope.relayedPeer(json)?['id'] as int?,
            ),
    ];

    const word = (E2eEnvelope.typeFriendAccepted, 1);
    const passedOn = (E2eEnvelope.typeRelay, 1);

    /// The requests of ours those words say were accepted, by name; null: they
    /// name none.
    Future<List<String?>> answered() async => [
      for (final frame in await other.frames(box))
        if (utf8.decode(frame.signal) case final json
            when (jsonDecode(json) as Map)['t'] ==
                E2eEnvelope.typeFriendAccepted)
          E2eEnvelope.offeredQueue(json),
    ];

    test('goes out before our accept ends', () async {
      await alice.reader.sendBoxFriendRequest(bob.searchEntry);
      await settle();
      bob.answer = (_) => [alice.searchEntry];
      await bob.reader.acceptBoxFriendRequest(1);
      expect(await told(), [word]);
      expect(await answered(), [null], reason: 'the request was theirs');
    });

    test('goes out when the one we asked accepts, and names the request '
        'they accepted', () async {
      await bob.reader.sendBoxFriendRequest(alice.searchEntry);
      await settle();
      final ours = boxQueueName(bob.recordOf(1)!.queues.single.sid);
      alice.answer = (_) => [bob.searchEntry];
      await alice.reader.acceptBoxFriendRequest(5);
      await settle();
      expect(bob.recordOf(1)?.state, ContactState.friend);
      expect(await told(), [word]);
      expect(await answered(), [ours]);
    });

    test('told again when the box went before it answered, it names the '
        'request still', () async {
      await bob.reader.sendBoxFriendRequest(alice.searchEntry);
      await settle();
      final ours = boxQueueName(bob.recordOf(1)!.queues.single.sid);
      final inner = box.sockets.respond!;
      box.sockets.respond = (socket, f) {
        if (f.event != 'send' || f.frame['sid'] != second) {
          return inner(socket, f);
        }
        box.sockets.respond = inner;
        return null;
      };
      alice.answer = (_) => [bob.searchEntry];
      await alice.reader.acceptBoxFriendRequest(5);
      await settleUntil(() => bob.recordOf(1)?.state == ContactState.friend);
      bob.boxGoes();
      await bob.boxComes();
      await settle();

      expect(await answered(), isNotEmpty);
      expect((await answered()).toSet(), {ours});
    });

    test('goes out when both asked at once', () async {
      final toBob = bob.searchEntry;
      final toAlice = alice.searchEntry;
      await alice.reader.sendBoxFriendRequest(toBob);
      final asked = bob.reader.sendBoxFriendRequest(toAlice);
      String? ours;
      await settleUntil(() {
        final queue = bob.recordOf(1)?.queues.firstOrNull;
        if (queue != null) ours ??= boxQueueName(queue.sid);
        return bob.recordOf(1)?.state == ContactState.friend;
      });
      await asked;
      await settle();
      expect(await told(), [word]);
      expect(ours, isNotNull);
      expect(await answered(), [ours]);
    });

    /// Program §10 row 54: Bob accepts while his box connection is down (the
    /// start of the app, a line that comes back). His device 2 was told into
    /// nothing, and threw away what she wrote.
    group('from an accept while the box is away', () {
      setUp(() async {
        await alice.reader.sendBoxFriendRequest(bob.searchEntry);
        await settle();
        bob.answer = (_) => [alice.searchEntry];
      });

      test(
        'shows the friend at once and tells the other device when the box is '
        'back, once',
        () async {
          var made = 0;
          bob.reader.onBoxFriendshipMade = (_, {required outgoing}) => made++;
          bob.boxGoes();

          expect(
            await bob.reader.acceptBoxFriendRequest(1),
            FirstContactAccept.accepted,
          );
          expect(bob.recordOf(1)?.state, ContactState.friend);
          expect(made, 1, reason: 'the accept does not wait for the box');
          expect(await told(), isEmpty);

          await bob.boxComes();
          expect(await told(), [word]);

          bob.boxGoes();
          await bob.boxComes();
          expect(await told(), [word], reason: 'told once');
        },
      );

      test('of two people tells of both', () async {
        final carol = _Side(7, 'carol', box);
        await carol.start();
        addTearDown(carol.session.dispose);
        await carol.reader.sendBoxFriendRequest(bob.searchEntry);
        await settle();
        bob
          ..answer = ((handle) => [
            (handle.startsWith('carol') ? carol : alice).searchEntry,
          ])
          ..boxGoes();
        for (final asker in [1, 7]) {
          await bob.reader.acceptBoxFriendRequest(asker);
        }

        await bob.boxComes();
        expect(
          await told(),
          unorderedEquals([word, (E2eEnvelope.typeFriendAccepted, 7)]),
        );
      });

      for (final (gone, how) in [
        (false, 'blocked'),
        (true, 'removed'),
      ]) {
        test('of somebody $how since tells nothing', () async {
          bob.boxGoes();
          await bob.reader.acceptBoxFriendRequest(1);
          if (gone) {
            await bob.store.remove(1);
          } else {
            await bob.store.update(
              1,
              (r) => r!.copyWith(state: ContactState.blocked),
            );
          }

          await bob.boxComes();
          expect(await told(), isEmpty);
        });
      }

      test(
        'is told on the next connection when the box goes before it answers, '
        'and before anything she wrote is passed on',
        () async {
          bob.boxGoes();
          await bob.reader.acceptBoxFriendRequest(1);
          final inner = box.sockets.respond!;
          box.sockets.respond = (socket, f) {
            if (f.event != 'send' || f.frame['sid'] != second) {
              return inner(socket, f);
            }
            box.sockets.respond = inner;
            return null;
          };
          await bob.boxComes();
          expect(await told(), [word], reason: 'left, and never answered');
          expect(alice.recordOf(5)?.state, ContactState.friend);
          bob.boxGoes();
          await alice.sendText(5, 'written meanwhile', addressed: [1]);

          final slow = bob.enc.ownSealGate = Completer<void>();
          await bob.boxComes();
          expect(await bob.textsFrom(1), isEmpty, reason: 'it waits its turn');
          slow.complete();
          await settleUntil(() => bob.store.pendingInbox.isEmpty);
          expect(await bob.textsFrom(1), ['written meanwhile']);
          expect(await told(), [word, word, passedOn]);
        },
      );

      test('is not asked for again of a box that refuses it', () async {
        final inner = box.sockets.respond!;
        box.sockets.respond = (socket, f) =>
            f.event == 'send' && f.frame['sid'] == second
            ? {'ok': false, 'code': 'queue_full'}
            : inner(socket, f);
        bob.boxGoes();
        await bob.reader.acceptBoxFriendRequest(1);
        await bob.boxComes();
        expect(await told(), [word]);

        bob.boxGoes();
        await bob.boxComes();
        expect(await told(), [word]);
      });

      test('is told on the next connection too when the box was there at the '
          'accept and goes before it answers', () async {
        final inner = box.sockets.respond!;
        box.sockets.respond = (socket, f) {
          if (f.event != 'send' || f.frame['sid'] != second) {
            return inner(socket, f);
          }
          box.sockets.respond = inner;
          Timer.run(bob.boxGoes);
          return null;
        };
        expect(
          await bob.reader.acceptBoxFriendRequest(1),
          FirstContactAccept.accepted,
        );
        expect(await told(), [word], reason: 'left, and never answered');

        await bob.boxComes();
        expect(await told(), [word, word]);
      });

      // The first seconds of the app: the connection is on its way, and a send
      // still answers offline.
      test(
        'is told once when the box is only being opened at the accept',
        () async {
          bob.boxGoes();
          bob.session.resume();
          expect(box.sockets.last, isNot(bob.socket), reason: 'on its way');

          expect(
            await bob.reader.acceptBoxFriendRequest(1),
            FirstContactAccept.accepted,
          );
          expect(await told(), isEmpty);

          await bob.boxComes();
          expect(await told(), [word]);
        },
      );

      // The old account's queues are still being deleted over its session while
      // the next one is signed in: that session reaches the box once more.
      test('tells the next account nothing', () async {
        bob.boxGoes();
        await bob.reader.acceptBoxFriendRequest(1);
        final friend = bob.recordOf(1)!;
        bob.reader.clearAll();
        bob.enc.clearAll();
        await bob.store.open(8);
        await bob.store.setSelf(
          UserModel(id: 8, username: 'grace', tag: '0008'),
        );
        await bob.store.update(1, (_) => friend);
        await bob.store.learnSibling(
          2,
          sid: second,
          sealPub: boxB64(keys.publicKey),
        );
        await bob.enc.initializeE2E(8);
        bob.enc.ownId = 8;
        bob.chats.setCurrentUserId(8);
        bob.reader
          ..setCurrentUserId(8)
          ..onConnect(false);

        await bob.boxComes();
        expect(await told(), isEmpty);
      });
    });
  });

  group('a first contact of ours, and our other device', () {
    final other = _PlayedQueue(9);

    setUp(() => bob.alsoOn(2, other));

    /// What it heard, in order.
    Future<List<Object?>> heard() async => [
      for (final frame in await other.frames(box))
        jsonDecode(utf8.decode(frame.signal)),
    ];

    test('hears of a request we sent, with all it needs to know the person '
        'by, and the name of the queue it offers', () async {
      final her = alice.searchEntry;

      await bob.reader.sendBoxFriendRequest(her);

      expect(
        await heard(),
        contains(
          equals(
            E2eEnvelope.buildFriendRelay(
              E2eEnvelope.typeFriendRequestSent,
              FirstContactPeer.fromSearchEntry(her)!.toSiblingJson(),
              offered: boxQueueName(bob.recordOf(1)!.queues.single.sid),
            ),
          ),
        ),
      );
    });

    test('that does not hear of our request: there is none, and nobody was '
        'asked (E15e)', () async {
      box.full.add(other.sid);

      expect(
        await bob.reader.sendBoxFriendRequest(alice.searchEntry),
        FirstContactSend.failed,
      );
      await settle();

      expect(alice.recordOf(5), isNull);
      expect(bob.recordOf(1), isNull);
    });

    test('hears of a request we declined', () async {
      await alice.reader.sendBoxFriendRequest(bob.searchEntry);
      await settle();

      await bob.reader.declineBoxFriendRequest(1);

      expect(
        await heard(),
        contains(equals(E2eEnvelope.buildFriendDeclined(1))),
      );
    });
  });

  test('asking somebody whose request waits here accepts it, by the answer '
      'already in hand', () async {
    await alice.reader.sendBoxFriendRequest(bob.searchEntry);
    await settle();

    expect(
      await bob.reader.sendBoxFriendRequest(alice.searchEntry),
      FirstContactSend.sent,
    );
    await settle();

    expect(bob.lookups, isEmpty);
    expect(bob.recordOf(1)?.state, ContactState.friend);
    expect(alice.recordOf(5)?.state, ContactState.friend);
  });

  test('between people on two devices each, every device is asked and every '
      'device is handed a queue, in a session of its own', () async {
    final herFirst = _PlayedQueue(7);
    final hisSecond = _PlayedQueue(8);
    final carol = _Side(7, 'carol', box, device: 2);
    await carol.start();
    addTearDown(carol.session.dispose);
    await carol.alsoOn(1, _PlayedQueue(9));
    final him = await bob.searchEntryWith(2, hisSecond);

    expect(
      await carol.reader.sendBoxFriendRequest(him),
      FirstContactSend.sent,
    );
    await settle();
    final asked = (await hisSecond.frames(box)).single;
    expect(asked.senderDeviceId, 2);
    expect(
      PreKeySignalMessage(asked.signal).getPreKeyId().value,
      (((him['devices'] as List)[1] as Map)['bundle']
          as Map)['oneTimePreKeyId'],
      reason: 'sealed for his second device, not for his first',
    );
    expect(bob.recordOf(7)!.boxOrigin!.kept.single.deviceId, 2);

    final her = await carol.searchEntryWith(1, herFirst);
    bob.answer = (_) => [her];
    expect(
      await bob.reader.acceptBoxFriendRequest(7),
      FirstContactAccept.accepted,
    );
    await settleUntil(() => carol.recordOf(5)?.state == ContactState.friend);
    expect(carol.recordOf(5)?.state, ContactState.friend);
    final route = bob.recordOf(7)!.outbound.single;
    expect(route.peerDeviceId, 2);
    expect(
      route.idk,
      await bob.enc.encryptionService.peerTofuIdentityBase64(7),
      reason: 'once she has a new key, this queue reads as an old one',
    );
    final handed = (await herFirst.frames(box)).single;
    expect(
      handed.kind,
      BoxFrameKind.preKey,
      reason: 'her first device never wrote: only a first message opens there',
    );
    expect(
      await hisSecond.frames(box),
      hasLength(2),
      reason: 'the request, then her queue',
    );
    expect(bob.lookups, ['carol#0007'], reason: 'one search names them all');
  });

  test('when both asked at once, the second device of each is handed a queue '
      'too', () async {
    final (hers, his) = (_PlayedQueue(7), _PlayedQueue(8));
    final toBob = await bob.searchEntryWith(2, his);
    final toAlice = await alice.searchEntryWith(2, hers);

    await alice.reader.sendBoxFriendRequest(toBob);
    await bob.reader.sendBoxFriendRequest(toAlice);
    await settle();

    expect(alice.recordOf(5)?.state, ContactState.friend);
    expect(bob.recordOf(1)?.state, ContactState.friend);
    expect(await his.frames(box), hasLength(2));
    expect(await hers.frames(box), hasLength(2));
  });

  test(
    'there is no request while the box makes us no queue for the answer',
    () async {
      final inner = box.sockets.respond!;
      box.sockets.respond = (socket, f) => f.event == 'createQueue'
          ? {'ok': false, 'code': 'quota_exceeded'}
          : inner(socket, f);

      expect(
        await alice.reader.sendBoxFriendRequest(bob.searchEntry),
        FirstContactSend.failed,
      );
      await settle();

      expect(alice.recordOf(5), isNull);
      expect(bob.recordOf(1), isNull);
    },
  );

  /// A frame of [from] about [json], as it lies in [to]'s journal, from queue
  /// [rid].
  Future<BoxInboxEntry> waited(
    _Side from,
    _Side to,
    String rid,
    String json,
  ) async => BoxInboxEntry(
    rid: rid,
    id: 'waited',
    localId: 9900,
    peerUserId: from.userId,
    senderDeviceId: 1,
    signal: (await from.reader.encryptForFriend(
      to.userId,
      1,
      json,
      permit: from.reader.friendPermitForTest(to.userId),
    ))!.signalCiphertext,
    receivedAt: DateTime.now().toUtc(),
    acked: true,
  );

  group('a friend who started over on a new phone (#381),', () {
    late _Side anew;

    /// What of Bob still waits in Alice's journal.
    Iterable<BoxInboxEntry> held() =>
        alice.store.pendingInbox.where((e) => e.peerUserId == 5);

    Future<void> newPhoneOf(_Side old) async {
      final copy = old.recordOf(1)!.toBackupJson();
      old.session.dispose();
      final prefs = await SharedPreferences.getInstance();
      for (final key in [...prefs.getKeys()]) {
        if (key.contains('e2e_5_')) await prefs.remove(key);
      }
      const safe = FlutterSecureStorage();
      for (final key in [...(await safe.readAll()).keys]) {
        if (key.contains('e2e_5_')) await safe.delete(key: key);
      }
      anew = _Side(5, 'bob', box)..answer = (_) => [alice.searchEntry];
      await anew.start();
      addTearDown(anew.session.dispose);
      await anew.store.update(1, (_) => ContactRecord.fromJson(copy));
      alice.answer = (_) => [anew.searchEntry];
      final before = held().length;
      anew.session.handOffTo(1);
      await settleUntil(
        () =>
            held().length > before &&
            alice.enc.peersWithHeldMessages.contains(5),
      );
    }

    /// Bob lost everything this device kept and signs in on a new phone: new
    /// keys, the contacts back from the copy, which carries no key. His first
    /// frame waits at Alice's for her tap. [before]: while he still has his old
    /// phone.
    Future<void> bobStartsOver({Future<void> Function()? before}) async {
      await befriend();
      await before?.call();
      await newPhoneOf(bob);
      expect(alice.enc.peersWithHeldMessages, contains(5));
      expect(anew.recordOf(1)?.state, ContactState.friend);
    }

    test('and is removed before the tap and invited again: nobody is a friend '
        'until they accept, and then both can write', () async {
      await bobStartsOver();
      await alice.endWith(5, block: false);
      expect(
        await alice.reader.sendBoxFriendRequest(anew.searchEntry),
        FirstContactSend.sent,
      );
      await alice.session.drainInboxSettled();
      await settle();

      expect(alice.recordOf(5)?.state, ContactState.pendingOut);
      expect(anew.recordOf(1)?.state, ContactState.pendingIn);

      expect(
        await anew.reader.acceptBoxFriendRequest(1),
        FirstContactAccept.accepted,
      );
      await settle();
      expect(alice.recordOf(5)?.state, ContactState.friend);
      await alice.sendText(5, 'again');
      await anew.sendText(1, 'welcome back');
      await settle();
      expect(await anew.textsFrom(1), ['again']);
      expect(await alice.textsFrom(5), ['welcome back']);
    });

    test('and is removed and invited again: a goodbye the box did not take is '
        'sent again with the next box', () async {
      await bobStartsOver();
      await alice.endWith(5, block: false);
      final theirs = anew.recordOf(1)!.queues.single.sid;
      final inner = box.sockets.respond!;
      box.sockets.respond = (s, f) =>
          f.event == 'send' && f.frame['sid'] == theirs
          ? {'ok': false, 'code': 'queue_full'}
          : inner(s, f);
      await alice.reader.sendBoxFriendRequest(anew.searchEntry);
      await settle();
      expect(anew.recordOf(1)?.state, ContactState.friend);

      box.sockets.respond = inner;
      alice.boxGoes();
      await alice.boxComes();
      await settle();

      expect(anew.recordOf(1)?.state, ContactState.pendingIn);
    });

    /// The queues [alice] writes to from here on.
    List<Object?> writtenTo() {
      final sent = <Object?>[];
      final inner = box.sockets.respond!;
      box.sockets.respond = (s, f) {
        if (f.event == 'send') sent.add(f.frame['sid']);
        return inner(s, f);
      };
      return sent;
    }

    test(
      'and is removed before the tap: they find out, by one search',
      () async {
        await bobStartsOver();
        alice.lookups.clear();

        await alice.endWith(5, block: false);
        await settleUntil(() => anew.recordOf(1) == null);

        expect(anew.recordOf(1), isNull);
        expect(alice.recordOf(5), isNull);
        expect(held(), isEmpty);
        expect(alice.lookups, ['bob#0005']);
      },
    );

    test('and is removed, and told: what comes on the queue of that friendship '
        'after that is not answered again', () async {
      await bobStartsOver();
      final theirs = anew.recordOf(1)!.queues.single;
      final again = await waited(
        anew,
        alice,
        alice.recordOf(5)!.queues.single.rid,
        jsonEncode(
          E2eEnvelope.buildQueueHandoff(
            sid: theirs.sid,
            sealPub: theirs.sealPub,
          ),
        ),
      );
      await alice.endWith(5, block: false);
      await settleUntil(() => anew.recordOf(1) == null);
      expect(held(), isEmpty);
      final sent = writtenTo();

      expect(await alice.reader.consumeBoxEntry(again, null), isTrue);
      await settle();

      expect(sent, isEmpty);
    });

    /// Decision 112: a blocked account's key never moves.
    test('and is blocked before the tap: nothing is looked up, no key moves, '
        'and only the phone we know is told', () async {
      await bobStartsOver();
      final old = alice.recordOf(5)!.outbound.single.sid;
      final pinned = alice.enc.accountAnchorSync(5);
      alice.lookups.clear();
      final sent = writtenTo();

      await alice.endWith(5, block: true);
      await settle();

      expect(sent, [old]);
      expect(alice.lookups, isEmpty);
      expect(alice.enc.accountAnchorSync(5), pinned);
      expect(alice.recordOf(5)?.state, ContactState.blocked);
      await alice.session.drainInboxSettled();
      expect(held(), isEmpty);
    });

    test(
      'and is removed while a request in their name waits: they find out',
      () async {
        await bobStartsOver();
        await asBob(
          (forger) => forger.reader.sendBoxFriendRequest(alice.searchEntry),
        );
        expect(alice.session.firstContact.waiting(5), hasLength(1));

        await alice.endWith(5, block: false);
        await settleUntil(() => anew.recordOf(1) == null);

        expect(anew.recordOf(1), isNull);
        expect(alice.recordOf(5)?.state, ContactState.pendingIn);
      },
    );

    test(
      'and is removed: a key its own bundle does not prove is not taken',
      () async {
        await bobStartsOver();
        final pinned = alice.enc.accountAnchorSync(5);
        final other = await bobUnderAnotherKey();
        Map<String, dynamic> bundleOf(Map<String, dynamic> entry) =>
            ((entry['devices'] as List).first as Map)['bundle']
                as Map<String, dynamic>;
        alice.answer = (_) {
          final entry = anew.searchEntry;
          bundleOf(entry)['signedPreKeySignature'] = bundleOf(
            other,
          )['signedPreKeySignature'];
          return [entry];
        };

        await alice.endWith(5, block: false);
        await settle();

        expect(alice.enc.accountAnchorSync(5), pinned);
        expect(anew.recordOf(1)?.state, ContactState.friend);
        expect(held(), isEmpty);
      },
    );

    test('and is removed, and we sign out while the goodbye goes: nobody is '
        'looked up for the next account, and nothing waits for ever', () async {
      await bobStartsOver();
      alice.lookups.clear();
      final asked = Completer<EmittedFrame>();
      final inner = box.sockets.respond!;
      box.sockets.respond = (s, f) {
        if (f.event != 'send' || asked.isCompleted) return inner(s, f);
        asked.complete(f);
        return null;
      };
      await alice.endWith(5, block: false);
      final goodbye = await asked.future;

      alice.reader
        ..clearAll()
        ..setCurrentUserId(7);
      goodbye.answer(inner(alice.socket, goodbye));
      await settle();
      expect(alice.lookups, isEmpty);

      alice.reader.setCurrentUserId(1);
      await alice.session.drainInboxSettled();
      await settle();
      expect(held(), isEmpty);
    });

    test('and is removed under the red warning: they find out there too, and '
        'the goodbye to the old phone goes as always', () async {
      alice.enc.keyChangeWarnings = () => true;
      await bobStartsOver();
      final old = alice.recordOf(5)!.outbound.single.sid;
      final sent = writtenTo();

      await alice.endWith(5, block: false);
      expect(sent, [old]);
      await settleUntil(() => anew.recordOf(1) == null);

      expect(anew.recordOf(1), isNull);
    });

    test('and is removed, and another account signs in during the search: it '
        'pins no key and tells nobody', () async {
      await bobStartsOver();
      final pinned = alice.enc.accountAnchorSync(5);
      final gate = alice.lookupGate = Completer<void>();
      await alice.endWith(5, block: false);
      alice.reader
        ..clearAll()
        ..setCurrentUserId(7);

      gate.complete();
      await settle();

      expect(alice.enc.accountAnchorSync(5), pinned);
      expect(anew.recordOf(1)?.state, ContactState.friend);
    });

    test('and is removed: what they sent waits for the search, also when the '
        'box comes again meanwhile', () async {
      await bobStartsOver();
      alice.lookupGate = Completer<void>();
      await alice.endWith(5, block: false);
      alice.boxGoes();
      await alice.boxComes();
      await alice.session.drainInboxSettled();
      expect(held(), isNotEmpty);
      expect(anew.recordOf(1)?.state, ContactState.friend);

      alice.lookupGate!.complete();
      await settleUntil(() => anew.recordOf(1) == null);

      expect(anew.recordOf(1), isNull);
    });

    test('and is removed: a goodbye the box did not take goes with the next '
        'box', () async {
      await bobStartsOver();
      final theirs = anew.recordOf(1)!.queues.single.sid;
      final inner = box.sockets.respond!;
      box.sockets.respond = (s, f) =>
          f.event == 'send' && f.frame['sid'] == theirs
          ? {'ok': false, 'code': 'queue_full'}
          : inner(s, f);
      await alice.endWith(5, block: false);
      await settle();
      expect(anew.recordOf(1)?.state, ContactState.friend);

      box.sockets.respond = inner;
      alice.boxGoes();
      await alice.boxComes();
      await settleUntil(() => anew.recordOf(1) == null);

      expect(anew.recordOf(1), isNull);
    });

    for (final (what, answer) in [
      ('nobody answers', null),
      ('it names nobody', <Object?>[]),
    ]) {
      test('and is removed: when $what they are not told, and nothing of them '
          'stays', () async {
        await bobStartsOver();
        alice.answer = (_) => answer;

        await alice.endWith(5, block: false);
        await settle();

        expect(alice.recordOf(5), isNull);
        expect(anew.recordOf(1)?.state, ContactState.friend);
        await alice.session.drainInboxSettled();
        await settle();
        expect(held(), isEmpty);
      });
    }

    test('and is removed: under a third key than the one they wrote with '
        'the new phone is not told', () async {
      await bobStartsOver();
      final other = await bobUnderAnotherKey();
      final pinned = alice.enc.accountAnchorSync(5);
      expect({
        servedKey(other),
        servedKey(anew.searchEntry),
        pinned,
      }, hasLength(3));
      alice.answer = (_) => [other];

      await alice.endWith(5, block: false);
      await settle();

      expect(held(), isEmpty);
      expect(anew.recordOf(1)?.state, ContactState.friend);
      expect(alice.enc.accountAnchorSync(5), pinned);
    });

    test('twice, and is removed: the last phone hears of it, and what the one '
        'before sent goes', () async {
      await bobStartsOver();
      await newPhoneOf(anew);
      expect(held(), hasLength(greaterThan(1)));

      await alice.endWith(5, block: false);
      await settleUntil(() => anew.recordOf(1) == null);

      expect(anew.recordOf(1), isNull);
      expect(held(), isEmpty);
      expect(alice.enc.peersWithHeldMessages, isEmpty);
    });

    test('and is removed, and invited again under a third key: what waited '
        'goes, and holds nothing', () async {
      await bobStartsOver();
      final other = await bobUnderAnotherKey();
      alice.answer = (_) => null;
      await alice.endWith(5, block: false);
      await settle();
      expect(held(), isNotEmpty);

      await alice.reader.sendBoxFriendRequest(other);
      await alice.session.drainInboxSettled();
      await settle();

      expect(alice.enc.accountAnchorSync(5), servedKey(other));
      expect(held(), isEmpty);
      expect(alice.enc.peersWithHeldMessages, isEmpty);
      expect(alice.recordOf(5)?.state, ContactState.pendingOut);
    });

    for (final (what, warned, block, told) in [
      ('verified', false, false, true),
      ('verified', false, false, false),
      ('verified, with the warnings on,', true, false, true),
      ('verified, with the warnings on,', true, false, false),
      ('verified', false, true, false),
    ]) {
      test('$what and is ${block ? 'blocked and unblocked' : 'removed'}, '
          '${told ? '' : 'not '}told: the mark does not stand on the new key, '
          'and a new invitation shows no trace of the old one', () async {
        final keys = alice.enc.encryptionService;
        await bobStartsOver(
          before: () async {
            await keys.markPeerVerified(
              5,
              expectedIdentityBase64: alice.enc.accountAnchorSync(5)!,
            );
            expect(await keys.isPeerVerified(5), isTrue);
            alice.enc.keyChangeWarnings = () => warned;
          },
        );
        if (!told) alice.answer = (_) => null;
        await alice.endWith(5, block: block);
        await settle();
        expect(anew.recordOf(1)?.state, told ? null : ContactState.friend);
        if (block) await alice.store.remove(5);

        await alice.reader.sendBoxFriendRequest(anew.searchEntry);
        await settle();
        // A new phone that heard of no block still lists us, and shows no
        // invitation: there is nobody to accept.
        if (!block) await anew.reader.acceptBoxFriendRequest(1);
        await settle();

        expect(
          alice.recordOf(5)?.state,
          block ? ContactState.pendingOut : ContactState.friend,
        );
        expect(alice.enc.accountAnchorSync(5), servedKey(anew.searchEntry));
        expect(await keys.isPeerVerified(5), isFalse);
        expect(alice.enc.peersWithChangedIdentity, isEmpty);
        expect(alice.enc.peersWithHeldMessages, isEmpty);
        expect(keys.keyChangeLogOf(5), isEmpty);
      });
    }

    for (final answered in [true, false]) {
      test('and is removed and invited again while the search is out'
          '${answered ? '' : ', which nobody answers'}: they find out, and see '
          'the invitation', () async {
        await bobStartsOver();
        final gate = alice.lookupGate = Completer<void>();
        await alice.endWith(5, block: false);
        await alice.reader.sendBoxFriendRequest(anew.searchEntry);
        if (!answered) alice.answer = (_) => null;
        gate.complete();
        await settle();

        expect(alice.recordOf(5)?.state, ContactState.pendingOut);
        expect(anew.recordOf(1)?.state, ContactState.pendingIn);
      });
    }

    test('and is removed, and invited again under a third key while the search '
        'is out: the key of the invitation stays', () async {
      await bobStartsOver();
      final other = await bobUnderAnotherKey();
      final gate = alice.lookupGate = Completer<void>();
      await alice.endWith(5, block: false);
      await alice.reader.sendBoxFriendRequest(other);
      expect(alice.enc.accountAnchorSync(5), servedKey(other));

      gate.complete();
      await settle();

      expect(alice.enc.accountAnchorSync(5), servedKey(other));
      expect(alice.recordOf(5)?.state, ContactState.pendingOut);
    });

    /// Decision 112: a blocked account's key never moves.
    test('and is removed, and blocked while the search is out: no key moves, '
        'and the new phone is not told', () async {
      await bobStartsOver();
      final pinned = alice.enc.accountAnchorSync(5);
      final gate = alice.lookupGate = Completer<void>();
      await alice.endWith(5, block: false);
      await alice.store.update(
        5,
        (_) => const ContactRecord(
          userId: 5,
          username: 'bob',
          tag: '0005',
          state: ContactState.blocked,
        ),
      );

      gate.complete();
      await settle();

      expect(alice.enc.accountAnchorSync(5), pinned);
      expect(anew.recordOf(1)?.state, ContactState.friend);
      expect(alice.recordOf(5)?.state, ContactState.blocked);
      expect(held(), isEmpty);
      expect(
        E2ePersistentDiag.entries.lastWhere(
          (e) => e.contains('BOX_LATE_GOODBYE'),
        ),
        contains('blocked'),
      );
    });
  });

  /// A held frame may be somebody else's: whoever knows the address Bob writes
  /// to can put one there under a key of their own, and he changed no phone.
  group('a friend in whose name somebody else wrote (#381)', () {
    late Map<String, dynamic> real;

    Future<void> claimed() async {
      await befriend();
      real = bob.searchEntry;
      final copy = bob.recordOf(1)!.toBackupJson();
      await asBob((forger) async {
        await forger.store.update(1, (_) => ContactRecord.fromJson(copy));
        forger.session.handOffTo(1);
      });
      await settleUntil(() => alice.enc.peersWithHeldMessages.contains(5));
      expect(alice.enc.peersWithHeldMessages, contains(5));
      alice.answer = (_) => [real];
    }

    for (final (what, answers) in [
      ('the search names the key we know', true),
      ('nobody answers the search', false),
    ]) {
      test('is removed, and $what: they find out', () async {
        await claimed();
        if (!answers) alice.answer = (_) => null;
        final pinned = alice.enc.accountAnchorSync(5);

        await alice.endWith(5, block: false);
        await settle();

        expect(bob.recordOf(1), isNull);
        expect(alice.enc.accountAnchorSync(5), pinned);
      });
    }

    /// Decision 52: the record that says how they were met is gone while the
    /// goodbye is on its way.
    test('is removed while their session is due for a rebuild: the server is '
        'asked for no keys by their number', () async {
      await claimed();
      alice.enc.markSessionRebuild(5);

      await alice.endWith(5, block: false);
      await settle();

      expect(alice.namedToServer(5), isEmpty);
    });

    test('is removed and invited again while the search is out: their yes '
        'counts at once', () async {
      await claimed();
      alice.lookupGate = Completer<void>();
      await alice.endWith(5, block: false);
      await settle();
      await alice.reader.sendBoxFriendRequest(real);
      await settle();
      await bob.reader.acceptBoxFriendRequest(1);
      await settle();

      expect(alice.recordOf(5)?.state, ContactState.friend);
      alice.lookupGate!.complete();
      await settle();
      expect(alice.recordOf(5)?.state, ContactState.friend);
      await bob.sendText(1, 'here again');
      await settle();
      expect(await alice.textsFrom(5), ['here again']);
    });
  });

  /// The box answers a delete when it likes, up to 15 s and more. Once the
  /// goodbyes are out, an end does not wait for it, and touches nothing that
  /// stands for the person by then.
  group('a friendship ends while the box is slow (#381):', () {
    late List<EmittedFrame> asked;
    late Object? Function(FakeBoxSocket, EmittedFrame) inner;
    late String queue;

    setUp(() async {
      await befriend();
      queue = alice.recordOf(5)!.queues.single.rid;
      asked = [];
      inner = box.sockets.respond!;
      box.sockets.respond = (socket, f) {
        if (f.event != 'deleteQueue' || !identical(socket, alice.socket)) {
          return inner(socket, f);
        }
        asked.add(f);
        return null;
      };
    });

    Future<void> boxAnswers() async {
      box.sockets.respond = inner;
      for (final f in asked) {
        f.answer(inner(alice.socket, f));
      }
      await settle();
    }

    Future<List<String>> owed() async => [
      for (final q in await alice.store.owedQueueDeletes()) q.rid,
    ];

    test(
      'it is over at once, and the queue goes when the box answers',
      () async {
        var over = false;
        unawaited(alice.endWith(5, block: false).then((_) => over = true));
        await settle();
        expect(over, isTrue);
        expect(alice.recordOf(5), isNull);
        expect(await owed(), [queue]);

        await boxAnswers();
        expect(_queuesDeletedBy(alice), {queue});
        expect(await owed(), isEmpty);
      },
    );

    test('an invitation of theirs that comes meanwhile stays', () async {
      unawaited(alice.endWith(5, block: false));
      await settle();
      expect(bob.recordOf(1), isNull);
      await bob.reader.sendBoxFriendRequest(alice.searchEntry);
      await settle();
      expect(alice.recordOf(5)?.state, ContactState.pendingIn);

      await boxAnswers();
      expect(alice.recordOf(5)?.state, ContactState.pendingIn);
    });

    test('a block written meanwhile stays, and the queue is still owed when '
        'the box could not delete it', () async {
      unawaited(alice.endWith(5, block: false));
      await settle();
      await alice.store.update(
        5,
        (_) => const ContactRecord(
          userId: 5,
          username: 'bob',
          tag: '0005',
          state: ContactState.blocked,
        ),
      );
      box.sockets.respond = inner;
      for (final f in asked) {
        f.answer({'ok': false, 'code': 'busy'});
      }
      await settle();

      expect(alice.recordOf(5)?.state, ContactState.blocked);
      expect(await owed(), [queue]);
    });

    test('a second one ends meanwhile: its queue goes too, without another '
        'connection', () async {
      final other = ContactQueue(
        rid: boxB64(List.filled(kBoxRidBytes, 1)),
        sid: boxB64(List.filled(32, 2)),
        nid: 'n',
        authPriv: alice.recordOf(5)!.queues.single.authPriv,
        sealPriv: 'sp',
        sealPub: 'p',
      );
      await alice.store.update(
        6,
        (_) => ContactRecord(
          userId: 6,
          username: 'carol',
          tag: '0006',
          state: ContactState.friend,
          queues: [other],
        ),
      );
      unawaited(alice.session.endBoxFriendship(5, block: false));
      await settle();
      unawaited(alice.session.endBoxFriendship(6, block: false));
      await settle();

      await boxAnswers();
      expect(_queuesDeletedBy(alice), {queue, other.rid});
    });

    test('one ends while a pass that finds nothing owed still reads: its queue '
        'goes too, without another connection', () async {
      await alice.store.update(
        6,
        (_) => const ContactRecord(
          userId: 6,
          username: 'carol',
          tag: '0006',
          state: ContactState.friend,
        ),
      );
      // Carol has no queue. Once her record is gone, the next read is the one
      // of the pass her end starts.
      final read = Completer<void>();
      alice.kv.onEvery = () {
        if (alice.kv.containsKey(ContactStore.recordKey(1, 6))) return;
        alice.kv
          ..onEvery = null
          ..snapshotGate = read;
      };
      await alice.session.endBoxFriendship(6, block: false);
      await settle();
      expect(alice.kv.snapshotGate, isNull, reason: 'the pass reads');

      await alice.session.endBoxFriendship(5, block: false);
      read.complete();
      await settle();

      expect(asked, hasLength(1));
      await boxAnswers();
      expect(await owed(), isEmpty);
    });
  });

  test(
    'what still waited of a friendship that ended moves nothing in the next '
    'one: no goodbye ends it, no handoff changes the address (#381)',
    () async {
      await befriend();
      final old = bob.recordOf(1)!.queues.single.rid;
      await alice.endWith(5, block: false);
      await settle();
      expect(bob.recordOf(1), isNull);
      await befriend();
      final address = bob.recordOf(1)!.outbound.single.sid;
      expect(bob.recordOf(1)!.queues.single.rid, isNot(old));

      for (final json in [
        E2eEnvelope.buildGoodbye(),
        E2eEnvelope.buildQueueHandoff(
          sid: boxB64(List.filled(32, 7)),
          sealPub: boxB64(List.filled(32, 8)),
        ),
      ]) {
        expect(
          await bob.reader.consumeBoxEntry(
            await waited(alice, bob, old, jsonEncode(json)),
            bob.recordOf(1),
          ),
          isTrue,
        );
      }

      expect(bob.recordOf(1)?.state, ContactState.friend);
      expect(bob.recordOf(1)!.outbound.single.sid, address);
      await bob.sendText(1, 'still here');
      await settle();
      expect(await alice.textsFrom(5), ['still here']);
    },
  );

  /// An end waits for the network before it writes, up to 15 s for each
  /// device. Here it waits until [goodbyesGo].
  group('while the goodbyes of our own end hang (#468),', () {
    final held = <EmittedFrame>[];
    late Object? Function(FakeBoxSocket, EmittedFrame) inner;

    setUp(() async {
      await befriend();
      held.clear();
      inner = box.sockets.respond!;
      box.sockets.respond = (socket, f) {
        if (f.event != 'send' || !identical(socket, alice.socket)) {
          return inner(socket, f);
        }
        held.add(f);
        return null;
      };
    });

    Future<void> goodbyesGo() async {
      expect(held, isNotEmpty);
      box.sockets.respond = inner;
      for (final f in held) {
        f.answer(inner(alice.socket, f));
      }
      await settle();
    }

    test('they end it and ask again: a removal leaves the new invitation '
        'alone', () async {
      unawaited(alice.endWith(5, block: false));
      await settle();
      await bob.endWith(1, block: false);
      await settle();
      expect(alice.recordOf(5), isNull);
      await bob.reader.sendBoxFriendRequest(alice.searchEntry);
      await settle();
      expect(alice.recordOf(5)?.state, ContactState.pendingIn);

      await goodbyesGo();

      expect(alice.recordOf(5)?.state, ContactState.pendingIn);
    });

    test('they end it: a block holds all the same', () async {
      unawaited(alice.endWith(5, block: true));
      await settle();
      await bob.endWith(1, block: false);
      await settle();
      expect(alice.recordOf(5), isNull);

      await goodbyesGo();

      expect(alice.recordOf(5)?.state, ContactState.blocked);
      expect(alice.recordOf(5)?.username, 'bob');
    });

    test('another device of ours blocks them: a removal does not take it '
        'back', () async {
      unawaited(alice.endWith(5, block: false));
      await settle();
      await alice.session.endBoxFriendship(5, block: true);
      await settle();

      await goodbyesGo();

      expect(alice.recordOf(5)?.state, ContactState.blocked);
    });
  });

  /// The app can end after any write of an end. What lies on the disk then has
  /// to lead to the same end at the next start: a goodbye is read again, and
  /// counts only by the queue it came on. And no queue the box still has may be
  /// forgotten: its only key lies on the record, or in the row of what is owed.
  for (final (how, answers) in [
    ('the box deletes every queue', [true, true]),
    ('the box deletes the first queue only', [true, false]),
    ('the box deletes none', [false, false]),
  ]) {
    for (final block in [false, true]) {
      test('an end cut off after any of its writes is still the end, '
          '${block ? 'a block' : 'a removal'}, $how (#381)', () async {
        await befriend();
        final first = bob.recordOf(1)!.queues.single;
        final second = ContactQueue(
          rid: boxB64(List.filled(kBoxRidBytes, 1)),
          sid: boxB64(List.filled(32, 2)),
          nid: 'n',
          authPriv: first.authPriv,
          sealPriv: first.sealPriv,
          sealPub: first.sealPub,
        );
        await bob.store.update(
          1,
          (r) => r!.copyWith(queues: [first, second]),
        );
        final gone = <String>{};
        final inner = box.sockets.respond!;
        final deletes = [...answers];
        box.sockets.respond = (socket, f) {
          if (f.event != 'deleteQueue') return inner(socket, f);
          if (!deletes.removeAt(0)) return {'ok': false, 'code': 'busy'};
          gone.add(f.frame['rid']! as String);
          return {'ok': true};
        };
        final cuts = [(bob.kv.copy(), <String>{})];
        bob.kv.onEvery = () => cuts.add((bob.kv.copy(), {...gone}));

        await bob.session.endBoxFriendship(1, block: block);
        bob.kv.onEvery = null;

        expect(cuts.length, greaterThan(2));
        for (final (kv, deleted) in cuts) {
          final store = ContactStore(
            open: () async => kv,
            lock: <T>(_, action) => action(),
            accepts: (_) => true,
          );
          await store.open(5);
          Future<Set<String>> held() async => {
            for (final q in store.byUserId(1)?.queues ?? <ContactQueue>[])
              q.rid,
            for (final q in await store.owedQueueDeletes()) q.rid,
          };
          final left = {first.rid, second.rid}.difference(deleted);
          expect(await held(), containsAll(left));

          if (store.byUserId(1)?.state == ContactState.friend) {
            expect(deleted, isEmpty, reason: 'the goodbye is read again');
            expect(store.byUserId(1)!.holdsQueue(first.rid), isTrue);
          } else {
            expect(await BoxFirstContact(store: store).letQueuesGo(), isTrue);
            expect(
              store.byUserId(1)?.state,
              block ? ContactState.blocked : null,
            );
            expect(await held(), containsAll(left));
          }
          store.close();
        }
      });
    }
  }

  test('what cannot be read of a friendship that ended goes, once they are '
      'asked again (#381)', () async {
    await befriend();
    final old = alice.recordOf(5)!.queues.single.rid;
    await alice.endWith(5, block: false);
    await alice.reader.sendBoxFriendRequest(bob.searchEntry);
    await settle();
    expect(alice.recordOf(5)?.state, ContactState.pendingOut);

    expect(
      await alice.reader.consumeBoxEntry(
        BoxInboxEntry(
          rid: old,
          id: 'unreadable',
          localId: 9901,
          peerUserId: 5,
          senderDeviceId: 1,
          signal: '2:AQID',
          receivedAt: DateTime.now().toUtc(),
          acked: true,
        ),
        alice.recordOf(5),
      ),
      isTrue,
    );
  });

  test('both asked at once and one request came late: when they remove us it '
      'is no new invitation (#381)', () async {
    final (toBob, toAlice) = (bob.searchEntry, alice.searchEntry);
    final requests = bob.store.requestQueue!.sid;
    final inner = box.sockets.respond!;
    final late = <void Function()>[];
    box.sockets.respond = (socket, f) {
      if (f.event != 'send' || f.frame['sid'] != requests) {
        return inner(socket, f);
      }
      late.add(() => inner(socket, f));
      return {'ok': true};
    };
    await alice.reader.sendBoxFriendRequest(toBob);
    await bob.reader.sendBoxFriendRequest(toAlice);
    await settleUntil(() => bob.recordOf(1)?.state == ContactState.friend);
    box.sockets.respond = inner;
    for (final deliver in late) {
      deliver();
    }
    await settle();
    expect(bob.recordOf(1)?.state, ContactState.friend);

    await alice.endWith(5, block: false);
    await settle();

    expect(bob.recordOf(1), isNull);
  });

  test('an invitation that overtakes the goodbye waits for it and is shown '
      'then (#381)', () async {
    await befriend();
    final old = bob.recordOf(1)!.queues.single.sid;
    final inner = box.sockets.respond!;
    void Function()? goodbye;
    box.sockets.respond = (socket, f) {
      if (f.event != 'send' || f.frame['sid'] != old) return inner(socket, f);
      goodbye = () => inner(socket, f);
      return {'ok': true};
    };
    await alice.endWith(5, block: false);
    await alice.reader.sendBoxFriendRequest(bob.searchEntry);
    await settle();
    expect(bob.recordOf(1)?.state, ContactState.friend);

    goodbye!();
    await settle();

    expect(bob.recordOf(1)?.state, ContactState.pendingIn);
    expect(alice.recordOf(5)?.state, ContactState.pendingOut);
    expect(
      await bob.reader.acceptBoxFriendRequest(1),
      FirstContactAccept.accepted,
      reason: 'it was opened to compare it, and can be opened again',
    );
    await settle();
    expect(alice.recordOf(5)?.state, ContactState.friend);
  });

  test("an invitation in a friend's name that no goodbye explains ends "
      'nothing, says nothing and holds up no later message (#381)', () async {
    await befriend();
    await alice.sendText(5, 'before');
    await settle();
    final chat = bob.recordOf(1)!.chatId!;
    final unread = bob.chats.getUnreadCount(chat);
    await alice.session.deliverRequest(
      bob.searchEntryAddress,
      BoxFrame(
        kind: BoxFrameKind.preKey,
        senderDeviceId: 1,
        senderUserId: 1,
        signal: Uint8List.fromList(List.filled(300, 7)),
        carriedClaim: BoxFirstContact.encodeClaim((
          username: 'alice',
          tag: '0001',
        )),
      ).encode(),
    );
    await settle();
    expect(bob.store.pendingInbox, hasLength(1));
    expect(bob.chats.getUnreadCount(chat), unread);

    await alice.sendText(5, 'after');
    await settle();

    expect(bob.recordOf(1)?.state, ContactState.friend);
    expect(await bob.textsFrom(1), ['before', 'after']);
    expect(bob.store.pendingInbox, hasLength(1));
  });

  test('somebody we removed can be asked again, also while the box still holds '
      'the queue they had', () async {
    await befriend();
    final inner = box.sockets.respond!;
    box.sockets.respond = (s, f) =>
        s == alice.socket && f.event == 'deleteQueue'
        ? {'ok': false, 'code': 'internal'}
        : inner(s, f);
    await alice.endWith(5, block: false);
    await settle();
    expect(alice.recordOf(5), isNull);

    await befriend();
  });

  test('a former contact an older build left with its queue: asked again they '
      'get another queue, and the old one is deleted', () async {
    await befriend();
    final old = alice.recordOf(5)!.queues.single;
    await alice.store.update(
      5,
      (r) => r!.copyWith(state: ContactState.former, outbound: const []),
    );

    expect(
      await alice.reader.sendBoxFriendRequest(bob.searchEntry),
      FirstContactSend.sent,
    );

    expect(alice.recordOf(5)!.queues.map((q) => q.rid), isNot([old.rid]));
    expect(alice.recordOf(5)!.queues, hasLength(1));
    expect(await _queuesOwedBy(alice), [old.rid]);
  });

  for (final boxMade in [true, false]) {
    test('a former contact an older build left with its queue, '
        '${boxMade ? 'box-made' : 'from before the box'}, goes with the next '
        'box that is ready, and the queue with it', () async {
      await befriend();
      final old = alice.recordOf(5)!.queues.single;
      await alice.store.update(
        5,
        (r) => r!.copyWith(
          state: ContactState.former,
          outbound: const [],
          clearBoxOrigin: !boxMade,
        ),
      );

      alice.boxGoes();
      await alice.boxComes();
      await settle();

      expect(alice.recordOf(5), isNull);
      expect(_queuesDeletedBy(alice), contains(old.rid));
      expect(await _queuesOwedBy(alice), isEmpty);
    });
  }

  test('asking again is refused when another key is served for the person by '
      'then', () async {
    await alice.reader.sendBoxFriendRequest(bob.searchEntry);
    await settle();
    final key = await alice.enc.encryptionService.peerTofuIdentityBase64(5);
    final other = _Side(9, 'bob', _RoutingBox());
    await other.start();
    addTearDown(other.session.dispose);

    expect(
      await alice.reader.sendBoxFriendRequest({
        ...other.searchEntry,
        'id': 5,
        'tag': bob.tag,
      }),
      FirstContactSend.failed,
    );

    expect(await alice.enc.encryptionService.peerTofuIdentityBase64(5), key);
  });

  test('a request that one of two devices does not take is sent all the same: '
      'the other one has it', () async {
    final second = _PlayedQueue(8);
    box.full.add(second.sid);

    expect(
      await alice.reader.sendBoxFriendRequest(
        await bob.searchEntryWith(2, second),
      ),
      FirstContactSend.sent,
    );
    await settle();

    expect(alice.recordOf(5)?.state, ContactState.pendingOut);
    expect(bob.recordOf(1)?.state, ContactState.pendingIn);
  });

  for (final (what, fails) in <(String, void Function(_Side))>[
    (
      'keep the list served',
      (side) => side.enc.onAdopted = () async => throw StateError('no storage'),
    ),
    (
      'open the request',
      (side) => side.enc.decryptGate = Completer<void>()
        ..future.ignore()
        ..completeError(StateError('no storage')),
    ),
    ('keep the friend', (side) => side.kv.refusesFriend = true),
  ]) {
    test('an accept that cannot $what now leaves the request to the next '
        'one', () async {
      await alice.reader.sendBoxFriendRequest(bob.searchEntry);
      await settle();
      final opened = bob.recordOf(1)!.boxOrigin!.kept.single.localId;
      bob.answer = (_) => [alice.searchEntry];
      bob.enc.replaysRemoved.clear();
      fails(bob);

      expect(
        await bob.reader.acceptBoxFriendRequest(1),
        FirstContactAccept.failed,
      );
      expect(bob.recordOf(1)?.state, ContactState.pendingIn);
      expect(bob.enc.replaysRemoved, isEmpty);

      expect(
        await bob.reader.acceptBoxFriendRequest(1),
        FirstContactAccept.accepted,
      );
      expect(
        bob.enc.replaysRemoved,
        [opened],
        reason: 'its opened text was kept for a second accept only',
      );
    });
  }

  test('their yes that cannot be kept now is read again', () async {
    await alice.reader.sendBoxFriendRequest(bob.searchEntry);
    await settle();
    bob.answer = (_) => [alice.searchEntry];
    alice.kv.refusesFriend = true;
    await bob.reader.acceptBoxFriendRequest(1);
    await settle();
    expect(alice.kv.refusesFriend, isFalse, reason: 'it was refused once');

    alice.boxGoes();
    await alice.boxComes();

    expect(alice.recordOf(5)?.state, ContactState.friend);
  });

  for (final crossing in [false, true]) {
    test('each has the photo of the other as soon as they are friends'
        '${crossing ? ', also when both asked at once' : ''}', () async {
      // An old upload is made again right before it goes (decision 138).
      _SlowPhotos photosOf(_Side side) {
        final photos = _SlowPhotos(
          () => side.store.updateSelfPhoto(
            (_) => (avatar: photoOf(side.userId), pending: false),
          ),
        );
        side.reader.boxLinks.wire(profilePhotos: photos);
        return photos;
      }

      final (hers, his) = (photosOf(alice), photosOf(bob));

      await (crossing ? askEachOther() : befriend());

      expect(alice.recordOf(5)?.avatar, photoOf(5));
      expect(hers.fetched, [photoOf(5)]);
      expect(bob.recordOf(1)?.avatar, photoOf(1));
      expect(his.fetched, [photoOf(1)]);
    });
  }

  for (final (crossing, who) in [
    (false, 'only the one who asked hears'),
    (true, 'when both asked at once, each hears'),
  ]) {
    test('$who that the other accepted', () async {
      final heard = <int, List<bool>>{1: [], 5: []};
      for (final side in [alice, bob]) {
        side.reader.onBoxFriendshipMade = (_, {required outgoing}) =>
            heard[side.userId]!.add(outgoing);
      }

      await (crossing ? askEachOther() : befriend());

      expect(heard, {
        1: [true],
        5: [crossing],
      });
    });
  }

  test('both can write as soon as they are friends', () async {
    await befriend();

    for (final (side, peer) in [(bob, 1), (alice, 5)]) {
      final chat = localConversationIdFor(peer);
      side.chats.openConversation(chat);
      side.reader
        ..setActiveConversationIdForTest(chat)
        ..sendMessage('from ${side.name}');
      await settle();
    }

    expect(await alice.textsFrom(5), ['from bob']);
    expect(await bob.textsFrom(1), ['from alice']);
  });

  /// The chat has the same id when the two are friends again.
  group('a friendship ends while their chat is open here:', () {
    for (final (who, ends) in <(String, Future<void> Function())>[
      ('we remove them', () => alice.endWith(5, block: false)),
      ('they remove us', () => bob.endWith(1, block: false)),
    ]) {
      for (final edit in [true, false]) {
        test('$who, and what stood typed there is gone with the '
            '${edit ? 'edit' : 'quote'}, also when we are friends '
            'again', () async {
          await befriend();
          final chat = localConversationIdFor(5);
          alice.chats.openConversation(chat);
          alice.reader
            ..setActiveConversationIdForTest(chat)
            ..sendMessage('ours');
          await settle();
          final ours = alice.reader.messages.single;
          alice.chats.keepTypedText(chat, 'half a sentence');
          if (edit) {
            alice.reader.beginEditMessage(ours);
            alice.chats.keepTypedText(chat, 'ours, changed');
            expect(alice.chats.typedText(chat), 'ours, changed');
          } else {
            alice.reader.setReplyingTo(ours);
            expect(alice.reader.replyingToMessage, isNotNull);
          }

          await ends();
          await settle();
          expect(alice.recordOf(5), isNull);
          await befriend();
          expect(alice.recordOf(5)?.chatId, chat);
          alice.chats.openConversation(chat);
          alice.reader.setActiveConversationIdForTest(chat);

          expect(alice.chats.typedText(chat), isEmpty);
          expect(alice.chats.editedIn(chat), isNull);
          expect(alice.reader.replyingToMessage, isNull);
        });
      }
    }
  });

  test('a request that came in is shown at once', () async {
    final shown = <ContactState?>[];
    bob.reader.onBoxContactsChanged = () => shown.add(bob.recordOf(1)?.state);

    await alice.reader.sendBoxFriendRequest(bob.searchEntry);
    await settle();

    expect(shown, [ContactState.pendingIn]);
  });

  test('a request of ours is shown as soon as it is out, and the screen is '
      'told that they accepted', () async {
    final shown = <ContactState?>[];
    final told = <ContactState?>[];
    alice.reader
      ..onBoxContactsChanged = (() => shown.add(alice.recordOf(5)?.state))
      ..addListener(() => told.add(alice.recordOf(5)?.state));

    await befriend();

    expect(shown, [ContactState.pendingOut, ContactState.friend]);
    // Once for the friendship, once for the daily sign of life to our own
    // devices, which the refreshed device lists start.
    expect(told, [ContactState.friend, ContactState.friend]);
  });

  /// Alice's device reads [copy], the word of her device 3 in the own queue.
  Future<bool> read(Map<String, dynamic> copy) {
    alice.enc.plaintextOf = jsonEncode(copy);
    return alice.reader.consumeBoxEntry(
      BoxInboxEntry(
        rid: 'self-rid',
        id: 'copy',
        localId: 9500,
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

  /// That word, of [type], about Bob as a search serves him now.
  Map<String, dynamic> relayed(String type, {String? offered}) =>
      E2eEnvelope.buildFriendRelay(
        type,
        FirstContactPeer.fromSearchEntry(bob.searchEntry)!.toSiblingJson(),
        offered: offered,
      );

  /// Her device 3 was off and only now passes on that Bob accepted [request].
  Future<void> lateWord(String request) async {
    await read(relayed(E2eEnvelope.typeFriendAccepted, offered: request));
    alice.enc.plaintextOf = null;
  }

  /// Both asked at once: Bob took hers for a yes, and his own came to her when
  /// they were friends already.
  Future<void> bothAskedAndHisCameLate() async {
    final (toBob, toAlice) = (bob.searchEntry, alice.searchEntry);
    final requests = alice.store.requestQueue!.sid;
    final inner = box.sockets.respond!;
    final late = <void Function()>[];
    box.sockets.respond = (socket, f) {
      // His request alone; his queue for her goes the same way.
      if (f.event != 'send' || f.frame['sid'] != requests || late.isNotEmpty) {
        return inner(socket, f);
      }
      late.add(() => inner(socket, f));
      return {'ok': true};
    };
    await Future.wait([
      alice.reader.sendBoxFriendRequest(toBob),
      bob.reader.sendBoxFriendRequest(toAlice),
    ]);
    await settleUntil(() => alice.recordOf(5)?.state == ContactState.friend);
    box.sockets.respond = inner;
    late.single();
    await settle();
    expect(alice.recordOf(5)?.state, ContactState.friend);
    expect(alice.session.firstContact.waiting(5), hasLength(1));
  }

  test('both asked at once and theirs came late: removed and invited again, '
      'that old request is no yes (#381)', () async {
    await bothAskedAndHisCameLate();
    final old = alice.session.firstContact.waiting(5).single.localId;

    await alice.endWith(5, block: false);
    expect(alice.enc.replaysRemoved, contains(old), reason: 'its plaintext');
    await alice.reader.sendBoxFriendRequest(bob.searchEntry);
    await settle();

    expect(alice.recordOf(5)?.state, ContactState.pendingOut);
  });

  test('both asked at once and theirs came late: removed and invited again on '
      'another device of ours, that old request is no yes (#381)', () async {
    await alice.alsoOn(3, _PlayedQueue(9));
    await bothAskedAndHisCameLate();

    await read(E2eEnvelope.buildGoodbye(sentTo: 5));
    await read(relayed(E2eEnvelope.typeFriendRequestSent));
    alice.enc.plaintextOf = null;
    alice.session.offerAgain(5);
    await settle();

    expect(alice.recordOf(5)?.state, ContactState.pendingOut);
  });

  group('another device of ours, opened late, says that somebody accepted '
      '(#381),', () {
    /// The queues our requests offered, the first and the one after the end.
    final (first, second) = (_PlayedQueue(7), _PlayedQueue(8));

    Future<void> accepted(_PlayedQueue of) => read(
      relayed(
        E2eEnvelope.typeFriendAccepted,
        offered: boxQueueName(of.sid),
      ),
    );

    Future<void> asked(_PlayedQueue with_) => read(
      relayed(
        E2eEnvelope.typeFriendRequestSent,
        offered: boxQueueName(with_.sid),
      ),
    );

    setUp(() async {
      await alice.alsoOn(3, _PlayedQueue(9));
      await asked(first);
    });

    test('and names the request that stands here: a friend', () async {
      await accepted(first);

      expect(alice.recordOf(5)?.state, ContactState.friend);
    });

    test('and we have removed them since: no friend', () async {
      await accepted(first);
      await read(E2eEnvelope.buildGoodbye(sentTo: 5));

      for (var i = 0; i < 2; i++) {
        await accepted(first);
        expect(alice.recordOf(5), isNull);
      }
    });

    test(
      'and we have removed them since, and the row of that was written over '
      'by an older build, which knows no names: a friend, as before',
      () async {
        await accepted(first);
        await read(E2eEnvelope.buildGoodbye(sentTo: 5));
        final row = ContactStore.friendLookupKey(1);
        final book =
            jsonDecode(alice.kv.getString(row)!) as Map<String, dynamic>;
        expect(book.remove('over'), isNotNull);
        await alice.kv.setString(row, jsonEncode(book));
        alice
          ..nextKv = alice.kv
          ..store.close();
        await alice.store.open(1);

        await accepted(first);

        expect(alice.recordOf(5)?.state, ContactState.friend);
      },
    );

    test('and we have blocked and unblocked them since: no friend', () async {
      await accepted(first);
      alice.enc.plaintextOf = null;
      await alice.endWith(5, block: true);
      expect(alice.recordOf(5)?.state, ContactState.blocked);
      await alice.store.remove(5);

      await accepted(first);

      expect(alice.recordOf(5), isNull);
    });

    test('and we have removed them and asked them again since: that one still '
        'waits for its answer', () async {
      await accepted(first);
      await read(E2eEnvelope.buildGoodbye(sentTo: 5));
      await asked(second);

      await accepted(first);
      expect(alice.recordOf(5)?.state, ContactState.pendingOut);

      await accepted(second);
      expect(alice.recordOf(5)?.state, ContactState.friend);
    });

    test('and we have removed them since and they asked us again: their '
        'invitation still waits for our answer', () async {
      await accepted(first);
      await read(E2eEnvelope.buildGoodbye(sentTo: 5));
      alice.enc.plaintextOf = null;
      await bob.reader.sendBoxFriendRequest(alice.searchEntry);
      await settle();
      expect(alice.recordOf(5)?.state, ContactState.pendingIn);

      await accepted(first);
      expect(alice.recordOf(5)?.state, ContactState.pendingIn);
    });

    /// The word for an accept of THEIR invitation, and an older build's.
    test('and names none: a friend, also when we had removed them', () async {
      await accepted(first);
      await read(E2eEnvelope.buildGoodbye(sentTo: 5));
      alice.enc.plaintextOf = null;
      await bob.reader.sendBoxFriendRequest(alice.searchEntry);
      await settle();
      expect(alice.recordOf(5)?.state, ContactState.pendingIn);

      await read(relayed(E2eEnvelope.typeFriendAccepted));
      expect(alice.recordOf(5)?.state, ContactState.friend);
    });

    test('and we asked them again before this one knew of the end: a friend '
        'once they accept', () async {
      await accepted(first);
      await asked(second);
      await read(E2eEnvelope.buildGoodbye(sentTo: 5));

      await accepted(second);
      expect(alice.recordOf(5)?.state, ContactState.friend);
    });

    test('and their own invitation came here before the word that we asked: a '
        'friend, also when we had removed them once', () async {
      await accepted(first);
      await read(E2eEnvelope.buildGoodbye(sentTo: 5));
      alice.enc.plaintextOf = null;
      await bob.reader.sendBoxFriendRequest(alice.searchEntry);
      await settle();
      expect(alice.recordOf(5)?.state, ContactState.pendingIn);
      await asked(second);

      await accepted(second);
      expect(alice.recordOf(5)?.state, ContactState.friend);
    });

    test(
      'and names the first of two that nobody took back: a friend',
      () async {
        await asked(second);

        await accepted(first);
        expect(alice.recordOf(5)?.state, ContactState.friend);
      },
    );
  });

  for (final (how, both) in [('they accepted', false), ('both asked', true)]) {
    test('asked on this device, $how, removed: another device of ours, opened '
        'late, brings them back with neither (#381)', () async {
      await alice.alsoOn(3, _PlayedQueue(9));
      final toAlice = alice.searchEntry;
      await alice.reader.sendBoxFriendRequest(bob.searchEntry);
      final offered = alice.recordOf(5)!.queues.single.sid;
      final ours = boxQueueName(offered)!;
      final inner = box.sockets.respond!;
      if (both) {
        // Nothing comes on the queue she offered: his request alone is the yes.
        box.sockets.respond = (socket, f) =>
            f.event == 'send' && f.frame['sid'] == offered
            ? {'ok': true}
            : inner(socket, f);
        await bob.reader.sendBoxFriendRequest(toAlice);
      } else {
        await settle();
        bob.answer = (_) => [toAlice];
        await bob.reader.acceptBoxFriendRequest(1);
      }
      await settle();
      box.sockets.respond = inner;
      expect(alice.recordOf(5)?.state, ContactState.friend);

      await alice.endWith(5, block: false);
      await lateWord(ours);

      expect(alice.recordOf(5), isNull);
    });
  }

  test('another device of ours says that somebody accepted a request this one '
      'never heard of: a friend, and once removed not again by the same word '
      '(#381)', () async {
    await alice.alsoOn(3, _PlayedQueue(9));
    final request = boxQueueName(_PlayedQueue(7).sid)!;

    await lateWord(request);
    expect(alice.recordOf(5)?.state, ContactState.friend);

    await alice.endWith(5, block: false);
    await lateWord(request);
    expect(alice.recordOf(5), isNull);
  });

  test('they ask while another device of ours asked them: this one waits for '
      'its word (#381)', () async {
    await alice.alsoOn(3, _PlayedQueue(9));
    await read(relayed(E2eEnvelope.typeFriendRequestSent));
    alice.enc.plaintextOf = null;

    await bob.reader.sendBoxFriendRequest(alice.searchEntry);
    await settle();
    expect(alice.recordOf(5)?.state, ContactState.pendingOut);

    await read(relayed(E2eEnvelope.typeFriendAccepted));
    alice.enc.plaintextOf = null;
    await settle();
    expect(alice.recordOf(5)?.state, ContactState.friend);
    expect(
      alice.store.pendingInbox,
      isEmpty,
      reason: 'answered on device 3: it waits for nothing here',
    );
  });

  /// The other device, 3, removed Bob and asked him again; he has not heard of
  /// either, and hands this device his queue as a friend does: he names the
  /// queue he had of that device, not the one it offered him now.
  test('invited again on another device of ours, somebody who only hands his '
      'queue over accepted nothing (#381)', () async {
    await alice.alsoOn(3, _PlayedQueue(9));
    await befriend();
    await read(E2eEnvelope.buildGoodbye(sentTo: 5));
    await read(
      relayed(
        E2eEnvelope.typeFriendRequestSent,
        offered: boxQueueName(_PlayedQueue(8).sid),
      ),
    );
    alice.enc.plaintextOf = null;
    expect(alice.recordOf(5)?.state, ContactState.pendingOut);

    final old = _PlayedQueue(7);
    await bob.store.update(
      1,
      (r) => r!.copyWith(
        outbound: [
          ContactOutbound(
            peerDeviceId: 3,
            sid: old.sid,
            sealPub: old.sealPub,
            idk: r.outbound.first.idk,
          ),
        ],
        queues: [for (final q in r.queues) q.withoutHandoffState()],
      ),
    );
    bob.session.handOffTo(1);
    await settle();

    expect(alice.recordOf(5)?.state, ContactState.pendingOut);
    expect(
      bob.recordOf(1)?.state,
      ContactState.friend,
      reason: 'no goodbye: one who just accepted hands over the same way',
    );
  });

  group('invited on another device of ours, which is closed when they accept '
      '(#381),', () {
    /// The queue that device offered; Bob has its address once he accepted.
    final offered = _PlayedQueue(8);
    final third = _PlayedQueue(9);

    /// Bob is asked there and says yes to it: he holds that queue, and hands
    /// this device his own over its public one. [between]: after we asked.
    Future<void> askedAndAccepted({Future<void> Function()? between}) async {
      await alice.alsoOn(3, third);
      alice.enc.plaintextOf = jsonEncode(
        E2eEnvelope.buildFriendRelay(
          E2eEnvelope.typeFriendRequestSent,
          FirstContactPeer.fromSearchEntry(bob.searchEntry)!.toSiblingJson(),
          offered: boxQueueName(offered.sid),
        ),
      );
      await alice.reader.consumeBoxEntry(
        BoxInboxEntry(
          rid: 'self-rid',
          id: 'asked',
          localId: 9600,
          peerUserId: 1,
          senderDeviceId: 3,
          signal: '2:AQID',
          receivedAt: DateTime.now().toUtc(),
          acked: true,
          viaSelfQueue: true,
        ),
        null,
      );
      alice.enc.plaintextOf = null;
      await between?.call();
      expect(alice.recordOf(5)?.state, ContactState.pendingOut);
      final her = FirstContactPeer.fromSearchEntry(alice.searchEntry)!;
      await bob.enc.adoptServedAccount(
        1,
        identityKey: her.identityKey!,
        authorization: null,
      );
      await bob.store.update(
        1,
        (_) => ContactRecord(
          userId: 1,
          username: 'alice',
          tag: '0001',
          state: ContactState.friend,
          outbound: [
            ContactOutbound(
              peerDeviceId: 3,
              sid: offered.sid,
              sealPub: offered.sealPub,
              idk: her.identityKey,
            ),
          ],
          boxOrigin: ContactBoxOrigin(
            at: DateTime.now().toUtc(),
            addresses: her.addresses,
            bundles: her.servedBundles,
          ),
        ),
      );
    }

    test('they are a friend here too', () async {
      await askedAndAccepted();

      bob.session.handOffTo(1);
      await settle();

      expect(alice.recordOf(5)?.state, ContactState.friend);
      expect(
        [
          for (final frame in await third.frames(box))
            ?E2eEnvelope.offeredQueue(utf8.decode(frame.signal)),
        ],
        [boxQueueName(offered.sid)],
        reason: 'a third device hears which request they accepted',
      );

      await alice.endWith(5, block: false);
      await lateWord(boxQueueName(offered.sid)!);
      expect(alice.recordOf(5), isNull);
    });

    test('and had asked us as well: the end shows no invitation nobody sent, '
        'also when they are on another queue by then', () async {
      await askedAndAccepted(
        between: () async {
          await bob.reader.sendBoxFriendRequest(alice.searchEntry);
          await settle();
        },
      );
      bob.session.handOffTo(1);
      await settle();
      expect(alice.recordOf(5)?.state, ContactState.friend);
      expect(alice.session.firstContact.waiting(5), hasLength(1));
      final moved = _PlayedQueue(7);
      expect(
        await alice.session.takeFriendHandoff(
          5,
          1,
          sid: moved.sid,
          sealPub: moved.sealPub,
          learnedUnder: alice.enc.accountAnchorSync(5),
        ),
        FriendWrite.stored,
      );

      await alice.endWith(5, block: false);
      await settle();

      expect(alice.recordOf(5), isNull);
      expect(alice.store.pendingInbox, isEmpty);
    });

    test('a record an older build wrote over names no queue: this device waits '
        'for the word of the other', () async {
      await askedAndAccepted();
      await alice.store.update(5, (r) {
        final json = r!.toJson();
        (json['box'] as Map<String, dynamic>).remove('offered');
        return ContactRecord.fromJson(json);
      });

      bob.session.handOffTo(1);
      await settle();
      expect(alice.recordOf(5)?.state, ContactState.pendingOut);

      await read(relayed(E2eEnvelope.typeFriendAccepted));
      expect(alice.recordOf(5)?.state, ContactState.friend);
    });

    /// Bob hands this device his queue the way an older build does: it names
    /// nothing he holds.
    Future<void> handsOverAsOlder() async {
      await bob.store.update(1, (r) => r!.copyWith(outbound: const []));
      bob.session.handOffTo(1);
      await settle();
      expect(alice.recordOf(5)?.state, ContactState.pendingOut);
    }

    test('by an older build, which names nothing: once the other device says '
        'so, this one can write to them, their app closed', () async {
      await askedAndAccepted();
      await handsOverAsOlder();
      bob.boxGoes();

      await read(relayed(E2eEnvelope.typeFriendAccepted));
      await settle();
      await alice.sendText(5, 'at once');
      await bob.boxComes();

      expect(await bob.textsFrom(1), ['at once']);
      expect(
        alice.store.pendingInbox.where((e) => e.peerUserId == 5),
        isEmpty,
      );
    });

    test('by an older build: what waits goes when another key is pinned for '
        'them by then', () async {
      await askedAndAccepted();
      await handsOverAsOlder();
      expect(alice.store.pendingInbox, hasLength(1));

      await alice.enc.adoptServedAccount(
        5,
        identityKey: servedKey(await bobUnderAnotherKey()),
        authorization: null,
        replaceStaleAnchor: true,
      );
      await alice.session.drainInboxSettled();

      expect(alice.store.pendingInbox, isEmpty);
      expect(alice.recordOf(5)?.state, ContactState.pendingOut);
    });

    test('and handed over twice before that: the newer queue counts', () async {
      await askedAndAccepted();
      await handsOverAsOlder();
      await bob.store.update(1, (r) => r!.copyWith(queues: const []));
      await handsOverAsOlder();
      bob.boxGoes();

      await read(relayed(E2eEnvelope.typeFriendAccepted));
      await settle();

      expect(
        alice.recordOf(5)!.outbound.single.sid,
        bob.recordOf(1)!.queues.single.sid,
      );
    });

    test('and handed over before that: a forged one in their name that came '
        'later does not push it out', () async {
      await askedAndAccepted();
      await handsOverAsOlder();
      bob.boxGoes();
      final real = alice.store.pendingInbox.single;
      await alice.store.journalDelivery(
        rid: real.rid,
        id: 'forged',
        peerUserId: 5,
        senderDeviceId: 1,
        signal: '3:${base64Encode(List.filled(200, 7))}',
        receivedAt: DateTime.now().toUtc(),
        viaRequestQueue: true,
      );

      await read(relayed(E2eEnvelope.typeFriendAccepted));
      await settle();
      await alice.session.drainInboxSettled();

      expect(
        alice.recordOf(5)!.outbound.single.sid,
        bob.recordOf(1)!.queues.single.sid,
      );
    });

    test(
      'and were a friend before: what they handed over may name a queue of '
      'then, where what we write would be lost: only their next one counts',
      () async {
        await alice.alsoOn(3, _PlayedQueue(9));
        await befriend();
        await read(E2eEnvelope.buildGoodbye(sentTo: 5));
        alice.enc.plaintextOf = null;
        expect(alice.recordOf(5), isNull);
        await askedAndAccepted();
        await handsOverAsOlder();
        expect(alice.store.pendingInbox, isEmpty);
        bob.boxGoes();

        await read(relayed(E2eEnvelope.typeFriendAccepted));
        alice.enc.plaintextOf = null;
        await settle();
        expect(alice.recordOf(5)!.outbound, isEmpty);

        await bob.boxComes();
        await settleUntil(() => alice.recordOf(5)!.outbound.isNotEmpty);
        expect(
          alice.recordOf(5)!.outbound.single.sid,
          bob.recordOf(1)!.queues.single.sid,
        );
      },
    );

    test('and a queue they handed over before the yes does not take the place '
        'of the one that came with it', () async {
      await askedAndAccepted();
      final yes = bob.recordOf(1)!.outbound;
      await handsOverAsOlder();
      await bob.store.update(
        1,
        (r) => r!.copyWith(queues: const [], outbound: yes),
      );
      bob.session.handOffTo(1);
      await settle();

      expect(alice.recordOf(5)?.state, ContactState.friend);
      expect(
        alice.recordOf(5)!.outbound.single.sid,
        bob.recordOf(1)!.queues.single.sid,
      );
    });
  });

  group('their second device hands over before the first one accepts, and is '
      'closed then (#381):', () {
    final queue = _PlayedQueue(6);

    /// Device 2 hands Alice [its], over her public queue.
    Future<void> handsOver(
      _PlayedQueue its, {
      Duration ago = Duration.zero,
    }) async {
      final sealed = await bob.enc.encrypt(
        1,
        jsonEncode(
          E2eEnvelope.buildQueueHandoff(sid: its.sid, sealPub: its.sealPub),
        ),
      );
      await alice.store.journalDelivery(
        rid: alice.store.requestQueue!.rid,
        id: 'from their second device, ${its.sid}',
        peerUserId: 5,
        senderDeviceId: 2,
        signal: sealed,
        receivedAt: DateTime.now().toUtc().subtract(ago),
        viaRequestQueue: true,
      );
      await alice.session.drainInboxSettled();
      expect(alice.recordOf(5)?.state, ContactState.pendingOut);
    }

    /// Alice asked them, and device 2 hands her its queue, [ago] by now.
    Future<void> askedAndHandedOver({Duration ago = Duration.zero}) async {
      await alice.reader.sendBoxFriendRequest(
        await bob.searchEntryWith(2, _PlayedQueue(7)),
      );
      await settle();
      bob.answer = (_) => [alice.searchEntry];
      final her = FirstContactPeer.fromSearchEntry(alice.searchEntry)!;
      await bob.enc.adoptServedAccount(
        1,
        identityKey: her.identityKey!,
        authorization: null,
      );
      await bob.enc.buildSessionFromServedBundle(
        1,
        1,
        her.devices.single.bundle,
      );
      await handsOver(queue, ago: ago);
    }

    Future<void> askedHandedOverAccepted() async {
      await askedAndHandedOver();
      expect(alice.store.pendingInbox, hasLength(1));

      expect(
        await bob.reader.acceptBoxFriendRequest(1),
        FirstContactAccept.accepted,
      );
      await settle();
      expect(alice.recordOf(5)?.state, ContactState.friend);
    }

    /// Whom a message of Alice goes to now, by its box address.
    Future<Set<int>> reached() async {
      final before = (await queue.frames(box)).length;
      final chat = localConversationIdFor(5);
      alice.chats.openConversation(chat);
      alice.reader
        ..setActiveConversationIdForTest(chat)
        ..sendMessage('at once');
      await settle();
      return {
        if ((await bob.textsFrom(1)).contains('at once')) 1,
        if ((await queue.frames(box)).length > before) 2,
      };
    }

    test('both get what we write', () async {
      await bob.alsoOn(2, _PlayedQueue(5));
      await askedHandedOverAccepted();

      expect(await reached(), {1, 2});
      expect(alice.store.pendingInbox, isEmpty);
    });

    test(
      'of two it handed over only the newer one waits, and is taken',
      () async {
        await askedAndHandedOver();
        final newer = _PlayedQueue(4);
        await handsOver(newer);
        expect(alice.store.pendingInbox, hasLength(1));

        await bob.reader.acceptBoxFriendRequest(1);
        await settle();

        expect(alice.recordOf(5)?.state, ContactState.friend);
        expect(
          [
            for (final o in alice.recordOf(5)!.outbound)
              if (o.peerDeviceId == 2) o.sid,
          ],
          [newer.sid],
        );
      },
    );

    test('it waits for no yes that could not come any more', () async {
      await askedAndHandedOver(ago: const Duration(days: 31));

      expect(alice.store.pendingInbox, isEmpty);
    });

    test('it goes with our request', () async {
      await askedAndHandedOver();
      expect(alice.store.pendingInbox, hasLength(1));

      await alice.session.retireFirstContact(5);
      await alice.session.drainInboxSettled();

      expect(alice.recordOf(5), isNull);
      expect(alice.store.pendingInbox, isEmpty);
    });
  });

  /// Program §10 row 16: Alice's device 3 made a first contact and its copy
  /// is still being read here when account 1 signs out and account 7 signs
  /// in. What the read writes then would land in account 7's contacts.
  group('a sibling copy still being read when another account signs in', () {
    setUp(() {
      alice.enc
        ..ownId = 1
        ..ownLive = [1, 3];
    });

    /// The same install under account 7: the one contact store re-opened,
    /// account 1's session and links left in place, as while its queues are
    /// still being retired. [holding] is what 7 already knows of Bob.
    Future<void> signInAs7({ContactRecord? holding}) async {
      alice.reader.clearAll();
      alice.enc.clearAll();
      await alice.store.open(7);
      await alice.store.setSelf(
        UserModel(id: 7, username: 'grace', tag: '0007'),
      );
      if (holding != null) await alice.store.update(5, (_) => holding);
      await alice.enc.initializeE2E(7);
      alice.chats.setCurrentUserId(7);
      alice.reader
        ..setCurrentUserId(7)
        ..onConnect(false);
    }

    /// Reads [copy] with the switch landing inside its own decrypt.
    Future<bool> readAcrossSwitch(
      Map<String, dynamic> copy, {
      ContactRecord? holding,
    }) async {
      final gate = Completer<void>();
      alice.enc.decryptGate = gate;
      final finished = read(copy);
      await alice.enc.decryptParked.future;
      await signInAs7(holding: holding);
      gate.complete();
      final result = await finished;
      await settle();
      return result;
    }

    ContactRecord bobAsks7() => ContactRecord(
      userId: 5,
      username: 'bob',
      tag: '0005',
      state: ContactState.pendingIn,
      boxOrigin: ContactBoxOrigin(at: DateTime.now().toUtc()),
    );

    test('of an accept befriends nobody there and pins no key', () async {
      final finished = await readAcrossSwitch(
        relayed(E2eEnvelope.typeFriendAccepted),
      );

      expect(alice.recordOf(5)?.state, isNull);
      expect(await alice.enc.getPeerIdentityFingerprint(5), isNull);
      expect(finished, isFalse, reason: 'it waits for its own account');
    });

    test('of a request asks nobody there', () async {
      alice.enc.onAdopted = signInAs7;

      final finished = await read(relayed(E2eEnvelope.typeFriendRequestSent));

      expect(alice.recordOf(5)?.state, isNull);
      expect(finished, isFalse);
    });

    test('of a decline leaves the request that account holds', () async {
      final finished = await readAcrossSwitch(
        E2eEnvelope.buildFriendDeclined(5),
        holding: bobAsks7(),
      );

      expect(alice.recordOf(5)?.state, ContactState.pendingIn);
      expect(finished, isFalse);
    });

    test('writes nothing when the switch lands while the served account is '
        'adopted', () async {
      alice.enc.onAdopted = signInAs7;

      final finished = await read(relayed(E2eEnvelope.typeFriendAccepted));
      await settle();

      expect(alice.recordOf(5)?.state, isNull);
      expect(finished, isFalse);
    });

    test('is not finished by a refusal the other account caused', () async {
      alice.enc.onAdopted = () async {
        await signInAs7();
        throw const DeviceListVerificationException(
          5,
          'served_identity_mismatch',
        );
      };

      expect(await read(relayed(E2eEnvelope.typeFriendAccepted)), isFalse);
    });

    test('befriends nobody when the switch lands while a kept request is '
        'opened', () async {
      await bob.reader.sendBoxFriendRequest(alice.searchEntry);
      await settle();
      expect(alice.recordOf(5)?.boxOrigin?.kept, hasLength(1));
      final gate = Completer<void>();
      alice.enc.onAdopted = () async => alice.enc.decryptGate = gate;

      final finished = read(relayed(E2eEnvelope.typeFriendAccepted));
      await alice.enc.decryptParked.future;
      await signInAs7(holding: bobAsks7());
      gate.complete();

      final result = await finished;
      expect(alice.recordOf(5)?.state, ContactState.pendingIn);
      expect(result, isFalse);
    });

    test('befriends nobody when the switch lands while the own photo is '
        'refreshed', () async {
      alice.reader.boxLinks.wire(
        profilePhotos: _SlowPhotos(() => signInAs7(holding: bobAsks7())),
      );

      final finished = await read(relayed(E2eEnvelope.typeFriendAccepted));
      expect(alice.recordOf(5)?.state, ContactState.pendingIn);
      expect(finished, isFalse);
    });

    /// Bob's request, kept here from [devices] of his, and the queue every
    /// kept frame offers once it is opened.
    Future<void> keepBobsRequest(List<int> devices) async {
      await bob.reader.sendBoxFriendRequest(alice.searchEntry);
      await settle();
      await alice.store.update(5, (current) {
        final origin = current!.boxOrigin!;
        final kept = origin.kept.single;
        return current.copyWith(
          boxOrigin: ContactBoxOrigin(
            at: origin.at,
            addresses: origin.addresses,
            bundles: origin.bundles,
            kept: [
              for (final device in devices)
                KeptRequest(
                  deviceId: device,
                  signal: kept.signal,
                  at: kept.at,
                  localId: kept.localId,
                  claim: kept.claim,
                ),
            ],
          ),
        );
      });
      alice.enc.servedList = VerifiedDeviceList.enrolled(
        version: 1,
        listHash: 'H' * 44,
        devices: [
          for (final device in devices)
            DeviceListEntry(deviceId: device, platform: 'test', addedAtMs: 0),
        ],
      );
      final offered = jsonEncode(
        E2eEnvelope.buildFriendRequest(
          sid: boxB64(List.filled(32, 1)),
          sealPub: boxB64(List.filled(32, 2)),
          profile: bob.session.firstContact.ownProfile!,
        ),
      );
      alice.enc.onAdopted = () async => alice.enc.plaintextOf = offered;
    }

    test('opens no kept request under that account', () async {
      await keepBobsRequest([1]);
      alice.enc
        ..decryptedFrom.clear()
        ..onFrameJudged = () => signInAs7(holding: bobAsks7());

      final finished = await read(relayed(E2eEnvelope.typeFriendAccepted));

      expect(alice.enc.decryptedFrom, [1], reason: 'the copy itself only');
      expect(alice.recordOf(5)?.state, ContactState.pendingIn);
      expect(finished, isFalse);
    });

    test('takes no queue when the switch lands once the friend is '
        'written', () async {
      await keepBobsRequest([1]);
      final link = _SwitchingLink(
        alice.session,
        afterContactWrite: signInAs7,
      );
      alice.reader.boxLinks.wire(firstContact: link);

      final finished = await read(relayed(E2eEnvelope.typeFriendAccepted));

      expect(link.queuesTakenFrom, isEmpty);
      expect(finished, isFalse);
    });

    test('takes no further queue, and tells no friendship, when the switch '
        'lands between two', () async {
      await keepBobsRequest([1, 2]);
      final link = _SwitchingLink(alice.session, afterQueueTaken: signInAs7);
      alice.reader.boxLinks.wire(firstContact: link);
      final told = <int>[];
      alice.reader.onBoxFriendshipMade = (user, {required outgoing}) =>
          told.add(user);

      final finished = await read(relayed(E2eEnvelope.typeFriendAccepted));

      expect(link.queuesTakenFrom, [1]);
      expect(told, isEmpty);
      expect(finished, isFalse);
    });

    test('of a decline deletes no queue that account uses with the same '
        'person', () async {
      alice.enc.ownLive = null; // befriend() runs no device 3
      await befriend();
      alice.enc.ownLive = [1, 3];
      final friend = alice.recordOf(5)!;
      expect(friend.queues, isNotEmpty);
      await alice.store.update(
        5,
        (current) => current!.copyWith(state: ContactState.pendingIn),
      );
      final link = _SwitchingLink(
        alice.session,
        afterContactWrite: () => signInAs7(holding: friend),
      );
      alice.reader.boxLinks.wire(firstContact: link);

      final finished = await read(E2eEnvelope.buildFriendDeclined(5));

      expect(link.retired, isEmpty);
      expect(finished, isFalse);
    });

    for (final type in [
      E2eEnvelope.typeFriendAccepted,
      E2eEnvelope.typeFriendRequestSent,
    ]) {
      test('waits for its own account when the switch refuses the contact '
          'write ($type)', () async {
        alice.reader.boxLinks.wire(
          firstContact: _SwitchingLink(
            alice.session,
            afterContactWrite: signInAs7,
          ),
        );

        expect(await read(relayed(type)), isFalse);
      });
    }

    test('tells no friendship when the switch lands while the kept replays '
        'go', () async {
      await keepBobsRequest([1]);
      alice.reader.boxLinks.wire(firstContact: _SwitchingLink(alice.session));
      alice.enc.onReplayRemoved = signInAs7;
      final told = <int>[];
      alice.reader.onBoxFriendshipMade = (user, {required outgoing}) =>
          told.add(user);

      final finished = await read(relayed(E2eEnvelope.typeFriendAccepted));

      expect(alice.store.userId, 7, reason: 'the switch did land');
      expect(told, isEmpty);
      expect(finished, isFalse);
    });

    test('stops removing replay rows once the switch landed', () async {
      await keepBobsRequest([1, 2]);
      alice.reader.boxLinks.wire(firstContact: _SwitchingLink(alice.session));
      alice.enc
        ..replaysRemoved.clear()
        ..onReplayRemoved = signInAs7;

      expect(await read(relayed(E2eEnvelope.typeFriendAccepted)), isFalse);

      expect(alice.enc.replaysRemoved, hasLength(1));
    });

    /// Alice and Bob are friends with a message in the chat; her device 3
    /// exists only from here on. Returns her record of him.
    Future<ContactRecord> friendsWithHistory() async {
      alice.enc.ownLive = null;
      await befriend();
      await bob.sendText(1, 'words of account 1');
      await settle();
      alice.enc.ownLive = [1, 3];
      expect(await alice.textsFrom(5), ['words of account 1']);
      return alice.recordOf(5)!;
    }

    test('of a goodbye ends no friendship there (program row 17)', () async {
      final friend = await friendsWithHistory();
      final ended = <int>[];
      alice.reader.onBoxFriendshipEnded = ended.add;

      final finished = await readAcrossSwitch(
        E2eEnvelope.buildGoodbye(sentTo: 5),
        holding: friend,
      );

      expect(alice.recordOf(5)?.state, ContactState.friend);
      expect(ended, isEmpty, reason: 'its chat and history stay');
      expect(_queuesDeletedBy(alice), isEmpty);
      expect(finished, isFalse);
    });

    test('of a goodbye keeps that chat, and leaves no history of its own '
        'account, when the switch lands once the queues are deleted', () async {
      final friend = await friendsWithHistory();
      final ended = <int>[];
      alice.reader
        ..onBoxFriendshipEnded = ended.add
        ..boxLinks.wire(
          firstContact: _SwitchingLink(
            alice.session,
            afterEnded: () => signInAs7(holding: friend),
          ),
        );

      final finished = await read(E2eEnvelope.buildGoodbye(sentTo: 5));

      expect(ended, isEmpty);
      expect(finished, isFalse);
      alice.enc.clearAll();
      await alice.enc.initializeE2E(1);
      expect(
        await alice.enc.localMessageRecords(localConversationIdFor(5)),
        isEmpty,
      );
    });

    test("of the friend's own goodbye ends no friendship there", () async {
      final friend = await friendsWithHistory();
      final ended = <int>[];
      alice.reader.onBoxFriendshipEnded = ended.add;
      final gate = Completer<void>();
      alice.enc.decryptGate = gate;

      await bob.reader.endBoxFriendship(1, block: false);
      await alice.enc.decryptParked.future;
      await signInAs7(holding: friend);
      // What account 1's session read: the fake's decrypt runs only now, on
      // account 7's sessions, and would throw.
      alice.enc.plaintextOf = jsonEncode(E2eEnvelope.buildGoodbye());
      gate.complete();
      await settle();

      expect(alice.recordOf(5)?.state, ContactState.friend);
      expect(ended, isEmpty);
      expect(_queuesDeletedBy(alice), isEmpty);
    });

    /// Runs [step] on Alice's session and lets the box answer its first
    /// [event] only once account 7, [holding] Bob, has the store. The
    /// session is NOT disposed: one that retires a revoked device outlives
    /// the logout by up to `kRetireWait`.
    Future<void> switchDuring(
      String event,
      Future<void> Function() step,
      ContactRecord holding,
    ) async {
      final inner = box.sockets.respond!;
      final asked = Completer<EmittedFrame>();
      box.sockets.respond = (socket, f) {
        if (f.event != event || asked.isCompleted) {
          return inner(socket, f);
        }
        asked.complete(f);
        return null;
      };
      final running = step();
      final held = await asked.future;
      await signInAs7(holding: holding);
      held.answer(inner(alice.socket, held));
      await running;
    }

    /// A goodbye counts by the queue it came on. Cut off here and read again at
    /// the next start, it would not be known for one any more (#381).
    test(
      'a friendship is over on disk before the first of its queues goes',
      () async {
        final rid = (await friendsWithHistory()).queues.single.rid;
        String? onDisk() => alice.kv.getString(ContactStore.recordKey(1, 5));
        expect(onDisk(), isNotNull);
        final seen = <(String?, bool)>[];
        final inner = box.sockets.respond!;
        box.sockets.respond = (socket, f) {
          if (f.event == 'deleteQueue') {
            final owed = alice.kv.getString(
              ContactStore.owedQueueDeletesKey(1),
            );
            seen.add((onDisk(), owed!.contains(rid)));
          }
          return inner(socket, f);
        };

        await alice.session.endBoxFriendship(5, block: false);
        await settle();

        expect(seen, [(null, true)]);
        expect(await alice.store.owedQueueDeletes(), isEmpty);
      },
    );

    test("the session ends no other account's friendship after its queue "
        'delete', () async {
      final friend = await friendsWithHistory();
      final other = friend.copyWith(queues: const []);

      await switchDuring(
        'deleteQueue',
        () => alice.session.endBoxFriendship(5, block: false),
        other,
      );

      expect(alice.recordOf(5)?.state, ContactState.friend);
    });

    test("the session drops no other account's request after its queue "
        'delete', () async {
      await friendsWithHistory();

      await switchDuring(
        'deleteQueue',
        () => alice.session.retireFirstContact(5),
        bobAsks7(),
      );

      expect(alice.recordOf(5)?.state, ContactState.pendingIn);
    });

    test("the session hands no other account's friend a queue after its "
        'ack', () async {
      final friend = await friendsWithHistory();
      final to = friend.outbound.single;
      int created() =>
          alice.socket.emitted.where((f) => f.event == 'createQueue').length;
      final before = created();

      await switchDuring(
        'send',
        () => alice.session.acceptFirstContact(
          5,
          to.peerDeviceId,
          sid: to.sid,
          sealPub: to.sealPub,
          profile: alice.session.firstContact.ownProfile!,
          learnedUnder: to.idk,
        ),
        friend.copyWith(queues: const []),
      );

      expect(created(), before);
      expect(alice.recordOf(5)?.queues, isEmpty);
    });

    /// Bob's queue, taken by Alice's session as an accept takes it.
    Future<FriendWrite> takeQueueOf(ContactRecord friend) {
      final to = friend.outbound.single;
      return alice.session.acceptFirstContact(
        5,
        to.peerDeviceId,
        sid: to.sid,
        sealPub: to.sealPub,
        profile: alice.session.firstContact.ownProfile!,
        learnedUnder: to.idk,
      );
    }

    /// Every envelope Alice's session asks to be sealed for a friend.
    List<String> sealedByAlice() {
      final sealed = <String>[];
      final seal = alice.session.encryptForFriend!;
      alice.session.encryptForFriend =
          (user, device, json, {fresh = false, permit}) {
            sealed.add(json);
            return seal(user, device, json, fresh: fresh, permit: permit);
          };
      return sealed;
    }

    test("the session tells no friend of one account's name under another, "
        'when the switch lands while a queue is made', () async {
      final friend = await friendsWithHistory();
      final bare = friend.copyWith(queues: const []);
      await alice.store.update(5, (_) => bare);
      final sealed = sealedByAlice();

      await switchDuring('createQueue', () => takeQueueOf(bare), bare);

      // The ordinary pass may hand 7's own queue over; it names nobody.
      expect(sealed.map(E2eEnvelope.profileOf).nonNulls, isEmpty);
    });

    test('the session answers no taken queue under another account, when the '
        'switch lands inside the contact write', () async {
      final friend = await friendsWithHistory();
      final other = _MemKv();
      final seven = ContactStore(
        open: () async => other,
        lock: <T>(_, action) => action(),
        accepts: (_) => true,
      );
      await seven.open(7);
      await seven.update(5, (_) => friend);
      final sealed = sealedByAlice();
      await alice.store.update(5, (r) => r!.copyWith(outbound: const []));
      alice.kv.onWritten = () {
        alice.nextKv = other;
        return alice.store.open(7);
      };

      expect(await takeQueueOf(friend), FriendWrite.retryLater);

      expect(alice.store.userId, 7, reason: 'the switch did land');
      expect(sealed, isEmpty);
    });

    test('with no switch, a request and a decline do their work', () async {
      expect(await read(relayed(E2eEnvelope.typeFriendRequestSent)), isTrue);
      expect(alice.recordOf(5)?.state, ContactState.pendingOut);
      await alice.store.update(5, (_) => bobAsks7());

      expect(await read(E2eEnvelope.buildFriendDeclined(5)), isTrue);
      expect(alice.recordOf(5), isNull);
    });

    test('with no switch, a request leaves the queue and the keys of the '
        'person here too', () async {
      await read(relayed(E2eEnvelope.typeFriendRequestSent));

      final origin = alice.recordOf(5)!.boxOrigin!;
      expect(origin.addresses.single.sid, bob.store.requestQueue!.sid);
      expect(
        origin.bundles[1]!['identityPublicKey'],
        origin.addresses.single.idk,
      );
    });

    test('with no switch, a copy whose served list cannot be kept now is '
        'offered again', () async {
      alice.enc.onAdopted = () async => throw StateError('no storage');

      expect(await read(relayed(E2eEnvelope.typeFriendAccepted)), isFalse);

      expect(await read(relayed(E2eEnvelope.typeFriendAccepted)), isTrue);
      expect(alice.recordOf(5)?.state, ContactState.friend);
    });

    test('with no switch, an accept is ours: nobody accepted us', () async {
      final heard = <bool>[];
      alice.reader.onBoxFriendshipMade = (_, {required outgoing}) =>
          heard.add(outgoing);

      await read(relayed(E2eEnvelope.typeFriendAccepted));

      expect(heard, [false]);
    });

    test('with no switch, a request and a decline are shown at once', () async {
      final shown = <ContactState?>[];
      alice.reader.onBoxContactsChanged = () =>
          shown.add(alice.recordOf(5)?.state);

      await read(relayed(E2eEnvelope.typeFriendRequestSent));
      expect(shown, [ContactState.pendingOut]);

      await alice.store.update(5, (_) => bobAsks7());
      await read(E2eEnvelope.buildFriendDeclined(5));
      expect(shown, [ContactState.pendingOut, null]);
    });

    test('with no switch, the same accept makes the friend', () async {
      expect(await read(relayed(E2eEnvelope.typeFriendAccepted)), isTrue);
      expect(alice.recordOf(5)?.state, ContactState.friend);
    });
  });

  /// Program §10 row 66: our device 3 became friends again with somebody whose
  /// old key and old session this device still holds.
  group('somebody who has new keys since the last friendship:', () {
    setUp(() {
      alice.enc
        ..ownId = 1
        ..ownLive = [1, 3];
    });

    Future<void> holdBobAs(ContactState state) => alice.store.update(
      5,
      (_) => ContactRecord(
        userId: 5,
        username: 'bob',
        tag: '0005',
        state: state,
        boxOrigin: ContactBoxOrigin(at: DateTime.now().toUtc()),
      ),
    );

    /// What an ended friendship leaves here of an install Bob no longer has:
    /// its key pinned, and a session under it.
    Future<void> holdAnOldKey() async {
      final before = _Side(9, 'bob', _RoutingBox());
      await before.start();
      addTearDown(before.session.dispose);
      final left = before.searchEntry;
      await alice.enc.adoptServedAccount(
        5,
        identityKey: servedKey(left),
        authorization: null,
      );
      await alice.enc.buildSessionFromServedBundle(
        5,
        1,
        ((left['devices'] as List).single as Map)['bundle']
            as Map<String, dynamic>,
      );
    }

    for (final (word, type, left, state) in [
      (
        'asked',
        E2eEnvelope.typeFriendRequestSent,
        null,
        ContactState.pendingOut,
      ),
      (
        'accepted',
        E2eEnvelope.typeFriendAccepted,
        ContactState.former, // removed a moment ago
        ContactState.friend,
      ),
    ]) {
      test('the word that we $word them is taken', () async {
        await holdAnOldKey();
        if (left != null) await holdBobAs(left);

        expect(await read(relayed(type)), isTrue);

        expect(alice.recordOf(5)?.state, state);
      });
    }

    test('the word that we accepted them opens the invitation that waits here '
        'under the new keys', () async {
      await holdAnOldKey();
      await bob.reader.sendBoxFriendRequest(alice.searchEntry);
      await settle();
      expect(alice.recordOf(5)?.state, ContactState.pendingIn);

      expect(await read(relayed(E2eEnvelope.typeFriendAccepted)), isTrue);

      expect(alice.recordOf(5)?.state, ContactState.friend);
    });

    test('the word that we accepted them leaves an invitation that waits here '
        'under other keys', () async {
      await holdAnOldKey();
      await bob.reader.sendBoxFriendRequest(alice.searchEntry);
      await settle();
      final pinned = await alice.enc.getPeerIdentityFingerprint(5);
      final others = FirstContactPeer.fromSearchEntry(
        bobStartedOver(generateIdentityKeyPair()),
      )!;

      await read(
        E2eEnvelope.buildFriendRelay(
          E2eEnvelope.typeFriendAccepted,
          others.toSiblingJson(),
        ),
      );

      expect(alice.recordOf(5)?.state, ContactState.pendingIn);
      expect(await alice.enc.getPeerIdentityFingerprint(5), pinned);
    });

    test('friends again while this device was away: it can write to them, also '
        'when its first try was cut off', () async {
      await holdAnOldKey();
      // Bob accepted our other device; what he handed this one then is gone.
      await bob.enc.adoptServedAccount(
        1,
        identityKey: servedKey(alice.searchEntry),
        authorization: null,
      );
      await bob.store.update(
        1,
        (_) => ContactRecord(
          userId: 1,
          username: 'alice',
          tag: '0001',
          state: ContactState.friend,
          boxOrigin: ContactBoxOrigin(at: DateTime.now().toUtc()),
        ),
      );

      // Cut off after the new key was pinned: the word is offered again.
      alice.enc.refuseBuild = true;
      expect(await read(relayed(E2eEnvelope.typeFriendRequestSent)), isFalse);
      expect(await read(relayed(E2eEnvelope.typeFriendRequestSent)), isTrue);
      expect(await read(relayed(E2eEnvelope.typeFriendAccepted)), isTrue);
      alice.enc.plaintextOf = null;
      await settle();

      expect(alice.recordOf(5)?.state, ContactState.friend);
      await alice.sendText(5, 'from the other device');
      await settle();
      expect(await bob.textsFrom(1), ['from the other device']);
    });

    test('no word replaces the key of somebody we asked under it', () async {
      await holdAnOldKey();
      await holdBobAs(ContactState.pendingOut);
      final pinned = await alice.enc.getPeerIdentityFingerprint(5);

      await read(relayed(E2eEnvelope.typeFriendRequestSent));

      expect(await alice.enc.getPeerIdentityFingerprint(5), pinned);
    });

    test('no word replaces the key of somebody we blocked', () async {
      await holdAnOldKey();
      await holdBobAs(ContactState.blocked);
      final pinned = await alice.enc.getPeerIdentityFingerprint(5);

      await read(relayed(E2eEnvelope.typeFriendAccepted));

      expect(alice.recordOf(5)?.state, ContactState.blocked);
      expect(await alice.enc.getPeerIdentityFingerprint(5), pinned);
    });
  });
}

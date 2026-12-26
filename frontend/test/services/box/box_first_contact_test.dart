import 'dart:convert';
import 'dart:typed_data';

import 'package:fireplace/models/profile_photo.dart';
import 'package:fireplace/services/box/box_first_contact.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// [plaintext] as a first contact sends it: the FIRST Signal message of a
/// fresh session, `"{type}:{base64}"`.
Future<String> _firstContactSignal(String plaintext) async {
  final bobIdentity = generateIdentityKeyPair();
  final bobPreKey = generatePreKeys(1, 1).single;
  final bobSigned = generateSignedPreKey(bobIdentity, 1);
  final alice = InMemorySignalProtocolStore(
    generateIdentityKeyPair(),
    generateRegistrationId(false),
  );
  const bob = SignalProtocolAddress('bob', 1);
  await SessionBuilder.fromSignalStore(alice, bob).processPreKeyBundle(
    PreKeyBundle(
      generateRegistrationId(false),
      1,
      bobPreKey.id,
      bobPreKey.getKeyPair().publicKey,
      bobSigned.id,
      bobSigned.getKeyPair().publicKey,
      bobSigned.signature,
      bobIdentity.getPublicKey(),
    ),
  );
  final message = await SessionCipher.fromStore(
    alice,
    bob,
  ).encrypt(Uint8List.fromList(utf8.encode(plaintext)));
  return '${message.getType()}:${base64Encode(message.serialize())}';
}

/// A PreKey frame of exactly [bytes] Signal bytes, distinct per [seed].
String _frame(int bytes, int seed) => '3:${base64Encode(
  Uint8List.fromList(List.generate(bytes, (i) => (i * 7 + seed) & 0xff)),
)}';

/// First contact over request queues (metadata-privacy slice (f), E15c,
/// E15i, decision 54): a stranger's request is kept undecrypted, capped, and
/// forgotten after the box TTL.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final t0 = DateTime.utc(2026, 9, 27, 12);
  late ContactStore store;
  late DateTime now;
  late BoxFirstContact contact;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final kv = await PrefsContentKv.open();
    store = ContactStore(
      open: () async => kv,
      lock: <T>(_, action) => action(),
      accepts: (_) => true,
    );
    await store.open(1);
    now = t0;
    contact = BoxFirstContact(store: store, now: () => now);
  });

  const ana = (username: 'ana', tag: '0342');

  group('the claim', () {
    test('is a username and a tag, nothing else', () {
      expect(
        BoxFirstContact.parseClaim('{"u":"ana","g":"0342"}'),
        (username: 'ana', tag: '0342'),
      );
    });

    test('that is not JSON, lacks a field, or runs over is no claim', () {
      for (final raw in [
        null,
        'not json',
        '[]',
        '{"u":"ana"}',
        '{"g":"0342"}',
        '{"u":"","g":"0342"}',
        '{"u":"ana","g":""}',
        '{"u":"${'a' * 65}","g":"0342"}',
        '{"u":"ana","g":"${'1' * 17}"}',
        '{"u":7,"g":"0342"}',
      ]) {
        expect(BoxFirstContact.parseClaim(raw), isNull, reason: '$raw');
      }
    });
  });

  group("a friend's request waits in the journal (#381)", () {
    Future<void> friend(int user) => store.update(
      user,
      (_) => ContactRecord(
        userId: user,
        username: 'u$user',
        tag: '0001',
        state: ContactState.friend,
        outbound: const [
          ContactOutbound(peerDeviceId: 1, sid: 'sid', sealPub: 'pub', idk: null),
        ],
      ),
    );

    var n = 0;
    Future<BoxInboxEntry> request(int user, {int bytes = 30, DateTime? at}) async =>
        (await store.journalDelivery(
          rid: 'requests',
          id: 'r${n++}',
          peerUserId: user,
          senderDeviceId: 1,
          signal: '3:${base64Encode(List.filled(bytes, 1))}',
          receivedAt: at ?? t0,
          viaRequestQueue: true,
          carriedClaim: BoxFirstContact.encodeClaim(ana),
        ))!;

    List<int> waiting() => [for (final e in store.pendingInbox) e.localId];

    test('the newest six of a person, the oldest beyond is finished', () async {
      await friend(342);
      final all = <int>[];
      for (var i = 0; i < 7; i++) {
        final entry = await request(342);
        all.add(entry.localId);
        expect(await contact.waits(entry), isTrue);
      }
      expect(waiting(), all.skip(1));
    });

    test('the newest fifty of everybody', () async {
      final all = <int>[];
      for (var i = 0; i < 51; i++) {
        await friend(300 + i ~/ 6);
        final entry = await request(300 + i ~/ 6);
        all.add(entry.localId);
        expect(await contact.waits(entry), isTrue);
      }
      expect(waiting(), all.skip(1));
    });

    test('none larger than a request that is kept, none longer than the box '
        'could still bring the goodbye', () async {
      await friend(342);
      expect(await contact.waits(await request(342, bytes: 5000)), isFalse);
      expect(
        await contact.waits(
          await request(342, at: t0.subtract(const Duration(days: 31))),
        ),
        isFalse,
      );
    });
  });

  test('a request that waited goes 30 days after it came, not after it was '
      'read (#381)', () async {
    now = t0.add(const Duration(days: 29));
    await contact.keep(
      userId: 342,
      deviceId: 1,
      signal: '3:AAAA',
      claim: ana,
      receivedAt: t0,
    );

    now = t0.add(BoxFirstContact.lifetime);
    expect(await contact.expired(), isEmpty);
    now = now.add(const Duration(milliseconds: 1));
    expect(await contact.expired(), [342]);
  });

  group('keeping a request (E15c)', () {
    test(
      "a stranger's request becomes a pending request under its claimed "
      'name, its Signal bytes kept for the accept',
      () async {
        expect(
          await contact.keep(
            userId: 342,
            deviceId: 2,
            signal: '3:AAAA',
            claim: ana,
          ),
          isTrue,
        );
        final record = store.byUserId(342)!;
        expect(record.state, ContactState.pendingIn);
        expect(record.username, 'ana');
        expect(record.tag, '0342');
        expect(record.avatar, isNull, reason: 'no photo before the accept');
        expect(record.boxOrigin?.at, t0);
        expect(record.boxOrigin?.kept.single.signal, '3:AAAA');
      },
    );

    test(
      "a second device's request joins the first, a device's newer one joins "
      'its own (the oldest beyond three goes), and the request keeps its '
      'first time',
      () async {
        await contact.keep(userId: 342, deviceId: 2, signal: '3:A', claim: ana);
        now = t0.add(const Duration(hours: 1));
        await contact.keep(userId: 342, deviceId: 3, signal: '3:B', claim: ana);
        for (final signal in ['3:C', '3:D', '3:E']) {
          await contact.keep(
            userId: 342,
            deviceId: 2,
            signal: signal,
            claim: ana,
          );
        }

        final origin = store.byUserId(342)!.boxOrigin!;
        expect(origin.at, t0);
        expect(
          [
            for (final k in origin.kept)
              if (k.deviceId == 2) k.signal,
          ],
          ['3:C', '3:D', '3:E'],
        );
        expect(
          [
            for (final k in origin.kept)
              if (k.deviceId == 3) k.signal,
          ],
          ['3:B'],
        );
      },
    );

    test(
      'a later frame naming a pending requester never renames it nor pushes '
      'its frame out: the frame and its claim are unauthenticated',
      () async {
        await contact.keep(userId: 342, deviceId: 2, signal: '3:A', claim: ana);
        await contact.keep(
          userId: 342,
          deviceId: 2,
          signal: '3:M',
          claim: (username: 'mallory', tag: '0001'),
        );

        final record = store.byUserId(342)!;
        expect(record.username, 'ana');
        expect(record.tag, '0342');
        expect(
          [for (final k in record.boxOrigin!.kept) (k.signal, k.claim)],
          [
            ('3:A', ana),
            ('3:M', (username: 'mallory', tag: '0001')),
          ],
        );
      },
    );

    test(
      'a request from an account we asked long ago keeps the name our own '
      'search verified, not the claim',
      () async {
        await contact.asked(userId: 343, profile: ana, addresses: const []);
        now = t0.add(BoxFirstContact.lifetime + const Duration(days: 1));
        await contact.keep(
          userId: 343,
          deviceId: 1,
          signal: '3:M',
          claim: (username: 'mallory', tag: '0001'),
        );

        final record = store.byUserId(343)!;
        expect(record.state, ContactState.pendingIn);
        expect((record.username, record.tag), ('ana', '0342'));
      },
    );

    test(
      'an accept that could not vouch for the shown name drops only the '
      'frames under it: a request other frames claim stays, shown under '
      'their name; with none left nothing is kept',
      () async {
        const mallory = (username: 'mallory', tag: '0001');
        await contact.keep(
          userId: 342,
          deviceId: 2,
          signal: '3:M',
          claim: mallory,
        );
        await contact.keep(userId: 342, deviceId: 2, signal: '3:A', claim: ana);
        expect(store.byUserId(342)?.username, 'mallory');

        expect(await contact.dropClaim(342, mallory), isTrue);
        final record = store.byUserId(342)!;
        expect((record.username, record.tag), ('ana', '0342'));
        expect([for (final k in record.boxOrigin!.kept) k.signal], ['3:A']);

        expect(await contact.dropClaim(342, ana), isFalse);
        expect(
          store.byUserId(342)?.boxOrigin?.kept.single.signal,
          '3:A',
          reason: 'the caller drops the request itself',
        );
      },
    );

    test(
      'a friend, a blocked account, an account we asked and a request the '
      'server carries are never turned into a box request',
      () async {
        for (final (id, state, requestId) in [
          (10, ContactState.friend, null),
          (11, ContactState.blocked, null),
          (12, ContactState.pendingOut, null),
          (13, ContactState.pendingIn, 77),
        ]) {
          await store.update(
            id,
            (_) => ContactRecord(
              userId: id,
              username: 'u$id',
              tag: '00$id',
              state: state,
              legacy: ContactLegacy(requestId: requestId),
            ),
          );
          expect(
            await contact.keep(
              userId: id,
              deviceId: 1,
              signal: '3:X',
              claim: ana,
            ),
            isFalse,
          );
          final record = store.byUserId(id)!;
          expect(record.state, state);
          expect(record.boxOrigin, isNull);
          expect(record.username, 'u$id');
        }
      },
    );

    test(
      'a claim naming a former contact is not kept: an unauthenticated frame '
      'cannot turn the queue material the record holds into a request',
      () async {
        const queue = ContactQueue(
          rid: 'r',
          sid: 's',
          nid: 'n',
          authPriv: 'a',
          sealPriv: 'sp',
          sealPub: 'p',
        );
        await store.update(
          20,
          (_) => const ContactRecord(
            userId: 20,
            username: 'old',
            tag: '0020',
            state: ContactState.former,
            queues: [queue],
          ),
        );
        expect(
          await contact.keep(
            userId: 20,
            deviceId: 1,
            signal: '3:X',
            claim: ana,
          ),
          isFalse,
        );
        final record = store.byUserId(20)!;
        expect(record.state, ContactState.former);
        expect(record.boxOrigin, isNull);
        expect(record.queues.single.rid, 'r');
      },
    );

    test(
      'at most 50 requests are kept: the oldest goes, a pending one we sent '
      'never does',
      () async {
        await store.update(
          999,
          (_) => ContactRecord(
            userId: 999,
            username: 'asked',
            tag: '0999',
            state: ContactState.pendingOut,
            boxOrigin: ContactBoxOrigin(
              at: t0.subtract(const Duration(days: 1)),
            ),
          ),
        );
        for (var i = 0; i < 51; i++) {
          now = t0.add(Duration(minutes: i));
          await contact.keep(
            userId: 100 + i,
            deviceId: 1,
            signal: '3:$i',
            claim: (username: 'u$i', tag: '$i'),
          );
        }
        final kept = [
          for (final r in store.all)
            if (r.state == ContactState.pendingIn) r.userId,
        ];
        expect(kept, hasLength(50));
        expect(kept, isNot(contains(100)), reason: 'the oldest');
        expect(
          store.lost(
            ContactRecord(
              userId: 100,
              username: 'u0',
              tag: '0',
              state: ContactState.pendingIn,
              boxOrigin: ContactBoxOrigin(at: t0),
            ),
          ),
          isTrue,
          reason: 'a flood of forged requests must not fill the store',
        );
        expect(kept, contains(150));
        expect(store.byUserId(999)?.state, ContactState.pendingOut);
      },
    );
  });

  group('kept requests cannot exhaust storage (G5, BOX-KEPT-STORAGE)', () {
    const cap = BoxFirstContact.maxKeptSignalBytes;

    test(
      'a real request carrying the largest profile a request can hold is '
      'kept',
      () async {
        final signal = await _firstContactSignal(
          jsonEncode(
            E2eEnvelope.buildFriendRequest(
              sid: '${'A' * 42}E',
              sealPub: '${'b' * 42}w',
              profile: (
                username: 'ż' * 64,
                tag: '9' * 16,
                avatar: ProfilePhotoRef(
                  rev: ProfilePhotoRef.maxRev,
                  mediaId: '${'A' * 42}E',
                  key: base64Encode(List.filled(32, 7)),
                  iv: base64Encode(List.filled(12, 7)),
                ),
              ),
            ),
          ),
        );

        expect(
          await contact.keep(
            userId: 342,
            deviceId: 2,
            signal: signal,
            claim: ana,
          ),
          isTrue,
        );
        expect(store.byUserId(342)?.boxOrigin?.kept.single.signal, signal);
      },
    );

    test(
      'a frame of more Signal bytes than a request needs is not kept; one '
      'at the bound is',
      () async {
        expect(
          await contact.keep(
            userId: 342,
            deviceId: 2,
            signal: _frame(cap + 1, 0),
            claim: ana,
          ),
          isFalse,
        );
        expect(store.byUserId(342), isNull);

        expect(
          await contact.keep(
            userId: 342,
            deviceId: 2,
            signal: _frame(cap, 0),
            claim: ana,
          ),
          isTrue,
        );
      },
    );

    test(
      'a request keeps at most six frames across its devices: the newest, '
      'under the name it was kept under',
      () async {
        final sent = <String>[];
        for (final (device, s) in [
          (2, 'A'),
          (2, 'B'),
          (3, 'C'),
          (3, 'D'),
          (4, 'E'),
          (4, 'F'),
          (5, 'G'),
        ]) {
          sent.add('3:$s');
          await contact.keep(
            userId: 342,
            deviceId: device,
            signal: '3:$s',
            claim: device == 2 ? ana : (username: 'mallory', tag: '0001'),
          );
        }

        final record = store.byUserId(342)!;
        expect(
          [for (final k in record.boxOrigin!.kept) k.signal],
          sent.skip(1),
        );
        expect(record.username, 'ana');
      },
    );

    test(
      'every kept request shares one byte budget: past it the oldest '
      'requests go',
      () async {
        const frames = BoxFirstContact.maxFramesPerRequest;
        const fits = BoxFirstContact.maxKeptBytes ~/ (frames * cap);
        for (var r = 0; r <= fits; r++) {
          now = t0.add(Duration(minutes: r));
          for (var f = 0; f < frames; f++) {
            await contact.keep(
              userId: 100 + r,
              deviceId: 1 + f ~/ BoxFirstContact.maxFramesPerDevice,
              signal: _frame(cap, r * frames + f),
              claim: (username: 'u$r', tag: '$r'),
            );
          }
        }

        final kept = [
          for (final r in store.all)
            if (r.state == ContactState.pendingIn) r.userId,
        ];
        expect(kept, hasLength(fits));
        expect(kept, isNot(contains(100)), reason: 'the oldest');
        expect(kept, contains(100 + fits), reason: 'the newest');
      },
    );
  });

  group('asking and becoming friends (E15b, E15d, E15e)', () {
    const address = ContactOutbound(
      peerDeviceId: 2,
      sid: 'req-sid',
      sealPub: 'pub',
      idk: null,
    );

    test(
      'asking a former contact swept from a server request makes a box '
      'request: the old request id goes',
      () async {
        await store.update(
          30,
          (_) => const ContactRecord(
            userId: 30,
            username: 'old',
            tag: '0030',
            state: ContactState.former,
            legacy: ContactLegacy(requestId: 77),
          ),
        );
        expect(
          await contact.asked(userId: 30, profile: ana, addresses: [address]),
          isTrue,
        );
        final record = store.byUserId(30)!;
        expect(record.state, ContactState.pendingOut);
        expect(record.legacy.requestId, isNull);
      },
    );

    test(
      "our request makes a pending one we sent, holding the peer's request "
      'addresses; a friend or a blocked account is never re-asked',
      () async {
        expect(
          await contact.asked(userId: 343, profile: ana, addresses: [address]),
          isTrue,
        );
        final record = store.byUserId(343)!;
        expect(record.state, ContactState.pendingOut);
        expect(record.boxOrigin?.at, t0);
        expect(record.boxOrigin?.addresses.single.sid, 'req-sid');

        for (final (id, state) in [
          (10, ContactState.friend),
          (11, ContactState.blocked),
        ]) {
          await store.update(
            id,
            (_) => ContactRecord(
              userId: id,
              username: 'u$id',
              tag: '00$id',
              state: state,
            ),
          );
          expect(
            await contact.asked(userId: id, profile: ana, addresses: [address]),
            isFalse,
          );
          expect(store.byUserId(id)?.state, state);
        }
      },
    );

    test(
      'a request either way becomes a friendship under its local chat id; '
      'the verified profile replaces the claim and the kept frames go',
      () async {
        await contact.keep(userId: 342, deviceId: 2, signal: '3:A', claim: ana);
        expect(
          await contact.befriend(
            342,
            profile: (username: 'ana', tag: '0342'),
            addresses: [address],
          ),
          isTrue,
        );
        final record = store.byUserId(342)!;
        expect(record.state, ContactState.friend);
        expect(record.legacy.conversationId, 281474976710656 + 342);
        expect(record.boxOrigin?.kept, isEmpty);
        expect(record.boxOrigin?.addresses.single.sid, 'req-sid');

        await contact.asked(userId: 343, profile: ana, addresses: [address]);
        expect(await contact.befriend(343), isTrue);
        expect(store.byUserId(343)?.state, ContactState.friend);
      },
    );

    test(
      'nothing but a pending box request becomes a friendship here: a server '
      'request, a blocked account and a stranger stay as they are',
      () async {
        await store.update(
          13,
          (_) => const ContactRecord(
            userId: 13,
            username: 'u13',
            tag: '0013',
            state: ContactState.pendingIn,
            legacy: ContactLegacy(requestId: 77),
          ),
        );
        await store.update(
          11,
          (_) => const ContactRecord(
            userId: 11,
            username: 'u11',
            tag: '0011',
            state: ContactState.blocked,
          ),
        );
        expect(await contact.befriend(13), isFalse);
        expect(await contact.befriend(11), isFalse);
        expect(await contact.befriend(404), isFalse);
        expect(store.byUserId(13)?.state, ContactState.pendingIn);
        expect(store.byUserId(11)?.state, ContactState.blocked);
        expect(store.byUserId(404), isNull);
      },
    );

    test(
      'a record that carries a box origin but is not a pending box request '
      'stays as it is: a friend, a former contact and a request the server '
      'also carries',
      () async {
        final origin = ContactBoxOrigin(at: t0, addresses: const [address]);
        for (final (id, state, legacy) in [
          (20, ContactState.friend, const ContactLegacy()),
          (21, ContactState.former, const ContactLegacy()),
          (22, ContactState.pendingIn, const ContactLegacy(requestId: 77)),
        ]) {
          await store.update(
            id,
            (_) => ContactRecord(
              userId: id,
              username: 'u$id',
              tag: '00$id',
              state: state,
              legacy: legacy,
              boxOrigin: origin,
            ),
          );
          expect(
            await contact.befriend(id, profile: (username: 'x', tag: '9999')),
            isFalse,
            reason: 'state $state',
          );
          final record = store.byUserId(id)!;
          expect(record.state, state);
          expect(record.username, 'u$id');
          expect(record.legacy.conversationId, legacy.conversationId);
        }
      },
    );
  });

  group('a search answer (wire.md "First contact")', () {
    final sid = 'A' * 42 + 'E';
    final pub = 'B' * 42 + 'Q';
    Map<String, dynamic> bundle(String ik, {bool otp = true}) => {
      'registrationId': 7,
      'identityPublicKey': ik,
      'signedPreKeyId': 1,
      'signedPreKeyPublic': 'spk',
      'signedPreKeySignature': 'sig',
      if (otp) 'oneTimePreKeyId': 9,
      if (otp) 'oneTimePreKeyPublic': 'otp',
    };
    Map<String, dynamic> entry(List<Map<String, dynamic>> devices) => {
      'id': 342,
      'username': 'ana',
      'tag': '0342',
      'devices': devices,
      'authorization': {'listVersion': 2},
    };

    test(
      'reads each device with its bundle and request address, one identity '
      'for the account',
      () {
        final peer = FirstContactPeer.fromSearchEntry(
          entry([
            {
              'deviceId': 1,
              'bundle': bundle('IK'),
              'requestSid': sid,
              'sealPub': pub,
            },
            {
              'deviceId': 2,
              'bundle': bundle('IK'),
              'requestSid': sid,
              'sealPub': pub,
            },
          ]),
        )!;
        expect(peer.userId, 342);
        expect(peer.profile, (username: 'ana', tag: '0342'));
        expect(peer.identityKey, 'IK');
        expect(peer.allOnBox, isTrue);
        expect(peer.addresses.map((a) => a.peerDeviceId), [1, 2]);
        expect(peer.authorization, {'listVersion': 2});
      },
    );

    test(
      'a device with no request address is not on the box, and devices that '
      'disagree on the identity name none',
      () {
        final partial = FirstContactPeer.fromSearchEntry(
          entry([
            {
              'deviceId': 1,
              'bundle': bundle('IK'),
              'requestSid': sid,
              'sealPub': pub,
            },
            {
              'deviceId': 2,
              'bundle': bundle('IK'),
              'requestSid': null,
              'sealPub': null,
            },
          ]),
        )!;
        expect(partial.allOnBox, isFalse);
        expect(partial.addresses.map((a) => a.peerDeviceId), [1]);

        final split = FirstContactPeer.fromSearchEntry(
          entry([
            {
              'deviceId': 1,
              'bundle': bundle('IK'),
              'requestSid': sid,
              'sealPub': pub,
            },
            {
              'deviceId': 2,
              'bundle': bundle('OTHER'),
              'requestSid': sid,
              'sealPub': pub,
            },
          ]),
        )!;
        expect(split.identityKey, isNull);
        expect(
          FirstContactPeer.fromSearchEntry(entry(const [])),
          isNull,
          reason: 'no device to reach',
        );
        expect(FirstContactPeer.fromSearchEntry({'id': 342}), isNull);
      },
    );

    test(
      "the copy a sibling gets carries no one-time pre-key: the searcher's "
      'own session already spent it',
      () {
        final peer = FirstContactPeer.fromSearchEntry(
          entry([
            {
              'deviceId': 1,
              'bundle': bundle('IK'),
              'requestSid': sid,
              'sealPub': pub,
            },
          ]),
        )!;
        final copy = FirstContactPeer.fromSearchEntry(
          jsonDecode(jsonEncode(peer.toSiblingJson())),
        )!;
        expect(copy.userId, 342);
        expect(copy.identityKey, 'IK');
        expect(copy.devices.single.bundle, bundle('IK', otp: false));
        expect(copy.addresses.single.sid, sid);
      },
    );
  });

  group('forgetting (decision 54, E15i)', () {
    test(
      'the same frame delivered again is kept once and pushes nothing out',
      () async {
        for (final s in ['3:A', '3:B', '3:C']) {
          await contact.keep(userId: 342, deviceId: 2, signal: s, claim: ana);
        }
        await contact.keep(userId: 342, deviceId: 2, signal: '3:A', claim: ana);
        expect(
          [for (final k in store.byUserId(342)!.boxOrigin!.kept) k.signal],
          ['3:A', '3:B', '3:C'],
        );
      },
    );

    for (final state in [ContactState.blocked, ContactState.former]) {
      test('the queue still held on a ${state.name} record is owed a delete, '
          'then the record lets it go', () async {
        final queue = ContactQueue(
          rid: boxB64(List.filled(kBoxRidBytes, 1)),
          sid: 's',
          nid: 'n',
          authPriv: boxB64(List.filled(64, 2)),
          sealPriv: 'sp',
          sealPub: 'p',
        );
        await store.update(
          77,
          (_) => ContactRecord(
            userId: 77,
            username: 'b',
            tag: '0077',
            state: state,
            queues: [queue],
          ),
        );

        expect(await contact.letQueuesGo(), isTrue);

        expect(await store.owedQueueDeletes(), [
          (rid: queue.rid, key: queue.authPriv),
        ]);
        final record = store.byUserId(77);
        expect(record?.state, state == ContactState.blocked ? state : null);
        expect(record?.queues ?? const [], isEmpty);
      });
    }

    test('what is left of a friendship that ended, its queues gone and the app '
        'closed before the record was, goes too: it would refuse their next '
        'invitation for good', () async {
      await store.update(
        77,
        (_) => const ContactRecord(
          userId: 77,
          username: 'b',
          tag: '0077',
          state: ContactState.former,
        ),
      );

      expect(await contact.letQueuesGo(), isTrue);

      expect(store.byUserId(77), isNull);
    });

    test("a friend's queue is never owed a delete", () async {
      await store.update(
        77,
        (_) => ContactRecord(
          userId: 77,
          username: 'b',
          tag: '0077',
          state: ContactState.friend,
          queues: [
            ContactQueue(
              rid: boxB64(List.filled(kBoxRidBytes, 1)),
              sid: 's',
              nid: 'n',
              authPriv: boxB64(List.filled(64, 2)),
              sealPriv: 'sp',
              sealPub: 'p',
            ),
          ],
        ),
      );
      await contact.letQueuesGo();
      expect(await store.owedQueueDeletes(), isEmpty);
      expect(store.byUserId(77)?.queues, hasLength(1));
    });

    test(
      'a decline drops the request and tells nobody; a request the server '
      'carries is not ours to drop',
      () async {
        await contact.keep(userId: 342, deviceId: 2, signal: '3:A', claim: ana);
        final asked = store.byUserId(342)!;
        expect(await contact.decline(342), isTrue);
        expect(store.byUserId(342), isNull);
        expect(
          store.lost(asked),
          isFalse,
          reason: 'an older copy of the contacts must not ask again',
        );

        await store.update(
          13,
          (_) => const ContactRecord(
            userId: 13,
            username: 'u13',
            tag: '0013',
            state: ContactState.pendingIn,
            legacy: ContactLegacy(requestId: 77),
          ),
        );
        expect(await contact.decline(13), isFalse);
        expect(store.byUserId(13)?.state, ContactState.pendingIn);
      },
    );

    test(
      'a received request is forgotten 30 d after it began, a sent one only '
      'once an accept sent on its last day could no longer arrive (60 d); '
      'a younger one and a friendship are kept',
      () async {
        await contact.keep(userId: 342, deviceId: 2, signal: '3:A', claim: ana);
        await store.update(
          400,
          (_) => ContactRecord(
            userId: 400,
            username: 'asked',
            tag: '0400',
            state: ContactState.pendingOut,
            boxOrigin: ContactBoxOrigin(at: t0),
          ),
        );
        await store.update(
          401,
          (_) => ContactRecord(
            userId: 401,
            username: 'friend',
            tag: '0401',
            state: ContactState.friend,
            boxOrigin: ContactBoxOrigin(at: t0),
          ),
        );
        now = t0.add(BoxFirstContact.lifetime);
        final young = await contact.keep(
          userId: 500,
          deviceId: 1,
          signal: '3:Y',
          claim: ana,
        );
        expect(young, isTrue);

        expect(await contact.expired(), isEmpty, reason: 'exactly 30 d: kept');
        now = now.add(const Duration(milliseconds: 1));
        expect(await contact.expired(), [342], reason: 'the sent one waits');
        expect(
          BoxFirstContact.shownPending(store.byUserId(400)!, now),
          isFalse,
          reason: 'but is no longer shown as pending (decision 54)',
        );
        now = t0.add(BoxFirstContact.sentLifetime);
        expect(await contact.expired(), [342]);
        now = now.add(const Duration(milliseconds: 1));
        expect(
          await contact.expired(),
          unorderedEquals([342, 400, 500]),
          reason: '500 is 30 d old by now too',
        );
        await contact.forget([342, 400]);
        expect(store.byUserId(342), isNull);
        expect(store.byUserId(400), isNull);
        expect(store.byUserId(500)?.state, ContactState.pendingIn);
        expect(store.byUserId(401)?.state, ContactState.friend);
      },
    );

    test(
      "a decline of a request whose record holds our lapsed request's queue "
      'hides it but keeps the queue, so it can still be deleted: it goes only '
      'with the queue',
      () async {
        const queue = ContactQueue(
          rid: 'r',
          sid: 's',
          nid: 'n',
          authPriv: 'a',
          sealPriv: 'sp',
          sealPub: 'p',
        );
        await contact.asked(userId: 343, profile: ana, addresses: const []);
        await store.update(343, (r) => r!.copyWith(queues: [queue]));
        now = t0.add(BoxFirstContact.lifetime + const Duration(days: 1));
        await contact.keep(userId: 343, deviceId: 1, signal: '3:A', claim: ana);

        expect(await contact.decline(343), isTrue);
        final record = store.byUserId(343)!;
        expect(record.state, ContactState.former);
        expect(record.queues.single.rid, 'r');
        expect(record.boxOrigin?.kept, isEmpty);
        expect(
          await contact.keep(
            userId: 343,
            deviceId: 1,
            signal: '3:B',
            claim: ana,
          ),
          isFalse,
          reason: 'a hidden record takes no new frame',
        );

        await contact.forget([343]);
        expect(
          store.byUserId(343)?.queues.single.rid,
          'r',
          reason: 'never forgotten while it holds a queue',
        );
        await store.update(343, (r) => r!.copyWith(queues: const []));
        await contact.forget([343]);
        expect(store.byUserId(343), isNull);
      },
    );

    test(
      'the cap evicts a request holding a queue the same way: hidden, its '
      'queue kept for deletion',
      () async {
        const queue = ContactQueue(
          rid: 'r',
          sid: 's',
          nid: 'n',
          authPriv: 'a',
          sealPriv: 'sp',
          sealPub: 'p',
        );
        await contact.asked(userId: 99, profile: ana, addresses: const []);
        await store.update(99, (r) => r!.copyWith(queues: [queue]));
        now = t0.add(BoxFirstContact.lifetime + const Duration(days: 1));
        await contact.keep(userId: 99, deviceId: 1, signal: '3:A', claim: ana);
        for (var i = 0; i < BoxFirstContact.maxKept; i++) {
          now = now.add(const Duration(minutes: 1));
          await contact.keep(
            userId: 100 + i,
            deviceId: 1,
            signal: '3:$i',
            claim: (username: 'u$i', tag: '$i'),
          );
        }
        final record = store.byUserId(99)!;
        expect(record.state, ContactState.former);
        expect(record.queues.single.rid, 'r');
      },
    );
  });
}

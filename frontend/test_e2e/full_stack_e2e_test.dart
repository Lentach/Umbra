// Full-stack two-account wire harness for the key, device-list and
// provisioning contracts that survive the Phase 4 step 5 removal of the
// server's message/friend path.
//
// NOT part of the default `flutter test` suite — this directory is a sibling
// of `test/` precisely so `flutter test` (local + CI) never picks it up.
//
// Invocation contract:
//
//   docker-compose up                     # repo root: backend :3000 + Postgres
//   cd frontend && flutter test test_e2e
//
// What it proves, over the REAL wire (REST auth -> Socket.IO -> ChatGateway ->
// DTO validation -> Postgres -> broadcast) with REAL libsignal on both ends:
//   1. register -> socketReady (parseable, plausible serverTime) -> WS key upload
//   2. first contact: `setRequestQueue` + `searchUsers` hand a stranger each
//      device with a bundle and the published request queue (PR3.2)
//   3. a SERVED bundle builds a real session: first ciphertext is PreKey (3:),
//      replies ratchet to whisper (2:), a mid-conversation rebuild goes PreKey
//      again (the shape of the 2026-07 field incidents). The ciphertext is
//      handed across IN-PROCESS: no server handler relays messages any more,
//      and `box_roundtrip_test.dart` owns transport.
//   4. per-device key material, DAK enrollment + signed device list, the
//      provisioning ceremony and device revocation
//
// Fresh accounts EVERY run, by design: the server never purges unused
// one-time pre-keys and serves them oldest-first, so reusing accounts with
// fresh client keys would deterministically produce phantom bad-MAC failures.
// Register throttle is 10/hr per IP; `docker compose restart backend` resets
// the in-memory counters when iterating.
// Each run leaves 2 throwaway accounts (key bundles/OTPs, linked devices) in
// the TARGET dev DB — harmless local cruft; never point E2E_BASE_URL at
// production.

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:fireplace/services/device_link/link_crypto.dart';
import 'package:fireplace/services/device_list/device_authority_engine.dart';
import 'package:fireplace/services/device_list/device_list_canonical.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/e2e_test_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Must come AFTER binding init: the binding's HttpOverrides answers every
  // real request with 400, which would silently break REST and the WS upgrade.
  enableRealNetwork();

  final baseUrl = e2eBaseUrl();
  final runTag = DateTime.now().millisecondsSinceEpoch.toString();

  late E2eClient alice;
  late E2eClient bob;
  // PR3.2 first contact, captured in setUpAll and asserted in the group.
  late List<dynamic> bobFirstContact;
  late String bobRequestSid;
  late String bobSealPub;
  // Shared by the T2 device-list group (which enrolls alice) and the T3
  // provisioning group (which signs later mutations): the DAK private key
  // exists ONLY inside this engine instance.
  final engine = DeviceAuthorityEngine();

  /// Asserts the `"{type}:{base64}"` wire format and returns the type
  /// (3 = PreKeySignalMessage, 2 = SignalMessage/whisper).
  int wireType(String ciphertext) {
    expect(
      ciphertext,
      matches(RegExp(r'^\d+:[A-Za-z0-9+/]+=*$')),
      reason: 'ciphertext must be "{type}:{base64}"',
    );
    return int.parse(ciphertext.substring(0, ciphertext.indexOf(':')));
  }

  /// Pins the server clock field which protects irreversible expiry purges.
  void expectSocketReadyServerTime(dynamic payload, String clientLabel) {
    expect(
      payload,
      isA<Map<dynamic, dynamic>>(),
      reason: '$clientLabel socketReady must carry an object payload',
    );
    final serverTime = (payload as Map)['serverTime'];
    expect(
      serverTime,
      isA<String>(),
      reason: '$clientLabel socketReady.serverTime must be a string',
    );

    final serverTimeString = serverTime as String;
    expect(
      serverTimeString,
      isNotEmpty,
      reason: '$clientLabel socketReady.serverTime must not be empty',
    );
    final parsed = DateTime.tryParse(serverTimeString);
    expect(
      parsed,
      isNotNull,
      reason:
          '$clientLabel socketReady.serverTime must be a parseable ISO-8601 instant',
    );
    expect(
      parsed!.isUtc,
      isTrue,
      reason: '$clientLabel socketReady.serverTime must be UTC',
    );
    expect(
      parsed.difference(DateTime.now().toUtc()).abs(),
      lessThan(const Duration(minutes: 5)),
      reason:
          '$clientLabel socketReady.serverTime must be close to the test machine clock',
    );
  }

  /// Encrypts [content] on [sender] and decrypts it on [recipient], handing
  /// the ciphertext across in-process: the server relay that used to carry it
  /// is gone (transport is `box_roundtrip_test.dart`'s). Asserts the wire type
  /// and the exact plaintext.
  Future<void> hop(
    E2eClient sender,
    E2eClient recipient,
    String content, {
    required int expectedWireType,
  }) async {
    final ciphertext = await sender.encryptText(recipient.userId, content);
    expect(
      wireType(ciphertext),
      expectedWireType,
      reason: 'unexpected ciphertext type for "$content"',
    );
    expect(await recipient.decryptText(sender.userId, ciphertext), content);
  }

  setUpAll(() async {
    await requireBackendUp(baseUrl);

    // In-memory Signal key storage, same pattern as the in-process roundtrip
    // test. Both clients share one mock store via per-user key prefixes.
    // The analyzer only recognizes @visibleForTesting use under `test/`;
    // this IS a test, deliberately outside the default suite dir.
    // ignore: invalid_use_of_visible_for_testing_member
    FlutterSecureStorage.setMockInitialValues({});
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({});

    alice = E2eClient('alice', baseUrl);
    bob = E2eClient('bob', baseUrl);

    // 1. Fresh accounts + tokens (REST).
    await alice.registerFresh();
    await bob.registerFresh();

    // 2. Real sockets, authenticated via handshake auth token.
    final aliceSocketReady = await alice.connectSocket();
    expectSocketReadyServerTime(aliceSocketReady, alice.label);
    await bob.connectSocket();

    // 3. Signal identity + key bundle upload (WS, like EncryptionProvider).
    await alice.initializeAndUploadKeys();
    await bob.initializeAndUploadKeys();

    // 3b. First contact (metadata-privacy PR3.2), while still strangers: bob
    // publishes a request queue, alice finds him by handle. Captured here,
    // asserted by the first test of the group.
    String canonical32() => base64Url
        .encode(List<int>.generate(32, (_) => Random.secure().nextInt(256)))
        .replaceAll('=', '');
    bobRequestSid = canonical32();
    bobSealPub = canonical32();
    bob.events.discard('requestQueueSet');
    bob.socketService.socket!.emit('setRequestQueue', {
      'sid': bobRequestSid,
      'sealPub': bobSealPub,
    });
    expect(
      await bob.events.next('requestQueueSet', reason: 'bob publishes'),
      {'success': true},
    );
    alice.events.discard('searchUsersResult');
    alice.socketService.searchUsers('${bob.username}#${bob.tag}');
    bobFirstContact =
        await alice.events.next(
              'searchUsersResult',
              reason: 'alice searches bob',
            )
            as List<dynamic>;
  });

  tearDownAll(() {
    alice.dispose();
    bob.dispose();
  });

  group('full-stack E2E wire', () {
    test('searchUsers hands a stranger each device with a live one-time '
        'pre-key and the request queue it published (PR3.2)', () async {
      expect(bobFirstContact, hasLength(1));
      final found = bobFirstContact.single as Map;
      expect(found['id'], bob.userId);
      expect(found['authorization'], isNull, reason: 'bob never enrolled');
      final devices = found['devices'] as List;
      expect(devices, hasLength(1), reason: 'bob has exactly device 1');
      final device = devices.single as Map;
      expect(device['deviceId'], 1);
      expect(device['requestSid'], bobRequestSid);
      expect(device['sealPub'], bobSealPub);
      final bundle = device['bundle'] as Map;
      final otpId = bundle['oneTimePreKeyId'];
      expect(otpId, isA<int>(), reason: 'design §4.4: bundle WITH an OTP');
      // The claim hit the real pool: that one-time pre-key is spent, so no
      // later fetch can hand it out a second time.
      final spent = await e2eSql(
        'SELECT used FROM public.one_time_pre_keys '
        'WHERE "userId" = ${bob.userId} AND "deviceId" = 1 '
        'AND "keyId" = $otpId;',
      );
      expect(spent, [
        ['t'],
      ]);
    });

    test(
      'a served bundle builds a real session: first ciphertext is PreKey (3:) '
      'and the peer decrypts it',
      () async {
        final bundle = await alice.fetchBundleFor(bob.userId);
        expect(bundle['identityPublicKey'], isA<String>());
        expect(
          bundle['oneTimePreKeyId'],
          isNotNull,
          reason: 'fresh account must have unused one-time pre-keys',
        );
        await alice.encryption.buildSession(
          bob.userId,
          bundle,
          expectedIdentityBase64: null,
        );

        await hop(alice, bob, 'first-contact-$runTag', expectedWireType: 3);
      },
      timeout: const Timeout(Duration(minutes: 1)),
    );

    test(
      'replies ratchet to whisper (2:) in both directions, in order',
      () async {
        await hop(bob, alice, 'reply-1-$runTag', expectedWireType: 2);
        await hop(alice, bob, 'msg-2-$runTag', expectedWireType: 2);
        await hop(bob, alice, 'reply-2-$runTag', expectedWireType: 2);

        // Same plaintext twice must produce different ciphertexts (ratchet
        // advanced), and both must decrypt.
        final ct1 = await alice.encryptText(bob.userId, 'twin-$runTag');
        final ct2 = await alice.encryptText(bob.userId, 'twin-$runTag');
        expect(ct1, isNot(ct2), reason: 'ratchet must advance per message');
        expect(await bob.decryptText(alice.userId, ct1), 'twin-$runTag');
        expect(await bob.decryptText(alice.userId, ct2), 'twin-$runTag');
      },
      timeout: const Timeout(Duration(minutes: 1)),
    );

    test(
      'mid-conversation session rebuild goes PreKey (3:) and peer recovers',
      () async {
        // The 2026-07 field-incident shape: sender loses/rebuilds its session
        // mid-conversation; next message is a type-3 that the receiver must
        // process over its existing session state.
        await alice.encryption.deleteSession(bob.userId);
        final bundle = await alice.fetchBundleFor(bob.userId);
        await alice.encryption.buildSession(
          bob.userId,
          bundle,
          expectedIdentityBase64: null,
        );

        await hop(alice, bob, 'post-rebuild-$runTag', expectedWireType: 3);

        // Bidirectional sanity after the rebuild.
        await hop(bob, alice, 'post-rebuild-reply-$runTag', expectedWireType: 2);
      },
      timeout: const Timeout(Duration(minutes: 1)),
    );

    // Phase 1 (spec §4 + §5.1 + §8): key material is namespaced by
    // (userId, deviceId), the device a bundle lands in comes from the
    // SESSION, and a device that published nothing is served nothing.
    //
    // Hosted here rather than in a file of its own because /auth/register is
    // throttled 10/hr per IP and this suite already spends every one of them;
    // alice is an account with real published keys, which is all this needs.
    group('per-device key material (Phase 1 §4)', () {
      late String sharedIdentity;
      late int deviceOneRegistration;

      setUpAll(() async {
        final deviceOne = await alice.fetchBundleFor(alice.userId, deviceId: 1);
        sharedIdentity = deviceOne['identityPublicKey'] as String;
        deviceOneRegistration = deviceOne['registrationId'] as int;
      });

      test(
        'an upload lands on the SESSION\'s device, whatever the payload claims',
        () async {
          // A client naming someone else's device could scatter key material
          // across namespaces peers later fetch, or park a bundle where the
          // account's real device-1 lookup never sees it (spec §5.1). The
          // SAME-install re-upload (same registrationId — amendment (lxiv))
          // proves the claim is ignored:
          final claimed = await alice.uploadDeviceKeyBundle(
            deviceId: 2,
            identityPublicKey: sharedIdentity,
            registrationId: deviceOneRegistration,
          );
          expect(claimed['success'], isTrue);

          // It went to device 1 — this session's device...
          final one = await alice.fetchBundleFor(alice.userId, deviceId: 1);
          expect(one['registrationId'], deviceOneRegistration);
          expect(
            one['identityPublicKey'],
            sharedIdentity,
            reason: 'the account identity is unchanged, so no lock refusal',
          );

          // ...and device 2 still does not exist.
          final two = await alice.fetchBundleRawFor(alice.userId, deviceId: 2);
          expect(two['bundle'], isNull);

          // Amendment (lxiv) clause 1: the same upload with a DIFFERENT
          // registrationId is by construction a foreign install writing into a
          // namespace it does not own (identity and registrationId are minted
          // together, once) — the revoked-device-signs-back-in shape whose
          // clobber mixes two installs' X3DH halves. Refused, nothing written.
          // Pre-(lxiv) this very upload SUCCEEDED and this test asserted the
          // clobber landing; the contract changed deliberately.
          final foreign = await alice.uploadDeviceKeyBundle(
            deviceId: 2,
            identityPublicKey: sharedIdentity,
            registrationId: deviceOneRegistration + 1,
          );
          expect(foreign['success'], isFalse);
          expect(foreign['error'], 'device_material_conflict');
          final after = await alice.fetchBundleFor(alice.userId, deviceId: 1);
          expect(
            after['registrationId'],
            deviceOneRegistration,
            reason: 'a refused foreign write must leave the row untouched',
          );
        },
        timeout: const Timeout(Duration(minutes: 1)),
      );

      test(
        'one-time pre-keys follow the session device too',
        () async {
          await alice.uploadDeviceOneTimePreKeys(
            deviceId: 2,
            identityPublicKey: sharedIdentity,
            keyIds: const [900, 901],
            publicKeyPrefix: 'claimed-dev2-otp-',
          );

          // Device 2 has no bundle, so nothing is served for it at all.
          final two = await alice.fetchBundleRawFor(alice.userId, deviceId: 2);
          expect(two['bundle'], isNull);

          // The keys landed in device 1's namespace, where this session lives.
          final one = await alice.fetchBundleFor(alice.userId, deviceId: 1);
          expect(one['oneTimePreKeyPublic'], isNotNull);
        },
        timeout: const Timeout(Duration(minutes: 1)),
      );

      test(
        'an unknown device is served nothing, never another device\'s keys',
        () async {
          // Fail-closed: serving device 1's bundle for a device that never
          // uploaded one would build a session no such device can decrypt.
          final missing = await alice.fetchBundleRawFor(
            alice.userId,
            deviceId: 97,
          );

          expect(missing['bundle'], isNull);
        },
        timeout: const Timeout(Duration(minutes: 1)),
      );

      test(
        'a client that names no device still gets device 1 (§8 rollout)',
        () async {
          final legacy = await alice.fetchBundleFor(alice.userId);

          expect(legacy['identityPublicKey'], sharedIdentity);
          expect(legacy['registrationId'], deviceOneRegistration);
        },
        timeout: const Timeout(Duration(minutes: 1)),
      );
    });

    // Phase 2 T2 (spec §3/§5.2 + §12 amendments (d)/(g)): DAK enrollment,
    // the DAK-signed device list, and its falsifications — 2 (IK-signed
    // mutation), 3 (rollback/replay), 23 (byte-exact canonical), 25
    // (cross-construction signatures). Reuses alice (enrolling primary) and
    // bob (verifying peer): the register throttle budget is spent
    // (10/hr/IP across the suite), so NO new accounts here.
    group('DAK-signed device list (Phase 2 T2)', () {
      late IdentityKeyPair aliceIdentity;
      late int enrolledCreatedAt;
      late Map<String, dynamic> enrollPayload;
      late Map<String, dynamic> enrolledAuthorization;

      setUpAll(() async {
        aliceIdentity = IdentityKeyPair.fromSerialized(
          base64Decode(await alice.exportIdentityPair()),
        );
      });

      test('enrollment pins DAK + v1 signed list, serves it byte-exact, and a '
          'peer chain-verifies IK→E→DAK→list (I7, falsification 23)', () async {
        // An unenrolled account answers null — the fail-closed shape a
        // legacy-server probe also relies on (§8).
        final before = await bob.searchPeer(alice);
        expect(before['authorization'], isNull);

        alice.events.discard('deviceListChanged');
        enrolledCreatedAt = DateTime.now().millisecondsSinceEpoch;
        final result = await engine.enroll(
          userId: alice.userId,
          identity: aliceIdentity,
          createdAtMs: enrolledCreatedAt,
          send: (payload) {
            enrollPayload = payload;
            return alice.enrollDeviceAuthority(payload);
          },
        );
        expect(result.accepted, isTrue, reason: 'error=${result.error}');

        // The account's sessions learn about the accepted write (§7 row
        // 424: deviceListChanged).
        final changed = await alice.events.next(
          'deviceListChanged',
          where: (p) => p is Map && p['userId'] == alice.userId,
          reason: 'alice deviceListChanged v1',
        );
        expect((changed as Map)['listVersion'], 1);

        // Served BYTE-EXACT: the stored base64 is the minted base64,
        // character for character (falsification 23 transport rule).
        final own = await alice.fetchDeviceList(alice.userId);
        final auth = (own['authorization'] as Map).cast<String, dynamic>();
        expect(auth['listCanonical'], enrollPayload['listCanonical']);
        expect(auth['listSignature'], enrollPayload['listSignature']);
        expect(auth['dakPub'], enrollPayload['dakPub']);
        expect(auth['enrollmentSig'], enrollPayload['enrollmentSig']);
        expect(
          auth['enrollmentCreatedAt'],
          enrolledCreatedAt,
          reason: 'peers re-verify E over the exact signed createdAt',
        );
        expect(auth['listVersion'], 1);

        // Peer view: bob looks alice up the way a stranger does (`searchUsers`
        // serves the account's signed list beside each device's bundle — the
        // server no longer answers a peer's `getDeviceList`) and verifies the
        // FULL chain against his TOFU'd view of alice's identity key (I7).
        final found = await bob.searchPeer(alice);
        final tofuBundle =
            ((found['devices'] as List).single as Map)['bundle'] as Map;
        enrolledAuthorization = (found['authorization'] as Map)
            .cast<String, dynamic>();
        expect(
          enrolledAuthorization['listCanonical'],
          enrollPayload['listCanonical'],
          reason: 'listCanonical must survive the wire byte-exact',
        );
        final verdict = DeviceAuthorityEngine.verifyPeerDeviceList(
          authorization: enrolledAuthorization,
          tofuIdentityKeyBase64: tofuBundle['identityPublicKey'] as String,
          expectedUserId: alice.userId,
        );
        expect(verdict.ok, isTrue, reason: 'reason=${verdict.reason}');
        expect(verdict.deviceList!.devices.single.deviceId, 1);
      }, timeout: const Timeout(Duration(minutes: 2)));

      test(
        'one-time pre-keys under an UNPUBLISHED identity are refused on an '
        'ENROLLED account and the published pool survives (§5.1)',
        () async {
          // Observed live 2026-08-18: the lock refused a session's identity and
          // that same session still upserted 20 OTPs over the legitimate
          // device's keyId 0..19 slots. Unservable (the fetch filter pins the
          // published identity) but the victim's pool went empty until a peer
          // fetch re-triggered replenishment.
          //
          // Runs AFTER alice's enrolment: since (lxxiii) clause 1 the OTP site
          // is exempt on an UN-enrolled account (bundle + OTPs are emitted back
          // to back and the keys may land first), so only an enrolled account
          // refuses here.
          final before = await alice.fetchBundleFor(alice.userId, deviceId: 1);
          final publishedIdentity = before['identityPublicKey'] as String;

          await alice.uploadDeviceOneTimePreKeys(
            deviceId: 1,
            identityPublicKey: 'unpublished-identity-$runTag',
            keyIds: const [0, 1],
            publicKeyPrefix: 'foreign-otp-',
            expectRefusal: 'identity_locked',
          );

          // The account still serves a key, and never the refused epoch's.
          final served = await alice.fetchBundleFor(alice.userId, deviceId: 1);
          expect(served['identityPublicKey'], publishedIdentity);
          final otp = served['oneTimePreKeyPublic'] as String?;
          expect(
            otp,
            isNotNull,
            reason: 'the refusal must not have emptied the pool',
          );
          expect(otp, isNot(startsWith('foreign-otp-')));
        },
        timeout: const Timeout(Duration(minutes: 1)),
      );

      test('a second enrollment is refused — first-write-wins, the DAK '
          'authority is born once (I2)', () async {
        final second = DeviceAuthorityEngine();
        final result = await second.enroll(
          userId: alice.userId,
          identity: aliceIdentity,
          send: alice.enrollDeviceAuthority,
        );
        expect(result.accepted, isFalse);
        expect(result.error, 'already_enrolled');

        // Nothing moved: the pinned enrollment is the original one.
        final own = await alice.fetchDeviceList(alice.userId);
        final auth = (own['authorization'] as Map).cast<String, dynamic>();
        expect(auth['dakPub'], enrollPayload['dakPub']);
        expect(auth['listVersion'], 1);
      }, timeout: const Timeout(Duration(minutes: 1)));

      test('a list mutation signed by IK instead of DAK is rejected by the '
          'server and by the peer verifier (falsification 2)', () async {
        final canonical = encodeCanonicalDeviceList(
          DeviceList(
            userId: alice.userId,
            version: 2,
            devices: [
              DeviceListEntry(
                deviceId: 1,
                platform: 'android',
                addedAtMs: enrolledCreatedAt,
              ),
            ],
          ),
        );
        // Signed with the CORRECT list context but the WRONG authority:
        // the account's identity key (what a compromised linked PWA holds).
        final ikSignature = Curve.calculateSignature(
          aliceIdentity.getPrivateKey(),
          buildDeviceListMessage(canonical),
        );
        final answer = await alice.updateDeviceList({
          'listCanonical': base64Encode(canonical),
          'listSignature': base64Encode(ikSignature),
        });
        expect(answer['success'], isFalse);
        expect(answer['error'], 'invalid_list_signature');

        // Client half: the same forgery presented as a getDeviceList
        // answer is refused by the chain verifier.
        final verdict = DeviceAuthorityEngine.verifyPeerDeviceList(
          authorization: {
            ...enrolledAuthorization,
            'listVersion': 2,
            'listCanonical': base64Encode(canonical),
            'listSignature': base64Encode(ikSignature),
          },
          tofuIdentityKeyBase64: base64Encode(
            aliceIdentity.getPublicKey().serialize(),
          ),
          expectedUserId: alice.userId,
        );
        expect(verdict.ok, isFalse);
        expect(verdict.reason, 'invalid_list_signature');

        // The stored list did not move.
        final own = await alice.fetchDeviceList(alice.userId);
        expect((own['authorization'] as Map)['listVersion'], 1);
      }, timeout: const Timeout(Duration(minutes: 1)));

      test('version rollback, replay, and unsigned mutations are refused '
          'loudly; a valid v2 advances (falsification 3)', () async {
        final v2 = DeviceList(
          userId: alice.userId,
          version: 2,
          devices: [
            DeviceListEntry(
              deviceId: 1,
              platform: 'android',
              addedAtMs: enrolledCreatedAt,
              name: 'primary',
            ),
          ],
        );
        alice.events.discard('deviceListChanged');
        final v2Payload = engine.signList(v2);
        final accepted = await alice.updateDeviceList(v2Payload);
        expect(accepted['success'], isTrue, reason: '$accepted');
        expect(accepted['listVersion'], 2);
        final changed = await alice.events.next(
          'deviceListChanged',
          where: (p) => p is Map && p['listVersion'] == 2,
          reason: 'alice deviceListChanged v2',
        );
        expect((changed as Map)['userId'], alice.userId);

        // Replay of the accepted v2 → refused (version <= stored).
        final replayed = await alice.updateDeviceList(v2Payload);
        expect(replayed['success'], isFalse);
        expect(replayed['error'], 'stale_version');

        // Rollback: a FRESH valid signature over version 1 → refused.
        final rollback = await alice.updateDeviceList(
          engine.signList(
            DeviceList(
              userId: alice.userId,
              version: 1,
              devices: [
                DeviceListEntry(
                  deviceId: 1,
                  platform: 'android',
                  addedAtMs: enrolledCreatedAt,
                ),
              ],
            ),
          ),
        );
        expect(rollback['success'], isFalse);
        expect(rollback['error'], 'stale_version');

        // Unsigned/garbage signature at a NEW version → refused.
        final v3 = engine.signList(
          DeviceList(userId: alice.userId, version: 3, devices: v2.devices),
        );
        final unsigned = await alice.updateDeviceList({
          'listCanonical': v3['listCanonical'],
          'listSignature': base64Encode(Uint8List(64)),
        });
        expect(unsigned['success'], isFalse);
        expect(unsigned['error'], 'invalid_list_signature');

        // The stored list is exactly the accepted v2, byte-exact.
        final own = await alice.fetchDeviceList(alice.userId);
        final auth = (own['authorization'] as Map).cast<String, dynamic>();
        expect(auth['listVersion'], 2);
        expect(auth['listCanonical'], v2Payload['listCanonical']);

        // Client half of the rollback flag: a peer that pinned v2 and is
        // then served the old v1 answer raises the LOUD flag (I7).
        final verdict = DeviceAuthorityEngine.verifyPeerDeviceList(
          authorization: enrolledAuthorization,
          tofuIdentityKeyBase64: base64Encode(
            aliceIdentity.getPublicKey().serialize(),
          ),
          expectedUserId: alice.userId,
          previousVersion: 2,
        );
        expect(verdict.ok, isFalse);
        expect(verdict.reason, 'version_rollback');
      }, timeout: const Timeout(Duration(minutes: 2)));

      test('an ambiguous canonical is rejected AT PARSE even when correctly '
          'DAK-signed (falsification 23)', () async {
        // Duplicate-key bytes a canonical writer can never produce, signed
        // with the REAL enrolled DAK so only the parser can refuse them.
        final duplicateKey = Uint8List.fromList(
          utf8.encode(
            '{"userId":${alice.userId},"version":4,"version":4,"devices":'
            '[{"addedAt":1,"deviceId":1,"platform":"android"}]}',
          ),
        );
        // ignore: invalid_use_of_visible_for_testing_member
        final dupSig = engine.debugSignCanonicalBytes(duplicateKey);
        final dup = await alice.updateDeviceList({
          'listCanonical': base64Encode(duplicateKey),
          'listSignature': base64Encode(dupSig),
        });
        expect(dup['success'], isFalse);
        expect(dup['error'], 'invalid_canonical');

        // Whitespace re-serialization of a valid list: same rejection.
        final whitespace = Uint8List.fromList(
          utf8.encode(
            '{"userId":${alice.userId}, "version":4,"devices":'
            '[{"addedAt":1,"deviceId":1,"platform":"android"}]}',
          ),
        );
        // ignore: invalid_use_of_visible_for_testing_member
        final wsSig = engine.debugSignCanonicalBytes(whitespace);
        final ws = await alice.updateDeviceList({
          'listCanonical': base64Encode(whitespace),
          'listSignature': base64Encode(wsSig),
        });
        expect(ws['success'], isFalse);
        expect(ws['error'], 'invalid_canonical');

        // The client parser refuses the identical bytes (shared grammar).
        expect(
          () => parseCanonicalDeviceList(duplicateKey),
          throwsA(isA<CanonicalDeviceListException>()),
        );

        final own = await alice.fetchDeviceList(alice.userId);
        expect((own['authorization'] as Map)['listVersion'], 2);
      }, timeout: const Timeout(Duration(minutes: 1)));

      test('a signature minted for one construction is rejected by every '
          'other construction\'s verifier (falsification 25)', () async {
        // Enrollment signature presented as a list signature.
        final crossList = await alice.updateDeviceList({
          'listCanonical': enrollPayload['listCanonical'],
          'listSignature': enrollPayload['enrollmentSig'],
        });
        expect(crossList['success'], isFalse);
        expect(crossList['error'], 'invalid_list_signature');

        // bob (unenrolled) attempts enrollment whose E-slot carries other
        // constructions' signatures. His engine mints honestly, then the
        // signature is swapped — everything else stays valid.
        final bobIdentity = IdentityKeyPair.fromSerialized(
          base64Decode(await bob.exportIdentityPair()),
        );
        final bobEngine = DeviceAuthorityEngine();
        final bobPayload = bobEngine.mintEnrollment(
          userId: bob.userId,
          identity: bobIdentity,
          createdAtMs: DateTime.now().millisecondsSinceEpoch,
        );

        // (a) The DAK list signature presented as the enrollment sig.
        final listAsEnroll = await bob.enrollDeviceAuthority({
          ...bobPayload,
          'enrollmentSig': bobPayload['listSignature'],
        });
        expect(listAsEnroll['success'], isFalse);
        expect(listAsEnroll['error'], 'invalid_enrollment_signature');

        // (b) A FROZEN §6.1 registration-lock signature (0x05-leading
        // layout, no context) presented as the enrollment sig — the
        // CVE-2022-39250-class replay amendment (d) exists to kill.
        final ikSerialized = bobIdentity.getPublicKey().serialize();
        final lockMessage = Uint8List.fromList([
          ...ikSerialized,
          ...utf8.encode('${bob.userId}'),
          ...List<int>.generate(32, (i) => i),
        ]);
        final lockSig = Curve.calculateSignature(
          bobIdentity.getPrivateKey(),
          lockMessage,
        );
        final lockAsEnroll = await bob.enrollDeviceAuthority({
          ...bobPayload,
          'enrollmentSig': base64Encode(lockSig),
        });
        expect(lockAsEnroll['success'], isFalse);
        expect(lockAsEnroll['error'], 'invalid_enrollment_signature');

        // The refusals wrote nothing: bob is still unenrolled.
        final bobOwn = await bob.fetchDeviceList(bob.userId);
        expect(bobOwn['authorization'], isNull);
      }, timeout: const Timeout(Duration(minutes: 1)));
    });

    // Decision 175. Alice is ENROLLED here (the T2 group left her so), which is
    // the only account an app from before that could still link a device to.
    // Such an app prints the answer as it is and spins for ever without one.
    test('nobody can open a link any more: both sides of a locked account are '
        'answered in plain words, and no device number is spent', () async {
      Future<String> nextDeviceId() async => (await e2eSql(
        'SELECT "nextDeviceId" FROM users WHERE id = ${alice.userId};',
      )).single.single;
      final before = await nextDeviceId();

      for (final role in [null, 'new', 'primary']) {
        final answer = await alice.openProvisioning(role: role);
        expect(answer['success'], isFalse, reason: 'role $role: $answer');
        expect(
          answer['error'],
          allOf(contains('Linking is closed'), contains('Łączenie wyłączone')),
        );
        expect(answer.containsKey('provisioningId'), isFalse);
      }
      expect(await nextDeviceId(), before);

      // A code issued before the server was replaced: its stage is gone.
      final hello = await alice.provisioningHello(
        provisioningId: '3f2c8a1e-9b7d-4c5a-8e2f-1a6b3c9d0e4f',
        ephPubP: base64Encode(
          linkEphemeralPublicBytes(generateLinkEphemeral()),
        ),
      );
      expect(hello['success'], isFalse);
      expect(hello['error'], 'unknown_stage');
    });

    test('no unexpected socket errors surfaced during the run', () {
      expect(
        alice.events.errors,
        isEmpty,
        reason: 'alice received server error events',
      );
      expect(
        bob.events.errors,
        isEmpty,
        reason: 'bob received server error events',
      );
    });
  });
}

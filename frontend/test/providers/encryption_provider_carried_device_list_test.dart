import 'dart:convert';

import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/services/device_list/device_authority_engine.dart';
import 'package:fireplace/services/device_list/device_list_canonical.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Metadata-privacy slice (e), decisions 50–51, E50a–E50c: a friend's device
/// list carried INSIDE E2E (a `list_update`, or the new device's own
/// handoff) is adopted with no server lookup — but only under the DAK this
/// device last verified from the server. Every linked device, a revoked one
/// too, holds the account identity key, so a list signed by a DAK the
/// identity endorsed is NOT enough (E50a).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const ownUserId = 7;
  const peerId = 42;

  late EncryptionProvider provider;
  late List<Map<String, dynamic>> emitted;
  late DeviceAuthorityEngine peerEngine;
  late IdentityKeyPair peerIdentity;
  late Map<String, dynamic> enrollment;

  List<DeviceListEntry> devicesUpTo(int n, {Set<int> revoked = const {}}) => [
    for (var d = 1; d <= n; d++)
      DeviceListEntry(
        deviceId: d,
        platform: 'web',
        addedAtMs: d * 1000,
        revokedAtMs: revoked.contains(d) ? 9000 : null,
      ),
  ];

  Map<String, dynamic> signedBy(
    DeviceAuthorityEngine engine,
    Map<String, dynamic> enrollmentPayload,
    int version,
    List<DeviceListEntry> devices,
  ) {
    final signed = engine.signList(
      DeviceList(userId: peerId, version: version, devices: devices),
    );
    return {
      'dakPub': enrollmentPayload['dakPub'],
      'enrollmentSig': enrollmentPayload['enrollmentSig'],
      'enrollmentCreatedAt': enrollmentPayload['createdAt'],
      'listVersion': version,
      'listSignature': signed['listSignature'],
      'listCanonical': signed['listCanonical'],
    };
  }

  Map<String, dynamic> genuine(int version, List<DeviceListEntry> devices) =>
      signedBy(peerEngine, enrollment, version, devices);

  /// A list a REVOKED device of the peer can mint: it holds the account
  /// identity key (link blob), so it endorses a DAK of its own.
  Map<String, dynamic> forgedByRevokedDevice(
    int version,
    List<DeviceListEntry> devices,
  ) {
    final rogue = DeviceAuthorityEngine();
    final rogueEnrollment = rogue.mintEnrollment(
      userId: peerId,
      identity: peerIdentity,
      createdAtMs: 555,
    );
    return signedBy(rogue, rogueEnrollment, version, devices);
  }

  /// A list anyone WITHOUT the account identity key can mint — the server
  /// among them: its DAK is endorsed by a key that is not the peer's.
  Map<String, dynamic> forgedByStranger(
    int version,
    List<DeviceListEntry> devices,
  ) {
    final stranger = DeviceAuthorityEngine();
    final strangerEnrollment = stranger.mintEnrollment(
      userId: peerId,
      identity: generateIdentityKeyPair(),
      createdAtMs: 777,
    );
    return signedBy(stranger, strangerEnrollment, version, devices);
  }

  /// Lookups of the peer's list, by handle (`lookupBoxPeerList`).
  int lookups() => emitted.where((e) => e['event'] == 'lookup').length;

  /// Serves [answer] to every lookup of the peer's list by handle.
  void serveTo(EncryptionProvider p, Map<String, dynamic>? Function() answer) {
    p
      ..listsByHandle = ((user) => user == peerId)
      ..lookupBoxPeerList = (user) async {
        emitted.add({
          'event': 'lookup',
          'data': {'userId': user},
        });
        return answer();
      };
  }

  void serve(Map<String, dynamic>? Function() answer) =>
      serveTo(provider, answer);

  Future<EncryptionProvider> freshProvider({DateTime Function()? clock}) async {
    final p = EncryptionProvider(clock: clock);
    p.setEmitCallback((event, data) {
      emitted.add({'event': event, 'data': data});
      if (event == 'checkOwnKeyBundle')
        p.onOwnKeyBundleStatus({'exists': false});
    });
    await p.initializeE2E(ownUserId);
    return p;
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    emitted = <Map<String, dynamic>>[];
    provider = await freshProvider();
    peerEngine = DeviceAuthorityEngine();
    peerIdentity = generateIdentityKeyPair();
    enrollment = peerEngine.mintEnrollment(
      userId: peerId,
      identity: peerIdentity,
      createdAtMs: 1234567890,
    );
    await provider.encryptionService.debugSavePeerIdentity(
      peerId,
      base64Encode(peerIdentity.getPublicKey().serialize()),
    );
  });

  /// The peer's list as the SERVER verified it: v1, devices 1–2.
  Future<void> serverVerified() async {
    serve(() => genuine(1, devicesUpTo(2)));
    await provider.getVerifiedDeviceList(peerId);
    emitted.clear();
  }

  test('a newer carried list under the pinned DAK is adopted with no lookup '
      '(decision 50)', () async {
    await serverVerified();

    final outcome = await provider.adoptCarriedDeviceList(
      peerId,
      genuine(2, devicesUpTo(3)),
    );

    expect(outcome, CarriedListOutcome.adopted);
    expect(provider.cachedDeviceList(peerId)?.version, 2);
    expect(provider.cachedDeviceList(peerId)?.liveDeviceIds, [1, 2, 3]);
    expect(lookups(), 0, reason: 'no server lookup names the pair');
  });

  test('E50a: a list signed by a DAK the account identity endorsed but the '
      'server never served is NOT adopted — one server lookup decides '
      '(falsification: a revoked device holds ikPriv)', () async {
    await serverVerified();
    serve(() => genuine(1, devicesUpTo(2)));

    final outcome = await provider.adoptCarriedDeviceList(
      peerId,
      forgedByRevokedDevice(5, devicesUpTo(4, revoked: {1, 2})),
    );

    expect(outcome, CarriedListOutcome.refetched);
    expect(
      provider.cachedDeviceList(peerId)?.liveDeviceIds,
      [1, 2],
      reason: 'the forged list must never enter the cache',
    );
    expect(lookups(), 1);
    await pumpEventQueue();
    expect(
      provider.peersWithChangedIdentity,
      isNot(contains(peerId)),
      reason: 'a carried list is peer data, never an I7 alarm',
    );
  });

  test(
    'E50a: the fallback lookup is spent once per account per session',
    () async {
      await serverVerified();
      serve(() => genuine(1, devicesUpTo(2)));

      await provider.adoptCarriedDeviceList(
        peerId,
        forgedByRevokedDevice(5, devicesUpTo(3)),
      );
      final second = await provider.adoptCarriedDeviceList(
        peerId,
        forgedByRevokedDevice(6, devicesUpTo(3)),
      );

      expect(second, CarriedListOutcome.refused);
      expect(lookups(), 1, reason: 'a forger must not buy a lookup per frame');
    },
  );

  group('BOX-CARRIED-LIST-ORACLE: a carried list the pinned identity does '
      'not vouch for spends no lookup', () {
    // A request-queue frame is journaled for any friend before identity or
    // decrypt, so a lookup bought by an unvouched list would let the server
    // probe which accounts are this device's box friends.
    test('a DAK the identity never endorsed, under a held list', () async {
      await serverVerified();
      serve(() => genuine(1, devicesUpTo(2)));

      final outcome = await provider.adoptCarriedDeviceList(
        peerId,
        forgedByStranger(5, devicesUpTo(4)),
      );

      expect(outcome, CarriedListOutcome.refused);
      expect(lookups(), 0);
      expect(provider.cachedDeviceList(peerId)?.liveDeviceIds, [1, 2]);
    });

    test(
      'a DAK the identity never endorsed, with no server list yet',
      () async {
        serve(() => genuine(1, devicesUpTo(2)));

        final outcome = await provider.adoptCarriedDeviceList(
          peerId,
          forgedByStranger(5, devicesUpTo(4)),
        );

        expect(outcome, CarriedListOutcome.refused);
        expect(lookups(), 0);
        expect(provider.cachedDeviceList(peerId), isNull);
      },
    );

    test('an endorsed DAK whose list signature does not verify', () async {
      await serverVerified();
      serve(() => genuine(1, devicesUpTo(2)));
      final endorsed = forgedByRevokedDevice(5, devicesUpTo(4));
      final otherList = forgedByRevokedDevice(5, devicesUpTo(3));

      final outcome = await provider.adoptCarriedDeviceList(peerId, {
        ...endorsed,
        'listCanonical': otherList['listCanonical'],
      });

      expect(outcome, CarriedListOutcome.refused);
      expect(lookups(), 0);
      expect(provider.cachedDeviceList(peerId)?.liveDeviceIds, [1, 2]);
    });

    test('no identity pinned for the account', () async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      provider = await freshProvider();
      emitted.clear();
      expect(
        await provider.encryptionService.peerTofuIdentityBase64(peerId),
        isNull,
      );
      serve(() => genuine(1, devicesUpTo(2)));

      final outcome = await provider.adoptCarriedDeviceList(
        peerId,
        genuine(2, devicesUpTo(3)),
      );

      expect(outcome, CarriedListOutcome.refused);
      expect(lookups(), 0);
    });

    test('a forged list does not spend the one lookup a real DAK change '
        'needs (decision 60)', () async {
      await serverVerified();
      serve(() => genuine(1, devicesUpTo(2)));

      await provider.adoptCarriedDeviceList(
        peerId,
        forgedByStranger(5, devicesUpTo(4)),
      );
      final real = await provider.adoptCarriedDeviceList(
        peerId,
        forgedByRevokedDevice(6, devicesUpTo(3)),
      );

      expect(real, CarriedListOutcome.refetched);
      expect(lookups(), 1);
    });
  });

  test('a carried list at or below the held version is ignored before any '
      'check — a replay is never a rollback alarm', () async {
    serve(() => genuine(3, devicesUpTo(3)));
    await provider.getVerifiedDeviceList(peerId);
    emitted.clear();

    final outcome = await provider.adoptCarriedDeviceList(
      peerId,
      genuine(2, devicesUpTo(2)),
    );

    expect(outcome, CarriedListOutcome.stale);
    expect(provider.cachedDeviceList(peerId)?.version, 3);
    expect(lookups(), 0);
    await pumpEventQueue();
    expect(provider.peersWithChangedIdentity, isNot(contains(peerId)));
  });

  // A restored friend's handoff (2026-12-07): this device had dropped the
  // friend's list on a rebuild request, the lookup that owed had not
  // answered, and the handoff carrying the very version pinned came back
  // `stale` with nothing held — its sender was then refused `not_live`.
  group('a carried list at the PINNED version while none is held', () {
    late EncryptionProvider next;

    /// The next process holds v2 from disk, then a rebuild request drops it
    /// and no lookup answers.
    setUp(() async {
      await serverVerified();
      await provider.adoptCarriedDeviceList(peerId, genuine(2, devicesUpTo(3)));
      next = await freshProvider();
      next
        ..listsByHandle = ((user) => user == peerId)
        ..lookupBoxPeerList = (user) async {
          emitted.add({
            'event': 'lookup',
            'data': {'userId': user},
          });
          throw StateError('unanswered');
        };
      next.onSessionRebuildNeeded({'fromUserId': peerId});
      await pumpEventQueue();
      expect(next.cachedDeviceList(peerId), isNull);
      emitted.clear();
    });

    test('is held again with no lookup', () async {
      final outcome = await next.adoptCarriedDeviceList(
        peerId,
        genuine(2, devicesUpTo(3)),
      );

      expect(outcome, CarriedListOutcome.adopted);
      expect(next.cachedDeviceList(peerId)?.version, 2);
      expect(next.cachedDeviceList(peerId)?.liveDeviceIds, [1, 2, 3]);
      expect(lookups(), 0);
    });

    test('under a DAK the server never served stays stale: nothing held, '
        'no lookup bought', () async {
      final outcome = await next.adoptCarriedDeviceList(
        peerId,
        forgedByRevokedDevice(2, devicesUpTo(4)),
      );

      expect(outcome, CarriedListOutcome.stale);
      expect(next.cachedDeviceList(peerId), isNull);
      expect(lookups(), 0);
    });

    test('a stranger cannot have one held', () async {
      final outcome = await next.adoptCarriedDeviceList(
        peerId,
        forgedByStranger(2, devicesUpTo(4)),
      );

      expect(outcome, CarriedListOutcome.stale);
      expect(next.cachedDeviceList(peerId), isNull);
      expect(lookups(), 0);
    });

    test('below the pin is still ignored', () async {
      final outcome = await next.adoptCarriedDeviceList(
        peerId,
        genuine(1, devicesUpTo(2)),
      );

      expect(outcome, CarriedListOutcome.stale);
      expect(next.cachedDeviceList(peerId), isNull);
      expect(lookups(), 0);
    });
  });

  test('a carried list for an account never verified from the server is not '
      'adopted: the pin comes only from the server', () async {
    serve(() => genuine(2, devicesUpTo(3)));

    final outcome = await provider.adoptCarriedDeviceList(
      peerId,
      genuine(2, devicesUpTo(3)),
    );

    expect(outcome, CarriedListOutcome.refetched);
    expect(lookups(), 1);
    expect(provider.cachedDeviceList(peerId)?.version, 2);
  });

  // Mutation: `adoptCarriedDeviceList` leaves the friend's initial lookup of
  // this process spent, so the carried one fails `lookup spent` unseen.
  test('a friend looked up by handle still gets its one carried lookup, and '
      'no id leaves (decision 114)', () async {
    final moved = forgedByRevokedDevice(2, devicesUpTo(2));
    var served = genuine(1, devicesUpTo(1));
    var byHandle = 0;
    provider
      ..listsByHandle = ((peer) => peer == peerId)
      ..lookupBoxPeerList = (peer) async {
        byHandle++;
        return served;
      };
    await provider.getVerifiedDeviceList(peerId);
    expect(byHandle, 1);

    served = moved;
    final outcome = await provider.adoptCarriedDeviceList(peerId, moved);

    expect(outcome, CarriedListOutcome.refetched);
    expect(byHandle, 2);
    expect(provider.cachedDeviceList(peerId)?.liveDeviceIds, [1, 2]);

    final again = await provider.adoptCarriedDeviceList(
      peerId,
      forgedByRevokedDevice(6, devicesUpTo(3)),
    );
    expect(again, CarriedListOutcome.refused);
    expect(byHandle, 2);
    expect(lookups(), 0);
  });

  // Mutation: the first-lookup branch of `_takeLookup` sets no floor, so the
  // lookup a carried list bought (E114l) leaves the next rebuild request free
  // to drop the list it just brought and buy another (E114o, second review).
  test('the carried lookup sets the floor like every lookup: a rebuild request '
      'seconds later keeps the list it brought', () async {
    var now = DateTime.utc(2026, 10, 22, 12);
    final timed = await freshProvider(clock: () => now);
    final moved = forgedByRevokedDevice(2, devicesUpTo(2));
    var served = genuine(1, devicesUpTo(1));
    timed
      ..listsByHandle = ((peer) => peer == peerId)
      ..lookupBoxPeerList = (peer) async => served;
    await timed.getVerifiedDeviceList(peerId);

    now = now.add(const Duration(minutes: 10));
    served = moved;
    await timed.adoptCarriedDeviceList(peerId, moved);
    expect(timed.cachedDeviceList(peerId)?.liveDeviceIds, [1, 2]);

    timed.onSessionRebuildNeeded({'fromUserId': peerId});

    expect(timed.cachedDeviceList(peerId)?.liveDeviceIds, [1, 2]);
  });

  test('a carried "not enrolled" is never adopted', () async {
    await serverVerified();

    final outcome = await provider.adoptCarriedDeviceList(peerId, null);

    expect(outcome, CarriedListOutcome.refused);
    expect(provider.cachedDeviceList(peerId)?.liveDeviceIds, [1, 2]);
    expect(lookups(), 0);
  });

  test('decision 51: a peer list survives a restart — the next process holds '
      'it with no lookup, and the DAK pin with it', () async {
    await serverVerified();
    await provider.adoptCarriedDeviceList(peerId, genuine(2, devicesUpTo(3)));

    final next = await freshProvider();
    emitted.clear();

    expect(next.cachedDeviceList(peerId)?.version, 2);
    expect(next.cachedDeviceList(peerId)?.liveDeviceIds, [1, 2, 3]);
    serveTo(next, () => genuine(2, devicesUpTo(3)));

    final forged = await next.adoptCarriedDeviceList(
      peerId,
      forgedByRevokedDevice(9, devicesUpTo(4)),
    );
    expect(
      forged,
      CarriedListOutcome.refetched,
      reason: 'the restored pin still refuses a DAK the server never served',
    );
    expect(next.cachedDeviceList(peerId)?.version, 2);
  });

  test("only a box peer's list is kept: an old-path peer's is looked up "
      'afresh after a restart, as before slice (e)', () async {
    serve(() => genuine(1, devicesUpTo(2)));
    await provider.getVerifiedDeviceList(peerId);
    expect((await freshProvider()).cachedDeviceList(peerId), isNull);

    provider
      ..keepsDeviceListFor = ((peer) => peer == peerId)
      ..invalidateDeviceList(peerId, byPerson: true);
    serve(() => genuine(2, devicesUpTo(3)));
    await provider.getVerifiedDeviceList(peerId);
    await pumpEventQueue();
    expect((await freshProvider()).cachedDeviceList(peerId)?.version, 2);
  });
}

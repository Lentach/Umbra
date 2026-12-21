import 'dart:convert';

import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/services/device_link/dak_store.dart';
import 'package:fireplace/services/device_link/link_ceremony_controller.dart';
import 'package:fireplace/services/device_link/link_crypto.dart';
import 'package:fireplace/services/device_list/device_authority_engine.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/lock_server.dart';

/// Issue #384. The §6.2 reset re-enrols this device over a PENDING DAK and
/// promotes it only on the server's acceptance. When that acceptance is lost
/// (socket drop, timeout, the app killed) the server has pinned the pending
/// DAK, stops offering, and the live DAK here is the orphaned old one: every
/// list this device signed after that was refused and the lock never armed,
/// until another 72 h reset. The verified own list is the proof the answer
/// could not give: a pending DAK it names is promoted.
void main() {
  const userId = 9;
  late EncryptionService service;
  late EncryptionProvider encryption;
  late LinkCeremonyController controller;
  late FakeLockServer server;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    service = EncryptionService();
    await service.initialize(
      userId,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    encryption = EncryptionProvider(service: service)..markE2EInitialized();
    server = FakeLockServer(userId: userId)..encryption = encryption;
    // A fresh controller over what is already persisted: the same state the
    // next app start sees after a kill right behind the server's acceptance.
    controller = LinkCeremonyController(
      userId: userId,
      emit: server.fromController,
      identity: encryption.linkGateway(),
      adoptSession: (_) async {},
      reconnect: (_) async {},
    );
    server.controller = controller;
  });

  tearDown(() => controller.dispose());

  /// A replacement enrolment as the reset mints it: its DAK and the row the
  /// server keeps once it accepted the enrolment. [identity] overrides the
  /// account identity the row is signed under.
  Future<(DakRecord, Map<String, dynamic>)> replacementEnrolment({
    IdentityKeyPair? identity,
  }) async {
    final engine = DeviceAuthorityEngine();
    final payload = engine.mintEnrollment(
      userId: userId,
      identity: identity ?? await encryption.linkGateway().ownIdentityKeyPair(),
      createdAtMs: 1755600000000,
    );
    final exported = engine.exportDakForPersistence();
    return (
      DakRecord(
        userId: userId,
        dakPub: exported['dakPub']!,
        dakPriv: exported['dakPriv']!,
        createdAtMs: 1755600000000,
      ),
      FakeLockServer.authorizationFrom(payload),
    );
  }

  test('a pending DAK the verified list names is promoted, and the device '
      'signs with it', () async {
    await controller.mintDak(); // the orphaned pre-reset authority
    final (pending, row) = await replacementEnrolment();
    await DakStore().persistPendingArmed(pending);
    server.authorization = row; // accepted; the answer never arrived

    expect(
      await controller.confirmHeldDakEnrolled(const Duration(seconds: 3)),
      isTrue,
    );
    expect((await DakStore().read(userId: userId))?.dakPub, pending.dakPub);
    expect(await DakStore().readPending(userId: userId), isNull);

    // A list signed now verifies under the DAK the server pinned.
    await controller.renameDevice(1, 'phone');
    final update =
        server.emitted.firstWhere((e) => e.$1 == 'updateDeviceList').$2
            as Map<String, dynamic>;
    expect(
      verifyDeviceListSignature(
        dakPubSerialized: base64Decode(pending.dakPub),
        canonicalBytes: base64Decode(update['listCanonical'] as String),
        signature: base64Decode(update['listSignature'] as String),
      ),
      isTrue,
    );
  });

  test('a pending DAK the verified list does NOT name stays pending and '
      'the live DAK is kept', () async {
    await controller.mintDak();
    final live = (await DakStore().read(userId: userId))!;
    final (stray, _) = await replacementEnrolment();
    await DakStore().persistPendingArmed(stray);
    final (_, otherRow) = await replacementEnrolment();
    server.authorization = otherRow;

    expect(
      await controller.confirmHeldDakEnrolled(const Duration(seconds: 3)),
      isFalse,
    );
    expect((await DakStore().read(userId: userId))?.dakPub, live.dakPub);
    expect(
      (await DakStore().readPending(userId: userId))?.dakPub,
      stray.dakPub,
    );
  });

  test('a link started before the list verified stages under the promoted '
      'DAK', () async {
    await controller.mintDak();
    final (pending, row) = await replacementEnrolment();
    await DakStore().persistPendingArmed(pending);
    server.authorization = row;

    // The cold-boot deep link: the link starts, and arms the signer, before
    // any list has verified.
    await controller.startPrimaryFlow(
      LinkOobCode(
        provisioningId: '3f2c8a1e-9b7d-4c5a-8e2f-1a6b3c9d0e4f',
        ephPub: linkEphemeralPublicBytes(generateLinkEphemeral()),
        platform: 'web',
      ).encode(),
    );
    controller.onProvisioningHelloAck({'success': true, 'deviceId': 2});
    expect(controller.primaryStep, PrimaryLinkStep.showSas);
    controller.refreshDeviceList();
    await eventually(() => controller.listState == DeviceListState.enrolled);

    await controller.approvePrimary();
    await eventually(() => server.events.contains('provisionDevice'));

    final stage =
        server.emitted.firstWhere((e) => e.$1 == 'provisionDevice').$2
            as Map<String, dynamic>;
    expect(
      verifyDeviceListSignature(
        dakPubSerialized: base64Decode(pending.dakPub),
        canonicalBytes: base64Decode(stage['listCanonical'] as String),
        signature: base64Decode(stage['listSignature'] as String),
      ),
      isTrue,
      reason: 'the server pinned the promoted DAK and refuses any other',
    );
  });

  test('a link armed before the reset pass promoted stages under the DAK the '
      'verified list names', () async {
    await controller.mintDak();
    final (accepted, row) = await replacementEnrolment();
    await DakStore().persistPendingArmed(accepted);
    server.authorization = row;

    // The link arms the signer with the orphaned DAK...
    await controller.startPrimaryFlow(
      LinkOobCode(
        provisioningId: '3f2c8a1e-9b7d-4c5a-8e2f-1a6b3c9d0e4f',
        ephPub: linkEphemeralPublicBytes(generateLinkEphemeral()),
        platform: 'web',
      ).encode(),
    );
    controller.onProvisioningHelloAck({'success': true, 'deviceId': 2});
    // ...and the list request re-reads it, still the orphaned one...
    server.answersList = false;
    controller.refreshDeviceList();
    await eventually(() => controller.holdsDak == true);
    // ...then the reset pass gets its answer and promotes before the list
    // answer lands.
    await DakStore().promotePendingNamed(
      userId: userId,
      dakPub: accepted.dakPub,
    );
    controller.onDeviceList({'userId': userId, 'authorization': row});
    await eventually(() => controller.listState == DeviceListState.enrolled);

    await controller.approvePrimary();
    await eventually(() => server.events.contains('provisionDevice'));

    final stage =
        server.emitted.firstWhere((e) => e.$1 == 'provisionDevice').$2
            as Map<String, dynamic>;
    expect(
      verifyDeviceListSignature(
        dakPubSerialized: base64Decode(accepted.dakPub),
        canonicalBytes: base64Decode(stage['listCanonical'] as String),
        signature: base64Decode(stage['listSignature'] as String),
      ),
      isTrue,
    );
  });

  test('a list that does not verify never promotes, even naming the pending '
      'DAK', () async {
    await controller.mintDak();
    final live = (await DakStore().read(userId: userId))!;
    // Signed under ANOTHER account identity: the chain fails against this
    // device's own, so the row's word about the DAK counts for nothing.
    final (pending, row) = await replacementEnrolment(
      identity: generateIdentityKeyPair(),
    );
    await DakStore().persistPendingArmed(pending);
    server.authorization = row;

    controller.refreshDeviceList();
    await eventually(
      () => controller.listState == DeviceListState.chainInvalid,
    );

    expect((await DakStore().read(userId: userId))?.dakPub, live.dakPub);
    expect(
      (await DakStore().readPending(userId: userId))?.dakPub,
      pending.dakPub,
    );
  });

  test('with no pending DAK a live DAK the list does not name is still '
      'reported as not enrolled', () async {
    await controller.mintDak();
    final live = (await DakStore().read(userId: userId))!;
    final (_, row) = await replacementEnrolment();
    server.authorization = row;

    expect(
      await controller.confirmHeldDakEnrolled(const Duration(seconds: 3)),
      isFalse,
    );
    expect((await DakStore().read(userId: userId))?.dakPub, live.dakPub);
  });
}

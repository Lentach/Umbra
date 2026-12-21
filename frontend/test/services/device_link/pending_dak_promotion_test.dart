import 'dart:convert';

import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/services/device_link/dak_store.dart';
import 'package:fireplace/services/device_link/link_ceremony_controller.dart';
import 'package:fireplace/services/device_list/device_authority_engine.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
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
      checkServerIdentity: () async =>
          const ServerIdentityGuard(exists: false),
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
  /// server keeps once it accepted the enrolment.
  Future<(DakRecord, Map<String, dynamic>)> replacementEnrolment() async {
    final engine = DeviceAuthorityEngine();
    final payload = engine.mintEnrollment(
      userId: userId,
      identity: await encryption.linkGateway().ownIdentityKeyPair(),
      createdAtMs: 1755600000000,
      platform: 'android',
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
    expect((await DakStore().readPending(userId: userId))?.dakPub,
        stray.dakPub);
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

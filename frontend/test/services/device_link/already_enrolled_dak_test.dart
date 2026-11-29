import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/services/device_link/dak_store.dart';
import 'package:fireplace/services/device_link/link_ceremony_controller.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/lock_server.dart';

/// The server refuses a SECOND enrolment as `already_enrolled`, even over the
/// same DAK. The controller used to delete the held DAK on that answer, which
/// destroyed this phone's key when the "other" enrolment was its own earlier
/// one whose answer was lost (review P1-1). The held DAK is now dropped only
/// when the verified own list shows a DIFFERENT one.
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

  test("already_enrolled over a row that carries THIS install's DAK keeps "
      'the DAK and drops the error', () async {
    await controller.mintDak();
    final held = (await DakStore().read(userId: userId))!.dakPub;
    // The row is ours: an earlier enrolment whose answer was lost.
    await controller.enableLinking(platform: 'android');
    await eventually(() => !controller.enrolling);
    server.authorization = FakeLockServer.authorizationFrom(
      server.emitted.firstWhere((e) => e.$1 == 'enrollDeviceAuthority').$2
          as Map<String, dynamic>,
    );

    await controller.enableLinking(platform: 'android');
    await eventually(
      () =>
          !controller.enrolling &&
          controller.enrollError == null &&
          controller.listState == DeviceListState.enrolled,
    );

    expect((await DakStore().read(userId: userId))?.dakPub, held);
    expect(controller.holdsDak, isTrue);
  });

  test("already_enrolled over ANOTHER install's row drops this install's "
      'DAK: it authorizes nothing there', () async {
    await controller.mintDak();
    server.authorization = FakeLockServer.otherInstallAuthorization(
      userId: userId,
      identityKeyPair: await encryption.linkGateway().ownIdentityKeyPair(),
    );

    await controller.enableLinking(platform: 'android');
    await eventually(() => controller.holdsDak == false);

    expect(await DakStore().read(userId: userId), isNull);
    expect(controller.enrollError, 'already_enrolled',
        reason: 'another install holds the authority: said as such');
  });
}

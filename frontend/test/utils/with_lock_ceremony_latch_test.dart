// P3-2 (review 2): `withLockCeremony` checks the in-flight latch BEFORE it
// registers its controller as the provisioning sink; a run already in flight
// keeps the one slot.

import 'package:fireplace/models/user_model.dart';
import 'package:fireplace/providers/auth_provider.dart';
import 'package:fireplace/providers/connection_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/services/device_link/link_ceremony_controller.dart';
import 'package:fireplace/utils/account_lock_arming.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeAuthProvider extends AuthProvider {
  @override
  UserModel? get currentUser => UserModel(id: 7, username: 'qa', tag: '0001');
}

class _FakeConnectionProvider extends ConnectionProvider {
  @override
  int? get currentUserId => 7;

  final List<ProvisioningEventSink> registered = [];
  final List<ProvisioningEventSink> unregistered = [];

  @override
  void registerProvisioningSink(ProvisioningEventSink sink) {
    registered.add(sink);
    super.registerProvisioningSink(sink);
  }

  @override
  void unregisterProvisioningSink(ProvisioningEventSink sink) {
    unregistered.add(sink);
    super.unregisterProvisioningSink(sink);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  tearDown(resetAccountLockLatch);

  late _FakeConnectionProvider connection;
  late EncryptionProvider encryption;

  setUp(() {
    connection = _FakeConnectionProvider();
    encryption = EncryptionProvider();
  });
  tearDown(() {
    encryption.dispose();
    connection.dispose();
  });

  Future<int> ceremony() => withLockCeremony<int>(
    connection: connection,
    auth: _FakeAuthProvider(),
    encryption: encryption,
    run: (_) async => 1,
  );

  // Mutation: register the sink before the latch check (the old order).
  test('a run already in flight keeps the sink slot', () async {
    accountLockInFlight.value = true;

    expect(await ceremony(), 1);

    expect(connection.registered, isEmpty);
  });

  test('with no run in flight the controller is the sink for the run and '
      'unregistered after', () async {
    expect(await ceremony(), 1);

    expect(connection.registered, hasLength(1));
    expect(connection.unregistered, connection.registered);
  });
}

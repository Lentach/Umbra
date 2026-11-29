import 'package:fireplace/services/encryption/signal_stores.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// N2 (review 3): the keep-keys adopt's unsettled marker is written under the
/// per-account link lock, and EVERY exit frees it. The provider-level
/// behaviour (a second tab refused, the run's own `finally`, logout) is
/// pinned in `test/providers/encryption_provider_keep_keys_test.dart`; this
/// file pins each service exit on its own, because the run's `finally` would
/// otherwise hide a missing release in `settle`/`discard`.
///
/// Mutation checked: drop the release in `settleRestoredIdentity`, in
/// `discardRestoredIdentity` (the `finally`), or the hold in
/// `markRestoreUnsettled`.
class _Locks {
  final Set<String> held = {};

  Future<void Function()> hold(String name) async {
    held.add(name);
    return () => held.remove(name);
  }
}

class _ReadAllBreaker extends FlutterSecureStorage {
  bool failReadAll = false;

  @override
  Future<Map<String, String>> readAll({
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) {
    if (failReadAll) throw StateError('readAll refused');
    return super.readAll();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const userId = 9;
  const secure = FlutterSecureStorage();
  const lockName = 'fireplace-e2e-link-$userId';
  const markerKey = 'e2e_${userId}_link_unsettled_v1';

  late _Locks locks;

  Future<EncryptionService> keyedService([FlutterSecureStorage? storage]) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    locks = _Locks();
    final service = EncryptionService(linkLockHolder: locks.hold);
    if (storage != null) service.debugSetDualStorage(DualStorage(storage));
    await service.initialize(
      userId,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    return service;
  }

  test('the marker is written under the lock; settle frees it', () async {
    final service = await keyedService();

    await service.markRestoreUnsettled(userId);

    expect(locks.held, {lockName});
    expect(await secure.read(key: markerKey), isNotNull);

    await service.settleRestoredIdentity(userId);

    expect(locks.held, isEmpty);
    expect(await secure.read(key: markerKey), isNull);
  });

  test('a discard frees the lock and removes the marker', () async {
    final service = await keyedService();
    await service.markRestoreUnsettled(userId);

    await service.discardRestoredIdentity(userId);

    expect(locks.held, isEmpty);
    expect(await secure.read(key: markerKey), isNull);
  });

  test('a discard whose wipe is not proven throws, frees the lock and keeps '
      'the marker', () async {
    final storage = _ReadAllBreaker();
    final service = await keyedService(storage);
    await service.markRestoreUnsettled(userId);
    storage.failReadAll = true;

    await expectLater(
      service.discardRestoredIdentity(userId),
      throwsStateError,
    );

    expect(locks.held, isEmpty);
    storage.failReadAll = false;
    expect(await secure.read(key: markerKey), isNotNull);
  });

  test('a marker that cannot be written frees the lock', () async {
    final service = await keyedService();
    await secure.delete(key: 'e2e_${userId}_identity_record_v1');

    await expectLater(
      service.markRestoreUnsettled(userId),
      throwsStateError,
    );

    expect(locks.held, isEmpty);
  });
}

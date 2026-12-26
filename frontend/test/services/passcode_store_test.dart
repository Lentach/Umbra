import 'dart:async';
import 'dart:typed_data';
import 'package:flutter/services.dart' show PlatformException;

import 'package:flutter_test/flutter_test.dart';
import 'package:fireplace/providers/passcode_provider.dart' show kPasscodeStoreReadTimeout;
import 'package:fireplace/services/passcode_store.dart';
import 'package:fireplace/services/secure_kv.dart';
import 'package:fireplace/utils/passcode_autolock.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class _FakeSecureKv implements SecureKv {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);

  @override
  Future<Map<String, String>> readAll() async => Map.of(values);

  @override
  Future<bool> flush() async => true;
}

Uint8List _bytes(List<int> b) => Uint8List.fromList(b);


/// Models a faulting Keystore: reads THROW rather than returning null, which
/// is the common Android failure shape. [failFirst] makes only the first N
/// read attempts fail, i.e. a transient hiccup.
class _ThrowingSecureKv implements SecureKv {
  _ThrowingSecureKv({this.failFirst});

  final int? failFirst;
  final Map<String, String> values = {};
  int reads = 0;

  @override
  Future<String?> read(String key) async {
    reads++;
    if (failFirst == null || reads <= failFirst!) {
      throw PlatformException(code: 'keystore', message: 'read failed');
    }
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);

  @override
  Future<Map<String, String>> readAll() async => Map.of(values);

  @override
  Future<bool> flush() async => true;
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('DevicePasscodeStore on virgin storage', () {
    test('reports disabled with the default auto-lock and no attempt state',
        () async {
      final record = await DevicePasscodeStore(useSecureStorage: false).load();

      expect(record.enabled, isFalse);
      expect(record.salt, isNull);
      expect(record.verifier, isNull);
      expect(record.autoLockSeconds, kPasscodeAutoLockDefaultSeconds);
      expect(record.lastActiveAtMs, isNull);
      expect(record.failedAttempts, 0);
      expect(record.lockoutUntilMs, isNull);
    });
  });

  group('DevicePasscodeStore credential round trip', () {
    test('a saved credential loads back byte-identical', () async {
      final store = DevicePasscodeStore(useSecureStorage: false);
      await store.saveCredential(
        mode: PasscodeMode.digits6,
        salt: _bytes(const [1, 2, 3, 4]),
        verifier: _bytes(const [9, 8, 7]),
        iterations: 1234,
      );

      final record = await DevicePasscodeStore(useSecureStorage: false).load();

      expect(record.enabled, isTrue);
      expect(record.mode, PasscodeMode.digits6);
      expect(record.salt, _bytes(const [1, 2, 3, 4]));
      expect(record.verifier, _bytes(const [9, 8, 7]));
      expect(record.iterations, 1234);
    });

    test('each mode survives the round trip', () async {
      for (final mode in PasscodeMode.values) {
        SharedPreferences.setMockInitialValues({});
        final store = DevicePasscodeStore(useSecureStorage: false);
        await store.saveCredential(
          mode: mode,
          salt: _bytes(const [1]),
          verifier: _bytes(const [2]),
          iterations: 1,
        );
        expect((await store.load()).mode, mode);
      }
    });

    test('clearCredential disables and drops the secret AND attempt state',
        () async {
      final store = DevicePasscodeStore(useSecureStorage: false);
      await store.saveCredential(
        mode: PasscodeMode.digits4,
        salt: _bytes(const [1]),
        verifier: _bytes(const [2]),
        iterations: 1,
      );
      await store.saveAttemptState(failedAttempts: 4, lockoutUntilMs: 999);

      await store.clearCredential();
      final record = await store.load();

      expect(record.enabled, isFalse);
      expect(record.salt, isNull);
      expect(record.verifier, isNull);
      expect(record.failedAttempts, 0);
      expect(record.lockoutUntilMs, isNull);
    });
  });

  group('DevicePasscodeStore mutable state', () {
    test('auto-lock seconds persist', () async {
      final store = DevicePasscodeStore(useSecureStorage: false);
      await store.saveAutoLockSeconds(3600);
      expect((await store.load()).autoLockSeconds, 3600);
    });

    test('the last-active stamp persists and can be cleared', () async {
      final store = DevicePasscodeStore(useSecureStorage: false);
      await store.saveLastActiveAt(1757000000000);
      expect((await store.load()).lastActiveAtMs, 1757000000000);

      await store.saveLastActiveAt(null);
      expect((await store.load()).lastActiveAtMs, isNull);
    });

    test('attempt state persists across store instances', () async {
      await DevicePasscodeStore(useSecureStorage: false)
          .saveAttemptState(failedAttempts: 3, lockoutUntilMs: 42);

      final record = await DevicePasscodeStore(useSecureStorage: false).load();
      expect(record.failedAttempts, 3);
      expect(record.lockoutUntilMs, 42);
    });
  });

  group('DevicePasscodeStore secure-storage path (Android)', () {
    test('salt and verifier go to secure storage, never to prefs', () async {
      final secure = _FakeSecureKv();
      final store = DevicePasscodeStore(secure: secure, useSecureStorage: true);
      await store.saveCredential(
        mode: PasscodeMode.alphanumeric,
        salt: _bytes(const [5, 5]),
        verifier: _bytes(const [6, 6]),
        iterations: 7,
      );

      expect(secure.values.keys, contains(DevicePasscodeStore.saltKey));
      expect(secure.values.keys, contains(DevicePasscodeStore.verifierKey));

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(DevicePasscodeStore.saltKey), isNull);
      expect(prefs.getString(DevicePasscodeStore.verifierKey), isNull);

      final record = await store.load();
      expect(record.enabled, isTrue);
      expect(record.verifier, _bytes(const [6, 6]));
      expect(record.mode, PasscodeMode.alphanumeric);
    });

    test('clearCredential deletes the secure secrets too', () async {
      final secure = _FakeSecureKv();
      final store = DevicePasscodeStore(secure: secure, useSecureStorage: true);
      await store.saveCredential(
        mode: PasscodeMode.digits4,
        salt: _bytes(const [1]),
        verifier: _bytes(const [2]),
        iterations: 1,
      );

      await store.clearCredential();

      expect(secure.values, isEmpty);
      expect((await store.load()).enabled, isFalse);
    });
  });

  group('DevicePasscodeStore damaged credential', () {
    // The flag READ TRUE, so a passcode exists and only its verifier is
    // missing. Reporting that as "no passcode" would let a wiped or tampered
    // Keystore entry silently UNLOCK the app — the error-as-absence
    // inversion `AuthTokenStore` was hardened against. It is reported as
    // damaged so the gate can fail CLOSED and route the user to recovery.
    test('a flag with a missing verifier reads as damaged, not disabled',
        () async {
      final store = DevicePasscodeStore(useSecureStorage: false);
      await store.saveCredential(
        mode: PasscodeMode.digits6,
        salt: _bytes(const [1]),
        verifier: _bytes(const [2]),
        iterations: 1,
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(DevicePasscodeStore.verifierKey);

      final record = await store.load();
      expect(record.credentialDamaged, isTrue);
      expect(record.enabled, isFalse, reason: 'nothing can be verified');
      expect(record.verifier, isNull);
    });

    test('a missing salt is damaged too', () async {
      final store = DevicePasscodeStore(useSecureStorage: false);
      await store.saveCredential(
        mode: PasscodeMode.digits4,
        salt: _bytes(const [1]),
        verifier: _bytes(const [2]),
        iterations: 1,
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(DevicePasscodeStore.saltKey);

      expect((await store.load()).credentialDamaged, isTrue);
    });

    test('no flag at all is plain disabled, never damaged', () async {
      final record = await DevicePasscodeStore(useSecureStorage: false).load();
      expect(record.enabled, isFalse);
      expect(record.credentialDamaged, isFalse);
    });
  });

  group('DevicePasscodeStore with a THROWING secure store', () {
    // On Android a Keystore fault throws far more often than it returns null,
    // and a throw used to escape load() into the provider's fail-OPEN branch
    // — i.e. a broken Keystore silently unlocked the app. The flag is now
    // read first and the secret read is retried, then reported as
    // UNAVAILABLE: a read that never answered is retryable, unlike a read
    // that answered and found nothing (`credentialDamaged`). Conflating the
    // two refused the correct code on every cold boot of a loaded Android
    // device and offered only the destructive erase (found on the emulator
    // 2026-09-04).
    test('a flagged credential whose secrets never answer is UNAVAILABLE',
        () async {
      final secure = _ThrowingSecureKv();
      SharedPreferences.setMockInitialValues({
        DevicePasscodeStore.enabledKey: true,
        DevicePasscodeStore.modeKey: 'digits4',
      });

      final record = await DevicePasscodeStore(
        secure: secure,
        useSecureStorage: true,
      ).load();

      expect(record.credentialUnavailable, isTrue);
      expect(record.credentialDamaged, isFalse,
          reason: 'nothing proves the credential is gone');
      expect(record.enabled, isFalse);
      expect(secure.reads, greaterThan(1), reason: 'must retry a hiccup');
    });

    test('an UNflagged store that throws is plain disabled, not damaged',
        () async {
      final record = await DevicePasscodeStore(
        secure: _ThrowingSecureKv(),
        useSecureStorage: true,
      ).load();

      expect(record.enabled, isFalse);
      expect(record.credentialDamaged, isFalse);
    });

    test('a transient failure is retried and the credential survives',
        () async {
      final secure = _ThrowingSecureKv(failFirst: 1);
      await DevicePasscodeStore(secure: secure, useSecureStorage: true)
          .saveCredential(
        mode: PasscodeMode.digits4,
        salt: _bytes(const [1, 2]),
        verifier: _bytes(const [3, 4]),
        iterations: 9,
      );

      final record = await DevicePasscodeStore(
        secure: secure,
        useSecureStorage: true,
      ).load();

      expect(record.enabled, isTrue, reason: 'retry recovered the read');
      expect(record.credentialDamaged, isFalse);
      expect(record.verifier, _bytes(const [3, 4]));
    });
  });

  group('read budget', () {
    test('the secret budget stays inside the provider ceiling', () {
      // The ordering has to hold so a slow-but-working Keystore resolves
      // through the store's own retries rather than through the provider's
      // ceiling — the difference between "your code works, one second later"
      // and a lock screen that refuses it.
      expect(
        DevicePasscodeStore.secretReadBudget,
        lessThan(kPasscodeStoreReadTimeout),
      );
    });

    test('a HANGING secret read is UNAVAILABLE, inside the budget', () async {
      SharedPreferences.setMockInitialValues({
        DevicePasscodeStore.enabledKey: true,
      });
      final store = DevicePasscodeStore(
        secure: _HangingSecureKv(),
        useSecureStorage: true,
      );

      final started = DateTime.now();
      final record = await store.load();
      final elapsed = DateTime.now().difference(started);

      expect(record.credentialUnavailable, isTrue,
          reason: 'a hang must not read as "no passcode" NOR as damage');
      expect(record.credentialDamaged, isFalse);
      expect(record.enabled, isFalse);
      expect(
        elapsed,
        lessThan(kPasscodeStoreReadTimeout),
        reason: 'must finish before the provider gives up on it',
      );
    });

    test('the flag reads WITHOUT touching the secret store', () async {
      // The anti-bypass primitive: it has to answer even when the Keystore
      // half is wedged, because it is what stops a slow device unlocking.
      SharedPreferences.setMockInitialValues({
        DevicePasscodeStore.enabledKey: true,
      });
      final store = DevicePasscodeStore(
        secure: _HangingSecureKv(),
        useSecureStorage: true,
      );

      expect(await store.readEnabledFlag(), isTrue);
    });
  });

  test('what another tab has written is in loadFresh, not in load', () async {
    SharedPreferences.setMockInitialValues({});
    final store = DevicePasscodeStore(useSecureStorage: false);
    await store.saveCredential(
      mode: PasscodeMode.digits6,
      salt: _bytes([1, 2, 3]),
      verifier: _bytes([4, 5, 6]),
      iterations: 1000,
    );
    expect((await store.load()).enabled, isTrue);

    // The other tab turns the lock off: past this page's SharedPreferences.
    final disk = SharedPreferencesStorePlatform.instance;
    await disk.setValue('Bool', 'flutter.passcode_enabled', false);
    await disk.remove('flutter.fp_passcode_salt_v1');
    await disk.remove('flutter.fp_passcode_verifier_v1');

    expect((await store.load()).enabled, isTrue);
    expect((await store.loadFresh()).enabled, isFalse);
  });
}

/// Reads that never complete — the shape a wedged platform channel takes.
class _HangingSecureKv implements SecureKv {
  @override
  Future<String?> read(String key) => Completer<String?>().future;

  @override
  Future<void> write(String key, String value) async {}

  @override
  Future<void> delete(String key) async {}

  @override
  Future<Map<String, String>> readAll() async => const {};

  @override
  Future<bool> flush() async => true;
}

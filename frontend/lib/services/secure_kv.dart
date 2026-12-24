import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Whether this device keeps its login, passcode, keys and records in secure
/// storage and in the encrypted database: the two phone apps do. The web and
/// every host a test runs on (`Platform` is the HOST there) keep them in
/// SharedPreferences.
///
/// The one place that decides it. A check for Android alone leaves an iPhone
/// with all of that in the clear, and tells its erase there is nothing to
/// delete.
bool get keepsSecretsInSecureStorage =>
    !kIsWeb && (Platform.isAndroid || Platform.isIOS);

/// The five secure-storage operations this app's stores need, as a seam so
/// tests can inject failures (a throwing `readAll` above all — misreading a
/// transient enumeration failure as key loss is THE catastrophic bug the
/// content-key manager defends against, and it must be reproducible on any
/// host). Shared by the E2E content-key manager and the auth token store so
/// neither drags the other's module in just for this interface.
abstract class SecureKv {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
  Future<Map<String, String>> readAll();

  /// On Android: puts everything written and deleted so far on the disk, and
  /// answers whether it is there. A write is answered before that, and a power
  /// cut in between takes it back. Elsewhere nobody is asked, and it says yes.
  Future<bool> flush();
}

/// Production adapter over `flutter_secure_storage`.
class FlutterSecureStorageKv implements SecureKv {
  const FlutterSecureStorageKv(this._storage);

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);

  @override
  Future<Map<String, String>> readAll() => _storage.readAll();

  /// `MainActivity.kt`.
  static const MethodChannel _android = MethodChannel('fireplace/secure_kv');

  @override
  Future<bool> flush() async {
    if (kIsWeb || !Platform.isAndroid) return true;
    try {
      return await _android.invokeMethod<bool>('flush') ?? false;
    } on Object {
      return false;
    }
  }
}

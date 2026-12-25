import 'package:fireplace/services/encryption/content_kv.dart';

/// A content store that keeps this device's catch-up stamp
/// (`BoxCatchUp.markKey`) in a row of its own, as a phone's store does:
/// SharedPreferences does not hold it. Every other row is the wrapped
/// store's.
class StampAside implements ContentKv {
  StampAside(this._rest);

  final ContentKv _rest;

  /// The stamp's row; null when there is none.
  String? stamp;

  static bool _isStamp(String key) => key.endsWith('_boxsync_v1');

  @override
  Future<void> reload() => _rest.reload();

  @override
  Future<Map<String, Object>?> authoritativeSnapshot() =>
      _rest.authoritativeSnapshot();

  @override
  String? getString(String key) => _isStamp(key) ? stamp : _rest.getString(key);

  @override
  int? getInt(String key) => _rest.getInt(key);

  @override
  bool containsKey(String key) =>
      _isStamp(key) ? stamp != null : _rest.containsKey(key);

  @override
  Set<String> getKeys() => _rest.getKeys();

  @override
  Future<bool> setString(String key, String value) async {
    if (!_isStamp(key)) return _rest.setString(key, value);
    stamp = value;
    return true;
  }

  @override
  Future<bool> setInt(String key, int value) => _rest.setInt(key, value);

  @override
  Future<bool> remove(String key) async {
    if (!_isStamp(key)) return _rest.remove(key);
    stamp = null;
    return true;
  }
}

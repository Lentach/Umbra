// Keyed on dart.library.js_interop like boot_markers.dart (the wasm trap).
import 'secure_store_probe_stub.dart'
    if (dart.library.js_interop) 'secure_store_probe_web.dart'
    as impl;

export 'secure_store_probe_logic.dart' show secureStoreProbeUnhealthy;

/// Web: a read-only look at the secure store (see
/// `secure_store_probe_logic.dart`); null elsewhere. Never writes and never
/// calls `flutter_secure_storage`.
Future<Map<String, Object>?> probeSecureStore() => impl.probeSecureStore();

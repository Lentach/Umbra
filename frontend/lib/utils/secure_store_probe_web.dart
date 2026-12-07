import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'secure_store_probe_logic.dart';

Future<Map<String, Object>?> probeSecureStore() =>
    probeSecureStoreWith(const _BrowserSource());

/// localStorage read directly and WebCrypto used directly: no path here can
/// create or store a key.
class _BrowserSource implements SecureStoreProbeSource {
  const _BrowserSource();

  @override
  Map<String, String> snapshot() {
    final storage = web.window.localStorage;
    final out = <String, String>{};
    for (var i = 0; i < storage.length; i++) {
      final name = storage.key(i);
      if (name == null) continue;
      final value = storage.getItem(name);
      if (value != null) out[name] = value;
    }
    return out;
  }

  @override
  Future<Uint8List> decrypt(
    Uint8List masterKey,
    Uint8List iv,
    Uint8List ciphertext,
  ) async {
    final subtle = web.window.crypto.subtle;
    final key = await subtle
        .importKey(
          'raw',
          masterKey.toJS,
          'AES-GCM'.toJS,
          false,
          ['decrypt'.toJS].toJS,
        )
        .toDart;
    final plain = await subtle
        .decrypt(
          {'name': 'AES-GCM', 'iv': iv.toJS}.jsify()! as JSObject,
          key,
          ciphertext.toJS,
        )
        .toDart;
    return (plain! as JSArrayBuffer).toDart.asUint8List();
  }
}

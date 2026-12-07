import 'dart:convert';
import 'dart:typed_data';

import 'package:fireplace/utils/secure_store_probe_logic.dart';
import 'package:flutter_test/flutter_test.dart';

/// The probe exists to tell "the master key was replaced" from "one entry is
/// damaged" on a device nobody can inspect, so each of those states must read
/// differently, and a missing key must never be probed into existence.
///
/// The fake "encryption": a value opens only under the key byte it was
/// written with (`ciphertext[0]`).
class _Source implements SecureStoreProbeSource {
  _Source(this.entries);

  final Map<String, String> entries;
  int decrypts = 0;

  @override
  Map<String, String> snapshot() => Map.of(entries);

  @override
  Future<Uint8List> decrypt(
    Uint8List masterKey,
    Uint8List iv,
    Uint8List ciphertext,
  ) async {
    decrypts++;
    if (ciphertext[0] != masterKey[0]) throw StateError('OperationError');
    return ciphertext.sublist(1);
  }
}

String _key(int keyByte) => base64Encode(List.filled(32, keyByte));

String _sealed(int keyByte, String plain) =>
    '${base64Encode(List.filled(12, 0))}.'
    '${base64Encode([keyByte, ...utf8.encode(plain)])}';

void main() {
  test('a healthy store: every entry opens, the canary age is read', () async {
    final now = DateTime.utc(2026, 12, 7, 12);
    final minted = now.subtract(const Duration(hours: 50));
    final source = _Source({
      'flutter.other': 'x',
      'FlutterSecureStorage': _key(7),
      'FlutterSecureStorage.fp_sig_key_k1796656772069123': _sealed(7, 'a'),
      'FlutterSecureStorage.content_key_canary_v1': _sealed(
        7,
        jsonEncode({'id': 'x', 'mintedAtMs': minted.millisecondsSinceEpoch}),
      ),
    });

    final payload = await probeSecureStoreWith(source, now: () => now);

    expect(payload['key'], 'present');
    expect(payload['keyLen'], 32);
    expect(payload['ls'], 4);
    expect([payload['entries'], payload['ok'], payload['fail']], [2, 2, 0]);
    expect(payload['canaryH'], 50);
    expect(payload['okFam'], contains('fp_sig_key_k#:1'));
    expect(secureStoreProbeUnhealthy(payload), isFalse);
  });

  test('a replaced master key: the old entries all fail, new ones open',
      () async {
    final source = _Source({
      'FlutterSecureStorage': _key(9),
      'FlutterSecureStorage.fp_sig_key_k1': _sealed(7, 'old'),
      'FlutterSecureStorage.fp_content_key_k2': _sealed(7, 'old'),
      'FlutterSecureStorage.content_key_canary_v1': _sealed(9, '{}'),
    });

    final payload = await probeSecureStoreWith(source);

    expect([payload['ok'], payload['fail']], [1, 2]);
    expect(payload['failFam'], 'fp_content_key_k#:1 fp_sig_key_k#:1');
    expect(payload['okFam'], 'content_key_canary_v#:1');
    expect(payload['err'], contains('OperationError'));
    expect(secureStoreProbeUnhealthy(payload), isTrue);
  });

  test('one damaged entry beside readable keys is told apart', () async {
    final source = _Source({
      'FlutterSecureStorage': _key(7),
      'FlutterSecureStorage.fp_sig_key_k1': _sealed(7, 'a'),
      'FlutterSecureStorage.fp_content_key_k2': _sealed(7, 'b'),
      'FlutterSecureStorage.passcode_v1': 'not-two-parts',
    });

    final payload = await probeSecureStoreWith(source);

    expect(
      [payload['ok'], payload['fail'], payload['malformed']],
      [2, 0, 1],
    );
    expect(payload['failFam'], 'passcode_v#:1');
    expect(secureStoreProbeUnhealthy(payload), isTrue);
  });

  test('a missing master key is reported and nothing is decrypted', () async {
    final source = _Source({
      'FlutterSecureStorage.fp_sig_key_k1': _sealed(7, 'a'),
    });

    final payload = await probeSecureStoreWith(source);

    expect(payload['key'], 'absent');
    expect([payload['entries'], payload['ok'], payload['fail']], [1, 0, 0]);
    expect(source.decrypts, 0);
    expect(source.entries.keys, ['FlutterSecureStorage.fp_sig_key_k1']);
    expect(secureStoreProbeUnhealthy(payload), isTrue);
  });
}

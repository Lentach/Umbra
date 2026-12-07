import 'dart:convert';
import 'dart:typed_data';

/// What the secure-store probe may touch: a read-only snapshot of
/// localStorage and one decrypt. There is deliberately NO write and no call
/// into `flutter_secure_storage`: the web plugin (1.2.1) generates and stores
/// a NEW master key on any read or write that finds the key entry missing,
/// which is the very damage this probe exists to tell apart from a single
/// unreadable entry.
abstract interface class SecureStoreProbeSource {
  /// Every localStorage entry, name to value.
  Map<String, String> snapshot();

  /// AES-GCM decrypt of [ciphertext] under the raw [masterKey]; throws when
  /// the key does not open it.
  Future<Uint8List> decrypt(
    Uint8List masterKey,
    Uint8List iv,
    Uint8List ciphertext,
  );
}

/// The web plugin ignores `WebOptions.dbName`: every `FlutterSecureStorage`
/// instance on web shares this one master-key entry and this one prefix.
const String secureStoreKeyEntry = 'FlutterSecureStorage';
const String secureStorePrefix = 'FlutterSecureStorage.';

const String _canaryEntry = 'content_key_canary_v1';

/// Reads the state of the web secure store WITHOUT changing it, as a
/// diagnostic payload:
///
///  * `key`: `present`, `absent` or `malformed` (the master-key entry), with
///    `keyLen` in bytes;
///  * `entries`: values under the prefix; `ok` / `fail` / `malformed`: how
///    many the CURRENT master key opens, does not open, or cannot be parsed;
///  * `okFam` / `failFam`: the entry-name families on each side, ids and
///    digits replaced by `#` (names only, never values);
///  * `canaryH`: hours since the canary record was minted, -1 when unreadable;
///  * `err`: the first decrypt error.
///
/// `ok == 0` with entries present means the master key was replaced; one or
/// two failures beside many successes mean damaged entries under the old key.
Future<Map<String, Object>> probeSecureStoreWith(
  SecureStoreProbeSource source, {
  DateTime Function() now = DateTime.now,
}) async {
  final all = source.snapshot();
  final rawKey = all[secureStoreKeyEntry];
  Uint8List? masterKey;
  var keyState = 'absent';
  if (rawKey != null) {
    try {
      masterKey = base64Decode(rawKey);
      keyState = 'present';
    } on FormatException {
      keyState = 'malformed';
    }
  }

  var entries = 0;
  var ok = 0;
  var fail = 0;
  var malformed = 0;
  var canaryHours = -1;
  String? firstError;
  final okFamilies = <String, int>{};
  final failFamilies = <String, int>{};

  for (final entry in all.entries) {
    if (!entry.key.startsWith(secureStorePrefix)) continue;
    entries++;
    final name = entry.key.substring(secureStorePrefix.length);
    final family = _family(name);
    final Uint8List iv;
    final Uint8List ciphertext;
    try {
      final parts = entry.value.split('.');
      iv = base64Decode(parts[0]);
      ciphertext = base64Decode(parts[1]);
    } on Object {
      malformed++;
      failFamilies.update(family, (n) => n + 1, ifAbsent: () => 1);
      continue;
    }
    if (masterKey == null) continue;
    try {
      final plain = await source.decrypt(masterKey, iv, ciphertext);
      ok++;
      okFamilies.update(family, (n) => n + 1, ifAbsent: () => 1);
      if (name == _canaryEntry) {
        canaryHours = _canaryAgeHours(plain, now());
      }
    } on Object catch (e) {
      fail++;
      failFamilies.update(family, (n) => n + 1, ifAbsent: () => 1);
      firstError ??= _short(e.toString(), 48);
    }
  }

  return {
    'ls': all.length,
    'key': keyState,
    'keyLen': masterKey?.length ?? 0,
    'entries': entries,
    'ok': ok,
    'fail': fail,
    'malformed': malformed,
    'okFam': _families(okFamilies),
    'failFam': _families(failFamilies),
    'canaryH': canaryHours,
    'err': firstError ?? '',
  };
}

/// True when the payload shows a store the app cannot fully read.
bool secureStoreProbeUnhealthy(Map<String, Object> payload) =>
    payload['key'] != 'present' ||
    payload['fail'] != 0 ||
    payload['malformed'] != 0;

int _canaryAgeHours(Uint8List plain, DateTime now) {
  try {
    final decoded = jsonDecode(utf8.decode(plain));
    if (decoded is Map && decoded['mintedAtMs'] is int) {
      final elapsed =
          now.millisecondsSinceEpoch - (decoded['mintedAtMs'] as int);
      return elapsed <= 0 ? 0 : elapsed ~/ Duration.millisecondsPerHour;
    }
  } on Object {
    // Unreadable record: reported as -1.
  }
  return -1;
}

final RegExp _idRun = RegExp(r'[0-9a-f]{6,}|\d+');

String _family(String name) => _short(name.replaceAll(_idRun, '#'), 28);

String _short(String s, int max) => s.length <= max ? s : s.substring(0, max);

String _families(Map<String, int> families) {
  final names = families.keys.toList()..sort();
  return [
    for (final name in names.take(12)) '$name:${families[name]}',
    if (names.length > 12) '+${names.length - 12}',
  ].join(' ');
}

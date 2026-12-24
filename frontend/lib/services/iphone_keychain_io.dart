import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';

import 'encryption/content_db.dart';

/// What the iPhone's Keychain needs before anything reads or writes a key:
/// first thing in `main`. Does nothing anywhere else.
///
/// Answers what the log should say about [forgetKeysOfDeletedApp].
Future<String?> prepareIphoneKeychain() async {
  if (!Platform.isIOS) return null;
  FlutterSecureStoragePlatform.instance = ThisDeviceKeychain();
  return forgetKeysOfDeletedApp(
    store: DriftRecordDb.databaseFile,
    deleteKeys: const FlutterSecureStorage().deleteAll,
  );
}

/// The plugin's own way to the Keychain, except that a key is written to stay
/// on this phone. The plugin's default lets it move to another one with a
/// backup.
///
/// Only [write] names a protection. The plugin deletes and lists only entries
/// with the one a call names, but reads all of them: naming it everywhere
/// would leave an entry of another kind readable and never deleted.
class ThisDeviceKeychain extends MethodChannelFlutterSecureStorage {
  static const String _protection = 'accessibility';

  static Map<String, String> _whatever(Map<String, String> options) =>
      {...options}..remove(_protection);

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) => super.write(
    key: key,
    value: value,
    options: {
      ...options,
      _protection: KeychainAccessibility.first_unlock_this_device.name,
    },
  );

  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) => super.read(key: key, options: _whatever(options));

  @override
  Future<bool> containsKey({
    required String key,
    required Map<String, String> options,
  }) => super.containsKey(key: key, options: _whatever(options));

  @override
  Future<void> delete({
    required String key,
    required Map<String, String> options,
  }) => super.delete(key: key, options: _whatever(options));

  @override
  Future<Map<String, String>> readAll({
    required Map<String, String> options,
  }) => super.readAll(options: _whatever(options));

  @override
  Future<void> deleteAll({required Map<String, String> options}) =>
      super.deleteAll(options: _whatever(options));
}

/// Lies beside the message store once this installation has started.
const String _marker = 'fp_installed';

/// The iPhone keeps an app's Keychain entries when the app is deleted, and a
/// new installation would find the old login and keys. So the first start of
/// an installation deletes them.
///
/// It is the first one when the folder of the message store ([store], the app
/// support folder, which `path_provider` creates) holds neither [_marker] nor
/// the store. These keys cannot be made again, so that takes a listing that
/// worked: `exists()` answers "no" to an error too. Where it cannot tell,
/// nothing is deleted. A delete that is refused leaves no marker, and the next
/// start asks again, unless this session made the store: then its keys are in
/// use and stay, the old ones with them.
@visibleForTesting
Future<String?> forgetKeysOfDeletedApp({
  required Future<File> Function() store,
  required Future<void> Function() deleteKeys,
}) async {
  try {
    final file = await store();
    final names = [
      await for (final entry in file.parent.list())
        entry.uri.pathSegments.lastWhere((s) => s.isNotEmpty),
    ];
    if (names.contains(_marker)) return null;
    final storeName = file.uri.pathSegments.last;
    final first = !names.any((name) => name.startsWith(storeName));
    if (first) await deleteKeys();
    await File('${file.parent.path}/$_marker').writeAsBytes([], flush: true);
    return first ? 'deleted' : 'marked';
  } on Object catch (e) {
    return 'failed: ${e.runtimeType}';
  }
}

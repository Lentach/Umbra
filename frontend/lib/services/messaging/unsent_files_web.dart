import 'dart:typed_data';

import 'unsent_files.dart';

UnsentFiles deviceUnsentFiles() => const _NoUnsentFiles();

Future<void> sweepUnsentFiles() async {}

/// The web is a test version: an attachment that is not out yet lives there in
/// the memory of the page, as before.
class _NoUnsentFiles implements UnsentFiles {
  const _NoUnsentFiles();

  @override
  Future<bool> put(
    int own,
    String tempId,
    Uint8List ciphertext, {
    required DateTime ends,
  }) async => false;

  @override
  Future<Uint8List?> get(int own, String tempId) async => null;

  @override
  Future<void> drop(int own, String tempId) async {}

  @override
  Future<void> clear(int own) async {}
}

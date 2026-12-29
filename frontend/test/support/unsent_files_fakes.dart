import 'dart:typed_data';

import 'package:fireplace/services/messaging/unsent_files.dart';

/// The device's place for unsent attachments, in memory: what a test hands to
/// the next outbox outlives the app.
class MemoryUnsentFiles implements UnsentFiles {
  final Map<(int, String), Uint8List> held = {};

  /// A full phone: nothing is taken any more.
  bool full = false;

  @override
  Future<bool> put(
    int own,
    String tempId,
    Uint8List ciphertext, {
    required DateTime ends,
  }) async {
    if (full) return false;
    held[(own, tempId)] = Uint8List.fromList(ciphertext);
    return true;
  }

  @override
  Future<Uint8List?> get(int own, String tempId) async => held[(own, tempId)];

  @override
  Future<void> drop(int own, String tempId) async => held.remove((own, tempId));

  @override
  Future<void> clear(int own) async =>
      held.removeWhere((key, _) => key.$1 == own);
}

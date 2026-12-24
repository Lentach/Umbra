import '../utils/download_utils_io.dart';
import 'audio_cache_store.dart';
import 'box/box_media_store_io.dart';
import 'encryption/content_db.dart';
import 'secure_kv.dart';

/// Native: delete the SQLCipher content store, WAL and shm included, the box
/// attachment copies (`<app support>/box_media`, decision 40) — their keys
/// lived in the store, so they go with it — the decrypted files the user
/// saved out of chats (`deleteSavedDownloads`), and the cached voice notes.
/// Each is tried whatever became of the others; false when one is left.
///
/// Only on the phones is there a directory to look in — on a test host
/// `getApplicationSupportDirectory` has no platform channel, so asking would
/// throw and report a failed arm for a store that was never created.
Future<bool> deleteLocalMessageStoreFiles({
  bool? onPhone,
  Duration voiceNotesLimit = const Duration(seconds: 5),
}) async {
  if (!(onPhone ?? keepsSecretsInSecureStorage)) return true;
  final store = await DriftRecordDb.deleteDatabaseFiles();
  final media = await deleteAllBoxMediaCopies();
  // Plaintext copies the user saved out of chats (A3-MSG-A-04).
  final saved = await deleteSavedDownloads();
  final voice = await _deleteVoiceNotes(voiceNotesLimit);
  return store && media && saved && voice;
}

/// They are sealed under a key that goes too, but the files are named after
/// the account and the message. [AudioCacheStore.clear] waits behind a seal
/// that is under way, and one that never ends must not hold up the erase.
Future<bool> _deleteVoiceNotes(Duration limit) async {
  try {
    await AudioCacheStore.clear().timeout(limit);
    return true;
  } on Object {
    return false;
  }
}

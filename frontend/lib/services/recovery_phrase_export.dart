import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../utils/download_utils_web.dart'
    if (dart.library.io) '../utils/download_utils_io.dart'
    as download_utils;

/// Where the words screen sends the twelve words when the person asks for a
/// copy: a picture in the gallery, or the system clipboard. One seam so a
/// widget test can see exactly what was handed out, and when.
abstract class RecoveryPhraseExport {
  /// Hands [png] to the system (Android: the gallery, through MediaStore; web:
  /// a download). True when it was stored.
  Future<bool> savePicture(Uint8List png, String filename);

  /// Whether [savePicture] can work on this device. False hides the button.
  Future<bool> canSavePicture();

  /// Puts [text] on the clipboard. On Android 13+ the clip is marked
  /// sensitive, so the keyboard and the system preview do not show it.
  Future<void> copyWords(String text);
}

/// The production [RecoveryPhraseExport]. The Android half is a thin channel
/// (`SensitiveExport.kt`); every other platform uses what the app already has.
class PlatformRecoveryPhraseExport implements RecoveryPhraseExport {
  const PlatformRecoveryPhraseExport();

  /// Channel name shared with `SensitiveExport.kt`.
  static const MethodChannel channel = MethodChannel('fireplace/sensitive');

  static bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<bool> savePicture(Uint8List png, String filename) async {
    if (_android) {
      try {
        final saved = await channel.invokeMethod<bool>('saveImage', {
          'bytes': png,
          'name': filename,
        });
        return saved == true;
      } on PlatformException catch (_) {
        return false;
      }
    }
    // Native but not Android (iOS has a project): the only place the PNG
    // could go is the app's Documents folder, which Photos does not show and
    // iCloud backs up. Not a "saved" picture, so not saved at all.
    if (!kIsWeb) return false;
    try {
      await download_utils.saveBytesAsDownload(png, filename);
      return true;
    } on Object catch (_) {
      return false;
    }
  }

  /// Asked of the native side once per process: Android 9 and older cannot
  /// store the picture without a broad storage permission the app does not
  /// hold, so the button is hidden there rather than failing.
  static Future<bool>? _capability;

  @visibleForTesting
  static void resetCapabilityCache() => _capability = null;

  @override
  Future<bool> canSavePicture() {
    // Web: a download. Native non-Android: no honest place to put it.
    if (!_android) return Future<bool>.value(kIsWeb);
    return _capability ??= () async {
      try {
        return await channel.invokeMethod<bool>('canSaveImage') == true;
      } on PlatformException catch (_) {
        return false;
      } on MissingPluginException catch (_) {
        return false;
      }
    }();
  }

  @override
  Future<void> copyWords(String text) async {
    if (_android) {
      try {
        await channel.invokeMethod<void>('copySensitive', {'text': text});
        return;
      } on MissingPluginException catch (_) {
        // No native half (a test, an old embedding): the plain clip below.
      }
    }
    await Clipboard.setData(ClipboardData(text: text));
  }
}

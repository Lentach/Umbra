import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:lottie/lottie.dart';

import '../../utils/e2e_persistent_diag.dart';

/// The animated emoji the app ships: Noto Animated Emoji (CC BY 4.0), packed
/// and pinned by `tool/emoji_font/build_animated.py`.
///
/// ONE asset, read whole (web: one request): a request per emoji — even to our
/// own server, which is inside the E2E threat model — would tell that server
/// which emoji a chat holds. Entries are parsed on first use.
class EmojiAnimations {
  EmojiAnimations._();

  /// The app's pack, loaded once at boot (`main()`).
  static final EmojiAnimations app = EmojiAnimations._();

  static const String asset = 'assets/emoji/animated.zip';

  final ValueNotifier<bool> _ready = ValueNotifier<bool>(false);
  Future<void>? _loading;

  /// Pack entries by FE0F-free key: "❤" and "❤️" name the same animation.
  Map<String, ArchiveFile> _files = const {};
  final Map<String, LottieComposition?> _compositions = {};

  /// True once the pack is read; it stays false if reading it failed.
  ValueListenable<bool> get ready => _ready;

  /// Reads the pack; repeated calls share the first read.
  Future<void> load() => _loading ??= _read();

  Future<void> _read() async {
    try {
      final data = await rootBundle.load(asset);
      final archive = ZipDecoder().decodeBytes(
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      );
      _files = {
        for (final file in archive.files)
          if (file.isFile && file.name.endsWith('.json'))
            _bare(file.name.substring(0, file.name.length - 5)): file,
      };
      _ready.value = true;
    } on Object catch (e) {
      // No animation is ever required: every emoji still draws from the font.
      // Deduped: a pack that fails at every boot must not fill the durable
      // E2E log, which is capped at 80 lines.
      final reason = '$e';
      E2ePersistentDiag.recordDeduped('EMOJI_PACK_LOAD_FAILED', {
        'error': reason.length > 160 ? reason.substring(0, 160) : reason,
      }, matchAll: const []);
    }
  }

  /// [emoji]'s animation; null when the pack has none for it, is not read
  /// yet, or holds an entry that does not parse.
  LottieComposition? compositionFor(String emoji) {
    final key = _bare(keyOf(emoji));
    final file = _files[key];
    if (file == null) return null;
    return _compositions.putIfAbsent(key, () {
      try {
        return LottieComposition.parseJsonBytes(file.content);
      } on Object {
        return null;
      }
    });
  }

  /// [emoji]'s code points in lowercase hex joined by `_` — how the pack (and
  /// Google's catalogue) names an animation: `2764_fe0f` for ❤️.
  static String keyOf(String emoji) =>
      emoji.runes.map((rune) => rune.toRadixString(16)).join('_');

  static String _bare(String key) =>
      key.split('_').where((part) => part != 'fe0f').join('_');
}

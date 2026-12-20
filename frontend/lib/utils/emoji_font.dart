import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'e2e_persistent_diag.dart';
import 'jumbo_emoji.dart';

/// The color-emoji font the web app ships (Noto Color Emoji, OFL 1.1; built,
/// pinned and CI-checked by `tool/emoji_font/`).
///
/// Flutter web draws every glyph itself. Any code point the text's own fonts
/// lack sends the engine to fonts.gstatic.com for Noto Color Emoji pieces —
/// telling Google the device's IP and which emoji groups its chats hold — and
/// some emoji get drawn from a CJK font instead (a black-and-white ☀️).
/// Registered under [kEmojiFontFamily], which every emoji style and every
/// theme text style names, this font covers every RGI emoji, so the engine
/// never has to look elsewhere.
///
/// Text shaped BEFORE the font registers falls back anyway, so the signed-in
/// app waits for [ready] (`AuthGate`). Native platforms draw emoji with the
/// system font: [app] is ready from the start there and loads nothing.
class EmojiFont {
  EmojiFont({
    AssetBundle? bundle,
    this.timeout = const Duration(seconds: 20),
    bool needed = true,
  }) : _bundle = bundle,
       _ready = ValueNotifier<bool>(!needed);

  /// The app's font: needed on web only.
  static final EmojiFont app = EmojiFont(needed: kIsWeb);

  static const String asset = 'assets/emoji/NotoColorEmoji.woff2';

  /// Upper bound on the wait. A font that fails or stalls must never hold the
  /// app at its boot screen: past this the app runs without it (emoji then
  /// come from the engine's fallback, as before this font existed).
  final Duration timeout;

  final AssetBundle? _bundle;
  final ValueNotifier<bool> _ready;
  Future<void>? _loading;

  /// True once the font is registered, or once loading it has failed or
  /// timed out.
  ValueListenable<bool> get ready => _ready;

  /// Registers the font; repeated calls share the first load.
  Future<void> load() => _loading ??= _register();

  Future<void> _register() async {
    if (_ready.value) return;
    try {
      final loader = FontLoader(kEmojiFontFamily)
        ..addFont((_bundle ?? rootBundle).load(asset));
      await loader.load().timeout(timeout);
    } on Object catch (e) {
      // `runtimeType` is minified in release web; the message is not.
      // Deduped: a font that fails at every boot must not fill the durable
      // E2E log, which is capped at 80 lines.
      final reason = '$e';
      E2ePersistentDiag.recordDeduped('EMOJI_FONT_LOAD_FAILED', {
        'error': reason.length > 160 ? reason.substring(0, 160) : reason,
      }, matchAll: const []);
    } finally {
      _ready.value = true;
    }
  }
}

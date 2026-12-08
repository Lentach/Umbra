enum ChatBackgroundPreference { themeDefault, plain, glyphs }

enum ChatBackgroundLayer { plain, glyphs, starfield, honeycomb }

/// `themeDefault` is the selected theme's own backdrop: the starfield for
/// Cosmic, the honeycomb for Honey, plain everywhere else.
ChatBackgroundLayer resolveChatBackground({
  required ChatBackgroundPreference preference,
  required String themePreference,
}) {
  return switch (preference) {
    ChatBackgroundPreference.themeDefault => switch (themePreference) {
      'cosmic' => ChatBackgroundLayer.starfield,
      'honey' => ChatBackgroundLayer.honeycomb,
      _ => ChatBackgroundLayer.plain,
    },
    ChatBackgroundPreference.plain => ChatBackgroundLayer.plain,
    ChatBackgroundPreference.glyphs => ChatBackgroundLayer.glyphs,
  };
}

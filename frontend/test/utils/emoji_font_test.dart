import 'dart:async';
import 'dart:io';

import 'package:emoji_picker_flutter/emoji_picker_flutter.dart';
import 'package:emoji_picker_flutter/locales/default_emoji_set_locale.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/utils/e2e_persistent_diag.dart';
import 'package:fireplace/utils/emoji_font.dart';
import 'package:fireplace/utils/jumbo_emoji.dart';
import 'package:fireplace/widgets/emoji/fireplace_emoji_picker.dart';
import 'package:fireplace/widgets/message/message_context_menu_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _StalledBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) => Completer<ByteData>().future;
}

void main() {
  group('bundled web emoji font', () {
    // CanvasKit re-falls-back a WHOLE text run when the run's fonts miss even
    // one of its code points, and the fallback is Google's Noto. So every code
    // point the app itself offers must be in the shipped font's cmap
    // (tool/emoji_font/font_cmap.txt, checked against the woff2 in CI). Fails
    // when an emoji_picker_flutter upgrade offers emoji newer than the font.
    test('maps every code point the picker and the reaction rows offer', () {
      final cmap = File('tool/emoji_font/font_cmap.txt')
          .readAsLinesSync()
          .where((line) => line.isNotEmpty)
          .map((line) => int.parse(line, radix: 16))
          .toSet();
      final offered = <String>{
        ...kFireplaceSuggestedEmoji,
        ...kQuickReactionEmoji,
        // `pl` falls through to the English set; both are what users see.
        for (final locale in const [Locale('pl'), Locale('en')])
          for (final category in getDefaultEmojiLocale(locale))
            for (final emoji in category.emoji) ...[
              emoji.emoji,
              if (emoji.hasSkinTone)
                for (final tone in SkinTone.values)
                  EmojiPickerUtils().applySkinTone(emoji, tone).emoji,
            ],
      };

      final unmapped = {
        for (final emoji in offered)
          for (final rune in emoji.runes)
            if (!cmap.contains(rune)) rune.toRadixString(16),
      };
      expect(unmapped, isEmpty);
    });

    // An Inter style without the emoji family in its fallback sends any emoji
    // it draws (a title, a hint, a button) to the engine's Google fetch.
    test(
      'every text style the theme hands out falls back to the emoji font',
      () {
        final themes = {
          'blue': RpgTheme.themeDataBlue,
          'darkGray': RpgTheme.themeDataDarkGray,
          'light': RpgTheme.themeDataLight,
          'tealStone': RpgTheme.themeDataTealStone,
          'cosmic': RpgTheme.themeDataCosmic,
          'honey': RpgTheme.themeDataHoney,
        };
        for (final MapEntry(key: name, value: theme) in themes.entries) {
          final text = theme.textTheme;
          final styles = <String, TextStyle?>{
            'bodyLarge': text.bodyLarge,
            'bodyMedium': text.bodyMedium,
            'bodySmall': text.bodySmall,
            'titleLarge': text.titleLarge,
            'titleMedium': text.titleMedium,
            'titleSmall': text.titleSmall,
            'labelLarge': text.labelLarge,
            'appBar title': theme.appBarTheme.titleTextStyle,
            'input hint': theme.inputDecorationTheme.hintStyle,
            'input label': theme.inputDecorationTheme.labelStyle,
            'elevated button': theme.elevatedButtonTheme.style?.textStyle
                ?.resolve({}),
            'text button': theme.textButtonTheme.style?.textStyle?.resolve({}),
          };
          for (final MapEntry(key: role, value: style) in styles.entries) {
            expect(
              style?.fontFamilyFallback,
              contains(kEmojiFontFamily),
              reason: '$name $role',
            );
          }
        }
        expect(
          RpgTheme.bodyFont().fontFamilyFallback,
          contains(kEmojiFontFamily),
        );
        expect(
          RpgTheme.screenHeaderTitle(color: Colors.black).fontFamilyFallback,
          contains(kEmojiFontFamily),
        );
      },
    );

    test('a stalled load still lets the app start, and says why', () async {
      await E2ePersistentDiag.clear();
      addTearDown(E2ePersistentDiag.clear);
      final font = EmojiFont(
        bundle: _StalledBundle(),
        timeout: const Duration(milliseconds: 20),
      );

      await font.load();

      expect(font.ready.value, isTrue);
      expect(
        E2ePersistentDiag.entries,
        contains(contains('EMOJI_FONT_LOAD_FAILED')),
      );
    });
  });
  // Red heart MUST be U+2764 U+FE0F. A bare U+2764 renders in text
  // presentation (monochrome outline → looks white on dark); U+1F90D is a
  // DIFFERENT emoji (White Heart). Editors hide the missing VS16, so assert on
  // codepoints. Locks both data traps out of the curated emote lists.
  const redHeart = '\u2764\uFE0F';

  group('curated emote codepoint integrity', () {
    test('suggested-emoji red heart carries the VS16 selector', () {
      expect(kFireplaceSuggestedEmoji, contains(redHeart));
    });

    test('no suggested emoji uses a bare U+2764 or the White Heart', () {
      for (final emote in kFireplaceSuggestedEmoji) {
        final units = emote.runes.toList();
        expect(
          units,
          isNot(contains(0x1F90D)),
          reason: 'U+1F90D White Heart found in "$emote"',
        );
        for (var i = 0; i < units.length; i++) {
          if (units[i] == 0x2764) {
            expect(
              i + 1 < units.length && units[i + 1] == 0xFE0F,
              isTrue,
              reason: 'U+2764 without the required U+FE0F in "$emote"',
            );
          }
        }
      }
    });
  });

  group('color-emoji font application', () {
    // The real root cause of the white heart: emoji Text inherits the ambient
    // Inter font, whose monochrome U+2764 glyph wins on Flutter-web CanvasKit
    // (VS16 ignored). The fix forces an emoji family as PRIMARY.
    test('withEmojiFont sets an emoji family as primary + fallbacks', () {
      final style = withEmojiFont(const TextStyle(fontFamily: 'Inter'));
      expect(style.fontFamily, kEmojiFontFamily);
      expect(style.fontFamilyFallback, kEmojiFontFamilyFallback);
      expect(kEmojiFontFamily, isNot('Inter'));
    });

    test(
      'inline spans render emoji with the emoji font, text with the base',
      () {
        const base = TextStyle(fontFamily: 'Inter', fontSize: 14);
        final spans = buildInlineEmojiSpans(
          'hi $redHeart',
          textStyle: base,
        ).whereType<TextSpan>().toList();

        final emojiSpan = spans.firstWhere((s) => s.text!.contains('\u2764'));
        final textSpan = spans.firstWhere((s) => s.text!.contains('hi'));

        expect(emojiSpan.style!.fontFamily, kEmojiFontFamily);
        expect(emojiSpan.style!.fontFamilyFallback, kEmojiFontFamilyFallback);
        expect(textSpan.style!.fontFamily, 'Inter');
      },
    );
  });
}

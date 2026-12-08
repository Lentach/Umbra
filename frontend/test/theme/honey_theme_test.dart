import 'package:fireplace/models/chat_background_preference.dart';
import 'package:fireplace/theme/glass_theme.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/wcag_contrast.dart';

/// The honey theme is the only DARK theme whose own bubble is a BRIGHT fill,
/// so every dark-theme default for "foreground on my bubble" (white meta,
/// pale ticks) is unreadable on it. These gates read the colors through the
/// same helpers the bubbles call, under the real honey ThemeData.
void main() {
  Future<BuildContext> honeyContext(WidgetTester tester) async {
    late BuildContext captured;
    await tester.pumpWidget(
      MaterialApp(
        theme: RpgTheme.themeDataHoney,
        home: Builder(
          builder: (context) {
            captured = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    return captured;
  }

  testWidgets('own bubble meta and both tick states hold ≥4.5:1 on honey', (
    tester,
  ) async {
    final context = await honeyContext(tester);
    final bubble = FireplaceColors.of(context).mineMsgBg;
    final meta = RpgTheme.messageBubbleMetaColor(
      context,
      isMine: true,
      themePreference: 'honey',
    );
    final (sent, read) = RpgTheme.messageBubbleDeliveryTickColors(
      context,
      isMine: true,
      themePreference: 'honey',
    );
    for (final (name, color) in [
      ('meta', meta),
      ('sent tick', sent),
      ('read tick', read),
    ]) {
      expect(
        wcagContrast(compositeOver(color, color.a, bubble), bubble),
        greaterThanOrEqualTo(4.5),
        reason: '$name on the honey bubble',
      );
    }
  });

  test('glass chrome text holds ≥4.5:1 over a solid honey bubble', () {
    // Worst case behind floating glass: the brightest content, a sent bubble.
    // (Blur would only average this toward the darker chat surface.)
    const glass = GlassTheme.honey;
    final pixel = compositeOver(glass.fill, glass.fill.a, RpgTheme.accentHoney);
    expect(
      wcagContrast(glass.onGlassMuted, pixel),
      greaterThanOrEqualTo(4.5),
    );
    expect(
      wcagContrast(glass.onGlassAccent, pixel),
      greaterThanOrEqualTo(4.5),
    );
  });

  test('theme default background is the honeycomb only for honey', () {
    expect(
      resolveChatBackground(
        preference: ChatBackgroundPreference.themeDefault,
        themePreference: 'honey',
      ),
      ChatBackgroundLayer.honeycomb,
    );
    expect(
      resolveChatBackground(
        preference: ChatBackgroundPreference.themeDefault,
        themePreference: 'dark',
      ),
      ChatBackgroundLayer.plain,
    );
    expect(
      resolveChatBackground(
        preference: ChatBackgroundPreference.plain,
        themePreference: 'honey',
      ),
      ChatBackgroundLayer.plain,
    );
  });
}

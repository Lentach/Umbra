import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fireplace/theme/glass_theme.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/widgets/starfield_background.dart';

import '../support/wcag_contrast.dart';

void main() {
  const base = RpgTheme.messagesAreaBgCosmic; // #04060C starfield base
  const starTint = Color(0xFFBEDCF0); // 190,220,240
  // Twinkle alpha range from drawStars: 0.22 (dimmest) .. 0.67 (brightest).
  const dimStar = 0.22, brightStar = 0.67;

  group('cosmic starfield contrast (darkest AND brightest moments)', () {
    test('opaque bubbles hold ≥4.5:1 regardless of stars', () {
      // Bubbles are opaque content painted ON TOP of the field, so star
      // brightness cannot affect them — but assert the palette anyway.
      expect(wcagContrast(Colors.white, RpgTheme.mineMsgBgCosmic),
          greaterThanOrEqualTo(4.5));
      expect(wcagContrast(const Color(0xFFCFE2F2), RpgTheme.theirsMsgBgCosmic),
          greaterThanOrEqualTo(4.5));
    });

    test('glass chrome text holds ≥4.5:1 over a full-bright star', () {
      // Worst case: a max-alpha star fully behind glass text, then the glass
      // fill composited over it. (Blur would only average this DOWN.)
      for (final starAlpha in [dimStar, brightStar]) {
        final backdrop = compositeOver(starTint, starAlpha, base);
        final glass = GlassTheme.cosmic;
        final glassPixel = compositeOver(glass.fill, glass.fill.a, backdrop);
        expect(wcagContrast(glass.onGlassMuted, glassPixel),
            greaterThanOrEqualTo(4.5),
            reason: 'onGlassMuted over star=$starAlpha');
        expect(wcagContrast(glass.onGlassAccent, glassPixel),
            greaterThanOrEqualTo(4.5),
            reason: 'onGlassAccent over star=$starAlpha');
      }
    });

    test('date pill text holds ≥4.5:1 over a full-bright star', () {
      final glass = GlassTheme.cosmic;
      final backdrop = compositeOver(starTint, brightStar, base);
      final pill = compositeOver(glass.datePillBg, glass.datePillBg.a, backdrop);
      expect(wcagContrast(glass.datePillText, pill), greaterThanOrEqualTo(4.5));
    });
  });

  group('StarfieldBackground motion gating', () {
    Widget wrap({required bool reduceMotion, int density = 40}) => MediaQuery(
          data: MediaQueryData(disableAnimations: reduceMotion),
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: StarfieldBackground(starColor: starTint, density: density),
          ),
        );

    testWidgets('animates when reduced-motion is OFF', (tester) async {
      await tester.pumpWidget(wrap(reduceMotion: false));
      await tester.pump();
      // A running Ticker keeps requesting frames.
      expect(tester.binding.hasScheduledFrame, isTrue);
      await tester.pumpWidget(const SizedBox()); // dispose ticker
    });

    testWidgets('is STATIC when reduced-motion is ON', (tester) async {
      await tester.pumpWidget(wrap(reduceMotion: true));
      await tester.pump();
      // No ticker started -> no continuously scheduled frames.
      expect(tester.binding.hasScheduledFrame, isFalse);
    });

    testWidgets('PAUSES the ticker when the app is backgrounded',
        (tester) async {
      await tester.pumpWidget(wrap(reduceMotion: false));
      await tester.pump();
      // Sanity: the ticker is running while the app is foregrounded.
      expect(tester.binding.hasScheduledFrame, isTrue);

      // Backgrounding the app (lifecycle != resumed) must stop the ticker so it
      // no longer requests frames — the docstring's battery/jank guarantee.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isFalse);

      await tester.pumpWidget(const SizedBox()); // dispose ticker
    });

    testWidgets('never starts a ticker when density is 0', (tester) async {
      // shouldRun requires density > 0: an empty field animates nothing, even
      // with reduced-motion OFF.
      await tester.pumpWidget(wrap(reduceMotion: false, density: 0));
      await tester.pump();
      expect(tester.binding.hasScheduledFrame, isFalse);
    });
  });
}

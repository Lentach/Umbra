import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/settings_provider.dart';
import 'package:fireplace/theme/glass_theme.dart';
import 'package:fireplace/widgets/glass/glass_surface.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/widgets/disappearing_timer_sheet.dart';
import 'package:fireplace/widgets/hearth_fade_hex.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import '../support/chat_seed.dart';
import '../support/l10n.dart';

/// Records what the sheet asks the provider to set.
class _RecordingConversations extends ConversationsProvider {
  final timerCalls = <(int, int?)>[];

  @override
  void setDisappearingTimer(int conversationId, int? timer) {
    timerCalls.add((conversationId, timer));
    super.setDisappearingTimer(conversationId, timer);
  }
}

Future<_RecordingConversations> _openSheet(
  WidgetTester tester, {
  int? initialSeconds,
  int activeConversationId = 1,
  Locale locale = const Locale('en'),
  ThemeData? theme,
  String? themePreference,
}) async {
  final convs = _RecordingConversations()
    ..openConversation(activeConversationId);
  // Production opener reads the timer from the ACTIVE conversation.
  seedConversations(convs, [
    {
      'id': activeConversationId,
      'userOne': {'id': 1, 'username': 'alice', 'tag': '0001'},
      'userTwo': {'id': 2, 'username': 'bob', 'tag': '0002'},
      'createdAt': '2026-01-01T00:00:00.000Z',
      'unreadCount': 0,
      'lastMessage': null,
      'disappearingTimer': ?initialSeconds,
    },
  ]);
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: locale,
      theme: theme ?? RpgTheme.themeDataLight,
      home: Scaffold(
        body: MultiProvider(
          providers: [
            ChangeNotifierProvider<SettingsProvider>(
              create: (_) => SettingsProvider(
                initialThemePreference: themePreference ?? 'light',
              ),
            ),
            ChangeNotifierProvider<ConversationsProvider>.value(value: convs),
          ],
          child: Builder(
            builder: (context) => ElevatedButton(
              // Production entry point: exercises the real glass sheet route.
              onPressed: () => showDisappearingTimerSheet(
                context,
                conversationId: activeConversationId,
              ),
              child: const Text('Open timer'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open timer'));
  await tester.pumpAndSettle();
  return convs;
}

Future<void> _tapSheetButton(WidgetTester tester, String label) async {
  final finder = find.text(label);
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

void main() {
  group('DisappearingTimerSheet', () {
    testWidgets('shows Hearth Fade hero, explainer, and pickers', (
      tester,
    ) async {
      await _openSheet(tester, initialSeconds: 300);

      expect(find.byType(HearthFadeHexHero), findsOneWidget);
      expect(find.text(l10n.disappearingTimerExplainerLine1), findsOneWidget);
      expect(find.byType(CupertinoPicker), findsNWidgets(4));
      expect(find.text(l10n.disappearingTimerMinutes(5)), findsOneWidget);
      expect(find.text(l10n.disappearingTimerSetTimer), findsOneWidget);
      expect(find.text(l10n.disappearingTimerTurnOff), findsOneWidget);
    });

    testWidgets('null timer shows all zeros and Off summary', (tester) async {
      await _openSheet(tester, initialSeconds: null);

      expect(find.text(l10n.disappearingTimerOff), findsOneWidget);
      expect(find.text('0'), findsNWidgets(4));
    });

    testWidgets('loads 1 day from initialSeconds', (tester) async {
      await _openSheet(tester, initialSeconds: 86400);

      expect(find.text(l10n.disappearingTimerDays(1)), findsOneWidget);
    });

    testWidgets('shows composite summary for multi-part duration', (
      tester,
    ) async {
      const twoDaysThreeMinutes = 2 * 86400 + 3 * 60;
      await _openSheet(tester, initialSeconds: twoDaysThreeMinutes);

      expect(
        find.text(
          '${l10n.disappearingTimerDays(2)} ${l10n.disappearingTimerMinutes(3)}',
        ),
        findsOneWidget,
      );
    });

    testWidgets('set timer applies valid duration and closes sheet', (
      tester,
    ) async {
      await _openSheet(tester, initialSeconds: 300);

      await _tapSheetButton(tester, l10n.disappearingTimerSetTimer);

      expect(find.byType(DisappearingTimerSheet), findsNothing);
    });

    // Setting it seals frames for the friend's devices. In the turn of the tap
    // that holds the end of the touch up, and iOS then opens no keyboard for the
    // message box behind the sheet.
    testWidgets('the tap closes the sheet and the timer is set after its turn', (
      tester,
    ) async {
      final convs = await _openSheet(tester, initialSeconds: 300);
      final set = find.text(l10n.disappearingTimerSetTimer);
      await tester.ensureVisible(set);
      await tester.pumpAndSettle();

      await tester.tap(set);
      expect(convs.timerCalls, isEmpty);
      await tester.pumpAndSettle();
      expect(convs.timerCalls, [(1, 300)]);
      expect(find.byType(DisappearingTimerSheet), findsNothing);
    });

    testWidgets('turn off sets a null timer', (tester) async {
      final convs = await _openSheet(tester, initialSeconds: 86400);

      await _tapSheetButton(tester, l10n.disappearingTimerTurnOff);

      expect(convs.timerCalls, [(1, null)]);
    });

    // The sheet belongs to the chat whose screen opened it, not to whichever
    // chat is active when it is submitted.
    testWidgets('writes the chat it was opened for after the active chat '
        'changed', (tester) async {
      final convs = await _openSheet(tester, initialSeconds: 300);
      convs.closeConversation();

      await _tapSheetButton(tester, l10n.disappearingTimerSetTimer);

      expect(convs.timerCalls, [(1, 300)]);
    });

    testWidgets('set timer keeps selected seconds', (tester) async {
      final convs = await _openSheet(tester, initialSeconds: 300);

      await _tapSheetButton(tester, l10n.disappearingTimerSetTimer);

      expect(convs.timerCalls, [(1, 300)]);
    });

    testWidgets('30 days exactly is valid and applies', (tester) async {
      final convs = await _openSheet(tester, initialSeconds: 2592000);

      expect(find.text(l10n.disappearingTimerDays(30)), findsOneWidget);

      await _tapSheetButton(tester, l10n.disappearingTimerSetTimer);

      expect(convs.timerCalls, [(1, 2592000)]);
      expect(find.byType(DisappearingTimerSheet), findsNothing);
    });

    // A3-MISC-4: the hint says all zeros turn the timer off.
    testWidgets('Set with all zeros turns the timer off', (tester) async {
      final convs = await _openSheet(tester, initialSeconds: 300);
      for (final picker in find.byType(CupertinoPicker).evaluate()) {
        tester
            .widget<CupertinoPicker>(find.byWidget(picker.widget))
            .scrollController!
            .jumpToItem(0);
      }
      await tester.pumpAndSettle();
      expect(find.text(l10n.disappearingTimerOff), findsOneWidget);

      await _tapSheetButton(tester, l10n.disappearingTimerSetTimer);

      expect(convs.timerCalls, [(1, null)]);
      expect(find.text(l10n.disappearingTimerOutOfRange), findsNothing);
      expect(find.byType(DisappearingTimerSheet), findsNothing);
    });

    testWidgets('out-of-range selection shows validation error', (
      tester,
    ) async {
      await _openSheet(tester, initialSeconds: 3);

      await _tapSheetButton(tester, l10n.disappearingTimerSetTimer);

      expect(
        find.text(l10n.disappearingTimerOutOfRange),
        findsOneWidget,
      );
      expect(find.byType(DisappearingTimerSheet), findsOneWidget);
    });

    testWidgets('picker columns expose semantics labels', (tester) async {
      await _openSheet(tester, initialSeconds: 60);

      final pickers = find.byType(CupertinoPicker);
      expect(pickers, findsNWidgets(4));
      final labels = [
        l10n.disappearingTimerDaysLabel,
        l10n.disappearingTimerHoursLabel,
        l10n.disappearingTimerMinutesLabel,
        l10n.disappearingTimerSecondsLabel,
      ];
      for (var i = 0; i < labels.length; i++) {
        expect(
          find.ancestor(
            of: pickers.at(i),
            matching: find.bySemanticsLabel(labels[i]),
          ),
          findsOneWidget,
        );
      }
    });

    testWidgets('renders on dark theme', (tester) async {
      await _openSheet(
        tester,
        initialSeconds: 86400,
        theme: RpgTheme.themeDataDarkGray,
        themePreference: 'dark',
      );

      expect(find.byType(DisappearingTimerSheet), findsOneWidget);
      expect(find.text(l10n.disappearingTimerDays(1)), findsOneWidget);
    });

    testWidgets('renders on teal theme with themed surface', (tester) async {
      await _openSheet(
        tester,
        initialSeconds: 86400,
        theme: RpgTheme.themeDataTealStone,
        themePreference: 'teal',
      );

      expect(find.byType(DisappearingTimerSheet), findsOneWidget);
      expect(find.text(l10n.disappearingTimerDays(1)), findsOneWidget);

      final hero = tester.widget<HearthFadeHexHero>(
        find.byType(HearthFadeHexHero),
      );
      expect(hero.color, RpgTheme.primaryTealStone);
      expect(hero.color, isNot(RpgTheme.primaryLight));

      // Liquid Glass contract: the sheet rides a GlassSurface (blur route,
      // per-theme translucent fill) instead of an opaque surface Container.
      expect(find.byType(GlassSurface), findsOneWidget);
      expect(find.byType(BackdropFilter), findsOneWidget);
      final fill = tester.widget<Container>(
        find
            .descendant(
              of: find.byType(GlassSurface),
              matching: find.byType(Container),
            )
            .first,
      );
      expect((fill.decoration! as BoxDecoration).color, GlassTheme.teal.fill);
    });

    testWidgets('renders on blue theme with themed surface', (tester) async {
      await _openSheet(
        tester,
        initialSeconds: 300,
        theme: RpgTheme.themeDataBlue,
        themePreference: 'blue',
      );

      expect(find.byType(DisappearingTimerSheet), findsOneWidget);
      expect(find.text(l10n.disappearingTimerMinutes(5)), findsOneWidget);

      expect(find.byType(GlassSurface), findsOneWidget);
      final fill = tester.widget<Container>(
        find
            .descendant(
              of: find.byType(GlassSurface),
              matching: find.byType(Container),
            )
            .first,
      );
      expect((fill.decoration! as BoxDecoration).color, GlassTheme.blue.fill);
    });

    testWidgets('Polish plural summary for 2 days', (tester) async {
      await _openSheet(
        tester,
        initialSeconds: 2 * 86400,
        locale: const Locale('pl'),
      );

      expect(find.textContaining('2 dni'), findsOneWidget);
    });
  });

  group('disappearingHeroProgress', () {
    test('each common duration draws a visibly different hex', () {
      const durations = [5, 60, 3600, 86400, 7 * 86400, 30 * 86400];
      final values = durations.map(disappearingHeroProgress).toList();

      for (var i = 1; i < values.length; i++) {
        expect(
          values[i] - values[i - 1],
          greaterThan(0.05),
          reason: '${durations[i - 1]}s vs ${durations[i]}s must not look alike',
        );
      }
      expect(values.first, closeTo(0.35, 1e-9));
      expect(values.last, closeTo(1.0, 1e-9));
    });

    test('off is dimmer than the shortest valid timer; out-of-range clamps', () {
      expect(disappearingHeroProgress(0), lessThan(disappearingHeroProgress(5)));
      expect(disappearingHeroProgress(1), closeTo(0.35, 1e-9));
      expect(disappearingHeroProgress(99 * 86400), closeTo(1.0, 1e-9));
    });
  });
}

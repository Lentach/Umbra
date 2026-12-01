import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/providers/settings_provider.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/widgets/conversation_tile.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import '../support/l10n.dart';

Future<void> _pumpTile(
  WidgetTester tester, {
  bool calmHold = false,
  bool isTyping = false,
  MessageModel? lastMessage,
  DateTime? heldArrivalAt,
}) => tester.pumpWidget(
  MaterialApp(
    theme: RpgTheme.themeDataDarkGray,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: const Locale('en'),
    home: Scaffold(
      body: MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => MessagingProvider()),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ],
        child: SizedBox(
          width: 390,
          child: ConversationTile(
            conversationId: 10,
            displayName: 'Alice',
            onTap: () {},
            lastMessage: lastMessage,
            heldArrivalAt: heldArrivalAt,
            onDelete: () {},
            calmHold: calmHold,
            isTyping: isTyping,
          ),
        ),
      ),
    ),
  ),
);

void main() {
  const preview = ValueKey('calm-hold-list-preview');

  testWidgets('a calm hold shows the muted preview in place of a message '
      '(a held frame has no row to preview)', (tester) async {
    await _pumpTile(tester, calmHold: true);

    expect(find.byKey(preview), findsOneWidget);
    expect(find.text(l10n.calmHoldListPreview), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(preview)).style?.color,
      RpgTheme.mutedDark,
    );
  });

  testWidgets('no calm hold, no preview', (tester) async {
    await _pumpTile(tester);

    expect(find.byKey(preview), findsNothing);
  });

  testWidgets('typing outranks the calm preview', (tester) async {
    await _pumpTile(tester, calmHold: true, isTyping: true);

    expect(find.byKey(preview), findsNothing);
    expect(find.text(l10n.typing), findsOneWidget);
  });

  // Decision 161: a held frame has no message row, yet the row says when it
  // arrived.
  group('the row time with a held frame', () {
    const time = ValueKey('conversation-tile-time');
    final now = DateTime.now();
    final earlier = now.subtract(const Duration(minutes: 90));
    final later = now.subtract(const Duration(minutes: 30));
    MessageModel message(DateTime at) => MessageModel(
      id: 1,
      content: 'hi',
      senderId: 2,
      senderUsername: 'bob',
      conversationId: 10,
      createdAt: at,
    );

    testWidgets('a held frame alone gives the row its time', (tester) async {
      await _pumpTile(tester, calmHold: true, heldArrivalAt: later);

      expect(
        tester.widget<Text>(find.byKey(time)).data,
        RpgTheme.formatMessageClock(later),
      );
    });

    testWidgets('the later of the last message and the held frame wins', (
      tester,
    ) async {
      await _pumpTile(
        tester,
        lastMessage: message(earlier),
        heldArrivalAt: later,
      );
      expect(
        tester.widget<Text>(find.byKey(time)).data,
        RpgTheme.formatMessageClock(later),
      );

      await _pumpTile(
        tester,
        lastMessage: message(later),
        heldArrivalAt: earlier,
      );
      expect(
        tester.widget<Text>(find.byKey(time)).data,
        RpgTheme.formatMessageClock(later),
      );
    });

    testWidgets('no message and no held frame: no time', (tester) async {
      await _pumpTile(tester);
      expect(find.byKey(time), findsNothing);
    });
  });
}

import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/widgets/message/text_message_content.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/l10n.dart';

/// Long enough to collapse at maxCollapsedMessageLines in a 280px column.
final String _longBody = List.filled(
  30,
  'Packing list: blankets, lanterns.',
).join(' ');

Future<Color?> _toggleColor(WidgetTester tester, {required bool isMine}) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('en'),
      // Honey: the own-bubble fill IS colorScheme.primary.
      theme: RpgTheme.themeDataHoney,
      home: Scaffold(
        body: Center(
          child: TextMessageContent(
            message: MessageModel(
              id: 1,
              content: _longBody,
              senderId: 1,
              senderUsername: 'alice',
              conversationId: 1,
              createdAt: DateTime(2026, 12, 8),
            ),
            isMine: isMine,
            textColor: isMine ? RpgTheme.inkHoney : RpgTheme.textColor,
            isDark: true,
            maxWidth: 280,
            themePreference: 'honey',
          ),
        ),
      ),
    ),
  );
  return tester.widget<Text>(find.text(l10n.messageReadMore)).style?.color;
}

void main() {
  testWidgets('own-bubble Read more takes the bubble foreground, not the '
      'accent the bubble is filled with', (tester) async {
    expect(await _toggleColor(tester, isMine: true), RpgTheme.inkHoney);
  });

  testWidgets('received-bubble Read more keeps the theme accent', (
    tester,
  ) async {
    expect(await _toggleColor(tester, isMine: false), RpgTheme.accentHoney);
  });
}

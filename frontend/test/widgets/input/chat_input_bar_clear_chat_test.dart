import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/providers/settings_provider.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/widgets/input/chat_input_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import '../../support/chat_seed.dart';
import '../../support/l10n.dart';

/// UI-25: the composer's action panel is a plain widget inside the chat, not
/// a route. Confirming "clear chat" used to pop "the action panel" off the
/// navigator, which on a phone is the chat screen itself.
void main() {
  const chatScreen = ValueKey<String>('chat-screen');

  /// A chat opened the way a phone opens it: its own route over the list.
  Future<({ChatInputBarState bar, ConversationsProvider convs})> openChat(
    WidgetTester tester,
  ) async {
    final convs = ConversationsProvider()..setCurrentUserId(1);
    seedConversations(convs, [
      {
        'id': 10,
        'userOne': {'id': 1, 'username': 'alice', 'tag': '0001'},
        'userTwo': {'id': 2, 'username': 'bob', 'tag': '0002'},
        'createdAt': '2026-01-01T00:00:00.000Z',
        'unreadCount': 0,
        'lastMessage': {
          'id': 5,
          'content': 'hello',
          'senderId': 2,
          'senderUsername': 'bob',
          'conversationId': 10,
          'createdAt': '2026-01-02T00:00:00.000Z',
        },
      },
    ]);
    convs.openConversation(10);
    final messaging = MessagingProvider()
      ..setConversationsProvider(convs)
      ..setCurrentUserId(1);
    final key = GlobalKey<ChatInputBarState>();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ConversationsProvider>.value(value: convs),
          ChangeNotifierProvider<MessagingProvider>.value(value: messaging),
          ChangeNotifierProvider(
            create: (_) => SettingsProvider(initialThemePreference: 'light'),
          ),
        ],
        child: MaterialApp(
          theme: RpgTheme.themeDataLight,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => Scaffold(
                      key: chatScreen,
                      body: Column(
                        children: [
                          const Spacer(),
                          ChatInputBar(key: key),
                        ],
                      ),
                    ),
                  ),
                ),
                child: const Text('open chat'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open chat'));
    await tester.pumpAndSettle();
    expect(find.byKey(chatScreen), findsOneWidget);

    await tester.tap(find.byIcon(Icons.keyboard_arrow_down));
    await tester.pumpAndSettle();
    expect(key.currentState!.isActionPanelOpenForTest, isTrue);
    return (bar: key.currentState!, convs: convs);
  }

  /// Holds the destructive tile through its 1.5 s accident guard.
  Future<void> holdClearTile(WidgetTester tester) async {
    final hold = await tester.startGesture(
      tester.getCenter(find.byIcon(Icons.delete_forever)),
    );
    await tester.pump(const Duration(milliseconds: 600)); // long-press accepted
    await tester.pump(const Duration(milliseconds: 1600)); // the hold itself
    await hold.up();
    await tester.pumpAndSettle();
  }

  testWidgets('confirming "clear chat" clears it, closes the action panel and '
      'stays in the chat', (tester) async {
    final chat = await openChat(tester);
    expect(chat.convs.lastMessages[10], isNotNull);

    await holdClearTile(tester);
    await tester.tap(find.byKey(const Key('clear-chat-confirm')));
    await tester.pumpAndSettle();

    expect(chat.convs.lastMessages[10], isNull, reason: 'the chat is cleared');
    expect(find.text(l10n.snackbarChatHistoryDeleted), findsOneWidget);
    expect(
      find.byKey(chatScreen),
      findsOneWidget,
      reason: 'the user stays in the now-empty chat',
    );
    expect(find.byKey(const Key('clear-chat-confirm')), findsNothing);
    expect(chat.bar.isActionPanelOpenForTest, isFalse);

    await tester.pump(const Duration(seconds: 3)); // the notice's own timer
  });

  testWidgets('cancelling "clear chat" clears nothing and leaves the action '
      'panel open', (tester) async {
    final chat = await openChat(tester);

    await holdClearTile(tester);
    await tester.tap(
      find.text(
        MaterialLocalizations.of(
          tester.element(find.byKey(chatScreen)),
        ).cancelButtonLabel,
      ),
    );
    await tester.pumpAndSettle();

    expect(chat.convs.lastMessages[10], isNotNull);
    expect(find.byKey(chatScreen), findsOneWidget);
    expect(chat.bar.isActionPanelOpenForTest, isTrue);
  });
}

import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/auth_provider.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/providers/friends_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/providers/settings_provider.dart';
import 'package:fireplace/screens/chat_detail_screen.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:fireplace/widgets/input/chat_input_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/chat_seed.dart';
import '../support/l10n.dart';

const _currentUserJwt =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOjEsInVzZXJuYW1lIjoiYWxpY2UiLCJ0YWciOiIwMDAxIiwiZXhwIjo5OTk5OTk5OTl9.abc';

void main() {
  testWidgets('an edit sent after its 15 minutes: the chat says why it is not '
      'saved, and the words are still there', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final conversations = ConversationsProvider()..setCurrentUserId(1);
    seedConversations(conversations, [
      {
        'id': 10,
        'userOne': {'id': 1, 'username': 'alice', 'tag': '0001'},
        'userTwo': {'id': 2, 'username': 'bob', 'tag': '0002'},
        'createdAt': '2026-01-01T00:00:00.000Z',
        'unreadCount': 0,
        'lastMessage': null,
      },
    ]);
    conversations.openConversation(10, notify: false);
    final messaging = MessagingProvider()
      ..setIncomingMessageSoundEnabledForTest(false)
      ..setConversationsProvider(conversations)
      ..setCurrentUserId(1)
      ..onConnect(false);
    addTearDown(messaging.dispose);

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: conversations),
          ChangeNotifierProvider.value(value: messaging),
          ChangeNotifierProvider(
            create: (_) =>
                AuthProvider()..setAccessTokenForTest(_currentUserJwt),
          ),
          ChangeNotifierProvider(create: (_) => FriendsProvider()),
          ChangeNotifierProvider(create: (_) => EncryptionProvider()),
          ChangeNotifierProvider(
            create: (_) => SettingsProvider(initialThemePreference: 'dark'),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          theme: RpgTheme.themeDataDarkGray,
          home: const ChatDetailScreen(conversationId: 10),
        ),
      ),
    );
    await tester.pump();

    final late = MessageModel(
      id: kFirstLocalMessageId + 1,
      content: 'typo',
      senderId: 1,
      senderUsername: 'alice',
      conversationId: 10,
      createdAt: DateTime.now().subtract(const Duration(minutes: 15)),
      wireId: 'wire-00000001',
    );
    messaging
      ..seedMessagesForTest(10, [late])
      ..beginEditMessage(late);
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'words of the edit');
    await tester
        .state<ChatInputBarState>(find.byType(ChatInputBar))
        .sendForTest();
    await tester.pump();

    expect(find.text(l10n.snackbarBoxEditTooLate), findsOneWidget);
    expect(find.text(l10n.messageEditingTitle), findsOneWidget);
    expect(find.text('words of the edit'), findsOneWidget);
    expect(messaging.messages.single.content, 'typo');
    await tester.pump(const Duration(seconds: 3)); // the notice goes
  });
}

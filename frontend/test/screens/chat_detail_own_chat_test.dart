import 'dart:async';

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
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/chat_seed.dart';

/// A chat screen opened for one person shows and sends into THAT chat, even
/// when the app-wide active chat moves to another one underneath it (owner
/// report 2026-12-02: bob's name over carol's conversation, sends to carol).
const _currentUserJwt =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOjEsInVzZXJuYW1lIjoiYWxpY2UiLCJ0YWciOiIwMDAxIiwiZXhwIjo5OTk5OTk5OTl9.abc';

const _bobChat = 10;
const _carolChat = 20;

Map<String, dynamic> _chat(int id, int peerId, String peer) => {
      'id': id,
      'userOne': {'id': 1, 'username': 'alice', 'tag': '0001'},
      'userTwo': {'id': peerId, 'username': peer, 'tag': '000$peerId'},
      'createdAt': '2026-01-01T00:00:00.000Z',
      'unreadCount': 0,
      'lastMessage': null,
    };

MessageModel _from(int senderId, int chat, int id, String content) =>
    MessageModel(
      id: id,
      content: content,
      senderId: senderId,
      senderUsername: '',
      conversationId: chat,
      createdAt: DateTime.utc(2026, 1, 2, 0, 0, id),
    );

Future<({ConversationsProvider conversations, MessagingProvider messaging})>
    _pumpBobChat(WidgetTester tester) async {
  SharedPreferences.setMockInitialValues({});
  // A phone: the chat is a pushed route with its own header.
  tester.view.physicalSize = const Size(420, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final conversations = ConversationsProvider()..setCurrentUserId(1);
  seedConversations(conversations, [
    _chat(_bobChat, 2, 'bob'),
    _chat(_carolChat, 3, 'carol'),
  ]);

  final messaging = MessagingProvider()
    ..setIncomingMessageSoundEnabledForTest(false)
    ..setConversationsProvider(conversations)
    ..setCurrentUserId(1)
    ..setToken('tok')
    ..setEmitCallback((event, data) {})
    ..onConnect(false);
  addTearDown(messaging.dispose);
  messaging.seedMessagesForTest(_bobChat, [_from(2, _bobChat, 1, 'from bob')]);

  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<ConversationsProvider>.value(
          value: conversations,
        ),
        ChangeNotifierProvider<MessagingProvider>.value(value: messaging),
        ChangeNotifierProvider<AuthProvider>.value(
          value: AuthProvider()..setAccessTokenForTest(_currentUserJwt),
        ),
        ChangeNotifierProvider(create: (_) => FriendsProvider()),
        ChangeNotifierProvider.value(value: EncryptionProvider()),
        ChangeNotifierProvider(
          create: (_) => SettingsProvider(initialThemePreference: 'dark'),
        ),
      ],
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        theme: RpgTheme.themeDataDarkGray,
        home: const ChatDetailScreen(conversationId: _bobChat),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  expect(_row('from bob'), findsOneWidget);
  return (conversations: conversations, messaging: messaging);
}

/// The app-wide active chat moves to carol while bob's screen stays on top,
/// as a notification handled for another chat did, and carol's rows are
/// installed as the open chat's. No frame is pumped.
void _activeChatMovesToCarol(
  ConversationsProvider conversations,
  MessagingProvider messaging,
) {
  conversations.setActiveConversation(_carolChat);
  messaging.seedMessagesForTest(
    _carolChat,
    [_from(3, _carolChat, 2, 'from carol')],
  );
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump();
  }
}

List<MessageModel> _rowsOf(MessagingProvider messaging, String content) => [
      for (final m in {
        ...messaging.messages,
        ...messaging.cachedMessagesFor(_bobChat),
        ...messaging.cachedMessagesFor(_carolChat),
      })
        if (m.content == content) m,
    ];

const ValueKey<String> _sendButton = ValueKey('composer_text_send_layer');

Finder _row(String text) => find.textContaining(text, findRichText: true);

void main() {
  testWidgets("bob's screen never lists carol's messages and takes the "
      'active chat back', (tester) async {
    final (:conversations, :messaging) = await _pumpBobChat(tester);

    _activeChatMovesToCarol(conversations, messaging);
    await tester.pump();

    // The very first frame: carol's rows are the provider's list, and none
    // of them is on bob's screen.
    expect(find.text('bob'), findsWidgets, reason: "still bob's screen");
    expect(_row('from carol'), findsNothing);

    await _settle(tester);

    expect(conversations.activeConversationId, _bobChat);
    expect(_row('from bob'), findsOneWidget);
    expect(_row('from carol'), findsNothing);
  });

  testWidgets("text typed on bob's screen after the active chat moved goes "
      'to bob', (tester) async {
    final (:conversations, :messaging) = await _pumpBobChat(tester);

    _activeChatMovesToCarol(conversations, messaging);
    await _settle(tester);

    await tester.enterText(find.byType(TextField), 'for bob only');
    await tester.pump();
    await tester.tap(find.byKey(_sendButton));
    await tester.pump();

    final rows = _rowsOf(messaging, 'for bob only');
    expect(rows, isNotEmpty, reason: 'the text was dropped');
    expect(rows.map((m) => m.conversationId).toSet(), {_bobChat});
    expect(
      conversations.lastMessages[_carolChat]?.content,
      isNot('for bob only'),
    );
  });

  // The composer's own check, without the screen's help: the send is tapped
  // in the same frame the active chat moved, before the screen could take
  // it back.
  testWidgets('a send tapped while carol is the active chat sends nothing '
      'and keeps the draft', (tester) async {
    final (:conversations, :messaging) = await _pumpBobChat(tester);
    await tester.enterText(find.byType(TextField), 'for bob only');
    await tester.pump();

    _activeChatMovesToCarol(conversations, messaging);
    await tester.tap(find.byKey(_sendButton));

    expect(_rowsOf(messaging, 'for bob only'), isEmpty);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'for bob only',
    );
    await _settle(tester);
  });

  testWidgets('a chat opened on top keeps the active chat; closing it gives '
      "it back to bob's screen", (tester) async {
    final (:conversations, :messaging) = await _pumpBobChat(tester);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));

    unawaited(
      navigator.push<void>(
        MaterialPageRoute(
          builder: (_) => const ChatDetailScreen(conversationId: _carolChat),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester);

    // Bob's screen is covered: it must not pull the active chat back.
    expect(conversations.activeConversationId, _carolChat);

    navigator.pop();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await _settle(tester);

    expect(conversations.activeConversationId, _bobChat);
    expect(_row('from bob'), findsOneWidget);
    expect(messaging.messages.map((m) => m.conversationId).toSet(), {_bobChat});
  });
}

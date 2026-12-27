import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/providers/settings_provider.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:fireplace/utils/web_focus_guard.dart';
import 'package:fireplace/widgets/input/chat_input_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import '../../support/chat_seed.dart';

Map<String, dynamic> _conversation(int id, int peer, String name) => {
  'id': id,
  'userOne': {'id': 1, 'username': 'alice', 'tag': '0001'},
  'userTwo': {'id': peer, 'username': name, 'tag': '000$peer'},
  'createdAt': '2026-01-01T00:00:00.000Z',
  'unreadCount': 0,
  'lastMessage': null,
};

/// The desktop split view keeps ONE composer mounted while the chat beside
/// it changes: what the composer shows and sends there must follow the chat.
void main() {
  late ConversationsProvider conversations;
  late MessagingProvider messaging;
  late ChatInputBarState bar;

  MessageModel ours(int n, int conversationId, String content) => MessageModel(
    id: kFirstLocalMessageId + n,
    content: content,
    senderId: 1,
    senderUsername: 'alice',
    conversationId: conversationId,
    createdAt: DateTime.now(),
    wireId: 'wire-0000000$n',
  );

  Future<void> pumpComposer(WidgetTester tester) async {
    conversations = ConversationsProvider()..setCurrentUserId(1);
    seedConversations(conversations, [
      _conversation(10, 2, 'bob'),
      _conversation(11, 3, 'carol'),
    ]);
    conversations.openConversation(10);
    messaging = MessagingProvider()
      ..setConversationsProvider(conversations)
      ..setCurrentUserId(1)
      ..setIncomingMessageSoundEnabledForTest(false)
      ..seedMessagesForTest(10, [ours(1, 10, 'typo')]);
    final key = GlobalKey<ChatInputBarState>();
    await tester.pumpWidget(
      MaterialApp(
        theme: RpgTheme.themeDataLight,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          body: MultiProvider(
            providers: [
              ChangeNotifierProvider.value(value: conversations),
              ChangeNotifierProvider.value(value: messaging),
              // The bar over the field reads the quoted words through it.
              ChangeNotifierProvider(create: (_) => EncryptionProvider()),
              ChangeNotifierProvider(
                create: (_) => SettingsProvider(initialThemePreference: 'light'),
              ),
            ],
            // As the pane does: the composer is rebuilt for the active chat.
            child: Consumer<ConversationsProvider>(
              builder: (_, convs, _) => ChatInputBar(
                key: key,
                conversationId: convs.activeConversationId!,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    bar = key.currentState!;
  }

  /// What the chat screen does when [id] becomes the chat beside the
  /// composer.
  Future<void> switchTo(WidgetTester tester, int id) async {
    conversations.openConversation(id);
    messaging.seedMessagesForTest(id, const []);
    await tester.pump();
  }

  String fieldText(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).controller!.text;

  testWidgets('a reply and an edit give the message box the focus or find it '
      'there, and the focus guard hears of both', (tester) async {
    await pumpComposer(tester);
    final field = tester.widget<TextField>(find.byType(TextField)).focusNode!;
    var heard = 0;
    setFocusGuardHooksForTest(keepFocus: () => heard++);
    addTearDown(resetFocusGuardHooksForTest);

    for (final begin in [
      () => messaging.setReplyingTo(messaging.messages.single),
      () => messaging.beginEditMessage(messaging.messages.single),
    ]) {
      field.unfocus();
      await tester.pump();
      for (final had in [false, true]) {
        expect(field.hasFocus, had);
        heard = 0;
        begin();
        await tester.pump();
        expect(field.hasFocus, isTrue);
        expect(heard, isPositive, reason: 'had the focus before: $had');
      }
    }
  });

  testWidgets('dropping the answered message leaves the box the focus, and '
      'the focus guard hears of that tap', (tester) async {
    await pumpComposer(tester);
    final field = tester.widget<TextField>(find.byType(TextField)).focusNode!;
    messaging.setReplyingTo(messaging.messages.single);
    await tester.pumpAndSettle();
    var heard = 0;
    setFocusGuardHooksForTest(keepFocus: () => heard++);
    addTearDown(resetFocusGuardHooksForTest);

    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(messaging.replyingToMessage, isNull);
    expect(field.hasFocus, isTrue);
    expect(heard, isPositive);
  });

  testWidgets('a reply connects the message box before it asks for the '
      'keyboard, and brings the keyboard back to a box that has the focus', (
    tester,
  ) async {
    await pumpComposer(tester);
    List<String> asked() => [
      for (final call in tester.testTextInput.log) call.method,
    ];
    tester.testTextInput.log.clear();

    messaging.setReplyingTo(messaging.messages.single);
    await tester.pump();
    // On the web a show before the first setClient locks the box (#479).
    expect(asked(), contains('TextInput.show'));
    expect(asked().first, 'TextInput.setClient');

    // Android's back key: the keyboard goes, the focus stays.
    tester.testTextInput
      ..hide()
      ..log.clear();
    messaging.setReplyingTo(messaging.messages.single);
    await tester.pump();
    expect(asked(), contains('TextInput.show'));
  });

  testWidgets('switching chats while editing: the other chat starts with an '
      'empty field, and what is typed there is sent as a normal message', (
    tester,
  ) async {
    await pumpComposer(tester);
    messaging.beginEditMessage(messaging.messages.single);
    await tester.pump();
    expect(fieldText(tester), 'typo');

    await switchTo(tester, 11);

    expect(fieldText(tester), isEmpty);
    expect(conversations.editedIn(11), isNull);

    await tester.enterText(find.byType(TextField), 'hello Carol');
    await bar.sendForTest();
    await tester.pump();

    final sent = messaging.messages.where((m) => m.content == 'hello Carol');
    expect(sent, hasLength(1));
    expect(sent.single.conversationId, 11);
    expect(fieldText(tester), isEmpty);
  });
}

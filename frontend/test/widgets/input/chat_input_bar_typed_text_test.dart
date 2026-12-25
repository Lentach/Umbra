import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/providers/settings_provider.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:fireplace/widgets/input/chat_input_bar.dart';
import 'package:fireplace/widgets/input/edit_preview_bar.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import '../../support/chat_seed.dart';

/// What is typed and not sent belongs to its chat: it used to be gone after an
/// edit of another message and after leaving the chat, and on the desktop it
/// stood in whichever chat was opened next.
void main() {
  const bobs = 10;
  const carols = 11;

  late ConversationsProvider conversations;
  late MessagingProvider messaging;

  /// The chat on screen; null is the list of chats.
  late ValueNotifier<int?> shown;

  /// The desktop keeps ONE composer while the chat beside the list changes; a
  /// phone makes one for each chat it opens.
  late bool desktop;

  void signIn(int user) {
    conversations.setCurrentUserId(user);
    seedConversations(conversations, [
      for (final (id, peer, name) in [(bobs, 2, 'bob'), (carols, 3, 'carol')])
        {
          'id': id,
          'userOne': {'id': user, 'username': 'user$user', 'tag': '0001'},
          'userTwo': {'id': peer, 'username': name, 'tag': '000$peer'},
          'createdAt': '2026-01-01T00:00:00.000Z',
          'unreadCount': 0,
          'lastMessage': null,
        },
    ]);
    messaging.setCurrentUserId(user);
  }

  Future<void> pumpApp(WidgetTester tester, {bool wide = false}) async {
    desktop = wide;
    shown = ValueNotifier(null);
    conversations = ConversationsProvider();
    messaging = MessagingProvider()
      ..setConversationsProvider(conversations)
      ..setIncomingMessageSoundEnabledForTest(false);
    signIn(1);
    final kept = GlobalKey<ChatInputBarState>();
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
              ChangeNotifierProvider(
                create: (_) => SettingsProvider(initialThemePreference: 'light'),
              ),
            ],
            child: ValueListenableBuilder<int?>(
              valueListenable: shown,
              builder: (_, chat, _) => chat == null
                  ? const SizedBox()
                  : ChatInputBar(
                      key: desktop ? kept : ValueKey(chat),
                      conversationId: chat,
                    ),
            ),
          ),
        ),
      ),
    );
  }

  /// Our own message 'typo' in the chat with Bob, the one to edit.
  MessageModel ours() => MessageModel(
    id: kFirstLocalMessageId + 1,
    content: 'typo',
    senderId: 1,
    senderUsername: 'user1',
    conversationId: bobs,
    createdAt: DateTime.now(),
    wireId: 'wire-00000001',
  );

  /// Opens [chat] as the chat screen does: the composer is there first, its
  /// rows are read after the frame.
  Future<void> open(WidgetTester tester, int chat) async {
    shown.value = chat;
    await tester.pump();
    conversations.openConversation(chat);
    messaging.seedMessagesForTest(chat, [if (chat == bobs) ours()]);
    await tester.pump();
  }

  Future<void> leave(WidgetTester tester) async {
    shown.value = null;
    conversations.closeConversation();
    await tester.pump();
  }

  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.pump();
  }

  Future<void> send(WidgetTester tester) async {
    await tester
        .state<ChatInputBarState>(find.byType(ChatInputBar))
        .sendForTest();
    await tester.pump();
  }

  Future<void> edit(WidgetTester tester) async {
    messaging.beginEditMessage(messaging.messages.single);
    await tester.pump();
  }

  String field(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).controller!.text;

  for (final wide in [false, true]) {
    testWidgets('each chat has its own text, there again when the chat is '
        '(${wide ? 'desktop' : 'phone'})', (tester) async {
      await pumpApp(tester, wide: wide);
      await open(tester, bobs);
      await type(tester, 'for Bob');
      if (!wide) await leave(tester);

      await open(tester, carols);
      expect(field(tester), isEmpty);
      await type(tester, 'for Carol');
      if (!wide) await leave(tester);

      await open(tester, bobs);
      expect(field(tester), 'for Bob');
      await open(tester, carols);
      expect(field(tester), 'for Carol');
    });
  }

  for (final saved in [true, false]) {
    testWidgets('an edit that is ${saved ? 'saved' : 'given up'} gives the text '
        'back that stood there', (tester) async {
      await pumpApp(tester);
      await open(tester, bobs);
      await type(tester, 'half a thought');

      await edit(tester);
      expect(field(tester), 'typo');
      await type(tester, 'fixed');
      if (saved) {
        await send(tester);
      } else {
        messaging.cancelEditMessage();
        await tester.pump();
      }

      expect(messaging.editingMessage, isNull);
      expect(field(tester), 'half a thought');
    });
  }

  for (final wide in [false, true]) {
    testWidgets('the words of an edit never become the text of the chat '
        '(${wide ? 'desktop' : 'phone'})', (tester) async {
      await pumpApp(tester, wide: wide);
      await open(tester, bobs);
      await type(tester, 'half a thought');
      await edit(tester);
      await type(tester, 'words of the edit');
      if (!wide) await leave(tester);

      // Another chat opened: the edit is over.
      await open(tester, carols);
      expect(field(tester), isEmpty);
      if (!wide) await leave(tester);

      await open(tester, bobs);
      expect(field(tester), 'half a thought');
    });
  }

  testWidgets('Ctrl+Z brings back neither the words of another chat nor those '
      'of an edit', (tester) async {
    Future<void> undo() async {
      await tester.tap(find.byType(TextField));
      // The undo history takes a text in after half a second.
      await tester.pump(const Duration(seconds: 1));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }

    await pumpApp(tester, wide: true);
    // Also when both fields are empty: it was sent to the other one.
    await open(tester, carols);
    await type(tester, 'sent to Carol');
    await tester.pump(const Duration(seconds: 1));
    await send(tester);
    await open(tester, bobs);
    await undo();
    expect(field(tester), isEmpty);

    await type(tester, 'for Bob');
    await tester.pump(const Duration(seconds: 1));
    await open(tester, carols);
    await undo();
    expect(field(tester), isEmpty);
    expect(conversations.typedText(carols), isEmpty);

    await open(tester, bobs);
    await edit(tester);
    await type(tester, 'words of the edit');
    await tester.pump(const Duration(seconds: 1));
    messaging.cancelEditMessage();
    await tester.pump();
    await undo();
    expect(field(tester), 'for Bob');

    // It does undo what the person typed here.
    await type(tester, 'for Bob and more');
    await undo();
    expect(field(tester), 'for Bob');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('a message that arrives and a line that comes back leave the '
      'field alone: the text, the caret, a running edit', (tester) async {
    await pumpApp(tester);
    await open(tester, bobs);
    await type(tester, 'half a thought');
    final controller = tester
        .widget<TextField>(find.byType(TextField))
        .controller!
      ..selection = const TextSelection.collapsed(offset: 4);
    conversations
      ..updateLastMessage(carols, ours())
      ..onConnect(true);
    await tester.pump();
    expect(field(tester), 'half a thought');
    expect(controller.selection.baseOffset, 4);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller,
      same(controller),
    );

    await edit(tester);
    await type(tester, 'words of the edit');
    conversations.updateLastMessage(carols, ours());
    await tester.pump();
    expect(field(tester), 'words of the edit');
  });

  testWidgets('the edit of one chat is none of the next one, also before the '
      'rows of that are read', (tester) async {
    await pumpApp(tester, wide: true);
    await open(tester, carols);
    await type(tester, 'for Carol');
    await open(tester, bobs);
    await edit(tester);

    shown.value = carols;
    await tester.pump();
    expect(messaging.editingMessage, isNotNull, reason: 'the last one stands');
    expect(find.byType(EditPreviewBar), findsNothing);
    expect(field(tester), 'for Carol');
    await type(tester, 'for Carol, and more');
    expect(conversations.typedText(carols), 'for Carol, and more');
  });

  testWidgets('what was sent does not come back, by the button or by the key '
      'of the keyboard', (tester) async {
    await pumpApp(tester);
    await open(tester, bobs);
    await type(tester, 'by the button');
    await send(tester);
    expect(field(tester), isEmpty);
    await leave(tester);
    await open(tester, bobs);
    expect(field(tester), isEmpty);

    await type(tester, 'by the key');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pump();
    expect(field(tester), isEmpty);
    await leave(tester);
    await open(tester, bobs);
    expect(field(tester), isEmpty);
    // A desktop: on a phone the key of the keyboard begins a new line.
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('another account on the same device never gets it: the chat has '
      'the same id there', (tester) async {
    await pumpApp(tester);
    await open(tester, bobs);
    await type(tester, 'of the first account');

    // As a sign-out does: the lists are emptied while the chat is on screen.
    conversations.clearAll();
    await tester.pump();
    expect(field(tester), isEmpty);
    await type(tester, 'a last key');
    await leave(tester);

    signIn(8);
    await open(tester, bobs);
    expect(field(tester), isEmpty);
  });

  testWidgets('a cleared chat keeps nothing typed, nor does a deleted one', (
    tester,
  ) async {
    await pumpApp(tester);
    await open(tester, bobs);
    await type(tester, 'before the clearing');
    messaging.clearChatHistory(bobs);
    await tester.pump();
    expect(field(tester), isEmpty);

    await type(tester, 'before the deleting');
    await leave(tester);
    conversations.deleteConversation(bobs);
    signIn(1);
    await open(tester, bobs);
    expect(field(tester), isEmpty);
  });

  testWidgets('everything wiped from this device: the typed texts too', (
    tester,
  ) async {
    await pumpApp(tester);
    await open(tester, bobs);
    await type(tester, 'half a thought');
    conversations.onLocalHistoryWiped();
    await tester.pump();
    expect(field(tester), isEmpty);
  });
}

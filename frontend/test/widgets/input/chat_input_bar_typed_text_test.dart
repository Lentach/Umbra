import 'dart:async';

import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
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

import '../../support/box_send_harness.dart';
import '../../support/chat_seed.dart';

/// What is typed and not sent belongs to its chat, the words of an edit too: it
/// used to be gone after an edit of another message and after leaving the chat,
/// and on the desktop it stood in whichever chat was opened next.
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

  /// The box that takes what is sent; null when there is no line to it.
  late SendOutbox? box;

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

  /// [line]: there is a box, and it takes what is sent.
  Future<void> pumpApp(
    WidgetTester tester, {
    bool wide = false,
    bool line = false,
  }) async {
    desktop = wide;
    shown = ValueNotifier(null);
    if (line) {
      final h = (await tester.runAsync(BoxSendHarness.create))!;
      conversations = h.conversations..closeConversation();
      messaging = h.provider..setActiveConversationIdForTest(null);
      box = h.outbox;
      for (final peer in [2, 3]) {
        h.encryption.lists[peer] = enrolledList([1]);
        h.outbox.addresses[peer] = {1: boxAddress(1)};
      }
      messaging.refreshBoxDeviceLists();
    } else {
      box = null;
      conversations = ConversationsProvider();
      messaging = MessagingProvider()
        ..setConversationsProvider(conversations)
        ..setIncomingMessageSoundEnabledForTest(false);
    }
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
                create: (_) =>
                    SettingsProvider(initialThemePreference: 'light'),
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

  /// Our own message 'typo' in the chat with Bob, the one to edit, or number
  /// [n] in [chat].
  MessageModel ours({
    int n = 1,
    int chat = bobs,
    String content = 'typo',
    Duration age = Duration.zero,
    DateTime? expiresAt,
  }) => MessageModel(
    id: kFirstLocalMessageId + n,
    content: content,
    senderId: 1,
    senderUsername: 'user1',
    conversationId: chat,
    createdAt: DateTime.now().subtract(age),
    wireId: 'wire-0000000$n',
    expiresAt: expiresAt,
  );

  /// Opens [chat] as the chat screen does: the composer is there first, its
  /// rows are read after the frame. None are read when [rows] is null.
  Future<void> open(
    WidgetTester tester,
    int chat, {
    List<MessageModel>? rows = const [],
  }) async {
    shown.value = chat;
    await tester.pump();
    conversations.openConversation(chat);
    if (rows != null) {
      messaging.seedMessagesForTest(chat, [
        if (rows.isNotEmpty) ...rows else if (chat == bobs) ours(),
      ]);
    }
    await tester.pump();
  }

  Future<void> leave(WidgetTester tester) async {
    shown.value = null;
    conversations.closeConversation();
    messaging.clearMessages();
    await tester.pump();
  }

  Future<void> type(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.pump();
  }

  /// The turns a frame needs to the box and back.
  /// What waits for the device goes on outside the test's own time, and what
  /// was begun inside it only at a pump: a send crosses between the two several
  /// times.
  Future<void> settle(WidgetTester tester) async {
    for (var round = 0; round < 10; round++) {
      await tester.runAsync(() async {
        for (var i = 0; i < 10; i++) {
          await Future<void>.delayed(Duration.zero);
        }
      });
      await tester.pump();
    }
  }

  Future<void> send(WidgetTester tester) async {
    final bar = tester.state<ChatInputBarState>(find.byType(ChatInputBar));
    await (box == null ? bar.sendForTest() : tester.runAsync(bar.sendForTest));
    await settle(tester);
  }

  Future<void> edit(WidgetTester tester, [MessageModel? message]) async {
    messaging.beginEditMessage(message ?? messaging.messages.single);
    await tester.pump();
  }

  /// The X of the line "Editing message".
  Future<void> giveUp(WidgetTester tester) async {
    await tester.tap(
      find.descendant(
        of: find.byType(EditPreviewBar),
        matching: find.byType(IconButton),
      ),
    );
    await tester.pump();
  }

  /// The words of the edit that stands in the composer; null without one.
  String? editOf(WidgetTester tester) =>
      find.byType(EditPreviewBar).evaluate().isEmpty
      ? null
      : tester.widget<TextField>(find.byType(TextField)).controller!.text;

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
    testWidgets(
      'an edit that is ${saved ? 'saved' : 'given up'} gives the text '
      'back that stood there',
      (tester) async {
        await pumpApp(tester, line: true);
        await open(tester, bobs);
        await type(tester, 'half a thought');

        await edit(tester);
        expect(field(tester), 'typo');
        await type(tester, 'fixed');
        await (saved ? send : giveUp)(tester);

        expect(editOf(tester), isNull);
        expect(field(tester), 'half a thought');
      },
    );
  }

  for (final wide in [false, true]) {
    testWidgets('an edit waits in its chat with the words it has, and the '
        "chat's own text behind it (${wide ? 'desktop' : 'phone'})", (
      tester,
    ) async {
      bool focused() =>
          tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus;
      await pumpApp(tester, wide: wide, line: true);
      await open(tester, bobs);
      await edit(tester);
      expect(focused(), isTrue);
      await giveUp(tester);
      await type(tester, 'half a thought');
      await edit(tester);
      await type(tester, 'words of the edit');
      if (!wide) await leave(tester);

      await open(tester, carols);
      expect(editOf(tester), isNull);
      expect(field(tester), isEmpty);
      await type(tester, 'for Carol');
      if (!wide) await leave(tester);

      await open(tester, bobs);
      expect(editOf(tester), 'words of the edit');
      if (!wide) {
        expect(
          focused(),
          isFalse,
          reason: 'a chat that is opened opens no keyboard',
        );
      }
      await send(tester);
      expect(messaging.messages.single.content, 'words of the edit');
      expect(editOf(tester), isNull);
      expect(field(tester), 'half a thought');
      if (!wide) await leave(tester);

      await open(tester, carols);
      expect(field(tester), 'for Carol');
    });
  }

  testWidgets('each chat has its own edit, and in one chat the last one begun '
      'counts', (tester) async {
    final first = ours(), second = ours(n: 2, content: 'second');
    final carolsOwn = ours(n: 3, chat: carols, content: 'to Carol');
    await pumpApp(tester);
    await open(tester, bobs, rows: [first, second]);
    await type(tester, 'half a thought');
    await edit(tester, first);
    await type(tester, 'first, changed');
    // "Edit" on the same message again: its words stay.
    await edit(tester, first);
    expect(editOf(tester), 'first, changed');

    await edit(tester, second);
    expect(editOf(tester), 'second');
    await type(tester, 'second, changed');
    await leave(tester);

    await open(tester, carols, rows: [carolsOwn]);
    await edit(tester, carolsOwn);
    await type(tester, 'to Carol, changed');
    await leave(tester);

    await open(tester, bobs, rows: [first, second]);
    expect(editOf(tester), 'second, changed');
    await giveUp(tester);
    expect(field(tester), 'half a thought');
    await edit(tester, first);
    expect(editOf(tester), 'typo', reason: 'the first one was over');
    await leave(tester);

    await open(tester, carols, rows: [carolsOwn]);
    expect(editOf(tester), 'to Carol, changed');
  });

  testWidgets(
    'an edit never outlives its message: deleted while it is edited',
    (tester) async {
      await pumpApp(tester);
      await open(tester, bobs);
      await type(tester, 'half a thought');
      await edit(tester);
      await type(tester, 'words of the edit');

      messaging.deleteMessage(ours().id, forEveryone: false);
      await tester.pump();

      expect(editOf(tester), isNull);
      expect(field(tester), 'half a thought');
    },
  );

  for (final left in [false, true]) {
    testWidgets('an edit never outlives its message: run out while the chat is '
        '${left ? 'left' : 'open'}', (tester) async {
      final now = DateTime.now();
      await pumpApp(tester);
      await open(tester, bobs);
      await type(tester, 'half a thought');
      await edit(tester, ours(expiresAt: now.add(const Duration(hours: 1))));
      await type(tester, 'words of the edit');
      messaging.removeExpiredMessages();
      await tester.pump();
      expect(editOf(tester), 'words of the edit', reason: 'an hour to go');
      await giveUp(tester);

      await edit(
        tester,
        ours(expiresAt: now.subtract(const Duration(seconds: 1))),
      );
      await type(tester, 'words of the edit');
      if (left) await leave(tester);
      messaging.removeExpiredMessages();
      await tester.pump();
      if (left) await open(tester, bobs);

      expect(editOf(tester), isNull);
      expect(field(tester), 'half a thought');
    });
  }

  testWidgets('an edit sent more than 15 minutes after its message is not '
      'saved, and its words stay', (tester) async {
    await pumpApp(tester);
    await open(tester, bobs, rows: [ours(age: const Duration(minutes: 16))]);
    await edit(tester);
    await type(tester, 'words of the edit');
    await send(tester);

    expect(messaging.messages.single.content, 'typo');
    expect(editOf(tester), 'words of the edit');
    await giveUp(tester);
    expect(field(tester), isEmpty);
  });

  testWidgets('an edit sent before the messages of its chat are read keeps its '
      'words', (tester) async {
    await pumpApp(tester, line: true);
    await open(tester, bobs);
    await edit(tester);
    await type(tester, 'words of the edit');
    await leave(tester);

    await open(tester, bobs, rows: null);
    await send(tester);
    expect(editOf(tester), 'words of the edit');

    messaging.seedMessagesForTest(bobs, [ours()]);
    await send(tester);
    expect(editOf(tester), isNull);
  });

  testWidgets('an edit that has no way out stands there again with its words, '
      'to be tried again', (tester) async {
    await pumpApp(tester);
    await open(tester, bobs);
    await type(tester, 'half a thought');
    await edit(tester);
    await type(tester, 'words of the edit');
    await send(tester);

    expect(messaging.messages.single.content, 'typo');
    expect(editOf(tester), 'words of the edit');
    await giveUp(tester);
    expect(field(tester), 'half a thought');
  });

  testWidgets('an edit nobody took comes back also when the half-written text '
      'behind it was sent meanwhile', (tester) async {
    await pumpApp(tester, line: true);
    await open(tester, bobs);
    await type(tester, 'half a thought');
    await edit(tester);
    await type(tester, 'words of the edit');
    final slow = Completer<void>();
    box!.beforeDeliver = (call) => call == 0 ? slow.future : Future.value();
    await send(tester);
    expect(field(tester), 'half a thought');
    await send(tester);
    expect(field(tester), isEmpty);

    box!.refuse.add(1);
    slow.complete();
    await settle(tester);
    expect(editOf(tester), 'words of the edit');
  });

  testWidgets(
    'an edit and a reply take the focus in the very gesture, also in a chat '
    'that lies over another one or over the pane of a widened window',
    (tester) async {
      await pumpApp(tester);
      final nav = GlobalKey<NavigatorState>();
      final pane = ValueNotifier<int?>(null);
      Route<void> chat(int id) => MaterialPageRoute(
        builder: (_) => Material(child: ChatInputBar(conversationId: id)),
      );
      shown.dispose();
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: conversations),
            ChangeNotifierProvider.value(value: messaging),
            ChangeNotifierProvider(create: (_) => EncryptionProvider()),
            ChangeNotifierProvider(
              create: (_) => SettingsProvider(initialThemePreference: 'light'),
            ),
          ],
          child: MaterialApp(
            navigatorKey: nav,
            theme: RpgTheme.themeDataLight,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            // The pane beside the chat list, there when the window is wide.
            home: ValueListenableBuilder<int?>(
              valueListenable: pane,
              builder: (_, id, _) => id == null
                  ? const SizedBox()
                  : Material(child: ChatInputBar(conversationId: id)),
            ),
          ),
        ),
      );
      Future<void> expectFocus(int id) async {
        conversations.openConversation(id);
        for (final begin in [
          messaging.beginEditMessage,
          messaging.setReplyingTo,
        ]) {
          begin(ours(chat: id));
          // No frame yet: iOS Safari opens the keyboard only inside the gesture.
          await tester.idle();
          final field = tester
              .widgetList<TextField>(find.byType(TextField))
              .last
              .focusNode!;
          expect(field.hasFocus, isTrue);
          await tester.pumpAndSettle();
          expect(field.hasFocus, isTrue, reason: 'nobody beneath takes it');
          conversations.endEdit(id);
          messaging.clearReplyingTo();
          field.unfocus();
          await tester.pumpAndSettle();
        }
      }

      nav.currentState!.push(chat(bobs)).ignore();
      await tester.pumpAndSettle();
      await expectFocus(bobs);
      // A notification: the last chat goes when the new one is there.
      nav.currentState!
          .pushAndRemoveUntil(chat(carols), (route) => route.isFirst)
          .ignore();
      await tester.pumpAndSettle();
      await expectFocus(carols);
      nav.currentState!.push(chat(bobs)).ignore();
      await tester.pumpAndSettle();
      await expectFocus(bobs);
      nav.currentState!.pop();
      await tester.pumpAndSettle();
      await expectFocus(carols);
      // The phone is turned: the pane is mounted later, and lies beneath.
      pane.value = carols;
      await tester.pumpAndSettle();
      await expectFocus(carols);
    },
  );

  testWidgets('an edit nobody took does not take the field from somebody who '
      'types there since', (tester) async {
    await pumpApp(tester, line: true);
    await open(tester, bobs);
    await edit(tester);
    await type(tester, 'words of the edit');
    final slow = Completer<void>();
    box!
      ..beforeDeliver = ((_) => slow.future)
      ..refuse.add(1);
    await send(tester);
    expect(field(tester), isEmpty);
    await type(tester, 'the next thought');

    slow.complete();
    await settle(tester);
    expect(messaging.messages.single.content, 'typo');
    expect(editOf(tester), isNull);
    expect(field(tester), 'the next thought');
  });

  testWidgets('a caption that comes back during an edit waits behind it', (
    tester,
  ) async {
    await pumpApp(tester);
    await open(tester, bobs);
    await type(tester, 'half a thought');
    await edit(tester);
    await type(tester, 'words of the edit');
    conversations.giveBackTypedText(bobs, 'caption');
    await tester.pump();
    expect(editOf(tester), 'words of the edit');

    await giveUp(tester);
    expect(field(tester), 'caption\nhalf a thought');
  });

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
    await tester.pump(const Duration(seconds: 1));
    await type(tester, 'words of the edit');
    await tester.pump(const Duration(seconds: 1));
    await undo();
    expect(editOf(tester), 'typo', reason: "the message's own words do come");
    await giveUp(tester);
    await undo();
    expect(field(tester), 'for Bob');

    // It does undo what the person typed here.
    await type(tester, 'for Bob and more');
    await undo();
    expect(field(tester), 'for Bob');

    // Nor the words of another chat in an edit that waited here.
    await edit(tester);
    await open(tester, carols);
    await type(tester, 'for Carol');
    await tester.pump(const Duration(seconds: 1));
    await open(tester, bobs);
    await undo();
    expect(editOf(tester), 'typo');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('a message that arrives and a line that comes back leave the '
      'field alone: the text, the caret, a running edit', (tester) async {
    await pumpApp(tester);
    await open(tester, bobs);
    await type(tester, 'half a thought');
    final controller =
        tester.widget<TextField>(find.byType(TextField)).controller!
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
    messaging.onDisconnect();
    conversations.onConnect(true);
    messaging.onConnect(true);
    await tester.pump();
    expect(editOf(tester), 'words of the edit');
    await giveUp(tester);
    expect(field(tester), 'half a thought');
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
    expect(editOf(tester), isNull);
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

  for (final edited in [false, true]) {
    final what = edited ? 'an edit' : 'a half-written text';

    /// [what] stands in the chat with Bob, which is open.
    Future<void> typed(WidgetTester tester) async {
      await open(tester, bobs);
      if (edited) await edit(tester);
      await type(tester, 'typed before');
    }

    void expectNothing(WidgetTester tester) {
      expect(editOf(tester), isNull);
      expect(field(tester), isEmpty);
    }

    testWidgets('another account on the same device never gets $what: the chat '
        'has the same id there', (tester) async {
      await pumpApp(tester);
      await typed(tester);

      // As a sign-out does: the lists are emptied while the chat is on screen.
      conversations.clearAll();
      messaging.clearAll();
      await tester.pump();
      expectNothing(tester);
      await type(tester, 'a last key');
      await leave(tester);

      signIn(8);
      await open(tester, bobs);
      expectNothing(tester);
    });

    testWidgets(
      'a cleared chat keeps nothing of $what, nor does a deleted one',
      (tester) async {
        await pumpApp(tester);
        await typed(tester);
        messaging.clearChatHistory(bobs);
        await tester.pump();
        expectNothing(tester);

        await typed(tester);
        await leave(tester);
        conversations.deleteConversation(bobs);
        signIn(1);
        await open(tester, bobs);
        expectNothing(tester);
      },
    );

    testWidgets('everything wiped from this device: $what too', (tester) async {
      await pumpApp(tester);
      await typed(tester);
      messaging.onLocalHistoryWiped();
      await tester.pump();
      expectNothing(tester);
    });
  }
}

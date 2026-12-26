// What a chat with no row on the screen says (#456). "No messages yet" is a
// statement about what this device keeps, so it may stand there only once the
// kept messages were read. They are read when the encryption has started, which
// waits for the server: without a line, for as long as there is none.

import 'dart:async';

import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/providers/auth_provider.dart';
import 'package:fireplace/providers/connection_provider.dart';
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

const _currentUserJwt =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOjEsInVzZXJuYW1lIjoiYWxpY2UiLCJ0YWciOiIwMDAxIiwiZXhwIjo5OTk5OTk5OTl9.abc';

/// The encryption layer as a chat meets it: not started, then started with
/// nothing kept for chat 10.
class _Encryption extends EncryptionProvider {
  bool ready = false;

  /// While set, a read of the kept messages waits for it.
  Completer<void>? hold;

  @override
  bool get isE2EReady => ready;

  @override
  Future<Map<int, Map<String, dynamic>>> localMessageRecords(
    int conversationId,
  ) async {
    await hold?.future;
    return {};
  }

  void start() {
    ready = true;
    notifyListeners();
  }
}

class _Connection extends ConnectionProvider {
  bool lost = false;

  @override
  bool get connectionLost => lost;

  void line({required bool lost}) {
    this.lost = lost;
    notifyListeners();
  }
}

void main() {
  final words = lookupAppLocalizations(const Locale('en'));
  final empty = words.noMessagesYet;
  late _Connection connection;
  late ValueNotifier<bool> shown;

  /// Every word the note can say, as the screen shows it now.
  List<String> said(WidgetTester tester) => [
    for (final word in [
      empty,
      words.chatLoading,
      words.chatLoadingLong,
      words.chatLoadOffline,
    ])
      if (find.text(word).evaluate().isNotEmpty) word,
  ];

  Future<(_Encryption, MessagingProvider)> openChat(
    WidgetTester tester, {
    bool ready = false,
  }) async {
    connection = _Connection();
    shown = ValueNotifier(true);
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
    final encryption = _Encryption()..ready = ready;
    final messaging = MessagingProvider()
      ..setIncomingMessageSoundEnabledForTest(false)
      ..setConversationsProvider(conversations)
      ..setEncryptionProvider(encryption)
      ..setCurrentUserId(1)
      ..setToken('tok')
      ..setEmitCallback((event, data) {})
      ..onConnect(false)
      ..setActiveConversationIdForTest(10);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<ConversationsProvider>.value(
            value: conversations,
          ),
          ChangeNotifierProvider<MessagingProvider>.value(value: messaging),
          ChangeNotifierProvider<EncryptionProvider>.value(value: encryption),
          ChangeNotifierProvider<ConnectionProvider>.value(value: connection),
          ChangeNotifierProvider(
            create: (_) =>
                AuthProvider()..setAccessTokenForTest(_currentUserJwt),
          ),
          ChangeNotifierProvider(create: (_) => FriendsProvider()),
          ChangeNotifierProvider(
            create: (_) => SettingsProvider(initialThemePreference: 'dark'),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          theme: RpgTheme.themeDataDarkGray,
          home: ValueListenableBuilder(
            valueListenable: shown,
            builder: (_, open, _) => open
                ? const ChatDetailScreen(conversationId: 10)
                : const SizedBox(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    return (encryption, messaging);
  }

  testWidgets('a chat whose kept messages were not read yet does not say that '
      'it has none: nothing first, then that it loads, then that it takes '
      'long', (tester) async {
    await openChat(tester);
    expect(said(tester), isEmpty);

    await tester.pump(const Duration(milliseconds: 900));
    expect(said(tester), isEmpty);
    await tester.pump(const Duration(milliseconds: 200));
    expect(said(tester), [words.chatLoading]);
    await tester.pump(const Duration(seconds: 21));
    expect(said(tester), [words.chatLoadingLong]);
  });

  testWidgets('without a connection it says so, and that it loads when the '
      'line is back', (tester) async {
    await openChat(tester);

    connection.line(lost: true);
    await tester.pump();
    expect(said(tester), isEmpty);
    await tester.pump(const Duration(milliseconds: 1100));
    expect(said(tester), [words.chatLoadOffline]);

    connection.line(lost: false);
    await tester.pump();
    expect(said(tester), [words.chatLoading]);
  });

  testWidgets('a chat found empty is not called empty when it is opened again, '
      'from the first frame until its messages were read once more', (
    tester,
  ) async {
    final (encryption, _) = await openChat(tester, ready: true);
    expect(said(tester), [empty]);
    shown.value = false;
    await tester.pump();
    await tester.pump();
    final hold = encryption.hold = Completer<void>();

    shown.value = true;
    for (var frame = 0; frame < 4; frame++) {
      await tester.pump();
      expect(said(tester), isEmpty, reason: 'frame $frame');
    }
    hold.complete();
    await tester.pump();
    await tester.pump();
    expect(said(tester), [empty]);
  });

  testWidgets('a slow read once the encryption is ready is no matter of the '
      'connection: it loads', (tester) async {
    final (encryption, messaging) = await openChat(tester);
    final hold = encryption.hold = Completer<void>();
    encryption.start();
    final read = messaging.rereadOpenChat();
    connection.line(lost: true);

    await tester.pump(const Duration(milliseconds: 1100));
    expect(said(tester), [words.chatLoading]);
    hold.complete();
    await read;
    await tester.pump();
    expect(said(tester), [empty]);
  });

  testWidgets('a chat that keeps none, opened on a normal line, says only '
      'that, without a connection too', (tester) async {
    await openChat(tester, ready: true);
    expect(said(tester), [empty]);

    connection.line(lost: true);
    await tester.pump(const Duration(seconds: 1));
    expect(said(tester), [empty]);
  });

  testWidgets('a chat that keeps none says so once they were read', (
    tester,
  ) async {
    final (encryption, messaging) = await openChat(tester);

    encryption.start();
    await messaging.rereadOpenChat();
    await tester.pump();

    expect(find.text(empty), findsOneWidget);
  });
}

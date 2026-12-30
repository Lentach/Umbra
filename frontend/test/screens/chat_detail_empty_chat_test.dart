// What a chat with no row on the screen says (#456). "No messages yet" is a
// statement about what this device keeps, so it may stand there only once the
// kept messages were read. They are read when the encryption has started, which
// waits for the server: without a line, for as long as there is none. A chat
// that shows a part of them says so under them.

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
import 'package:fireplace/services/messaging/signal_port.dart';
import 'package:fireplace/services/plaintext_record_codec.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/chat_seed.dart';

const _currentUserJwt =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOjEsInVzZXJuYW1lIjoiYWxpY2UiLCJ0YWciOiIwMDAxIiwiZXhwIjo5OTk5OTk5OTl9.abc';

/// The encryption layer as a chat meets it: not started, then started with
/// what is [kept] for chat 10.
class _Encryption extends EncryptionProvider {
  bool ready = false;

  /// While set, a read of the kept messages waits for it.
  Completer<void>? hold;

  Map<int, Map<String, dynamic>> kept = {};

  @override
  bool get isE2EReady => ready;

  @override
  Future<Map<int, Map<String, dynamic>>> localMessageRecords(
    int conversationId,
  ) async {
    await hold?.future;
    return {...kept};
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
      words.chatTimersWaitOffline,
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

  Map<String, dynamic> keptOf(
    String words, {
    int? timer,
    int from = 2,
    int minutesAgo = 5,
    String? link,
  }) => {
    'content': words,
    'senderId': from,
    PlaintextRecordCodec.conversationIdKey: 10,
    PlaintextRecordCodec.createdAtKey: DateTime.now()
        .subtract(Duration(minutes: minutesAgo))
        .millisecondsSinceEpoch,
    PlaintextRecordCodec.disappearAfterKey: ?timer,
    PlaintextRecordCodec.wireIdKey: 'wire of $words',
    PlaintextRecordCodec.wireSenderKey: from,
    'linkPreviewUrl': ?link,
    'linkPreviewTitle': ?link,
  };
  Finder row(String words) => find.textContaining(words, findRichText: true);

  testWidgets('messages with a timer wait without a connection: the chat shows '
      'the others and says so under them, until all are there', (tester) async {
    final (encryption, messaging) = await openChat(tester);
    encryption.kept = {
      kFirstLocalMessageId: keptOf('stays'),
      kFirstLocalMessageId + 1: keptOf('fleeting', timer: 3600),
    };
    connection.line(lost: true);
    messaging.recordsEarly(EarlyRecords.open);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1100));
    expect(row('stays'), findsOneWidget);
    expect(row('fleeting'), findsNothing);
    expect(said(tester), [words.chatTimersWaitOffline]);
    expect(
      tester.getTopLeft(find.text(words.chatTimersWaitOffline)).dy,
      greaterThan(tester.getBottomLeft(row('stays')).dy),
    );

    encryption.start();
    await messaging.rereadOpenChat();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(row('stays'), findsOneWidget);
    expect(row('fleeting'), findsOneWidget);
    expect(said(tester), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a chat that has only such ones says the same in their place', (
    tester,
  ) async {
    final (encryption, messaging) = await openChat(tester);
    encryption.kept = {
      kFirstLocalMessageId: keptOf('fleeting', timer: 3600),
    };
    connection.line(lost: true);
    messaging.recordsEarly(EarlyRecords.open);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1100));
    expect(row('fleeting'), findsNothing);
    expect(said(tester), [words.chatTimersWaitOffline]);
  });

  testWidgets('the line that says so takes no room before it says anything: '
      'an ordinary start does not move the chat', (tester) async {
    final last = <double>[];
    for (final waiting in [false, true]) {
      final (encryption, messaging) = await openChat(tester);
      encryption.kept = {
        for (var n = 0; n < 40; n++)
          kFirstLocalMessageId + n: keptOf('row $n.', minutesAgo: 90 - n),
        if (waiting)
          kFirstLocalMessageId + 40: keptOf('fleeting', timer: 3600),
      };
      messaging.recordsEarly(EarlyRecords.open);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(messaging.timersWaitIn(10), waiting);
      expect(said(tester), isEmpty);
      last.add(tester.getBottomLeft(row('row 39.')).dy);
      await tester.pumpWidget(const SizedBox());
    }
    expect(last.last, last.first);
  });

  for (final (what, link) in [
    ('', null),
    (', with a link that shows a card', 'https://example.org/'),
  ]) {
    testWidgets('whoever reads further up stays there when they join, and none '
        'of them counts as new$what', (tester) async {
      final (encryption, messaging) = await openChat(tester);
      encryption.kept = {
        for (var n = 0; n < 40; n++)
          kFirstLocalMessageId + n: keptOf('row $n.', minutesAgo: 90 - n),
        kFirstLocalMessageId + 40: keptOf(
          'theirs fleeting',
          timer: 7200,
          minutesAgo: 10,
          link: link,
        ),
        kFirstLocalMessageId + 41: keptOf(
          'mine fleeting',
          timer: 7200,
          from: 1,
          minutesAgo: 9,
        ),
      };
      messaging.recordsEarly(EarlyRecords.open);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.drag(row('row 38.'), const Offset(0, 900));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final list = tester
          .widget<ListView>(
            find.byWidgetPredicate((w) => w is ListView && w.reverse),
          )
          .controller!;
      final before = list.offset;
      expect(before, greaterThan(400));

      encryption.start();
      await messaging.rereadOpenChat();
      for (var frame = 0; frame < 8; frame++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(messaging.messages, hasLength(42));
      expect(list.offset, before);
      expect(find.text('1'), findsNothing);
      expect(find.text('2'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  }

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

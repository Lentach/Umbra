import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/auth_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/providers/settings_provider.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/widgets/message/chat_message_bubble.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

/// #479, point 4: a short text of an own message that did not go out stood
/// further right than in every other bubble, pushed there by the wider line
/// below it.
void main() {
  Future<void> pump(
    WidgetTester tester,
    MessageDeliveryStatus status, {
    bool waiting = false,
    String content = 'Hey',
    ReplyToPreview? replyTo,
  }) async {
    final message = MessageModel(
      id: -1,
      content: content,
      senderId: 1,
      senderUsername: '',
      conversationId: 10,
      deliveryStatus: status,
      waitingToSend: waiting,
      createdAt: DateTime(2026, 1, 1, 14, 30),
      tempId: 't1',
      replyTo: replyTo,
    );
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>(create: (_) => AuthProvider()),
          ChangeNotifierProvider<MessagingProvider>(
            create: (_) => MessagingProvider(),
          ),
          ChangeNotifierProvider<SettingsProvider>(
            create: (_) => SettingsProvider(),
          ),
          ChangeNotifierProvider<EncryptionProvider>(
            create: (_) => EncryptionProvider(),
          ),
        ],
        child: MaterialApp(
          theme: RpgTheme.themeDataLight,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: SizedBox(
              width: 360,
              child: ChatMessageBubble(message: message, isMine: true),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Finder word() => find.textContaining('Hey', findRichText: true).first;

  Rect bubble(WidgetTester tester) => tester.getRect(
    find
        .ancestor(
          of: word(),
          matching: find.byWidgetPredicate(
            (w) => w is Container && w.decoration is BoxDecoration,
          ),
        )
        .first,
  );

  /// How far the word stands from the left edge of its bubble.
  double gap(WidgetTester tester) =>
      tester.getRect(word()).left - bubble(tester).left;

  for (final (name, quote) in [
    ('a short text', null),
    (
      'a short answer under its quote',
      const ReplyToPreview(
        id: 5,
        content: 'Are you coming?',
        senderUsername: 'bob',
        messageType: MessageType.text,
      ),
    ),
  ]) {
    testWidgets('$name stands at the same place, sent or not', (tester) async {
      Future<double> at(MessageDeliveryStatus s, {bool waiting = false}) async {
        await pump(tester, s, waiting: waiting, replyTo: quote);
        return gap(tester);
      }

      final sent = await at(MessageDeliveryStatus.sent);
      final red = await at(MessageDeliveryStatus.failed);
      final waits = await at(MessageDeliveryStatus.failed, waiting: true);
      expect((red, waits), (sent, sent));
    });
  }

  testWidgets('a short text that did not go out has a small bubble', (
    tester,
  ) async {
    await pump(tester, MessageDeliveryStatus.failed);
    final short = bubble(tester).width;
    await pump(
      tester,
      MessageDeliveryStatus.failed,
      content: 'Hey ' * 30,
    );
    expect(short, lessThan(bubble(tester).width - 40));
  });

  testWidgets('"Retry" ends at the right, close under the words', (
    tester,
  ) async {
    await pump(tester, MessageDeliveryStatus.failed, content: 'word ' * 30);
    final words = tester.getRect(
      find.textContaining('word', findRichText: true).first,
    );
    final button = tester.getRect(find.byType(TextButton));
    expect(button.right, moreOrLessEquals(words.right, epsilon: 60));
    expect(button.left, greaterThan(words.center.dx));
    expect(button.top - words.bottom, lessThan(8));
    expect(button.height, 36);
  });

  testWidgets('an emote keeps its place at the right edge', (tester) async {
    Future<double> right(
      MessageDeliveryStatus status, {
      bool waiting = false,
    }) async {
      await pump(tester, status, content: '🔥', waiting: waiting);
      return tester
          .getRect(find.textContaining('🔥', findRichText: true).first)
          .right;
    }

    final sent = await right(MessageDeliveryStatus.sent);
    expect(await right(MessageDeliveryStatus.failed), sent);
    expect(await right(MessageDeliveryStatus.failed, waiting: true), sent);
  });
}

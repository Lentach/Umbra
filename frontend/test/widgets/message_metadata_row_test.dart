import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/providers/settings_provider.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/widgets/hearth_fade_hex.dart';
import 'package:fireplace/widgets/message/message_metadata_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import '../support/l10n.dart';

MessageModel _message({
  int? disappearAfterSeconds,
  DateTime? expiresAt,
  DateTime? createdAt,
}) {
  return MessageModel(
    id: 1,
    content: 'hi',
    senderId: 2,
    senderUsername: 'alice',
    conversationId: 1,
    createdAt: createdAt ?? DateTime.now().subtract(const Duration(minutes: 1)),
    disappearAfterSeconds: disappearAfterSeconds,
    expiresAt: expiresAt,
  );
}

void main() {
  group('MessageMetadataRow ephemeral hex', () {
    testWidgets('pre-read shows pre-read hex without countdown', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: RpgTheme.themeDataLight,
          home: Scaffold(
            body: MultiProvider(
              providers: [
                ChangeNotifierProvider(create: (_) => MessagingProvider()),
                ChangeNotifierProvider(create: (_) => SettingsProvider()),
              ],
              child: MessageMetadataRow(
                message: _message(disappearAfterSeconds: 3600),
                isMine: false,
                timeColor: Colors.grey,
              ),
            ),
          ),
        ),
      );

      expect(find.byType(HearthFadeHexIndicator), findsOneWidget);
      expect(find.textContaining('h'), findsNothing);
    });

    testWidgets('post-read shows hex and countdown', (tester) async {
      final expiresAt = DateTime.now().add(const Duration(hours: 3, minutes: 5));
      await tester.pumpWidget(
        MaterialApp(
          theme: RpgTheme.themeDataLight,
          home: Scaffold(
            body: MultiProvider(
              providers: [
                ChangeNotifierProvider(create: (_) => MessagingProvider()),
                ChangeNotifierProvider(create: (_) => SettingsProvider()),
              ],
              child: MessageMetadataRow(
                message: _message(
                  disappearAfterSeconds: 7200,
                  expiresAt: expiresAt,
                ),
                isMine: true,
                timeColor: Colors.white,
              ),
            ),
          ),
        ),
      );

      expect(find.byType(HearthFadeHexIndicator), findsOneWidget);
      expect(find.text('3h'), findsOneWidget);
    });

    testWidgets('never-read past retention hides ephemeral indicator',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: RpgTheme.themeDataLight,
          home: Scaffold(
            body: MultiProvider(
              providers: [
                ChangeNotifierProvider(create: (_) => MessagingProvider()),
                ChangeNotifierProvider(create: (_) => SettingsProvider()),
              ],
              child: MessageMetadataRow(
                message: _message(
                  disappearAfterSeconds: 3600,
                  createdAt: DateTime.now().subtract(
                    const Duration(seconds: 86401),
                  ),
                ),
                isMine: false,
                timeColor: Colors.grey,
              ),
            ),
          ),
        ),
      );

      expect(find.byType(HearthFadeHexIndicator), findsNothing);
    });

    testWidgets('plain message hides ephemeral indicator', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: RpgTheme.themeDataLight,
          home: Scaffold(
            body: MultiProvider(
              providers: [
                ChangeNotifierProvider(create: (_) => MessagingProvider()),
                ChangeNotifierProvider(create: (_) => SettingsProvider()),
              ],
              child: MessageMetadataRow(
                message: _message(),
                isMine: false,
                timeColor: Colors.grey,
              ),
            ),
          ),
        ),
      );

      expect(find.byType(HearthFadeHexIndicator), findsNothing);
    });
  });

  group('MessageMetadataRow countdown ticker subscription', () {
    Widget host(MessageModel message) => MaterialApp(
      theme: RpgTheme.themeDataLight,
      home: Scaffold(
        body: MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => MessagingProvider()),
            ChangeNotifierProvider(create: (_) => SettingsProvider()),
          ],
          child: MessageMetadataRow(
            message: message,
            isMine: false,
            timeColor: Colors.grey,
          ),
        ),
      ),
    );

    testWidgets('a non-ephemeral row never subscribes to the 1 Hz tick', (
      tester,
    ) async {
      await tester.pumpWidget(host(_message()));

      // countdownTickNotifier ticks once per second unconditionally, so a
      // subscription here rebuilds every visible bubble's metadata forever.
      expect(find.byType(ValueListenableBuilder<int>), findsNothing);
    });

    testWidgets('an ephemeral row still subscribes', (tester) async {
      await tester.pumpWidget(
        host(
          _message(
            disappearAfterSeconds: 3600,
            expiresAt: DateTime.now().add(const Duration(minutes: 30)),
          ),
        ),
      );

      expect(find.byType(ValueListenableBuilder<int>), findsOneWidget);
      expect(find.byType(HearthFadeHexIndicator), findsOneWidget);
    });
  });

  group('MessageMetadataRow edited label', () {
    MessageModel editedMsg({DateTime? editedAt}) => MessageModel(
          id: 1,
          content: 'hi',
          senderId: 1,
          senderUsername: 'me',
          conversationId: 1,
          createdAt: DateTime.now().subtract(const Duration(minutes: 1)),
          deliveryStatus: MessageDeliveryStatus.sent,
          editedAt: editedAt,
        );

    Future<void> pumpEdited(WidgetTester tester, MessageModel message) {
      return tester.pumpWidget(
        MaterialApp(
          theme: RpgTheme.themeDataLight,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: Scaffold(
            body: MultiProvider(
              providers: [
                ChangeNotifierProvider(create: (_) => MessagingProvider()),
                ChangeNotifierProvider(create: (_) => SettingsProvider()),
              ],
              child: MessageMetadataRow(
                message: message,
                isMine: true,
                timeColor: Colors.grey,
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('shows "edited" when editedAt is set', (tester) async {
      await pumpEdited(tester, editedMsg(editedAt: DateTime.now()));
      await tester.pump();
      expect(find.text(l10n.messageEditedLabel), findsOneWidget);
    });

    testWidgets('hides "edited" when editedAt is null', (tester) async {
      await pumpEdited(tester, editedMsg());
      await tester.pump();
      expect(find.text(l10n.messageEditedLabel), findsNothing);
    });
  });

  group('MessageMetadataRow delivery ticks (honest ticks)', () {
    MessageModel own(MessageDeliveryStatus status) => MessageModel(
      id: 1,
      content: 'hi',
      senderId: 1,
      senderUsername: '',
      conversationId: 1,
      createdAt: DateTime.now().subtract(const Duration(minutes: 1)),
      deliveryStatus: status,
    );

    Future<void> pumpRow(
      WidgetTester tester,
      MessageDeliveryStatus status, {
      required bool onChatSurface,
    }) => tester.pumpWidget(
      MaterialApp(
        theme: RpgTheme.themeDataLight,
        home: Scaffold(
          body: MultiProvider(
            providers: [
              ChangeNotifierProvider(create: (_) => MessagingProvider()),
              ChangeNotifierProvider(create: (_) => SettingsProvider()),
            ],
            child: MessageMetadataRow(
              message: own(status),
              isMine: true,
              timeColor: Colors.grey,
              onChatSurface: onChatSurface,
            ),
          ),
        ),
      ),
    );

    for (final onChatSurface in [false, true]) {
      testWidgets(
        'sent is one tick, delivered two ticks in the same colour, read two '
        'ticks in another (onChatSurface: $onChatSurface)',
        (tester) async {
          await pumpRow(tester, MessageDeliveryStatus.sent,
              onChatSurface: onChatSurface);
          expect(find.byIcon(Icons.check), findsOneWidget);
          expect(find.byIcon(Icons.done_all), findsNothing);
          final sentColor = tester.widget<Icon>(find.byIcon(Icons.check)).color;

          await pumpRow(tester, MessageDeliveryStatus.delivered,
              onChatSurface: onChatSurface);
          expect(find.byIcon(Icons.check), findsNothing);
          expect(find.byIcon(Icons.done_all), findsOneWidget);
          final deliveredColor =
              tester.widget<Icon>(find.byIcon(Icons.done_all)).color;
          expect(deliveredColor, sentColor);

          await pumpRow(tester, MessageDeliveryStatus.read,
              onChatSurface: onChatSurface);
          expect(find.byIcon(Icons.done_all), findsOneWidget);
          expect(
            tester.widget<Icon>(find.byIcon(Icons.done_all)).color,
            isNot(deliveredColor),
          );
        },
      );
    }

    testWidgets('sending and failed keep their own look', (
      tester,
    ) async {
      await pumpRow(tester, MessageDeliveryStatus.sending, onChatSurface: false);
      expect(find.byIcon(Icons.access_time), findsOneWidget);
      await pumpRow(tester, MessageDeliveryStatus.failed, onChatSurface: false);
      expect(find.byIcon(Icons.error), findsOneWidget);
    });
  });
}

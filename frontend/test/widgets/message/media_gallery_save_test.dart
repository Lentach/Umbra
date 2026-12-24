import 'dart:convert';

import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/widgets/message/media_gallery.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import '../../support/l10n.dart';

/// "Save image" in the fullscreen viewer. An iPhone asks in its share sheet
/// where the picture goes, and the person can close that without saving.
void main() {
  const shareChannel = MethodChannel('dev.fluttercommunity.plus/share');
  final png = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGA'
    'WjR9awAAAABJRU5ErkJggg==',
  );
  final photo = MessageModel(
    id: 1,
    content: '',
    senderId: 2,
    senderUsername: 'bob',
    conversationId: 1,
    createdAt: DateTime(2026, 12, 23),
    messageType: MessageType.image,
    mediaUrl: 'https://media.test/photo.png',
  );

  // Mutation: say "saved" without looking at the answer.
  for (final (answer, said) in [
    ('com.apple.UIKit.activity.SaveToCameraRoll', true),
    ('', false),
  ]) {
    testWidgets('iPhone: "saved" is said = $said for a share sheet answered '
        'with "$answer"', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      final messenger = tester.binding.defaultBinaryMessenger;
      String? offered;
      messenger.setMockMethodCallHandler(shareChannel, (call) async {
        final paths = (call.arguments as Map)['paths'] as List;
        offered = (paths.single as String).split('/').last;
        return answer;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(shareChannel, null));

      await tester.pumpWidget(
        ChangeNotifierProvider(
          create: (_) => MessagingProvider(),
          child: MaterialApp(
            theme: RpgTheme.themeDataLight,
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () =>
                      showMediaGallery(context, message: photo, bytes: png),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip(l10n.saveImage));
      // Real file IO: each hop resumes in the fake-async zone on a pump.
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 30)),
        );
        await tester.pump();
      }
      debugDefaultTargetPlatformOverride = null;

      expect(offered, endsWith('.png'));
      expect(
        find.text(l10n.imageSaved),
        said ? findsOneWidget : findsNothing,
      );
      expect(find.text(l10n.imageSaveFailed), findsNothing);
      await tester.pump(const Duration(seconds: 10));
    });
  }
}

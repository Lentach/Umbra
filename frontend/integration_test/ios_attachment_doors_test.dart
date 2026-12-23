import 'dart:io';

import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/conversation_model.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/widgets/chat_action_tiles.dart';
import 'package:fireplace/widgets/input/composer_keyboard_signals.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:provider/provider.dart';

/// The paperclip on a running iPhone: its Gallery door opens the system's
/// photo picker. A file of its own, because nobody is there to close it.
/// Which picker each door asks for: `test/widgets/chat_action_tiles_iphone_doors_test.dart`.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // So that the whole folder can still be run on an Android phone.
  if (!Platform.isIOS) {
    test('only on an iPhone', () {}, skip: true);
    return;
  }

  testWidgets('the gallery door opens a picker that stays open', (
    tester,
  ) async {
    final chats = ConversationsProvider()
      ..setCurrentUserId(1)
      ..debugSeed([
        ConversationModel.fromJson(const {
          'id': 42,
          'userOne': {'id': 1, 'username': 'alice', 'tag': '0001'},
          'userTwo': {'id': 2, 'username': 'bob', 'tag': '0002'},
          'createdAt': '2026-12-23T00:00:00.000Z',
        }),
      ])
      ..setActiveConversation(42);
    addTearDown(chats.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: chats),
          ChangeNotifierProvider(create: (_) => MessagingProvider()),
        ],
        child: MaterialApp(
          theme: RpgTheme.themeDataLight,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const Scaffold(body: ChatActionTiles(conversationId: 42)),
        ),
      ),
    );
    // The sheet's rows lie on glass; a debug build remarks that their ink may
    // not show. On every platform, and not what is tested here.
    final report = FlutterError.onError!;
    FlutterError.onError = (details) {
      if ('$details'.contains('ink splashes may be invisible')) return;
      report(details);
    };

    await tester.tap(find.byIcon(Icons.attach_file));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('attachment-door-gallery')));
    await tester.pumpAndSettle();
    FlutterError.onError = report;
    await Future<void>.delayed(const Duration(seconds: 5));

    // Over as soon as the picker closes, or if it could not open.
    expect(composerNativePickerActive.value, isTrue);
  });
}

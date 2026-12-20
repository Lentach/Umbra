// Web emoji font, AuthGate wiring: until the bundled emoji font is registered
// the signed-in app is not even built offstage — text an offstage MainShell
// lays out would send the web engine to Google for Noto Color Emoji
// (`EmojiFont`). The app appears the moment the font is in.
//
// Mutation: drop `auth.isLoggedIn && !_emojiFontReady.value` from the boot
// screen condition in `AuthGate`.

import 'dart:async';

import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/main.dart';
import 'package:fireplace/models/user_model.dart';
import 'package:fireplace/providers/auth_provider.dart';
import 'package:fireplace/providers/connection_provider.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/providers/friends_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/providers/passcode_provider.dart';
import 'package:fireplace/providers/settings_provider.dart';
import 'package:fireplace/screens/main_shell.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/widgets/boot_honeycomb.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/passcode_fakes.dart';

class _StubAuth extends AuthProvider {
  @override
  bool get isLoggedIn => true;

  @override
  bool get isRestoringSession => false;

  @override
  UserModel? get currentUser => UserModel(id: 7, username: 'qa', tag: '0001');

  @override
  Future<void> ensureSessionReady() => Completer<void>().future;
}

Future<void> _pumpFrames(WidgetTester tester, [int frames = 12]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  setUp(() {
    // Holds an identity record, so the shell WOULD show once the font is in:
    // the assertions below are the font gate and nothing else.
    FlutterSecureStorage.setMockInitialValues({
      'e2e_7_identity_record_v1': '{}',
    });
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('the signed-in app is not built until the emoji font is in', (
    tester,
  ) async {
    final auth = _StubAuth();
    final encryption = EncryptionProvider();
    final fontReady = ValueNotifier<bool>(false);
    addTearDown(auth.dispose);
    addTearDown(encryption.dispose);
    addTearDown(fontReady.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>.value(value: auth),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
          ChangeNotifierProvider<EncryptionProvider>.value(value: encryption),
          ChangeNotifierProvider(create: (_) => FriendsProvider()),
          ChangeNotifierProvider(create: (_) => ConversationsProvider()),
          ChangeNotifierProvider(create: (_) => MessagingProvider()),
          ChangeNotifierProvider(create: (_) => ConnectionProvider()),
          ChangeNotifierProvider<PasscodeProvider>(
            create: (_) => PasscodeProvider(
              store: MemoryPasscodeStore(),
              kdf: FakePasscodeKdf(),
            ),
          ),
        ],
        child: MaterialApp(
          theme: RpgTheme.themeDataLight,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: AuthGate(emojiFontReady: fontReady),
        ),
      ),
    );
    await _pumpFrames(tester);

    expect(
      find.byType(MainShell, skipOffstage: false),
      findsNothing,
      reason: 'not even offstage: offstage text still shapes',
    );
    expect(find.byType(BootHoneycomb), findsOneWidget);

    fontReady.value = true;
    await _pumpFrames(tester);

    expect(find.byType(MainShell), findsOneWidget);
  });
}

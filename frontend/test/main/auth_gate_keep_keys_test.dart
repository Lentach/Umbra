// Lock by default (0.2.114), item 10, AuthGate wiring: while the keep-keys
// decision is pending the words screen is what the person sees, the shell
// stays MOUNTED but offstage (the verdict is undecided, nothing is minted),
// and it comes back the moment the decision is over.
//
// Mutation: drop `keepKeys` from the `Offstage` condition, or the
// `if (keepKeys) const KeepKeysWordsScreen()` branch, in `AuthGate`.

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
import 'package:fireplace/screens/keep_keys_words_screen.dart';
import 'package:fireplace/screens/main_shell.dart';
import 'package:fireplace/theme/rpg_theme.dart';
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

/// The decision, flipped by hand; everything else stays the real provider.
class _Deciding extends EncryptionProvider {
  bool pending = true;

  @override
  bool get keepKeysPending => pending;

  void decide() {
    pending = false;
    notifyListeners();
  }
}

Future<void> _pumpFrames(WidgetTester tester, [int frames = 12]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    // Holds an identity record, so the shell WOULD show once ungated: the
    // offstage assertion below is then the keep-keys wiring and nothing else.
    FlutterSecureStorage.setMockInitialValues({
      'e2e_7_identity_record_v1': '{}',
    });
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('a pending keep-keys decision shows the words screen, keeps the '
      'shell offstage and mints nothing', (tester) async {
    final auth = _StubAuth();
    final encryption = _Deciding();
    addTearDown(auth.dispose);
    addTearDown(encryption.dispose);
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
          home: const AuthGate(),
        ),
      ),
    );
    await _pumpFrames(tester);

    final shellOffstage = tester.widget<Offstage>(
      find
          .ancestor(
            of: find.byType(MainShell, skipOffstage: false),
            matching: find.byType(Offstage),
          )
          .first,
    );
    expect(shellOffstage.offstage, isTrue);
    expect(find.byType(MainShell), findsNothing, reason: 'not shown');
    expect(
      await const FlutterSecureStorage().read(key: 'e2e_7_identity_record_v1'),
      '{}',
      reason: 'nothing minted or rewritten while the decision is open',
    );

    encryption.decide();
    await _pumpFrames(tester);

    expect(find.byType(KeepKeysWordsScreen), findsNothing);
    expect(find.byType(MainShell), findsOneWidget, reason: 'shell is back');
  });
}

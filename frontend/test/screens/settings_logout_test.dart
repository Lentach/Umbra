import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/user_model.dart';
import 'package:fireplace/providers/auth_provider.dart';
import 'package:fireplace/providers/connection_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/providers/passcode_provider.dart';
import 'package:fireplace/providers/settings_provider.dart';
import 'package:fireplace/screens/settings_screen.dart';
import 'package:fireplace/services/e2e_lock_revoker.dart';
import 'package:fireplace/services/local_data_eraser.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/l10n.dart';
import '../support/passcode_fakes.dart';

/// Web logout (metadata audit 2026-12-14, g1): the browser's data goes only
/// when the person ticks the box; the default keeps it. Native has no prompt.
class _Auth extends AuthProvider {
  int logouts = 0;

  /// What the eraser had done when the session ended: nothing yet
  /// (`eraseThisDevice`).
  int erasesAtLogout = -1;
  FakeLocalDataEraser? eraser;

  @override
  UserModel? get currentUser => UserModel(id: 7, username: 'Marta', tag: '0007');

  @override
  Future<bool> logout() async {
    logouts++;
    erasesAtLogout = eraser?.calls ?? -1;
    return true;
  }
}

void main() {
  late _Auth auth;
  late FakeLocalDataEraser eraser;

  /// What the eraser had done when the stores forgot their keys.
  int? erasesAtForget;

  setUp(() {
    erasesAtForget = null;
    SharedPreferences.setMockInitialValues({});
    auth = _Auth();
    eraser = FakeLocalDataEraser();
    auth.eraser = eraser;
  });

  Future<void> pump(WidgetTester tester, {required bool web}) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>.value(value: auth),
          ChangeNotifierProvider(create: (_) => ConnectionProvider()),
          ChangeNotifierProvider(create: (_) => EncryptionProvider()),
          ChangeNotifierProvider(create: (_) => SettingsProvider()),
          ChangeNotifierProvider(
            create: (_) => PasscodeProvider(
              store: MemoryPasscodeStore(),
              kdf: FakePasscodeKdf(),
              revoker: E2eLockRevoker()
                ..onRevoke = () async {
                  erasesAtForget ??= eraser.calls;
                },
            ),
          ),
        ],
        child: MaterialApp(
          theme: RpgTheme.themeDataLight,
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SettingsScreen(offerBrowserErase: web, eraser: eraser),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tapLogoutRow(WidgetTester tester) async {
    final row = find.text(l10n.logout);
    await tester.scrollUntilVisible(row, 200);
    await tester.tap(row);
    await tester.pumpAndSettle();
  }

  testWidgets('web default keeps the browser data and logs out', (
    tester,
  ) async {
    await pump(tester, web: true);
    await tapLogoutRow(tester);

    await tester.tap(find.byKey(const Key('logout-confirm')));
    await tester.pumpAndSettle();

    expect(auth.logouts, 1);
    expect(eraser.calls, 0);
  });

  testWidgets('web with the box ticked logs out, then erases', (
    tester,
  ) async {
    await pump(tester, web: true);
    await tapLogoutRow(tester);

    await tester.tap(find.byKey(const Key('logout-erase-browser-data')));
    await tester.pumpAndSettle();
    expect(find.text(l10n.logoutEraseAction), findsOneWidget);
    await tester.tap(find.byKey(const Key('logout-confirm')));
    await tester.pumpAndSettle();

    expect(eraser.calls, isPositive);
    expect(auth.logouts, 1);
    expect(auth.erasesAtLogout, 0, reason: 'the logout precedes the erase');
    expect(erasesAtForget, 0, reason: 'the stores forget their keys first');
  });

  testWidgets('web cancel does nothing', (tester) async {
    await pump(tester, web: true);
    await tapLogoutRow(tester);

    await tester.tap(find.byKey(const Key('logout-erase-browser-data')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.cancel));
    await tester.pumpAndSettle();

    expect(auth.logouts, 0);
    expect(eraser.calls, 0);
  });

  testWidgets('a partial erase still logs out and says so', (tester) async {
    eraser.failed = [LocalDataEraseArm.originStorage];
    await pump(tester, web: true);
    await tapLogoutRow(tester);

    await tester.tap(find.byKey(const Key('logout-erase-browser-data')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('logout-confirm')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(auth.logouts, 1);
    expect(auth.statusMessage, l10n.logoutErasePartial);
    expect(auth.isError, isTrue);
  });

  testWidgets('native logs out at once with no prompt and no erase', (
    tester,
  ) async {
    await pump(tester, web: false);
    await tapLogoutRow(tester);

    expect(find.byKey(const Key('logout-confirm')), findsNothing);
    expect(auth.logouts, 1);
    expect(eraser.calls, 0);
  });
}

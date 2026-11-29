import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/user_model.dart';
import 'package:fireplace/providers/auth_provider.dart';
import 'package:fireplace/providers/connection_provider.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/providers/friends_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/providers/passcode_provider.dart';
import 'package:fireplace/providers/settings_provider.dart';
import 'package:fireplace/screens/conversations_screen.dart';
import 'package:fireplace/screens/recovery_key_screen.dart';
import 'package:fireplace/screens/secure_account_screen.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/utils/account_lock_arming.dart';
import 'package:fireplace/utils/web_display_mode.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/l10n.dart' as support;
import '../support/passcode_fakes.dart';

/// Lock by default (0.2.114), item 5 on the chat list: the "Zabezpiecz konto"
/// screen opens once per launch for an existing, not-locked account on a lock
/// platform, after E2E is ready and the server said `linkingEnabled == false`
/// and this install's own identity is the published one. "Później" leaves the
/// reminder line, which leads to the same screen.
class _FakeAuthProvider extends AuthProvider {
  _FakeAuthProvider({this.fresh = false});

  final bool fresh;

  @override
  UserModel? get currentUser =>
      UserModel(id: 9, username: 'Marta', tag: '0009');

  @override
  String? get token => 'test-token';

  @override
  Future<void> ensureSessionReady() async {}

  @override
  bool consumeFreshRegistration() => fresh;
}

class _FakeConnectionProvider extends ConnectionProvider {
  final List<String> emitted = [];

  @override
  Future<void> connect(
    int userId,
    String token,
    String baseUrl, {
    bool immediate = false,
  }) async {}

  @override
  void emit(String event, dynamic data) => emitted.add(event);
}

void main() {
  late EncryptionProvider encryption;
  late SettingsProvider settings;

  setUp(() {
    resetAccountLockLatch();
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() {
    debugInstalledDisplayModeOverride = null;
    resetAccountLockLatch();
  });

  Future<void> pump(
    WidgetTester tester, {
    bool fresh = false,
    bool e2eReady = true,
    Map<String, Object> prefs = const {},
  }) async {
    SharedPreferences.setMockInitialValues(prefs);
    final service = EncryptionService();
    await service.initialize(
      9,
      checkServerIdentity: () async =>
          const ServerIdentityGuard(exists: false),
    );
    encryption = EncryptionProvider(service: service);
    if (e2eReady) encryption.markE2EInitialized();
    settings = SettingsProvider(initialThemePreference: 'light');
    // The app reads the credential at start; until then the state is
    // `unknown` and nothing is decided over the chat list.
    final passcode = PasscodeProvider(
      store: MemoryPasscodeStore(),
      kdf: FakePasscodeKdf(),
    );
    await passcode.initialize();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>(
            create: (_) => _FakeAuthProvider(fresh: fresh),
          ),
          ChangeNotifierProvider<ConnectionProvider>.value(
            value: _FakeConnectionProvider(),
          ),
          ChangeNotifierProvider(create: (_) => FriendsProvider()),
          ChangeNotifierProvider(
            create: (_) => ConversationsProvider()..setCurrentUserId(9),
          ),
          ChangeNotifierProvider<SettingsProvider>.value(value: settings),
          ChangeNotifierProvider<EncryptionProvider>.value(value: encryption),
          ChangeNotifierProvider(create: (_) => MessagingProvider()),
          ChangeNotifierProvider<PasscodeProvider>.value(value: passcode),
        ],
        child: MaterialApp(
          theme: RpgTheme.themeDataLight,
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const MediaQuery(
            data: MediaQueryData(size: Size(400, 800), disableAnimations: true),
            child: ConversationsScreen(),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  /// An existing account that is not locked, whose own upload was acked.
  void existingAccount({bool locked = false, bool phrase = true}) {
    encryption
      ..onOwnKeyBundleStatus({
        'exists': true,
        'linkingEnabled': locked,
        'hasRecoveryPhrase': phrase,
        'hasIdentityBackup': phrase,
      })
      ..onKeyBundleUploaded(const {'success': true});
  }

  const nudge = Key('backup-nudge');

  testWidgets('an existing not-locked account is offered the screen once the '
      'server has said so', (tester) async {
    await pump(tester);
    expect(find.byType(SecureAccountScreen), findsNothing,
        reason: 'nothing is known yet');
    existingAccount();
    await tester.pumpAndSettle();

    expect(find.byType(SecureAccountScreen), findsOneWidget);
    expect(find.text(support.l10n.secureAccountBody), findsOneWidget);
  });

  testWidgets('once per launch: closing it without choosing does not bring it '
      'back by itself', (tester) async {
    await pump(tester);
    existingAccount();
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(find.byType(SecureAccountScreen), findsNothing);

    encryption.onOwnKeyBundleStatus(const {
      'exists': true,
      'linkingEnabled': false,
      'hasRecoveryPhrase': false,
    });
    await tester.pumpAndSettle();
    expect(find.byType(SecureAccountScreen), findsNothing);
    // The reminder line is the way back.
    expect(find.byKey(nudge), findsOneWidget);
  });

  testWidgets('"Później" postpones; the reminder line leads to the same '
      'screen', (tester) async {
    await pump(tester);
    existingAccount();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('secure-account-later')));
    await tester.pumpAndSettle();
    expect(find.byType(SecureAccountScreen), findsNothing);

    expect(find.byKey(nudge), findsOneWidget);
    expect(find.text(support.l10n.lockNudgeTitle), findsOneWidget);
    await tester.tap(find.byKey(nudge));
    await tester.pumpAndSettle();
    expect(find.byType(SecureAccountScreen), findsOneWidget);
  });

  testWidgets('postponed on an earlier launch: not opened by itself within '
      'the snooze, the line is still there', (tester) async {
    await pump(
      tester,
      prefs: {
        'lock_offer_postponed_at_9': DateTime.now()
            .subtract(const Duration(days: 1))
            .millisecondsSinceEpoch,
      },
    );
    existingAccount();
    await tester.pumpAndSettle();

    expect(find.byType(SecureAccountScreen), findsNothing);
    expect(find.byKey(nudge), findsOneWidget);
  });

  testWidgets('postponed long ago: offered again', (tester) async {
    await pump(
      tester,
      prefs: {
        'lock_offer_postponed_at_9': DateTime.now()
            .subtract(const Duration(days: 30))
            .millisecondsSinceEpoch,
      },
    );
    existingAccount();
    await tester.pumpAndSettle();

    expect(find.byType(SecureAccountScreen), findsOneWidget);
  });

  testWidgets('H4: a plain browser tab is never offered the lock',
      (tester) async {
    debugInstalledDisplayModeOverride = false;
    await pump(tester);
    existingAccount();
    await tester.pumpAndSettle();

    expect(find.byType(SecureAccountScreen), findsNothing);
    expect(find.text(support.l10n.lockNudgeTitle), findsNothing);
  });

  testWidgets('H2: an account that is already locked (a linked device lives '
      'there) is not offered it', (tester) async {
    await pump(tester);
    existingAccount(locked: true);
    await tester.pumpAndSettle();

    expect(find.byType(SecureAccountScreen), findsNothing);
    expect(find.byKey(nudge), findsNothing);
  });

  testWidgets('a device another login replaced is not offered it: its '
      'identity is no longer the published one', (tester) async {
    await pump(tester);
    existingAccount();
    encryption.onOwnIdentityReplaced(const {});
    await tester.pumpAndSettle();

    expect(find.byType(SecureAccountScreen), findsNothing);
    expect(find.byKey(nudge), findsNothing);
  });

  testWidgets('before the server has acked the own upload of this install '
      'nothing is offered', (tester) async {
    await pump(tester);
    encryption.onOwnKeyBundleStatus(const {
      'exists': true,
      'linkingEnabled': false,
      'hasRecoveryPhrase': true,
    });
    await tester.pumpAndSettle();

    expect(find.byType(SecureAccountScreen), findsNothing);
  });

  testWidgets('E2E not ready: nothing is offered', (tester) async {
    await pump(tester, e2eReady: false);
    existingAccount();
    await tester.pumpAndSettle();

    expect(find.byType(SecureAccountScreen), findsNothing);
  });

  testWidgets('the sign-up door goes first: a fresh account is not shown the '
      'existing-account screen', (tester) async {
    await pump(tester, fresh: true);
    encryption.onOwnKeyBundleStatus(const {
      'exists': true,
      'linkingEnabled': false,
      'hasRecoveryPhrase': false,
    });
    encryption.onKeyBundleUploaded(const {'success': true});
    await tester.pumpAndSettle();

    expect(find.byType(RecoveryKeyScreen), findsOneWidget);
    expect(find.byType(SecureAccountScreen), findsNothing);
  });

  testWidgets('the mandatory words screen opens only once E2E is ready',
      (tester) async {
    await pump(tester, fresh: true, e2eReady: false);
    encryption.onOwnKeyBundleStatus(const {
      'exists': true,
      'linkingEnabled': false,
      'hasRecoveryPhrase': false,
    });
    await tester.pumpAndSettle();
    expect(find.byType(RecoveryKeyScreen), findsNothing,
        reason: 'a screen whose generate button cannot work is a trap');

    // The real init notifies when it flips `isE2EReady`; the test helper does
    // not, so the first upload ack stands in for that notification.
    encryption
      ..markE2EInitialized()
      ..onKeyBundleUploaded(const {'success': true});
    await tester.pumpAndSettle();
    expect(find.byType(RecoveryKeyScreen), findsOneWidget);
  });
}

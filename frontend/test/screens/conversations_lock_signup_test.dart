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
import 'package:fireplace/services/device_link/dak_store.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/utils/web_display_mode.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/l10n.dart' as support;
import '../support/passcode_fakes.dart';

/// Lock by default (0.2.114), the registration door: on a lock platform the
/// words are NOT deferrable and the arming sequence runs; on a plain tab the
/// deferrable offer is unchanged and nothing is armed (H4); a linked device is
/// never offered the sequence (H2). The order of the sequence itself, the DAK
/// in the sealed copy and the retries are pinned in
/// `test/utils/account_lock_arming_test.dart`; the real seal needs the native
/// webcrypto library this PC lacks, so the words screen is not driven through
/// to a confirmed copy here.
class _FakeAuthProvider extends AuthProvider {
  @override
  UserModel? get currentUser =>
      UserModel(id: 9, username: 'Marta', tag: '0009');

  @override
  String? get token => 'test-token';

  @override
  Future<void> ensureSessionReady() async {}

  @override
  bool consumeFreshRegistration() => true;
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
  late _FakeConnectionProvider connection;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => debugInstalledDisplayModeOverride = null);

  Future<void> pump(WidgetTester tester) async {
    final service = EncryptionService();
    await service.initialize(
      9,
      checkServerIdentity: () async =>
          const ServerIdentityGuard(exists: false),
    );
    encryption = EncryptionProvider(service: service)..markE2EInitialized();
    connection = _FakeConnectionProvider();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>(
            create: (_) => _FakeAuthProvider(),
          ),
          ChangeNotifierProvider<ConnectionProvider>.value(value: connection),
          ChangeNotifierProvider(create: (_) => FriendsProvider()),
          ChangeNotifierProvider(
            create: (_) => ConversationsProvider()..setCurrentUserId(9),
          ),
          ChangeNotifierProvider(
            create: (_) => SettingsProvider(initialThemePreference: 'light'),
          ),
          ChangeNotifierProvider<EncryptionProvider>.value(value: encryption),
          ChangeNotifierProvider(create: (_) => MessagingProvider()),
          ChangeNotifierProvider(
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

  void status(Map<String, dynamic> extra) => encryption.onOwnKeyBundleStatus({
    'exists': true,
    'hasRecoveryPhrase': false,
    ...extra,
  });

  testWidgets('lock platform: the registration door shows the words with NO '
      '"later" and no back arrow, and mints the DAK first', (tester) async {
    await pump(tester);
    status({'linkingEnabled': false});
    await tester.pumpAndSettle();

    expect(find.byType(RecoveryKeyScreen), findsOneWidget);
    expect(find.byKey(const Key('recovery-key-later')), findsNothing,
        reason: 'the door cannot be postponed on a lock platform');
    expect(find.byIcon(Icons.arrow_back), findsNothing);
    expect(find.byKey(const Key('recovery-key-mandatory-line')), findsOneWidget);
    expect(await DakStore().read(userId: 9), isNotNull,
        reason: 'the sealed copy must carry a DAK, so it exists before words');
    // System back does not leave either.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(RecoveryKeyScreen), findsOneWidget);
    expect(connection.emitted, isNot(contains('enrollDeviceAuthority')));
  });

  testWidgets('a failure at the door says the account is NOT locked and the '
      'retry opens the words again; "later" ends an ordinary account',
      (tester) async {
    await pump(tester);
    status({'linkingEnabled': false});
    await tester.pumpAndSettle();

    // The words screen ends without a confirmed copy.
    tester.state<NavigatorState>(find.byType(Navigator).last).pop(false);
    await tester.pumpAndSettle();
    expect(find.text(support.l10n.accountLockFailedTitle), findsOneWidget);

    await tester.tap(find.byKey(const Key('account-lock-retry')));
    await tester.pumpAndSettle();
    expect(find.byType(RecoveryKeyScreen), findsOneWidget,
        reason: 'a retry must work');

    tester.state<NavigatorState>(find.byType(Navigator).last).pop(false);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('account-lock-later')));
    await tester.pumpAndSettle();
    expect(find.byType(RecoveryKeyScreen), findsNothing);
    expect(connection.emitted, isNot(contains('enrollDeviceAuthority')),
        reason: 'declining arms nothing: an existing not-locked account');
  });

  testWidgets('H4: a plain tab keeps the deferrable offer and arms nothing',
      (tester) async {
    debugInstalledDisplayModeOverride = false;
    await pump(tester);
    status({'linkingEnabled': false});
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('recovery-key-later')), findsOneWidget);
    await tester.tap(find.byKey(const Key('recovery-key-later')));
    await tester.pumpAndSettle();

    expect(find.byType(RecoveryKeyScreen), findsNothing);
    expect(await DakStore().read(userId: 9), isNull,
        reason: 'a plain tab never mints the DAK, so it can never lock');
    expect(connection.emitted, isNot(contains('enrollDeviceAuthority')));
  });

  testWidgets('installed web counts as a lock platform', (tester) async {
    debugInstalledDisplayModeOverride = true;
    await pump(tester);
    status({'linkingEnabled': false});
    await tester.pumpAndSettle();

    expect(find.byType(RecoveryKeyScreen), findsOneWidget);
    expect(find.byKey(const Key('recovery-key-later')), findsNothing);
  });

  testWidgets('H2: a device of an already LOCKED account (a linked device) '
      'is never offered the sequence at the door', (tester) async {
    await pump(tester);
    status({'linkingEnabled': true});
    await tester.pumpAndSettle();

    expect(find.byType(RecoveryKeyScreen), findsNothing);
    expect(await DakStore().read(userId: 9), isNull,
        reason: 'no DAK is minted on a linked device');
    expect(connection.emitted, isEmpty);
  });
}

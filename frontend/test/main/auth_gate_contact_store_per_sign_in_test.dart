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
import 'package:fireplace/screens/auth_screen.dart';
import 'package:fireplace/screens/main_shell.dart';
import 'package:fireplace/services/box/box_client.dart';
import 'package:fireplace/services/contacts/contact_backup_service.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/passcode_fakes.dart';

/// Session state the test flips by hand; nothing touches storage or network.
class _SwitchingAuth extends AuthProvider {
  int? _user = 7;

  @override
  bool get isLoggedIn => _user != null;

  @override
  bool get isRestoringSession => false;

  @override
  UserModel? get currentUser => switch (_user) {
    final id? => UserModel(id: id, username: 'qa$id', tag: '000$id'),
    null => null,
  };

  /// ConversationsScreen awaits this before opening the socket; parking it
  /// keeps the test free of a real connection attempt and its timers.
  @override
  Future<void> ensureSessionReady() => Completer<void>().future;

  void signInAs(int? user) {
    _user = user;
    notifyListeners();
  }
}

/// Every contact store the app was wired with, in order.
class _RecordingConnection extends ConnectionProvider {
  final List<ContactStore?> stores = [];

  @override
  void setProviders({
    required EncryptionProvider encryption,
    required FriendsProvider friends,
    required ConversationsProvider conversations,
    required MessagingProvider messaging,
    ContactStore? contactStore,
    ContactBackupService? contactBackup,
    BoxClient Function(String baseUrl)? boxClient,
  }) {
    stores.add(contactStore);
    super.setProviders(
      encryption: encryption,
      friends: friends,
      conversations: conversations,
      messaging: messaging,
      contactStore: contactStore,
      contactBackup: contactBackup,
      boxClient: boxClient,
    );
  }
}

/// Both shells animate continuously, so pumpAndSettle never quiesces.
Future<void> _pumpFrames(WidgetTester tester) async {
  for (var i = 0; i < 30; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({
      'e2e_7_identity_record_v1': '{}',
      'e2e_8_identity_record_v1': '{}',
    });
    SharedPreferences.setMockInitialValues({});
  });

  for (final (what, next) in [('another', 8), ('the same', 7)]) {
    testWidgets('a sign-in after a sign-out wires a contact store of its own '
        '($what account)', (tester) async {
      final auth = _SwitchingAuth();
      final connection = _RecordingConnection();
      final friends = FriendsProvider();
      addTearDown(auth.dispose);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AuthProvider>.value(value: auth),
            ChangeNotifierProvider(create: (_) => SettingsProvider()),
            ChangeNotifierProvider(create: (_) => EncryptionProvider()),
            ChangeNotifierProvider(create: (_) => friends),
            ChangeNotifierProvider(create: (_) => ConversationsProvider()),
            ChangeNotifierProvider(create: (_) => MessagingProvider()),
            ChangeNotifierProvider<ConnectionProvider>(
              create: (_) => connection,
            ),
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
      expect(find.byType(MainShell, skipOffstage: false), findsOneWidget);
      expect(connection.stores, hasLength(1));

      auth.signInAs(null);
      await _pumpFrames(tester);
      expect(find.byType(AuthScreen), findsOneWidget);
      expect(find.byType(MainShell, skipOffstage: false), findsNothing);

      auth.signInAs(next);
      await _pumpFrames(tester);
      expect(find.byType(MainShell, skipOffstage: false), findsOneWidget);

      expect(connection.stores, hasLength(2), reason: 'setProviders ran');
      expect(connection.stores.last, isNot(same(connection.stores.first)));
      expect(friends.contactStore, same(connection.stores.last));
    });
  }
}

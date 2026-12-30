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
import 'package:fireplace/services/box/box_client.dart';
import 'package:fireplace/services/contacts/contact_backup_service.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/passcode_unlock_gate.dart';
import 'package:fireplace/services/socket_service.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/contact_seed.dart';
import '../support/passcode_fakes.dart';

const _me = 7;
const _bob = 2;
const _chat = 10;

class _Auth extends AuthProvider {
  @override
  UserModel? get currentUser =>
      UserModel(id: _me, username: 'Marta', tag: '0007');
  @override
  String? get token => 'test-token';
  @override
  Future<void> ensureSessionReady() async {}
  @override
  bool get contactBackupAwaitsPassword => false;
  @override
  Future<void> get contactBackupReady async {}
}

/// A server that never answers.
class _NoServer extends SocketService {
  @override
  bool get isConnected => false;
  @override
  void connect({required String baseUrl, required String token}) {}
  @override
  void disconnect() {}
  @override
  void on(String event, void Function(dynamic) callback) {}
  @override
  void onConnect(void Function() callback) {}
  @override
  void onDisconnect(void Function(dynamic) callback) {}
}

/// The connection as the screen wires it, but for the box's own socket.
class _Connection extends ConnectionProvider {
  _Connection() : super(socketService: _NoServer());

  @override
  void setProviders({
    required EncryptionProvider encryption,
    required FriendsProvider friends,
    required ConversationsProvider conversations,
    required MessagingProvider messaging,
    ContactStore? contactStore,
    ContactBackupService? contactBackup,
    BoxClient Function(String baseUrl)? boxClient,
    Future<int?> Function()? storedSessionDeviceId,
  }) => super.setProviders(
    encryption: encryption,
    friends: friends,
    conversations: conversations,
    messaging: messaging,
    contactStore: contactStore,
  );
}

/// The app opened without a network (#456), from the chat list down to the
/// stores: the real connection, encryption layer and records, on an install
/// that was used before.
void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    PasscodeUnlockGate.instance = PasscodeUnlockGate();
  });
  tearDown(() => PasscodeUnlockGate.instance = PasscodeUnlockGate());

  /// What the last run of the app left: keys, a friend and two messages.
  Future<void> used() async {
    final service = EncryptionService();
    await service.initialize(
      _me,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    for (final (n, words) in ['first words', 'last words'].indexed) {
      await service.saveDecryptedContent(
        kFirstLocalMessageId + n,
        {'content': words, 'senderId': _bob},
        conversationId: _chat,
        createdAt: DateTime.utc(2026, 12, 29, 10, n),
        wire: (senderId: _bob, wireId: 'wire-$n'),
      );
    }
    final contacts = ContactStore(open: () => service.contentKv);
    await contacts.open(_me);
    await contacts.update(
      _bob,
      (_) => contactRecord(_bob, 'bob', ContactState.friend, chatId: _chat),
    );
    await contacts.settled;
    contacts.close();
  }

  Future<({_Connection connection, EncryptionProvider encryption})> open(
    WidgetTester tester,
  ) async {
    await tester.runAsync(used);
    final connection = _Connection();
    final encryption = EncryptionProvider();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>(create: (_) => _Auth()),
          ChangeNotifierProvider<ConnectionProvider>(create: (_) => connection),
          ChangeNotifierProvider(create: (_) => FriendsProvider()),
          ChangeNotifierProvider(create: (_) => ConversationsProvider()),
          ChangeNotifierProvider(
            create: (_) => SettingsProvider(initialThemePreference: 'light'),
          ),
          ChangeNotifierProvider<EncryptionProvider>(create: (_) => encryption),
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
    for (var n = 0; n < 20; n++) {
      await tester.runAsync(pumpEventQueue);
      await tester.pump(const Duration(milliseconds: 50));
    }
    return (connection: connection, encryption: encryption);
  }

  Future<void> phone(WidgetTester tester) async {
    final (:connection, :encryption) = await open(tester);

    expect(find.text('last words'), findsOneWidget);
    expect(encryption.isE2EReady, isFalse);
    expect(encryption.encryptionService.isInitialized, isFalse);
    expect(connection.isConnected, isFalse);
    await tester.pumpWidget(const SizedBox());
  }

  Future<void> web(WidgetTester tester) async {
    final (:connection, :encryption) = await open(tester);

    expect(connection.openRecords, isNull);
    expect(find.text('bob'), findsOneWidget);
    expect(find.text('last words'), findsNothing);
    expect(encryption.encryptionService.activeUserId, isNull);
    // Nor would the service, if somebody wired it.
    expect(await encryption.encryptionService.openRecords(_me), isFalse);
    expect(encryption.encryptionService.activeUserId, isNull);
    await tester.pumpWidget(const SizedBox());
  }

  // `kIsWeb` is a constant: here the phones' half runs, the web's in the CI job
  // `session-lock` (`flutter test --platform chrome`).
  if (kIsWeb) {
    testWidgets('the web shows no words before the server answered', web);
  } else {
    testWidgets('a phone shows the last words it keeps', phone);
  }
}

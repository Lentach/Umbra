import 'dart:io';

import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/user_model.dart';
import 'package:fireplace/providers/auth_provider.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/providers/settings_provider.dart';
import 'package:fireplace/screens/privacy_safety_screen.dart';
import 'package:fireplace/services/api_service.dart';
import 'package:fireplace/services/auth_token_store.dart';
import 'package:fireplace/services/backup/history_backup.dart';
import 'package:fireplace/services/backup/history_backup_service.dart';
import 'package:fireplace/services/contacts/contact_backup_service.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/l10n.dart';
import '../support/passcode_fakes.dart';

class _SignedIn extends AuthProvider {
  @override
  UserModel? get currentUser =>
      UserModel(id: 1, username: 'alice', tag: '0001');

  @override
  final _Contacts contactBackup = _Contacts();
}

/// Counts how often the copy of the contacts was asked to go up now.
class _Contacts extends ContactBackupService {
  _Contacts()
    : super(
        api: ApiService(baseUrl: 'http://t'),
        tokens: AuthTokenStore(useSecureStorage: false),
      );
  int asked = 0;
  @override
  Future<bool> publishNow() async {
    asked++;
    return true;
  }
}

/// "Save backup to a file" says what the phone's share window answered. A
/// person who went back without choosing a place has no file, and would find
/// out on the day they need it.
void main() {
  const share = MethodChannel('dev.fluttercommunity.plus/share');
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  late Directory temp;

  setUp(() {
    SharedPreferences.setMockInitialValues({'e2e_1_decrypted_5': '{"c":"hi"}'});
    temp = Directory.systemTemp.createTempSync('copy_saved_');
  });

  tearDown(() => temp.deleteSync(recursive: true));

  late _SignedIn auth;

  Future<void> pumpScreen(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 6000);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>(
            create: (_) => auth = _SignedIn(),
          ),
          ChangeNotifierProvider(create: (_) => EncryptionProvider()),
          ChangeNotifierProvider(create: (_) => ConversationsProvider()),
          ChangeNotifierProvider(create: (_) => MessagingProvider()),
          ChangeNotifierProvider(
            create: (_) => SettingsProvider(initialThemePreference: 'light'),
          ),
        ],
        child: MaterialApp(
          theme: RpgTheme.themeDataLight,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: PrivacySafetyScreen(
            // The app's own way out of the service (the share window), with a
            // seal that needs no native crypto library.
            historyBackup: HistoryBackupService(
              open: PrefsContentKv.open,
              codec: HistoryBackupCodec(
                kdf: FakePasscodeKdf(),
                sealer: FakeContentSealer(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  final saved = l10n.snackbarHistoryBackupExported(1, 0);
  final notSaved = l10n.snackbarHistoryBackupNotSaved;
  final unknown = l10n.snackbarHistoryBackupUnknown;

  Future<void> makeCopy(WidgetTester tester) async {
    await tester.tap(find.text(l10n.historyBackupExportButton));
    await tester.pumpAndSettle();
    Finder inDialog(Type type) => find.descendant(
      of: find.byType(Dialog),
      matching: find.byType(type),
    );
    await tester.enterText(inDialog(TextField).at(0), 'a good password');
    await tester.enterText(inDialog(TextField).at(1), 'a good password');
    await tester.tap(inDialog(FilledButton));
    // Real file work: each step resumes in the fake clock on a pump. It takes
    // as long as the machine needs; the screen says when it is over.
    bool answered() =>
        [saved, notSaved, unknown].any((t) => find.text(t).evaluate().isNotEmpty);
    for (var i = 0; i < 1000 && !answered(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  for (final (answer, said) in [
    ('com.google.android.apps.docs/.UploadMenuActivity', saved),
    ('', notSaved),
    ('dev.fluttercommunity.plus/share/unavailable', unknown),
  ]) {
    testWidgets('share window answered "$answer": says "$said"', (
      tester,
    ) async {
      final messenger = tester.binding.defaultBinaryMessenger;
      var offered = 0;
      messenger
        ..setMockMethodCallHandler(paths, (_) async => temp.path)
        ..setMockMethodCallHandler(share, (call) async {
          final files = (call.arguments as Map)['paths'] as List;
          if (File(files.single as String).existsSync()) offered++;
          return answer;
        });
      addTearDown(() {
        messenger
          ..setMockMethodCallHandler(paths, null)
          ..setMockMethodCallHandler(share, null);
      });

      await pumpScreen(tester);
      await makeCopy(tester);

      expect(offered, 1);
      expect(find.text(said), findsOneWidget);
      if (said != saved) expect(find.text(saved), findsNothing);
      expect(
        auth.contactBackup.asked,
        said == saved ? 1 : 0,
        reason: 'the newest friends go up when the file was taken along',
      );
      // The toast takes itself away; its timer must not outlive the test.
      await tester.pump(const Duration(seconds: 5));
    });
  }
}

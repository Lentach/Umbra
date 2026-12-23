import 'package:fireplace/main.dart' as app;
import 'package:fireplace/screens/auth_screen.dart';
import 'package:fireplace/services/auth_token_store.dart';
import 'package:fireplace/services/iphone_keychain_io.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

/// The app is deleted and installed again. Two runs, because `flutter test`
/// removes the app when it ends (`ios-build.yml`):
///
///   flutter test integration_test/ios_reinstall_test.dart -d `simulator id` --dart-define=RUN=1
///   flutter test integration_test/ios_reinstall_test.dart -d `simulator id` --dart-define=RUN=2
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const run = int.fromEnvironment('RUN');
  Future<Iterable<String>> keychain() async =>
      (await const FlutterSecureStorage().readAll()).keys;

  test('run 1: a login is stored, and a second start leaves it alone', () async {
    await prepareIphoneKeychain();
    await AuthTokenStore().write(access: 'a', refresh: 'r');

    expect(await prepareIphoneKeychain(), isNull);
    expect(await keychain(), containsAll(['jwt_token', 'refresh_token']));
  }, skip: run != 1);

  testWidgets('run 2: the app opens on the login form, and the old login is '
      'gone', (tester) async {
    expect(
      await keychain(),
      containsAll(['jwt_token', 'refresh_token']),
      reason: 'the iPhone kept them, or this run proves nothing',
    );

    await app.main();
    for (var i = 0; i < 60 && find.byType(AuthScreen).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }

    expect(find.byType(AuthScreen), findsOneWidget);
    expect(await keychain(), isEmpty);
  }, skip: run != 2);
}

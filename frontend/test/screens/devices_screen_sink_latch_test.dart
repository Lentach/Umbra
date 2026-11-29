// P3-2 (review 2): an arming run in flight owns the connection's ONE
// provisioning-sink slot. The Devices screen, opened meanwhile, must not take
// it (the run's enrolment and own-list answers would go to the screen's
// controller and the run would end "lock state unknown"); it takes the slot
// when the latch is released.

import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/user_model.dart';
import 'package:fireplace/providers/auth_provider.dart';
import 'package:fireplace/providers/connection_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/screens/devices_screen.dart';
import 'package:fireplace/services/device_link/link_ceremony_controller.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/utils/account_lock_arming.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _FakeAuthProvider extends AuthProvider {
  @override
  UserModel? get currentUser => UserModel(id: 7, username: 'qa', tag: '0001');
}

class _FakeConnectionProvider extends ConnectionProvider {
  @override
  int? get currentUserId => 7;

  @override
  void emit(String event, dynamic data) {}

  /// Every sink registered, in order.
  final List<ProvisioningEventSink> registered = [];

  @override
  void registerProvisioningSink(ProvisioningEventSink sink) {
    registered.add(sink);
    super.registerProvisioningSink(sink);
  }
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  tearDown(resetAccountLockLatch);

  Future<_FakeConnectionProvider> pump(WidgetTester tester) async {
    final connection = _FakeConnectionProvider();
    final encryption = EncryptionProvider();
    addTearDown(encryption.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AuthProvider>(
            create: (_) => _FakeAuthProvider(),
          ),
          ChangeNotifierProvider<ConnectionProvider>.value(value: connection),
          ChangeNotifierProvider<EncryptionProvider>.value(value: encryption),
        ],
        child: MaterialApp(
          theme: RpgTheme.themeDataDarkGray,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const DevicesScreen(),
        ),
      ),
    );
    await tester.pump();
    return connection;
  }

  // Mutation: register unconditionally in `initState` (the old line).
  testWidgets('opened while an arming run is in flight it does NOT take the '
      'sink, and takes it when the latch is released', (tester) async {
    accountLockInFlight.value = true;
    final connection = await pump(tester);

    expect(
      connection.registered,
      isEmpty,
      reason: 'the live run owns the slot',
    );

    accountLockInFlight.value = false;
    await tester.pump();

    expect(connection.registered, hasLength(1));
  });

  testWidgets('opened with no run in flight it registers at once',
      (tester) async {
    final connection = await pump(tester);

    expect(connection.registered, hasLength(1));
  });
}

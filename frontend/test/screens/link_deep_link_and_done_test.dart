// No phone can be linked any more (plan 004): a code an older app's QR brings
// in, cold or warm, is taken from Android and dropped. The page of devices
// neither opens a ceremony nor offers one.
//
// The ceremony screens have no way in; until they go (plan 008) their own
// contracts stay pinned here: `done` pops back to the caller and toasts
// there, and the QR carries the deep-link form.

import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/models/user_model.dart';
import 'package:fireplace/providers/auth_provider.dart';
import 'package:fireplace/providers/connection_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/screens/devices_screen.dart';
import 'package:fireplace/screens/link_device_screen.dart';
import 'package:fireplace/screens/link_this_device_screen.dart';
import 'package:fireplace/services/device_link/link_ceremony_controller.dart';
import 'package:fireplace/services/device_link/link_crypto.dart';
import 'package:fireplace/services/device_link/pending_link_code.dart';
import 'package:fireplace/services/device_list/device_list_canonical.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/utils/link_fragment_stub.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../support/l10n.dart';

/// A canonical code minted by the real ephemeral generator (a hand-typed key
/// segment fails the strict re-encode check).
String _codeOf(LinkRole role) => LinkOobCode(
  provisioningId: '3f2c8a1e-9b7d-4c5a-8e2f-1a6b3c9d0e4f',
  ephPub: linkEphemeralPublicBytes(generateLinkEphemeral()),
  platform: 'web',
  role: role,
).encode();

final String _code = _codeOf(LinkRole.newDevice);

class _FakeAuthProvider extends AuthProvider {
  @override
  UserModel? get currentUser => UserModel(id: 7, username: 'qa', tag: '0001');
}

class _FakeConnectionProvider extends ConnectionProvider {
  @override
  int? get currentUserId => 7;
  LinkCeremonyController? sink;
  final List<String> emitted = [];
  @override
  void emit(String event, dynamic data) => emitted.add(event);
  @override
  void registerProvisioningSink(ProvisioningEventSink sink) {
    this.sink = sink as LinkCeremonyController;
    super.registerProvisioningSink(sink);
  }
}

class _HealthyEncryption extends EncryptionProvider {
  @override
  bool get deviceMaterialMismatch => false;
  @override
  bool get identityIncomplete => false;
  @override
  bool get identityUploadLocked => false;
}

late _FakeConnectionProvider _connection;

Widget _devicesHost() {
  _connection = _FakeConnectionProvider();
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AuthProvider>(create: (_) => _FakeAuthProvider()),
      ChangeNotifierProvider<ConnectionProvider>.value(value: _connection),
      ChangeNotifierProvider<EncryptionProvider>(
        create: (_) => _HealthyEncryption(),
      ),
    ],
    child: MaterialApp(
      theme: RpgTheme.themeDataDarkGray,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const DevicesScreen(),
    ),
  );
}

const _list = DeviceList(
  userId: 7,
  version: 3,
  devices: [DeviceListEntry(deviceId: 1, platform: 'android', addedAtMs: 1)],
);

/// A bare controller with no wire: steps are driven by hand.
LinkCeremonyController _bareController() => LinkCeremonyController(
  userId: 7,
  emit: (_, _) {},
  identity: _NoIdentity(),
  adoptSession: (_) async {},
  reconnect: (_) async {},
);

class _NoIdentity implements LinkIdentityGateway {
  @override
  Future<String?> ownIdentityPublicKeyBase64() async => null;
  @override
  Future<dynamic> ownIdentityKeyPair() async => throw StateError('unused');
  @override
  Future<void> adoptProvisionedIdentity({
    required int userId,
    required String ikPubBase64,
    required String ikPrivBase64,
    required String dakPubBase64,
    bool disposeStaleMaterial = false,
  }) async {}
  @override
  Future<void> discardProvisionedIdentity(int userId) async {}

  @override
  Future<void> settleProvisionedIdentity(int userId) async {}
}

/// Hosts a ceremony screen above a marker page so a pop is observable.
Widget _ceremonyHost(Widget Function(BuildContext) push) {
  return MaterialApp(
    theme: RpgTheme.themeDataDarkGray,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Builder(
      builder: (context) => Scaffold(
        body: TextButton(
          key: const Key('open'),
          onPressed: () =>
              Navigator.of(context).push(MaterialPageRoute(builder: push)),
          child: const Text('marker-page'),
        ),
      ),
    ),
  );
}

void main() {
  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    PendingLinkCode.take();
  });

  group('a scanned code links nothing', () {
    const channel = MethodChannel('fireplace/link');

    for (final role in LinkRole.values) {
      testWidgets('${role.name}: cold and warm, on a phone that could link', (
        tester,
      ) async {
        final code = _codeOf(role);
        final asked = <String>[];
        final messenger = tester.binding.defaultBinaryMessenger
          ..setMockMethodCallHandler(channel, (call) async {
            asked.add(call.method);
            return code;
          });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

        // Cold: what Android parked is taken from it, once.
        expect(consumeLinkFragment(), isNull);
        await tester.pump();
        expect(asked, ['consumeLinkFragment']);
        expect(PendingLinkCode.isArmed, isFalse);

        await tester.pumpWidget(_devicesHost());
        await tester.pumpAndSettle();
        _connection.sink!
          ..listState = DeviceListState.enrolled
          ..verifiedList = _list
          ..holdsDak = true
          ..notifyListeners();
        await tester.pumpAndSettle();

        // Warm: Android hands it to the running app.
        await messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(MethodCall('linkFragment', code)),
          (_) {},
        );
        await tester.pumpAndSettle();

        expect(PendingLinkCode.isArmed, isFalse);
        expect(find.byType(LinkDeviceScreen), findsNothing);
        expect(find.byType(DevicesScreen), findsOneWidget);
        expect(_connection.emitted, isNot(contains('openProvisioning')));
        expect(_connection.emitted, isNot(contains('provisioningHello')));
      });
    }
  });

  qrTests();

  group('a finished ceremony returns to the caller', () {
    testWidgets('primary side: done pops and toasts', (tester) async {
      final c = _bareController();
      addTearDown(c.dispose);
      await tester.pumpWidget(
        _ceremonyHost((_) => LinkDeviceScreen(controller: c)),
      );
      await tester.tap(find.byKey(const Key('open')));
      // The screen auto-opens the flipped flow on mount ((lxxvii)); with no
      // DAK in the mock Keystore it lands on `failed` — irrelevant here, the
      // pin is the POP on `done`.
      await tester.pumpAndSettle();
      expect(find.byType(LinkDeviceScreen), findsOneWidget);

      c.primaryStep = PrimaryLinkStep.done;
      c.notifyListeners();
      await tester.pumpAndSettle();

      expect(find.byType(LinkDeviceScreen), findsNothing);
      expect(find.text('marker-page'), findsOneWidget);
      expect(find.text(l10n.linkPrimaryDone), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
    });
  });
}

// Appended: the QR must carry the DEEP-LINK form, not the bare code — the
// bare code is what a phone camera turns into a search page.
void qrTests() {
  testWidgets('the QR encodes /link#<code>, the text shows the bare code', (
    tester,
  ) async {
    final c = _bareController();
    addTearDown(() async {
      await c.abortNewDevice('cancelled');
      c.dispose();
    });
    await tester.pumpWidget(
      _ceremonyHost(
        (_) => Scaffold(
          body: SingleChildScrollView(child: LinkThisDeviceBody(controller: c)),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open')));
    await tester.pump();
    // Drive the controller to the code-showing step by hand.
    c.oobCode = _code;
    c.newDeviceStep = NewDeviceLinkStep.showCode;
    c.notifyListeners();
    await tester.pump();
    final qr = tester.widget<QrImageView>(find.byType(QrImageView));
    expect(qr.semanticsLabel, endsWith('/link#$_code'));
    expect(qr.semanticsLabel, startsWith(l10n.linkQrSemantics('http')));
    expect(find.text(_code), findsOneWidget);
  });
}

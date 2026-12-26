import 'dart:async';
import 'dart:convert';

import 'package:fireplace/l10n/app_localizations.dart';
import 'package:fireplace/providers/auth_provider.dart';
import 'package:fireplace/providers/connection_provider.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/providers/friends_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/providers/passcode_provider.dart';
import 'package:fireplace/providers/settings_provider.dart';
import 'package:fireplace/screens/settings_screen.dart';
import 'package:fireplace/services/api_service.dart';
import 'package:fireplace/services/auth_token_store.dart';
import 'package:fireplace/services/box/box_client.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/device_list/device_list_cache.dart';
import 'package:fireplace/services/e2e_lock_revoker.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/local_data_eraser.dart';
import 'package:fireplace/services/passcode_store.dart';
import 'package:fireplace/services/push_service.dart';
import 'package:fireplace/services/socket_service.dart';
import 'package:fireplace/theme/rpg_theme.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:fireplace/widgets/passcode_gate.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/box_fakes.dart';
import '../support/l10n.dart';
import '../support/passcode_fakes.dart';

// Built at runtime: a literal JWT trips the gitleaks pre-commit gate.
String _jwt({required int exp}) => [
  base64Url.encode(utf8.encode('{"alg":"HS256","typ":"JWT"}')),
  base64Url.encode(
    utf8.encode('{"sub":1,"username":"test","tag":"0000","exp":$exp}'),
  ),
  'sig',
].join('.');

final String _access = _jwt(exp: 9999999999);
final String _expiredAccess = _jwt(exp: 1516239022);

const _signedIn = 'SIGNED IN';
const _login = 'LOGIN';
const _loginKeys = {'jwt_token', 'refresh_token'};

/// Secure storage of one device. From the [hangAt]-th delete on nothing
/// answers any more; [store] is then what the next start finds.
class _DeviceKv extends MemorySecureKv {
  _DeviceKv([Map<String, String> found = const {}]) : disk = Map.of(found) {
    store.addAll(found);
  }

  /// What was there at the last [flush], and what was written since.
  Map<String, String> disk;

  /// So many of the next flushes are refused.
  int refusedFlushes = 0;

  int? hangAt;
  int deletes = 0;

  /// What becomes of the next deletes of the stored login, first to last;
  /// the last one stands for all that follow.
  List<_LoginDelete> loginDeletes = const [_LoginDelete.works];
  int _loginDeletes = 0;

  /// What happens elsewhere while a key is being deleted.
  void Function(String key)? onDelete;

  /// So many of the next writes are refused.
  int refusedWrites = 0;

  /// So many of the next reads of the stored login are refused.
  int refusedReads = 0;

  /// The next read of the stored login that gets to the refresh token waits
  /// for this, and then answers with what was there when it was asked.
  Completer<void>? heldRead;

  @override
  Future<String?> read(String key) async {
    if (_loginKeys.contains(key) && refusedReads > 0) {
      refusedReads--;
      throw StateError('the keystore refused');
    }
    final value = await super.read(key);
    final held = heldRead;
    if (key == 'refresh_token' && held != null) {
      heldRead = null;
      await held.future;
    }
    return value;
  }

  @override
  Future<void> write(String key, String value) async {
    if (refusedWrites > 0) {
      refusedWrites--;
      throw StateError('the keystore refused');
    }
    await super.write(key, value);
    disk[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (hangAt != null && deletes >= hangAt!) await Completer<void>().future;
    deletes++;
    onDelete?.call(key);
    if (_loginKeys.contains(key)) {
      final at = _loginDeletes++;
      switch (loginDeletes[at < loginDeletes.length
          ? at
          : loginDeletes.length - 1]) {
        case _LoginDelete.works:
          break;
        case _LoginDelete.throws:
          throw StateError('the keystore refused');
        case _LoginDelete.keepsIt:
          return;
      }
    }
    await super.delete(key);
  }

  @override
  Future<bool> flush() async {
    if (refusedFlushes > 0) {
      refusedFlushes--;
      return false;
    }
    disk = Map.of(store);
    return true;
  }
}

enum _LoginDelete { works, throws, keepsIt }

/// Runs the real eraser and notes what was still there when it began.
class _WatchedEraser implements LocalDataEraser {
  _WatchedEraser(this._kv, {this.failed = const []});

  final _DeviceKv _kv;
  final List<LocalDataEraseArm> failed;
  AuthProvider? auth;
  _Online? online;

  /// Holds the erase open once the stores are empty.
  Completer<void>? hold;

  bool ran = false;
  bool? signedInAtStart;
  bool? loginOnDiskAtStart;
  bool? connectedAtStart;

  @override
  Future<LocalDataEraseReport> eraseEverything() async {
    ran = true;
    signedInAtStart = auth?.isLoggedIn;
    loginOnDiskAtStart = _kv.disk.keys.any(_loginKeys.contains);
    connectedAtStart = online?.connected;
    final report = await DeviceLocalDataEraser(
      secure: _kv,
      useSecureStorage: true,
    ).eraseEverything();
    await hold?.future;
    return failed.isEmpty ? report : LocalDataEraseReport(failed: failed);
  }
}

class _HangingPush extends PushService {
  bool asked = false;

  @override
  Future<void> dropRegistration() {
    asked = true;
    return Completer<void>().future;
  }
}

class _QuietPush extends PushService {
  @override
  Future<void> dropRegistration() async {}
}

typedef _Answer = Future<http.Response> Function();

Future<http.Response> _noAnswer() => Completer<http.Response>().future;
Future<http.Response> _ok() async => http.Response('', 204);
Future<http.Response> _noNetwork() =>
    Future<http.Response>.error(http.ClientException('no network'));
Future<http.Response> _refused([String message = 'Unauthorized']) async =>
    http.Response(jsonEncode({'message': message}), 401);
Future<http.Response> _tokens() async => http.Response(
  jsonEncode({'access_token': _access, 'refresh_token': 'rt-1'}),
  201,
);
Future<http.Response> _me() async => http.Response(
  jsonEncode({'id': 1, 'username': 'test', 'tag': '0000'}),
  200,
  headers: {'Content-Type': 'application/json'},
);

ApiService _api({
  _Answer onLogout = _ok,
  _Answer onRefresh = _tokens,
  _Answer onMe = _me,
}) => ApiService(
  baseUrl: 'http://localhost:3999',
  httpClient: MockClient(
    (request) async => switch (request.url.path) {
      '/auth/logout' => await onLogout(),
      '/auth/refresh' => await onRefresh(),
      '/users/me' => await onMe(),
      _ => http.Response('unexpected ${request.url.path}', 500),
    },
  ),
);

/// The account socket, driven by hand.
class _AccountSocket extends SocketService {
  final Map<String, List<void Function(dynamic)>> _handlers = {};

  @override
  bool get isConnected => true;
  @override
  void connect({required String baseUrl, required String token}) {}
  @override
  void disconnect() {}
  @override
  void on(String event, void Function(dynamic) callback) =>
      _handlers.putIfAbsent(event, () => []).add(callback);
  @override
  void onConnect(void Function() callback) {}
  @override
  void onDisconnect(void Function(dynamic) callback) {}
  @override
  void getServerTime() {}

  void serve(String event, Object? payload) {
    for (final handler
        in _handlers[event] ?? const <void Function(dynamic)>[]) {
      handler(payload);
    }
  }
}

class _QuietConnection extends ConnectionProvider {
  _QuietConnection({required super.socketService});

  @override
  void emit(String event, dynamic data) {}
}

/// The real message store; only Signal's decrypt and the device list round
/// trip are faked.
class _Encryption extends EncryptionProvider {
  _Encryption(EncryptionService service) : super(service: service);

  @override
  bool get isE2EReady => true;
  @override
  bool get hadIdentityReset => false;
  @override
  Future<void> drainPurgeBacklog() async {}
  @override
  Future<void> sweepDestroyablePlaintext() async {}
  @override
  Future<bool?> stampedDeviceRevoked(int userId) async => false;
  @override
  VerifiedDeviceList? cachedDeviceList(int userId) => null;
  @override
  Future<VerifiedDeviceList> getVerifiedDeviceList(
    int userId, {
    bool forceRefresh = false,
    bool batched = false,
    Duration timeout = const Duration(seconds: 10),
  }) async => throw StateError('no list in this test');
  @override
  Future<String> decrypt(
    int senderId,
    String ciphertext, {
    int? messageId,
    int deviceId = 1,
    void Function(String? remoteIdentity)? onIdentity,
  }) async => jsonEncode(E2eEnvelope.build('hello'));
}

/// A signed-in, connected app with one friend: the real connection, box
/// reader and stores.
class _Online {
  _Online._(this.connection, this._store, this._encryption, this._sockets);

  static Future<_Online> open() async {
    FlutterSecureStorage.setMockInitialValues({});
    final service = EncryptionService();
    await service.initialize(
      1,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    final encryption = _Encryption(service)
      ..storedSessionDeviceId = (() async => 2);
    final account = _AccountSocket();
    final sockets = FakeBoxSockets()
      ..respond = (_, f) => switch (f.event) {
        'subscribe' => {'ok': true, 'refused': <Object?>[]},
        _ => {'ok': true},
      };
    final store = ContactStore(
      open: () => service.contentKv,
      lock: <T>(_, action) => action(),
      accepts: (_) => true,
    );
    final connection = _QuietConnection(socketService: account)
      ..setProviders(
        encryption: encryption,
        friends: FriendsProvider(),
        conversations: ConversationsProvider(),
        messaging: MessagingProvider()
          ..setIncomingMessageSoundEnabledForTest(false),
        contactStore: store,
        boxClient: (url) =>
            BoxClient(signer: hereSigner, baseUrl: url, socketFactory: sockets.call),
      );
    await connection.connect(1, 'token', 'http://api.test');
    await store.update(
      5,
      (_) => ContactRecord(
        userId: 5,
        username: 'bob',
        tag: '0005',
        state: ContactState.friend,
        queues: [_queue],
        legacy: const ContactLegacy(conversationId: 900),
      ),
    );
    account.serve('socketReady', {'deviceId': 2});
    encryption.onE2EReady!();
    sockets.last.serverConnect('S1');
    await pumpEventQueue(times: 100);
    return _Online._(connection, store, encryption, sockets);
  }

  static final ContactQueue _queue = ContactQueue(
    rid: _b64(32, 0x31),
    sid: _b64(32, 0x32),
    nid: _b64(16, 0x33),
    authPriv: _b64(64, 0x34),
    sealPriv: _b64(32, 0x35),
    sealPub: _b64(32, 0x36),
  );

  static String _b64(int length, int fill) =>
      boxB64(Uint8List(length)..fillRange(0, length, fill));

  final ConnectionProvider connection;
  final ContactStore _store;
  final _Encryption _encryption;
  final FakeBoxSockets _sockets;
  int _arrived = 0;

  bool get connected => !_sockets.last.disposed && _store.isOpen;

  /// A message from the friend, as the box reader takes it once the seal of
  /// its frame is open (the seal needs the native crypto library, which the
  /// widget tests do not have): journaled, then read and stored.
  Future<void> messageArrives() async {
    await _store.journalDelivery(
      rid: _queue.rid,
      id: _b64(16, ++_arrived),
      peerUserId: 5,
      senderDeviceId: 1,
      signal: '2:AQID',
      receivedAt: DateTime.utc(2026, 12, 23),
    );
    _encryption.onE2EReady?.call();
    await pumpEventQueue(times: 100);
  }
}

/// A sign-out also deletes the files saved out of chats, and it waits for the
/// folder they are in. This host has none, and unlike a phone it would not
/// even say so.
const _pathProvider = MethodChannel('plugins.flutter.io/path_provider');

void main() {
  late _DeviceKv kv;

  setUp(() {
    E2eLockRevoker.instance = E2eLockRevoker();
    SharedPreferences.setMockInitialValues({});
    kv = _DeviceKv({'jwt_token': _access, 'refresh_token': 'rt-0'});
    TestWidgetsFlutterBinding.ensureInitialized()
        .defaultBinaryMessenger
        .setMockMethodCallHandler(
          _pathProvider,
          (_) async => throw PlatformException(code: 'no_directory'),
        );
  });

  void documentsNeverAnswer() => TestWidgetsFlutterBinding
      .instance
      .defaultBinaryMessenger
      .setMockMethodCallHandler(
        _pathProvider,
        (_) => Completer<Object?>().future,
      );

  /// The signed-in ones hold a timer, which has to stop inside the test.
  final running = <AuthProvider>{};
  void stop(AuthProvider auth) {
    if (running.remove(auth)) auth.dispose();
  }

  tearDown(() {
    running.toList().forEach(stop);
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_pathProvider, null);
  });

  AuthTokenStore tokens(_DeviceKv kv) => AuthTokenStore(
    secure: kv,
    useSecureStorage: true,
    wakeSessionWriter:
        ({required refresh, required api, required wanted}) async {},
    wakeSessionClearer: () async {},
  );

  AuthProvider start(_DeviceKv kv, {ApiService? api, PushService? push}) {
    final auth = AuthProvider(
      api: api ?? _api(),
      tokenStore: tokens(kv),
      pushService: push ?? _QuietPush(),
    );
    running.add(auth);
    return auth;
  }

  Future<AuthProvider> boot(
    WidgetTester tester,
    _DeviceKv kv, {
    ApiService? api,
    PushService? push,
  }) async {
    final auth = start(kv, api: api, push: push);
    // The boot and its own refresh land before anything is measured.
    await tester.pump(const Duration(milliseconds: 100));
    expect(auth.isRestoringSession, isFalse);
    return auth;
  }

  PasscodeProvider passcodeOf(_DeviceKv kv, {int nowMs = 1757000000000}) {
    // A queue that starts outside the test's fake clock never moves under it.
    final registered = E2eLockRevoker.instance;
    E2eLockRevoker.instance = E2eLockRevoker()
      ..onRevoke = registered.onRevoke
      ..onRestore = registered.onRestore;
    return PasscodeProvider(
      store: DevicePasscodeStore(secure: kv, useSecureStorage: true),
      kdf: FakePasscodeKdf(),
      nowMs: () => nowMs,
    );
  }

  Widget app({
    required AuthProvider auth,
    required PasscodeProvider passcode,
    required Widget Function(AuthProvider) signedIn,
    ConnectionProvider? connection,
    LocalDataEraser? eraser,
  }) => MultiProvider(
    providers: [
      ChangeNotifierProvider<AuthProvider>.value(value: auth),
      ChangeNotifierProvider<PasscodeProvider>.value(value: passcode),
      ChangeNotifierProvider<ConnectionProvider>.value(
        value: connection ?? ConnectionProvider(),
      ),
      ChangeNotifierProvider(create: (_) => EncryptionProvider()),
      ChangeNotifierProvider(create: (_) => SettingsProvider()),
    ],
    child: MaterialApp(
      theme: RpgTheme.themeDataLight,
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: PasscodeGate(
        eraser: eraser,
        child: Consumer<AuthProvider>(
          builder: (_, a, _) => a.isLoggedIn
              ? signedIn(a)
              : Scaffold(
                  body: Column(
                    children: [const Text(_login), Text(a.statusMessage ?? '')],
                  ),
                ),
        ),
      ),
    ),
  );

  Future<void> typeTheWord(WidgetTester tester) async {
    await tester.tap(find.byKey(const Key('passcode-forgot-link')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('passcode-erase-field')),
      l10n.passcodeEraseConfirmWord,
    );
    await tester.pumpAndSettle();
  }

  Future<void> eraseFromLockScreen(WidgetTester tester) async {
    await typeTheWord(tester);
    await tester.tap(find.byKey(const Key('passcode-erase-confirm')));
  }

  Future<void> expectNextStartSignedOut(WidgetTester tester) async {
    expect(kv.store, isEmpty);
    await tester.pumpWidget(const SizedBox());
    final next = await boot(tester, kv);
    expect(next.isLoggedIn, isFalse);
  }

  Future<void> pumpLocked(
    WidgetTester tester,
    AuthProvider auth, {
    LocalDataEraser? eraser,
    ConnectionProvider? connection,
  }) async {
    final passcode = passcodeOf(kv);
    await passcode.initialize();
    await passcode.enable(passcode: '1234', mode: PasscodeMode.digits4);
    await passcode.lockNow();
    await tester.pumpWidget(
      app(
        auth: auth,
        passcode: passcode,
        connection: connection,
        eraser: eraser ?? _WatchedEraser(kv),
        signedIn: (_) => const Scaffold(body: Text(_signedIn)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(_signedIn), findsNothing, reason: 'starts locked');
  }

  Future<void> eraseFromSettings(
    WidgetTester tester,
    AuthProvider auth,
    LocalDataEraser eraser, {
    ConnectionProvider? connection,
  }) async {
    final passcode = passcodeOf(kv);
    await passcode.initialize();
    await tester.pumpWidget(
      app(
        auth: auth,
        passcode: passcode,
        connection: connection,
        signedIn: (_) =>
            SettingsScreen(offerBrowserErase: true, eraser: eraser),
      ),
    );
    await tester.pumpAndSettle();
    final row = find.text(l10n.logout);
    await tester.scrollUntilVisible(row, 200);
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('logout-erase-browser-data')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('logout-confirm')));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));
  }

  group('the erase signs out first (gate)', () {
    Future<void> check(
      WidgetTester tester, {
      _Answer onLogout = _ok,
      PushService? push,
    }) async {
      final auth = await boot(
        tester,
        kv,
        api: _api(onLogout: onLogout),
        push: push,
      );
      await pumpLocked(tester, auth);
      expect(auth.isLoggedIn, isTrue);

      await eraseFromLockScreen(tester);
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text(_signedIn), findsNothing, reason: 'frame $i');
      }
      expect(find.text(_login), findsOneWidget);
      expect(find.text(l10n.erasePartialDevice), findsNothing);
      expect(kv.store, isEmpty);

      // Whatever is still being told outside gives up, and changes nothing.
      await tester.pump(const Duration(minutes: 1));
      expect(find.text(_login), findsOneWidget);
    }

    testWidgets('with a server', check);
    testWidgets(
      'with a silent server',
      (tester) => check(tester, onLogout: _noAnswer),
    );
    testWidgets(
      'offline',
      (tester) => check(tester, onLogout: _noNetwork),
    );
    testWidgets('the open stores forget their keys before the wipe', (
      tester,
    ) async {
      final auth = await boot(tester, kv);
      final eraser = _WatchedEraser(kv);
      await pumpLocked(tester, auth, eraser: eraser);
      bool? wipedBefore;
      E2eLockRevoker.instance.onRevoke = () async => wipedBefore ??= eraser.ran;

      await eraseFromLockScreen(tester);
      await tester.pump(const Duration(seconds: 1));

      expect((wipedBefore, eraser.ran), (false, true));
      await tester.pump(const Duration(minutes: 1));
    });

    testWidgets('with a silent push service', (tester) async {
      final push = _HangingPush();
      await check(tester, push: push);
      expect(push.asked, isTrue, reason: 'the sign-out lets go of push');
    });

    testWidgets('when the sign-out gets no answer for the documents folder', (
      tester,
    ) async {
      documentsNeverAnswer();
      final auth = await boot(tester, kv);
      await pumpLocked(tester, auth);

      await eraseFromLockScreen(tester);
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();

      expect(find.text(_login), findsOneWidget);
      expect(kv.store, isEmpty);
    });

    testWidgets('the session is gone before anything is erased', (
      tester,
    ) async {
      final auth = await boot(tester, kv);
      final eraser = _WatchedEraser(kv)..auth = auth;
      await pumpLocked(tester, auth, eraser: eraser);

      await eraseFromLockScreen(tester);
      await tester.pumpAndSettle();

      expect(eraser.signedInAtStart, isFalse);
      expect(eraser.loginOnDiskAtStart, isFalse);
    });

    testWidgets('a partial erase is reported', (tester) async {
      final auth = await boot(tester, kv);
      await pumpLocked(
        tester,
        auth,
        eraser: _WatchedEraser(
          kv,
          failed: const [LocalDataEraseArm.messageStoreFiles],
        ),
      );

      await eraseFromLockScreen(tester);
      await tester.pumpAndSettle();

      expect(find.text(_login), findsOneWidget);
      expect(find.text(l10n.erasePartialDevice), findsOneWidget);
    });

    testWidgets('interrupted at any step', (tester) async {
      // Every delete in secure storage is one step; the loop ends with the
      // first run that is no longer interrupted.
      for (var hangAt = 0; ; hangAt++) {
        SharedPreferences.setMockInitialValues({});
        kv = _DeviceKv({
          'jwt_token': _access,
          'refresh_token': 'rt-0',
          'fp_content_key_1': 'key',
        });
        final auth = await boot(tester, kv);
        await pumpLocked(tester, auth);
        kv
          ..deletes = 0
          ..hangAt = hangAt;

        await eraseFromLockScreen(tester);
        await tester.pump(const Duration(seconds: 1));
        final reached = kv.deletes == hangAt && kv.store.isNotEmpty;
        await tester.pumpWidget(const SizedBox());
        stop(auth);

        final next = _DeviceKv(kv.store);
        final passcode = passcodeOf(next, nowMs: 1757000000000 + 86400000);
        await passcode.initialize();
        final after = await boot(tester, next);
        expect(
          after.isLoggedIn && passcode.state != PasscodeLockState.locked,
          isFalse,
          reason: 'interrupted at step $hangAt',
        );
        stop(after);
        if (!reached) {
          expect(hangAt, greaterThan(3), reason: 'it was interrupted');
          break;
        }
      }
    });

    for (final (name, deletes) in [
      ('refuses the delete', const [_LoginDelete.throws]),
      ('keeps the login', const [_LoginDelete.keepsIt]),
      (
        'keeps the refresh token',
        [
          for (var i = 0; i < 3; i++) ...[
            _LoginDelete.works,
            _LoginDelete.keepsIt,
          ],
        ],
      ),
    ]) {
      testWidgets('nothing is erased when the store $name', (tester) async {
        final online = (await tester.runAsync(_Online.open))!;
        final auth = await boot(tester, kv);
        final eraser = _WatchedEraser(kv);
        await pumpLocked(
          tester,
          auth,
          eraser: eraser,
          connection: online.connection,
        );
        final before = Map.of(kv.store);
        kv.loginDeletes = deletes;

        await eraseFromLockScreen(tester);
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();

        expect(find.text(l10n.passcodeEraseNothing), findsOneWidget);
        expect(find.text(_signedIn), findsNothing);
        expect(find.text(_login), findsNothing);
        expect(eraser.ran, isFalse);
        expect(before.keys, containsAll(_loginKeys));
        expect(kv.store, before);
        expect(auth.isLoggedIn, isTrue);
        expect(online.connected, isTrue);
        await tester.runAsync(
          () async => online.connection.disconnect(isLogout: true),
        );
        stop(auth);
      });
    }

    // The sign-out removes the login once more, behind whatever stored one in
    // the meantime, and that removal can fail as well.
    testWidgets('nothing is erased when the store refuses the last removal, '
        'and the next try goes through', (tester) async {
      final auth = await boot(tester, kv);
      final eraser = _WatchedEraser(kv);
      await pumpLocked(tester, auth, eraser: eraser);
      kv.loginDeletes = const [
        _LoginDelete.works,
        _LoginDelete.works,
        _LoginDelete.throws,
      ];

      await eraseFromLockScreen(tester);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.text(l10n.passcodeEraseNothing), findsOneWidget);
      expect(eraser.ran, isFalse);

      // The session is over by now: a second refusal has no login to put back.
      await tester.tap(find.byKey(const Key('passcode-erase-confirm')));
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.text(l10n.passcodeEraseNothing), findsOneWidget);
      expect(kv.store.keys, isNot(contains('jwt_token')));

      kv.loginDeletes = const [_LoginDelete.works];
      await tester.tap(find.byKey(const Key('passcode-erase-confirm')));
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.text(_login), findsOneWidget);
      expect(kv.store, isEmpty);
    });

    // Mutation: go on without the flush's yes.
    testWidgets('nothing is erased when the flush is refused, and the next try '
        'goes through', (tester) async {
      final auth = await boot(tester, kv);
      final eraser = _WatchedEraser(kv);
      await pumpLocked(tester, auth, eraser: eraser);
      final before = Map.of(kv.store);
      kv.refusedFlushes = 3;

      await eraseFromLockScreen(tester);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.text(l10n.passcodeEraseNothing), findsOneWidget);
      expect(eraser.ran, isFalse);
      expect(auth.isLoggedIn, isTrue);
      expect(before.keys, containsAll(_loginKeys));
      expect(kv.store, before);

      await tester.tap(find.byKey(const Key('passcode-erase-confirm')));
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.text(_login), findsOneWidget);
      expect(kv.store, isEmpty);
    });

    testWidgets('a store that refuses for a moment is asked again', (
      tester,
    ) async {
      final auth = await boot(tester, kv);
      await pumpLocked(tester, auth);
      kv.loginDeletes = const [
        _LoginDelete.throws,
        _LoginDelete.keepsIt,
        _LoginDelete.works,
      ];

      await eraseFromLockScreen(tester);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      expect(find.text(_login), findsOneWidget);
      expect(kv.store, isEmpty);
    });
  });

  group('the erase signs out first (push)', () {
    // Whoever signs in next waits for it, so it has to be under way by the
    // time the login screen is there.
    testWidgets('a sign-out lets go of push without waiting for its own '
        'files', (tester) async {
      documentsNeverAnswer();
      final push = _HangingPush();
      final auth = await boot(tester, kv, push: push);

      unawaited(auth.logout());

      expect(auth.isLoggedIn, isFalse);
      expect(PushService.signingOut, isNotNull);
      await tester.pump(PushService.signOutLimit);
      expect(PushService.signingOut, isNull);

      // In a browser all pages share one subscription.
      unawaited(auth.logout());
      expect(
        PushService.signingOut,
        isNull,
        reason: 'nobody was signed in: the push is not this sign-out\'s',
      );
      await tester.pump(PushService.signOutLimit);
    });
  });

  group('the erase signs out first (refresh)', () {
    for (final begunBefore in [true, false]) {
      testWidgets(begunBefore ? 'answered meanwhile' : 'begun meanwhile', (
        tester,
      ) async {
        final answer = Completer<http.Response>();
        var asked = 0;
        final auth = await boot(
          tester,
          kv,
          api: _api(
            onRefresh: () => ++asked == 1 ? _tokens() : answer.future,
          ),
        );
        final eraser = _WatchedEraser(kv);
        await pumpLocked(tester, auth, eraser: eraser);
        final handedOn = <String>[];
        auth
          ..onAccessTokenChanged = handedOn.add
          ..setAccessTokenForTest(_expiredAccess);
        if (begunBefore) unawaited(auth.ensureSessionReady());
        // The answer lands between the two deletes and the read back.
        kv.onDelete = (key) {
          if (key == 'jwt_token' && asked == 1) {
            unawaited(auth.ensureSessionReady());
          }
          if (key == 'refresh_token' && !answer.isCompleted) {
            answer.complete(_tokens());
          }
        };

        await eraseFromLockScreen(tester);
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();

        expect(asked, 2);
        if (begunBefore) expect(handedOn, isEmpty);
        expect(auth.isLoggedIn, isFalse);
        expect(eraser.loginOnDiskAtStart, isFalse);
        await expectNextStartSignedOut(tester);
      });
    }

    // The server may go on with the token of that answer only.
    testWidgets('answered while nothing could be removed: its login is kept', (
      tester,
    ) async {
      final answer = Completer<http.Response>();
      var asked = 0;
      final auth = await boot(
        tester,
        kv,
        api: _api(onRefresh: () => ++asked == 1 ? _tokens() : answer.future),
      );
      await pumpLocked(tester, auth);
      auth.setAccessTokenForTest(_expiredAccess);
      unawaited(auth.ensureSessionReady());
      kv
        ..loginDeletes = const [_LoginDelete.throws]
        ..onDelete = (_) {
          if (answer.isCompleted) return;
          answer.complete(
            http.Response(
              jsonEncode({'access_token': _access, 'refresh_token': 'rt-2'}),
              201,
            ),
          );
        };

      await eraseFromLockScreen(tester);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      expect(find.text(l10n.passcodeEraseNothing), findsOneWidget);
      expect(auth.isLoggedIn, isTrue);
      expect(auth.token, _access);
      expect(kv.store['refresh_token'], 'rt-2');
      stop(auth);
    });

    testWidgets('its login is stored at the second try', (tester) async {
      final auth = await boot(tester, kv);
      await pumpLocked(tester, auth);
      await typeTheWord(tester);
      auth.setAccessTokenForTest(_expiredAccess);
      kv.refusedWrites = 1;
      unawaited(auth.ensureSessionReady());
      await tester.pump(const Duration(milliseconds: 1));
      expect(kv.refusedWrites, 0, reason: 'the first try was refused');

      await tester.tap(find.byKey(const Key('passcode-erase-confirm')));
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      expect(auth.isLoggedIn, isFalse);
      await expectNextStartSignedOut(tester);
    });
  });

  group('the erase signs out first (start)', () {
    /// Erases while a start is at one of its waits, then lets that wait end.
    /// A refresh timer left running fails the test as well.
    Future<void> eraseDuringStart(
      WidgetTester tester, {
      required void Function() release,
      ApiService? api,
      Duration after = Duration.zero,
    }) async {
      final auth = start(kv, api: api);
      await tester.pump(after);
      expect(auth.isRestoringSession, isTrue, reason: 'the start waits');
      await pumpLocked(tester, auth);

      await eraseFromLockScreen(tester);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(_login), findsOneWidget);
      release();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();

      expect(auth.token, isNull);
      expect(auth.currentUser, isNull);
      expect(auth.statusCode, isNull);
      expect(auth.takeRevokedDeviceAccount(), isNull);
      expect(auth.lastSessionEndReason, 'explicit_logout');
      expect(find.text(_login), findsOneWidget);
      await expectNextStartSignedOut(tester);
    }

    testWidgets('while the stored login is being read', (tester) async {
      final held = kv.heldRead = Completer<void>();

      await eraseDuringStart(tester, release: held.complete);
    });

    testWidgets('while the stored login is being read again', (tester) async {
      kv.refusedReads = 3;
      final held = kv.heldRead = Completer<void>();

      await eraseDuringStart(
        tester,
        after: const Duration(seconds: 3),
        release: held.complete,
      );
    });

    testWidgets('while the session is being refreshed', (tester) async {
      kv.store['jwt_token'] = _expiredAccess;
      final last = Completer<http.Response>();
      var asked = 0;

      await eraseDuringStart(
        tester,
        api: _api(
          onRefresh: () => ++asked < 3 ? _noNetwork() : last.future,
        ),
        after: const Duration(seconds: 1),
        release: () => last.complete(_noNetwork()),
      );

      expect(asked, 3);
    });

    testWidgets('while a refused session is being looked up', (tester) async {
      kv.store['jwt_token'] = _expiredAccess;
      final held = Completer<void>();

      await eraseDuringStart(
        tester,
        api: _api(
          onRefresh: () {
            kv.heldRead = held;
            return _refused('Device revoked');
          },
        ),
        release: held.complete,
      );
    });

    for (final (name, before, last) in <(String, List<_Answer>, _Answer)>[
      ('is answered', [], _me),
      ('is refused', [], _refused),
      ('is answered at the second try', [_refused], _me),
      ('fails at the second try', [_refused], _noNetwork),
    ]) {
      testWidgets('while the profile request $name', (tester) async {
        final answer = Completer<http.Response>();
        var asked = 0;

        await eraseDuringStart(
          tester,
          api: _api(
            onMe: () => asked < before.length
                ? before[asked++]()
                : answer.future,
          ),
          release: () => answer.complete(last()),
        );
      });
    }

    testWidgets('while a refused profile request refreshes the session', (
      tester,
    ) async {
      final answer = Completer<http.Response>();

      await eraseDuringStart(
        tester,
        api: _api(onMe: _refused, onRefresh: () => answer.future),
        release: () => answer.complete(_tokens()),
      );
    });
  });

  group('the erase signs out first (settings)', () {
    for (final (name, answer, push) in <(String, _Answer, PushService?)>[
      ('with a silent server', _noAnswer, null),
      ('offline', _noNetwork, null),
      ('with a silent push service', _ok, _HangingPush()),
    ]) {
      testWidgets(name, (tester) async {
        final auth = await boot(
          tester,
          kv,
          api: _api(onLogout: answer),
          push: push,
        );
        final eraser = _WatchedEraser(kv)..auth = auth;

        await eraseFromSettings(tester, auth, eraser);

        expect(eraser.signedInAtStart, isFalse);
        expect(find.text(_login), findsOneWidget);
        await tester.pump(const Duration(minutes: 1));
      });
    }

    testWidgets('a partial erase is reported', (tester) async {
      final auth = await boot(tester, kv);

      await eraseFromSettings(
        tester,
        auth,
        _WatchedEraser(kv, failed: const [LocalDataEraseArm.originStorage]),
      );

      expect(find.text(l10n.logoutErasePartial), findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
    });

    testWidgets('nothing is erased when the store refuses the delete', (
      tester,
    ) async {
      final auth = await boot(tester, kv);
      final eraser = _WatchedEraser(kv);
      kv.loginDeletes = const [_LoginDelete.throws];

      await eraseFromSettings(tester, auth, eraser);
      await tester.pump(const Duration(seconds: 1));

      expect(find.text(l10n.passcodeEraseNothing), findsOneWidget);
      expect(eraser.ran, isFalse);
      expect(auth.isLoggedIn, isTrue);
      await tester.pump(const Duration(seconds: 10));
      stop(auth);
    });
  });

  group('the erase signs out first (arrivals)', () {
    for (final fromSettings in [false, true]) {
      testWidgets(fromSettings ? 'settings' : 'gate', (tester) async {
        final prefs = await SharedPreferences.getInstance();
        Iterable<String> rows() =>
            prefs.getKeys().where((k) => k.startsWith('e2e_1_'));
        final online = (await tester.runAsync(_Online.open))!;
        final auth = await boot(tester, kv);
        final before = rows().length;
        await tester.runAsync(online.messageArrives);
        expect(rows().length, greaterThan(before), reason: 'it is stored');

        final hold = Completer<void>();
        final eraser = _WatchedEraser(kv)
          ..online = online
          ..hold = hold;
        if (fromSettings) {
          await eraseFromSettings(
            tester,
            auth,
            eraser,
            connection: online.connection,
          );
        } else {
          await pumpLocked(
            tester,
            auth,
            eraser: eraser,
            connection: online.connection,
          );
          await eraseFromLockScreen(tester);
        }
        await tester.pump(const Duration(milliseconds: 100));
        expect(eraser.ran, isTrue);
        await tester.runAsync(online.messageArrives);
        hold.complete();
        await tester.pump(const Duration(seconds: 1));

        expect(eraser.connectedAtStart, isFalse);
        expect(rows(), isEmpty);
        await tester.pump(const Duration(seconds: 10));
      });
    }
  });
}

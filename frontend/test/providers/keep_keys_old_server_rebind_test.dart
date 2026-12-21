import 'dart:async';
import 'dart:convert';

import 'package:fireplace/providers/connection_provider.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/providers/friends_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/services/device_link/identity_backup.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/recovery_phrase.dart';
import 'package:fireplace/services/socket_service.dart';
import 'package:fireplace/utils/e2e_persistent_diag.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/passcode_fakes.dart';

/// Review 2, item 9: an OLD server's teardown ack of a keep-keys restore
/// reaches the restore machine THROUGH the real connection's rebind path
/// (`keyBundleUploaded` listener -> `_adoptReboundSession` -> the ack), not
/// handed straight to `onKeyBundleUploaded`. The session is rebound, the
/// restore completes as `restoredOldServer`, and the owed enrolment is only
/// HELD: nothing is enrolled.
class _FakeSocket extends SocketService {
  final Map<String, List<void Function(dynamic)>> handlers = {};
  int connects = 0;
  final List<Map<String, dynamic>> enrollments = [];

  @override
  bool get isConnected => true;

  @override
  void connect({required String baseUrl, required String token}) {
    handlers.clear();
    connects++;
  }

  @override
  void disconnect() => handlers.clear();

  @override
  void enrollDeviceAuthority(Map<String, dynamic> payload) =>
      enrollments.add(payload);

  @override
  void on(String event, void Function(dynamic) callback) =>
      handlers.putIfAbsent(event, () => []).add(callback);

  @override
  void onConnect(void Function() callback) {}

  @override
  void onDisconnect(void Function(dynamic) callback) {}

  void emitServer(String event, dynamic payload) {
    for (final h in List.of(handlers[event] ?? const [])) {
      h(payload);
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const userId = 9;
  final words = RecoveryPhrase.generate();
  final phrase = RecoveryPhrase.normalize(words.join(' '));

  IdentityBackupCodec codec() =>
      IdentityBackupCodec(kdf: FakePasscodeKdf(), sealer: FakeContentSealer());

  late Map<String, dynamic> backupAnswer;
  late String publishedIdentity;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final original = EncryptionService();
    await original.initialize(
      userId,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    final payload = await original.exportIdentityForBackup();
    publishedIdentity = original.backupIdentityPublicKey(payload)!;
    final sealed = await codec().seal(payload, phrase);
    backupAnswer = {'exists': true, ...sealed.toWire()};
    // The fresh install: nothing of the arrangement's own minting stays.
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    await E2ePersistentDiag.clear();
    await E2ePersistentDiag.init();
  });

  test("an OLD server's teardown ack rebinds through the connection, then "
      'completes the restore with the enrolment only HELD', () async {
    final socket = _FakeSocket();
    final conn = ConnectionProvider(socketService: socket);
    addTearDown(conn.dispose);
    var rebound = 0;
    conn.onSessionRebound = (_) async => rebound++;
    final enc = EncryptionProvider(
      service: EncryptionService(),
      backupCodec: codec(),
    )..sessionRebuildPeers = (() => const <int>[]);
    conn.setProviders(
      encryption: enc,
      friends: FriendsProvider(),
      conversations: ConversationsProvider(),
      messaging: MessagingProvider(),
    );
    await conn.connect(userId, 'old-token', 'http://127.0.0.1:3000');
    final connectsBefore = socket.connects;
    final sent = <String>[];
    enc.setEmitCallback((event, data) {
      sent.add(event);
      switch (event) {
        case 'checkOwnKeyBundle':
          scheduleMicrotask(
            () => enc.onOwnKeyBundleStatus({
              'exists': true,
              'linkingEnabled': false,
              'hasIdentityBackup': true,
              'hasRecoveryPhrase': true,
            }),
          );
        case 'getIdentityBackup':
          scheduleMicrotask(() => enc.onIdentityBackup(backupAnswer));
        case 'fetchPreKeyBundle':
          scheduleMicrotask(
            () => enc.onPreKeyBundleResponse({
              'userId': userId,
              'deviceId': 1,
              'bundle': {'identityPublicKey': publishedIdentity},
            }),
          );
        case 'getRegistrationLockNonce':
          scheduleMicrotask(
            () => enc.onRegistrationLockNonce({
              'nonce': base64Encode([1, 2, 3]),
            }),
          );
        case 'uploadKeyBundle':
          // The OLD server: it ran the roster teardown and re-issued a
          // session. The ack goes through the connection's own listener.
          scheduleMicrotask(
            () => socket.emitServer('keyBundleUploaded', {
              'success': true,
              'identityChanged': false,
              'restored': true,
              'deviceId': 3,
              'access_token': 'new-access',
              'refresh_token': 'new-refresh',
              'nextListVersion': 1,
            }),
          );
      }
    });
    await enc.initializeE2E(userId);
    expect(enc.keepKeysPending, isTrue);

    final result = await enc.restoreKeptKeys(words.join(' '));

    // The rebound socket turns ready, where an owed enrolment would go out.
    socket.emitServer('socketReady', {'deviceId': 3});
    await pumpEventQueue();

    expect(result, KeepKeysResult.restoredOldServer);
    expect(rebound, 1, reason: 'the session was rebound by the connection');
    expect(socket.connects, greaterThan(connectsBefore));
    expect(socket.enrollments, isEmpty);
    expect(sent, isNot(contains('enrollDeviceAuthority')));
    expect(enc.owedEnrolment, (deviceId: 3, version: 1));
    expect(enc.isE2EReady, isTrue);
  });
}

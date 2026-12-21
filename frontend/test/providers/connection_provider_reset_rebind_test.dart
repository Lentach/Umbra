import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:fireplace/constants/app_constants.dart';
import 'package:fireplace/providers/connection_provider.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/providers/friends_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/device_link/dak_store.dart';
import 'package:fireplace/services/device_list/device_list_canonical.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/socket_service.dart';
import 'package:fireplace/utils/e2e_persistent_diag.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The §6.2 recovery ack re-homes this account onto a NEWLY allocated device
/// and hands back the session bound to it. The server states the contract at
/// its own emit site: *the client MUST adopt these before uploading one-time
/// pre-keys, or those keys land in the namespace the teardown just abandoned.*
///
/// That upload is triggered BY the ack — `onKeyBundleUploaded` replenishes on
/// `identityChanged` — so the whole contract is an ORDERING one, and ordering
/// is what these tests pin. A test that only checked "the token was persisted"
/// would pass with the adoption running after the ack and the pre-keys still
/// landing on the revoked device.
class _FakeSocket extends SocketService {
  final Map<String, List<void Function(dynamic)>> handlers = {};
  int connects = 0;
  int disconnects = 0;

  @override
  bool get isConnected => true;

  /// Faithful to the real [SocketService], which DISPOSES `_socket` and builds
  /// a fresh one — so every previously registered listener goes with it. A fake
  /// that kept them would accumulate handlers across the rebind's reconnect and
  /// report duplicate deliveries that production cannot produce.
  @override
  void connect({required String baseUrl, required String token}) {
    handlers.clear();
    connects++;
  }

  @override
  void disconnect() {
    handlers.clear();
    disconnects++;
  }

  /// Replacement enrollments this recovery emitted ((xlv) clause 1).
  final List<Map<String, dynamic>> enrollments = [];

  @override
  void enrollDeviceAuthority(Map<String, dynamic> payload) {
    enrollments.add(payload);
  }

  @override
  void on(String event, void Function(dynamic) callback) {
    handlers.putIfAbsent(event, () => []).add(callback);
  }

  @override
  void onConnect(void Function() callback) {}

  /// Registered like every listener, so it goes with the socket too.
  @override
  void onDisconnect(void Function(dynamic) callback) =>
      on(_transportLost, callback);

  static const _transportLost = '__transportLost';

  /// The transport drops on its own (network loss), not by our disconnect().
  void dropTransport() => emitServer(_transportLost, 'transport close');

  void emitServer(String event, dynamic payload) {
    for (final h in List.of(handlers[event] ?? const [])) {
      h(payload);
    }
  }
}

/// Supplies the account identity the replacement enrollment is signed with.
/// The real service reads it from a keystore this test has no business
/// standing up.
class _FakeEncryptionService extends EncryptionService {
  _FakeEncryptionService(this.pair);
  final IdentityKeyPair pair;

  /// When set, the re-enrolment's mint parks here until it completes.
  Completer<void>? mintGate;

  @override
  Future<IdentityKeyPair> identityKeyPairForLinking() async {
    await mintGate?.future;
    return pair;
  }
}

/// Records WHEN the ack reached the encryption layer, relative to the rebind.
class _RecordingEncryption extends EncryptionProvider {
  _RecordingEncryption(this.order, EncryptionService service)
    : super(service: service);
  final List<String> order;

  /// What the server answers when the lock state is asked for (null = nothing
  /// within the wait). Locked by default: the §6.2 recovery tests are about an
  /// enrolled account.
  bool? statusAnswer = true;
  int statusAsks = 0;

  @override
  Future<bool?> requestAccountLockStatus(Duration wait) async {
    statusAsks++;
    final answer = statusAnswer;
    if (answer != null) {
      onOwnKeyBundleStatus({'exists': true, 'linkingEnabled': answer});
    }
    return answer;
  }

  @override
  void onKeyBundleUploaded(dynamic data) => order.add('ack');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeSocket socket;
  late List<String> order;
  late ConnectionProvider conn;
  late _RecordingEncryption enc;
  late _FakeEncryptionService service;

  Future<void> connectOnce() =>
      conn.connect(7, 'old-token', 'http://127.0.0.1:3000');

  setUp(() async {
    // The armed DAK write of (xlv) clause 1 goes through secure storage, and
    // `persistArmed` only counts a write it can read back.
    FlutterSecureStorage.setMockInitialValues({});
    socket = _FakeSocket();
    order = <String>[];
    conn = ConnectionProvider(socketService: socket);
    service = _FakeEncryptionService(generateIdentityKeyPair());
    enc = _RecordingEncryption(order, service);
    conn.setProviders(
      encryption: enc,
      friends: FriendsProvider(),
      conversations: ConversationsProvider(),
      messaging: MessagingProvider(),
    );
    await connectOnce();
    // The server's offer rides the answer to an authenticated upload, so it
    // only ever reaches a socket that is ready.
    socket.emitServer('socketReady', {'deviceId': 1});
    await pumpEventQueue();
  });

  tearDown(() => conn.dispose());

  Map<String, dynamic> recoveryAck() => {
    'success': true,
    'identityChanged': true,
    'deviceId': 3,
    'access_token': 'new-access',
    'refresh_token': 'new-refresh',
  };

  test('adopts the session and reconnects BEFORE delivering the ack', () async {
    final adopted = <Map<String, dynamic>>[];
    conn.onSessionRebound = (tokens) async {
      order.add('adopt');
      adopted.add(tokens);
    };
    final connectsBefore = socket.connects;

    socket.emitServer('keyBundleUploaded', recoveryAck());
    await Future<void>.delayed(Duration.zero);

    expect(
      order,
      ['adopt', 'ack'],
      reason:
          'the ack is what triggers the pre-key upload, so adopting after it '
          'publishes those keys under the device the teardown revoked',
    );
    expect(adopted.single, {
      'access_token': 'new-access',
      'refresh_token': 'new-refresh',
    });
    expect(
      socket.connects,
      greaterThan(connectsBefore),
      reason: 'persisting the token is not enough — the SOCKET must rebind',
    );
  });

  test('an ordinary ack is passed straight through, untouched', () async {
    var adoptCalls = 0;
    conn.onSessionRebound = (_) async => adoptCalls++;
    final connectsBefore = socket.connects;

    socket.emitServer('keyBundleUploaded', {
      'success': true,
      'identityChanged': false,
    });
    await Future<void>.delayed(Duration.zero);

    expect(order, ['ack']);
    expect(adoptCalls, 0, reason: 'no reset happened; nothing to adopt');
    expect(socket.connects, connectsBefore);
  });

  test('a refusal never rebinds, even carrying a token-shaped body', () async {
    var adoptCalls = 0;
    conn.onSessionRebound = (_) async => adoptCalls++;

    socket.emitServer('keyBundleUploaded', {
      'success': false,
      'error': 'identity_locked',
      'access_token': 'attacker-supplied',
      'refresh_token': 'attacker-supplied',
    });
    await Future<void>.delayed(Duration.zero);

    expect(adoptCalls, 0);
    expect(order, ['ack']);
  });

  test('a HALF payload is ignored rather than half-adopted', () async {
    var adoptCalls = 0;
    conn.onSessionRebound = (_) async => adoptCalls++;

    // An access token with no refresh token would leave a session that cannot
    // be renewed — worse than not adopting at all.
    socket.emitServer('keyBundleUploaded', {
      'success': true,
      'identityChanged': true,
      'access_token': 'only-access',
    });
    await Future<void>.delayed(Duration.zero);

    expect(adoptCalls, 0);
    expect(order, ['ack']);
  });

  test('the ack still reaches the client when the rebind THROWS', () async {
    conn.onSessionRebound = (_) async {
      order.add('adopt');
      throw StateError('storage unavailable');
    };

    socket.emitServer('keyBundleUploaded', recoveryAck());
    await Future<void>.delayed(Duration.zero);

    expect(
      order,
      ['adopt', 'ack'],
      reason:
          'dropping the ack strands the stashed pre-keys forever, which is '
          'worse than publishing them somewhere a later rebind can replace',
    );
  });

  test('a SECOND recovery LATER in the same session still rebinds', () async {
    var adoptCalls = 0;
    conn.onSessionRebound = (_) async => adoptCalls++;

    socket.emitServer('keyBundleUploaded', recoveryAck());
    await Future<void>.delayed(Duration.zero);

    // Past the floor: a later ceremony is a legitimate second recovery, and the
    // latch must not have closed for the lifetime of the provider.
    await withClock(
      Clock.fixed(
        DateTime.now().add(AppConstants.reconnectConnectCooldown * 2),
      ),
      () async {
        socket.emitServer('keyBundleUploaded', recoveryAck());
        await Future<void>.delayed(Duration.zero);
      },
    );

    expect(
      adoptCalls,
      2,
      reason:
          'the in-flight latch guards concurrency, not the lifetime of the '
          'provider — a later ceremony is a legitimate second rebind',
    );
  });

  test('a REPEATED ack inside the floor is throttled, not re-adopted', () async {
    var adoptCalls = 0;
    conn.onSessionRebound = (_) async => adoptCalls++;

    // This ack is entirely server-driven and its rebind bypasses the reconnect
    // cooldown, so a flapping or hostile server must not be able to drive
    // unbounded socket churn and token rewrites by repeating it.
    for (var i = 0; i < 5; i++) {
      socket.emitServer('keyBundleUploaded', recoveryAck());
      await Future<void>.delayed(Duration.zero);
    }

    expect(adoptCalls, 1);
    expect(
      order.where((e) => e == 'ack').length,
      5,
      reason: 'every ack is still delivered — throttling must not swallow it',
    );
  });

  // --- (xlv) clause 1: the recovery re-enrolls the device authority --------
  // The teardown revoked every device the surviving list names and allocated
  // an id it does not name, so without this the account is addressable by
  // nobody. It cannot live on LinkCeremonyController: that is registered by
  // DevicesScreen, and a recovery runs at login with no screen mounted.

  test('a recovery re-enrolls at the server-named version and device', () async {
    conn.onSessionRebound = (_) async {};

    socket.emitServer('keyBundleUploaded', {
      ...recoveryAck(),
      'nextListVersion': 4,
    });
    // Let the rebind run, let the rebound socket turn ready (the mint + armed
    // DAK persist follow), then answer the enroll.
    await pumpEventQueue();
    socket.emitServer('socketReady', {'deviceId': 3});
    await pumpEventQueue();
    socket.emitServer('deviceAuthorityEnrolled', {'success': true});
    await pumpEventQueue();

    expect(
      socket.enrollments,
      hasLength(1),
      reason: 'a completed recovery owes exactly one replacement enrollment',
    );
    final list = parseCanonicalDeviceList(
      base64Decode(socket.enrollments.single['listCanonical'] as String),
    );
    expect(
      list.version,
      4,
      reason:
          'the replacement must carry the version the server named — the '
          'client cannot read a row whose enrollment signature is orphaned',
    );
    expect(
      list.devices.map((d) => d.deviceId),
      [3],
      reason:
          'it must name the freshly allocated id, never device 1: ids are '
          'never reused ((a)) and device 1 is what the teardown revoked',
    );
  });

  // Issue #384: the verified own list promotes a pending DAK the server
  // accepted. When it lands while this pass still waits for its answer, the
  // pass then found no pending slot and logged the promoted account as
  // RESET_REENROLL_FAILED. Both owners now promote by the DAK they compared.
  test('an enrolment the verified list already promoted settles as promoted, '
      'not failed', () async {
    SharedPreferences.setMockInitialValues({});
    await E2ePersistentDiag.init();
    await E2ePersistentDiag.clear();
    conn.onSessionRebound = (_) async {};

    socket.emitServer('keyBundleUploaded', {
      ...recoveryAck(),
      'nextListVersion': 4,
    });
    await pumpEventQueue();
    socket.emitServer('socketReady', {'deviceId': 3});
    await pumpEventQueue();
    final sent = socket.enrollments.single;

    // The link controller's verified list names the sent DAK first.
    final store = DakStore();
    final viaList = await store.readPending(userId: 7);
    await store.persistArmed(viaList!);
    await store.clearPending(userId: 7);

    socket.emitServer('deviceAuthorityEnrolled', {'success': true});
    await pumpEventQueue();

    expect((await store.read(userId: 7))?.dakPub, sent['dakPub']);
    expect(
      E2ePersistentDiag.entries.where((e) => e.contains('RESET_REENROLL_')),
      [contains('RESET_REENROLL_PROMOTED')],
    );
  });

  // The server drops `enrollDeviceAuthority` WITHOUT an answer until its auth
  // lookups have set the socket's user, which is what `socketReady` announces
  // (`chat-device-list.service.ts`). The rebind's connect() returns as soon as
  // the socket exists, so an enrol sent from there went out on a socket the
  // server did not know yet: dropped, a 20 s timeout, no retry, and the valid
  // offer on the ready socket swallowed by the in-flight latch. Until the next
  // reconnect the server refused the account's own device list, so invites
  // failed and friends' sends failed closed. Mutation: emit from
  // `_adoptReboundSession` again instead of recording the owed enrolment.
  test('a recovery re-enrolls only once the REBOUND socket is ready, exactly '
      'once, even with the reconnect upload re-offering it', () async {
    conn.onSessionRebound = (_) async {};

    socket.emitServer('keyBundleUploaded', {
      ...recoveryAck(),
      'nextListVersion': 4,
    });
    await pumpEventQueue();

    expect(
      socket.enrollments,
      isEmpty,
      reason:
          'the rebound socket has not seen socketReady, and the server drops '
          'an enrol it receives before that without ever answering',
    );

    // The rebound socket turns ready; its own E2E upload then meets the
    // server's standing offer for the same replacement enrollment.
    socket
      ..emitServer('socketReady', {'deviceId': 3})
      ..emitServer('keyBundleUploaded', {
        'success': true,
        'identityChanged': false,
        'deviceId': 3,
        'nextListVersion': 4,
      });
    await pumpEventQueue();

    expect(
      socket.enrollments,
      hasLength(1),
      reason:
          'the owed enrolment goes out on the ready socket, once: the offer '
          'riding the same upload is the duplicate, not the attempt',
    );
    final list = parseCanonicalDeviceList(
      base64Decode(socket.enrollments.single['listCanonical'] as String),
    );
    expect(list.version, 4);
    expect(list.devices.map((d) => d.deviceId), [3]);

    // The answer reaches the pass that sent it, which releases the latch; a
    // spent owed enrolment is not sent again on a later ready.
    socket.emitServer('deviceAuthorityEnrolled', {'success': true});
    await pumpEventQueue();
    socket.emitServer('socketReady', {'deviceId': 3});
    await pumpEventQueue();
    expect(
      socket.enrollments,
      hasLength(1),
      reason: 'a spent owed enrolment is never sent again on a later ready',
    );
  });

  // A socket lost while the enrol's answer is pending can never carry that
  // answer. The pass used to sit on the in-flight latch for its 20 s window,
  // so the next socket's offer was dropped as RESET_REENROLL_INFLIGHT and the
  // account stayed addressable by nobody until a later upload. The lost answer
  // is ambiguous (the server may have accepted): the pending DAK is kept, the
  // owed record is not re-sent from the client, and the retry is the server's
  // offer, which it makes only while the enrolment is still owed.
  // Two ways the socket goes: the transport drops and socket.io reconnects
  // the same socket by itself, or connect() replaces a socket that never
  // reported a drop (the zombie the resume probe catches).
  for (final viaConnect in [false, true]) {
    test('a socket lost before the enrol answer releases the pass '
        '(${viaConnect ? 'connect() replaces it' : 'the transport drops'}): '
        'the next ready re-sends nothing, and the offer enrols once', () async {
      conn.onSessionRebound = (_) async {};

      socket.emitServer('keyBundleUploaded', {
        ...recoveryAck(),
        'nextListVersion': 4,
      });
      await pumpEventQueue();
      socket.emitServer('socketReady', {'deviceId': 3});
      await pumpEventQueue();
      expect(socket.enrollments, hasLength(1));

      await withClock(
        Clock.fixed(
          DateTime.now().add(AppConstants.reconnectConnectCooldown * 2),
        ),
        () async {
          if (viaConnect) {
            await conn.connect(7, 'new-access', 'http://127.0.0.1:3000');
          } else {
            socket.dropTransport();
          }
          await pumpEventQueue();
          expect(
            await DakStore().readPending(userId: 7),
            isNotNull,
            reason: 'a lost answer may be an accepted enrolment: keep its DAK',
          );
          socket.emitServer('socketReady', {'deviceId': 3});
          await pumpEventQueue();
          expect(
            socket.enrollments,
            hasLength(1),
            reason:
                'the owed record was spent when sent; re-sending it could '
                'overwrite an accepted DAK with one the server then refuses',
          );

          socket.emitServer('keyBundleUploaded', {
            'success': true,
            'identityChanged': false,
            'deviceId': 3,
            'nextListVersion': 4,
          });
          await pumpEventQueue();
        },
      );

      expect(
        socket.enrollments,
        hasLength(2),
        reason:
            'the server still owes the enrolment, so its offer is the retry, '
            'and the dead pass must not hold the latch against it',
      );
    });
  }

  // The same loss one step earlier: the socket goes while the pass is still
  // minting, so no answer is pending yet. The pass used to emit anyway on the
  // socket that replaced it, which is not ready, so the server dropped it
  // unanswered; the pass then held the latch for 20 s and the ready socket's
  // offer was swallowed as RESET_REENROLL_INFLIGHT.
  for (final viaConnect in [false, true]) {
    test('a socket lost while the pass mints emits nothing on the socket '
        'that is not ready (${viaConnect ? 'connect() replaces it' : 'the '
        'transport drops'}), and the offer at the next ready enrols once',
        () async {
      conn.onSessionRebound = (_) async {};

      socket.emitServer('keyBundleUploaded', {
        ...recoveryAck(),
        'nextListVersion': 4,
      });
      await pumpEventQueue();
      final gate = service.mintGate = Completer<void>();
      socket.emitServer('socketReady', {'deviceId': 3});
      await pumpEventQueue();

      await withClock(
        Clock.fixed(
          DateTime.now().add(AppConstants.reconnectConnectCooldown * 2),
        ),
        () async {
          if (viaConnect) {
            await conn.connect(7, 'new-access', 'http://127.0.0.1:3000');
          } else {
            socket.dropTransport();
          }
          await pumpEventQueue();
          gate.complete();
          await pumpEventQueue();
          expect(
            socket.enrollments,
            isEmpty,
            reason:
                'the server drops an enrol from a socket that is not ready '
                'without ever answering',
          );

          socket.emitServer('socketReady', {'deviceId': 3});
          await pumpEventQueue();
          expect(
            socket.enrollments,
            isEmpty,
            reason: 'the owed record was spent; the offer is the retry',
          );
          socket.emitServer('keyBundleUploaded', {
            'success': true,
            'identityChanged': false,
            'deviceId': 3,
            'nextListVersion': 4,
          });
          await pumpEventQueue();
        },
      );

      expect(
        socket.enrollments,
        hasLength(1),
        reason: 'the settled pass must not hold the latch against the offer',
      );
    });
  }

  test('a repeated offer with NO rebind still re-enrolls (the retry path)', () async {
    conn.onSessionRebound = (_) async {};

    // The recovery's own attempt died — dropped socket, killed app. The
    // teardown runs only on the upload that consumed the ceremony, so nothing
    // re-fires on its own; the server re-offers the terms on every
    // authenticated upload instead. No tokens here, so the rebind path must
    // NOT run.
    socket.emitServer('keyBundleUploaded', {
      'success': true,
      'identityChanged': false,
      'deviceId': 5,
      'nextListVersion': 2,
    });
    await pumpEventQueue();
    socket.emitServer('deviceAuthorityEnrolled', {'success': true});
    await pumpEventQueue();

    expect(socket.connects, 1, reason: 'a retry offer must not rebind');
    expect(socket.enrollments, hasLength(1));
    final retried = parseCanonicalDeviceList(
      base64Decode(socket.enrollments.single['listCanonical'] as String),
    );
    expect(retried.version, 2);
    expect(retried.devices.map((d) => d.deviceId), [5]);
  });

  test('an IMPLAUSIBLE server-named version is refused, not signed', () async {
    conn.onSessionRebound = (_) async {};

    // Every later DAK-signed mutation must strictly exceed the stored version,
    // so signing a number near the ceiling would freeze this account's device
    // list permanently — and it would stay frozen after the server turned
    // honest again. The client cannot authenticate the number, so it bounds it.
    socket.emitServer('keyBundleUploaded', {
      ...recoveryAck(),
      'nextListVersion': 2147483000,
    });
    await pumpEventQueue();
    // The rebound socket turns ready, where an owed enrolment would go out.
    socket.emitServer('socketReady', {'deviceId': 3});
    await pumpEventQueue();

    expect(socket.enrollments, isEmpty);
  });

  test('an ack that names no version enrolls NOTHING', () async {
    conn.onSessionRebound = (_) async {};

    // An older server that reissues a session without naming the version.
    // Guessing 1 against a surviving row reads as a rollback attempt, so the
    // client must decline to guess rather than mint something refusable.
    socket.emitServer('keyBundleUploaded', recoveryAck());
    await pumpEventQueue();
    socket.emitServer('socketReady', {'deviceId': 3});
    await pumpEventQueue();

    expect(socket.enrollments, isEmpty);
  });

  // Lock by default (0.2.114), item 13. Mutation: remove the
  // `holdOwedEnrolmentOffer` guard in `connection_provider.events.dart`.
  test('an owed offer for an account known NOT locked is HELD, never '
      'enrolled (a DAK minted there is in no sealed copy; a tab never arms)',
      () async {
    conn.onSessionRebound = (_) async {};
    enc.onOwnKeyBundleStatus(const {
      'exists': true,
      'linkingEnabled': false,
    });

    socket.emitServer('keyBundleUploaded', {
      'success': true,
      'identityChanged': false,
      'deviceId': 5,
      'nextListVersion': 1,
    });
    await pumpEventQueue();

    expect(socket.enrollments, isEmpty);
    expect(enc.owedEnrolment, (deviceId: 5, version: 1));
    expect(order, ['ack'], reason: 'the ack itself is still delivered');
  });

  test('item 13: an OLD server\'s restore teardown on a not-locked account '
      'rebinds as today but enrols nothing, now or on the later owed offer',
      () async {
    var adopted = 0;
    conn.onSessionRebound = (_) async => adopted++;
    enc.onOwnKeyBundleStatus(const {
      'exists': true,
      'linkingEnabled': false,
    });

    socket.emitServer('keyBundleUploaded', {
      ...recoveryAck(),
      'identityChanged': false,
      'restored': true,
      'nextListVersion': 1,
    });
    await pumpEventQueue();
    // The reconnect's own upload meets the server's standing offer.
    socket.emitServer('keyBundleUploaded', {
      'success': true,
      'identityChanged': false,
      'deviceId': 3,
      'nextListVersion': 1,
    });
    await pumpEventQueue();

    expect(adopted, 1, reason: 'the session rebind is unchanged');
    expect(socket.enrollments, isEmpty);
    expect(enc.owedEnrolment, (deviceId: 3, version: 1));
  });

  test('an owed offer for an ENROLLED account still re-enrols (the §6.2 '
      'recovery is unchanged)', () async {
    conn.onSessionRebound = (_) async {};
    enc.onOwnKeyBundleStatus(const {
      'exists': true,
      'linkingEnabled': true,
    });

    socket.emitServer('keyBundleUploaded', {
      'success': true,
      'identityChanged': false,
      'deviceId': 5,
      'nextListVersion': 2,
    });
    await pumpEventQueue();

    expect(socket.enrollments, hasLength(1));
    expect(enc.owedEnrolment, isNull);
  });

  // P3-3. Mutation checked: drop the `requestAccountLockStatus` await in
  // `_handleOwedEnrolmentOffer` (the enrolled recovery is then held, not
  // re-enrolled); and `_accountLocked == true` back to `!= false` in
  // `holdOwedEnrolmentOffer` (an unanswered status then enrols).
  test('an owed offer before the FIRST status asks for it and waits: an '
      'enrolled account then re-enrols', () async {
    conn.onSessionRebound = (_) async {};
    expect(enc.accountLocked, isNull);
    enc.statusAnswer = true;

    socket.emitServer('keyBundleUploaded', {
      'success': true,
      'identityChanged': false,
      'deviceId': 5,
      'nextListVersion': 2,
    });
    await pumpEventQueue();

    expect(enc.statusAsks, 1);
    expect(socket.enrollments, hasLength(1));
  });

  test('an owed offer before the first status, answered NOT locked, is HELD',
      () async {
    conn.onSessionRebound = (_) async {};
    enc.statusAnswer = false;

    socket.emitServer('keyBundleUploaded', {
      'success': true,
      'identityChanged': false,
      'deviceId': 5,
      'nextListVersion': 1,
    });
    await pumpEventQueue();

    expect(enc.statusAsks, 1);
    expect(socket.enrollments, isEmpty);
    expect(enc.owedEnrolment, (deviceId: 5, version: 1));
  });

  test('an owed offer whose status never answers is HELD, never enrolled',
      () async {
    conn.onSessionRebound = (_) async {};
    enc.statusAnswer = null;

    socket.emitServer('keyBundleUploaded', {
      'success': true,
      'identityChanged': false,
      'deviceId': 5,
      'nextListVersion': 1,
    });
    await pumpEventQueue();

    expect(enc.statusAsks, 1);
    expect(socket.enrollments, isEmpty);
    expect(enc.owedEnrolment, (deviceId: 5, version: 1));
  });
  test('an ORDINARY ack never re-enrolls', () async {
    conn.onSessionRebound = (_) async {};

    // No rebind, so no teardown happened and the device list is untouched.
    // Re-enrolling here would replace a live DAK the account still holds.
    socket.emitServer('keyBundleUploaded', {
      'success': true,
      'identityChanged': false,
      'nextListVersion': 4,
    });
    await pumpEventQueue();

    expect(socket.enrollments, isEmpty);
  });

  test('a RESTORED rebind adopts + reconnects but NEVER re-enrolls', () async {
    // (lxxviii): the restore kept its DAK and its enrollment — E still
    // verifies under the unchanged identity, and the restore machine
    // re-signs the list via `updateDeviceList`. Minting a replacement
    // enrollment here would discard the very authority the backup preserved.
    var adopted = 0;
    conn.onSessionRebound = (_) async => adopted++;
    final connectsBefore = socket.connects;

    socket.emitServer('keyBundleUploaded', {
      ...recoveryAck(),
      'identityChanged': false,
      'restored': true,
      'nextListVersion': 4,
    });
    await pumpEventQueue();
    socket.emitServer('socketReady', {'deviceId': 3});
    await pumpEventQueue();

    expect(adopted, 1, reason: 'the rebind itself must still run');
    expect(socket.connects, greaterThan(connectsBefore));
    expect(order, contains('ack'));
    expect(socket.enrollments, isEmpty,
        reason: 'a restored account keeps its DAK — updateDeviceList, not enroll');
  });

  test('a RESTORED offer with NO rebind never re-enrolls either', () async {
    conn.onSessionRebound = (_) async {};

    // The (lxxviii) restore ack rides every later authenticated upload, and
    // this one carries no session — the restore already rebound, or the ack
    // arrived on a socket that needs no rebind. The no-rebind branch must
    // honour the same exemption as the rebind branch: the restore PRESERVED
    // the DAK and its enrollment (E still verifies under the unchanged
    // identity), so minting a replacement enrollment here would discard the
    // very authority the phrase backup exists to keep, and every peer holding
    // the old E would be re-anchored onto a DAK the account never needed.
    socket.emitServer('keyBundleUploaded', {
      'success': true,
      'restored': true,
      'deviceId': 5,
      'nextListVersion': 3,
    });
    await pumpEventQueue();

    expect(socket.connects, 1, reason: 'no tokens — nothing to rebind');
    expect(
      socket.enrollments,
      isEmpty,
      reason: 'a restored account re-signs via updateDeviceList, not enroll',
    );
    expect(
      order,
      ['ack'],
      reason: 'the exemption must skip the enrollment, never swallow the ack',
    );
  });

  test('a second offer INSIDE the ack window enrolls ONCE, and the answer still lands', () async {
    conn.onSessionRebound = (_) async {};

    Map<String, dynamic> offer(int version) => {
      'success': true,
      'identityChanged': false,
      'deviceId': 5,
      'nextListVersion': version,
    };

    // The offer rides EVERY authenticated upload and the listener fires the
    // pass unawaited, so a second upload arriving before
    // `deviceAuthorityEnrolled` used to start an entire second pass: two DAKs
    // minted, the pending slot AND the ack completer overwritten, and then the
    // first pass's `finally` cleared the survivor's completer — so the server's
    // answer had nowhere to land, both passes timed out on the 20 s ceiling,
    // and the account stayed addressable by nobody ((lxxxv)).
    socket.emitServer('keyBundleUploaded', offer(2));
    await pumpEventQueue();
    socket.emitServer('keyBundleUploaded', offer(2));
    await pumpEventQueue();

    expect(
      socket.enrollments,
      hasLength(1),
      reason: 'the duplicate offer must cost nothing — one pass is already it',
    );

    socket.emitServer('deviceAuthorityEnrolled', {'success': true});
    await pumpEventQueue();

    // This second enrollment is the load-bearing half: it can only happen if
    // the answer above reached the pass that was waiting (which releases the
    // latch). A clobbered completer leaves the pass stuck until its timeout,
    // so a still-held latch would swallow this offer and leave the count at 1.
    socket.emitServer('keyBundleUploaded', offer(3));
    await pumpEventQueue();

    expect(
      socket.enrollments,
      hasLength(2),
      reason:
          'the latch guards CONCURRENCY, not the session — and the answer '
          'must have landed for it to have cleared at all',
    );
  });

  // CONN-17. Mutation: set `rebound = true` unconditionally after the awaited
  // `connect()` in `_adoptReboundSession`.
  test('a rebind whose connect() was superseded enrolls NOTHING on the '
      'socket that is left', () async {
    SharedPreferences.setMockInitialValues({});
    var gate = Future<void>.value();
    final store = ContactStore(
      open: () async {
        await gate;
        return PrefsContentKv.open();
      },
      lock: <T>(_, action) => action(),
      accepts: (_) => true,
    );
    final parkedSocket = _FakeSocket();
    final parked = ConnectionProvider(socketService: parkedSocket)
      ..setProviders(
        encryption: _RecordingEncryption(
          order,
          _FakeEncryptionService(generateIdentityKeyPair()),
        ),
        friends: FriendsProvider(),
        conversations: ConversationsProvider(),
        messaging: MessagingProvider(),
        contactStore: store,
      )
      ..onSessionRebound = (_) async {};
    await parked.connect(7, 'old-token', 'http://127.0.0.1:3000');
    // The rebind's connect must re-open the store, and that parks it.
    final slow = Completer<void>();
    gate = slow.future;
    store.close();

    parkedSocket.emitServer('keyBundleUploaded', {
      ...recoveryAck(),
      'nextListVersion': 4,
    });
    await pumpEventQueue();
    // The session ends while that connect waits: it opens no socket.
    parked.disconnect();
    slow.complete();
    await pumpEventQueue();
    expect(parkedSocket.connects, 1, reason: 'the superseded connect opened none');
    // The next session's socket turning ready must not carry an enrolment the
    // rebind never earned. Past the connect cooldown, so the connect is real.
    await withClock(
      Clock.fixed(
        DateTime.now().add(AppConstants.reconnectConnectCooldown * 2),
      ),
      () async {
        await parked.connect(7, 'old-token', 'http://127.0.0.1:3000');
        parkedSocket.emitServer('socketReady', {'deviceId': 3});
        await pumpEventQueue();
      },
    );
    expect(parkedSocket.connects, 2, reason: 'the next session did connect');
    expect(
      parkedSocket.enrollments,
      isEmpty,
      reason: 'the rebind never happened, so nothing is owed on a socket it '
          'did not open',
    );
    parked.dispose();
  });
}

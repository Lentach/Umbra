import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fireplace/providers/auth_provider.dart';
import 'package:fireplace/services/api_exception.dart';
import 'package:fireplace/services/api_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _validAccessJwt =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOjEsInVzZXJuYW1lIjoidGVzdCIsInRhZyI6IjAwMDAiLCJleHAiOjk5OTk5OTk5OTl9.abc';

/// Expired access JWT (exp 1516239022). Signature is not verified client-side.
const _expiredAccessJwt =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOjEsInVzZXJuYW1lIjoidGVzdCIsInRhZyI6IjAwMDAiLCJleHAiOjE1MTYyMzkwMjJ9.abc';

/// Account delete (decisions 113 and 163, E114h, E114i): the password is
/// checked FIRST (a mistyped one must tell nobody goodbye), then the goodbyes
/// are sealed (nothing leaves), then the delete, and only an accepted delete
/// sends them, before the teardown.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// Every request the fake server saw, and the seal / send steps when they ran.
  late List<String> calls;

  /// The calls the order is about; the boot's own requests are not.
  const flow = {
    'POST /users/verify-password',
    'seal',
    'send',
    'DELETE /users/account',
    'POST /auth/logout',
  };

  /// The server hears of the logout in the background: nobody waits for it.
  Future<List<String>> flowSeen() async {
    await pumpEventQueue();
    return calls.where(flow.contains).toList();
  }

  /// When set, the first `GET /users/me` after the DELETE waits for it.
  Completer<void>? probeHold;

  setUp(() {
    calls = [];
    probeHold = null;
  });

  /// A restored session whose server answers [verifyStatus] to the password
  /// check and [deleteStatus] to the delete. [access] is the saved access
  /// token; [refreshWorks] false makes the boot's refresh fail transiently,
  /// which keeps an expired access token in hand.
  Future<AuthProvider> restoredSession({
    int verifyStatus = 201,
    int deleteStatus = 200,
    bool deleteThrows = false,
    String meAfterDelete = 'alive',
    String access = _validAccessJwt,
    bool Function()? refreshWorks,
    void Function(http.Request request)? onRequest,
  }) async {
    SharedPreferences.setMockInitialValues({
      'jwt_token': access,
      'refresh_token': 'opaque_refresh',
    });
    final mock = MockClient((request) async {
      calls.add('${request.method} ${request.url.path}');
      onRequest?.call(request);
      switch ((request.method, request.url.path)) {
        case ('GET', '/users/me'):
          if (calls.contains('DELETE /users/account')) {
            final hold = probeHold;
            if (hold != null) {
              probeHold = null;
              await hold.future;
            }
            if (meAfterDelete == 'throws') {
              throw http.ClientException('connection lost');
            }
            if (meAfterDelete == 'gone') {
              return http.Response(
                jsonEncode({'message': 'Account not found'}),
                401,
                headers: {'Content-Type': 'application/json'},
              );
            }
          }
          return http.Response(
            jsonEncode({'id': 1, 'username': 'test', 'tag': '0000'}),
            200,
            headers: {'Content-Type': 'application/json'},
          );
        case ('POST', '/auth/refresh'):
          if (!(refreshWorks?.call() ?? true)) {
            return http.Response('{}', 503);
          }
          return http.Response(
            jsonEncode({
              'access_token': _validAccessJwt,
              'refresh_token': 'opaque_refresh',
            }),
            201,
            headers: {'Content-Type': 'application/json'},
          );
        case ('POST', '/users/verify-password'):
          return http.Response('{}', verifyStatus);
        case ('DELETE', '/users/account'):
          if (deleteThrows) throw http.ClientException('connection lost');
          return http.Response('{}', deleteStatus);
        case ('POST', '/auth/logout'):
          return http.Response('', 200);
        default:
          return http.Response('{}', 404);
      }
    });
    final auth = AuthProvider(
      api: ApiService(baseUrl: 'http://t', httpClient: mock),
    );
    addTearDown(auth.dispose);
    for (var i = 0; i < 60 && !auth.isLoggedIn; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(auth.isLoggedIn, isTrue, reason: 'boot must restore the session');
    await auth.contactBackupReady;
    return auth;
  }

  /// What `deleteAccount` is handed: the prepare step records `seal` and hands
  /// back the send step, which records `send`.
  Future<Future<void> Function()> Function() sealing({
    bool sealThrows = false,
    bool sendThrows = false,
  }) => () async {
    calls.add('seal');
    if (sealThrows) throw StateError('the box is down');
    return () async {
      calls.add('send');
      if (sendThrows) throw StateError('the box is down');
    };
  };

  // Mutation: skip the verify call (or seal before it) -> red.
  test('a wrong password stops everything: no goodbye, no delete, and the '
      'session stays', () async {
    final auth = await restoredSession(verifyStatus: 403);

    await expectLater(
      auth.deleteAccount('wrong', sealGoodbyes: sealing()),
      throwsA(
        isA<ApiException>().having(
          (e) => e.statusCode,
          'statusCode',
          403,
        ),
      ),
    );

    expect(await flowSeen(), ['POST /users/verify-password']);
    expect(auth.isLoggedIn, isTrue, reason: 'nothing happened to the session');
  });

  // Mutation: send before the delete, or the delete before the seal, or no
  // logout after -> red.
  test('the right password runs the check, seals, deletes, THEN sends, then '
      'logs out', () async {
    final auth = await restoredSession();

    final deleted = await auth.deleteAccount(
      'right',
      sealGoodbyes: sealing(),
    );

    expect(deleted, isTrue);
    expect(await flowSeen(), [
      'POST /users/verify-password',
      'seal',
      'DELETE /users/account',
      'send',
      'POST /auth/logout',
    ]);
    expect(auth.token, isNull);
    expect(auth.isLoggedIn, isFalse);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('jwt_token'), isNull);
    expect(prefs.getString('refresh_token'), isNull);
  });

  group('saved copies (A3-MSG-A-04)', () {
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    late Directory docs;
    late File savedCopy;

    setUp(() {
      docs = Directory.systemTemp.createTempSync('logout_saved_');
      savedCopy = File('${docs.path}/saved_downloads/photo.png')
        ..createSync(recursive: true)
        ..writeAsBytesSync([1, 2, 3]);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathChannel, (call) async => docs.path);
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(pathChannel, null);
      docs.deleteSync(recursive: true);
    });

    // Mutation: drop the delete from the session clear -> red.
    test('a logout deletes the plaintext files the user saved', () async {
      final auth = await restoredSession();

      await auth.logout();

      expect(savedCopy.existsSync(), isFalse);
    });

    test('deleting the account deletes them too', () async {
      final auth = await restoredSession();

      await auth.deleteAccount('right');

      expect(savedCopy.existsSync(), isFalse);
    });

    test('a session that merely lapsed keeps them: nothing was signed out '
        'by the server or the user', () async {
      final auth = await restoredSession(
        access: _expiredAccessJwt,
        refreshWorks: () => false,
      );

      await auth.ensureSessionReady();

      expect(savedCopy.existsSync(), isTrue);
    });
  });

  // Mutation: let the seal step's error out (drop the try, or `on Exception`).
  test('a seal step that throws never holds the delete and sends nothing',
      () async {
    final auth = await restoredSession();

    final deleted = await auth.deleteAccount(
      'right',
      sealGoodbyes: sealing(sealThrows: true),
    );

    expect(deleted, isTrue);
    expect(await flowSeen(), [
      'POST /users/verify-password',
      'seal',
      'DELETE /users/account',
      'POST /auth/logout',
    ]);
    expect(auth.isLoggedIn, isFalse);
  });

  // Mutation: drop the try around the send step -> the logout never runs.
  test('a send step that throws never holds the logout', () async {
    final auth = await restoredSession();

    final deleted = await auth.deleteAccount(
      'right',
      sealGoodbyes: sealing(sendThrows: true),
    );

    expect(deleted, isTrue);
    expect(await flowSeen(), [
      'POST /users/verify-password',
      'seal',
      'DELETE /users/account',
      'send',
      'POST /auth/logout',
    ]);
    expect(auth.isLoggedIn, isFalse);
  });

  // Mutation: send (or retire) before the delete answers, swallow the
  // delete's failure, or log out before the delete -> red.
  for (final refusal in <(String, int, bool)>[
    ('a 429', 429, false),
    ('a 500', 500, false),
    ('a lost connection', 200, true),
  ]) {
    test('a delete refused by ${refusal.$1} sends nothing, throws and keeps '
        'the session, so a retry can finish it', () async {
      final auth = await restoredSession(
        deleteStatus: refusal.$2,
        deleteThrows: refusal.$3,
      );

      await expectLater(
        auth.deleteAccount('right', sealGoodbyes: sealing()),
        throwsA(isA<Exception>()),
      );

      expect(await flowSeen(), [
        'POST /users/verify-password',
        'seal',
        'DELETE /users/account',
      ], reason: 'sealed, refused: no send, no logout');
      expect(auth.isLoggedIn, isTrue);
    });
  }

  /// The `GET /users/me` calls made after the DELETE.
  List<String> probesAfterDelete() => [
    for (final c in calls.skip(calls.indexOf('DELETE /users/account') + 1))
      if (c == 'GET /users/me') c,
  ];

  // Mutation: treat a 5xx as a plain refusal (no probe), or skip the send.
  test('a 500 whose probe says the account is gone is a delete that happened: '
      'the goodbyes go, the session ends and it returns true', () async {
    final auth = await restoredSession(
      deleteStatus: 500,
      meAfterDelete: 'gone',
    );

    final deleted = await auth.deleteAccount('right', sealGoodbyes: sealing());

    expect(deleted, isTrue);
    expect(probesAfterDelete(), hasLength(1));
    expect(await flowSeen(), [
      'POST /users/verify-password',
      'seal',
      'DELETE /users/account',
      'send',
      'POST /auth/logout',
    ]);
    expect(auth.isLoggedIn, isFalse);
  });

  // Mutation: send on any probe answer, or on a probe that failed.
  test('a 500 whose probe finds the account alive rethrows the 500 and sends '
      'nothing', () async {
    final auth = await restoredSession(deleteStatus: 500);

    await expectLater(
      auth.deleteAccount('right', sealGoodbyes: sealing()),
      throwsA(
        isA<ApiException>().having((e) => e.statusCode, 'statusCode', 500),
      ),
    );

    expect(probesAfterDelete(), hasLength(1));
    expect(await flowSeen(), [
      'POST /users/verify-password',
      'seal',
      'DELETE /users/account',
    ]);
    expect(auth.isLoggedIn, isTrue);
  });

  test('a lost connection whose probe also fails rethrows the original error '
      'and sends nothing', () async {
    final auth = await restoredSession(
      deleteThrows: true,
      meAfterDelete: 'throws',
    );

    await expectLater(
      auth.deleteAccount('right', sealGoodbyes: sealing()),
      throwsA(isA<http.ClientException>()),
    );

    expect(probesAfterDelete(), hasLength(1));
    expect(await flowSeen(), [
      'POST /users/verify-password',
      'seal',
      'DELETE /users/account',
    ]);
    expect(auth.isLoggedIn, isTrue);
  });

  // R2-P3. Mutation: `deleteAccount` lowers `_accountDeleteInFlight` at the
  // start of the inner `catch`, before the one `GET /users/me` check: the
  // account-gone probe then runs against the delete's own half-done state.
  test("while the delete's own account check is in flight, the account-gone "
      'probe stands down and asks the server nothing', () async {
    final auth = await restoredSession(
      deleteStatus: 500,
      meAfterDelete: 'gone',
    );
    final hold = probeHold = Completer<void>();
    bool checkInFlight() =>
        calls.contains('DELETE /users/account') &&
        probesAfterDelete().length == 1;

    final deleting = auth.deleteAccount('right', sealGoodbyes: sealing());
    for (var i = 0; i < 50 && !checkInFlight(); i++) {
      await pumpEventQueue();
    }
    expect(checkInFlight(), isTrue, reason: 'the check is in flight');
    final seen = calls.length;

    expect(await auth.endSessionIfAccountGone(), isFalse);
    expect(calls.length, seen, reason: 'no request while the delete runs');

    hold.complete();
    expect(await deleting, isTrue);
    expect(auth.isLoggedIn, isFalse);
  });

  // Mutation: probe after a 4xx too.
  test('a 429 is a definite refusal: no probe at all', () async {
    final auth = await restoredSession(
      deleteStatus: 429,
      meAfterDelete: 'gone',
    );

    await expectLater(
      auth.deleteAccount('right', sealGoodbyes: sealing()),
      throwsA(isA<ApiException>()),
    );

    expect(probesAfterDelete(), isEmpty);
    expect(await flowSeen(), isNot(contains('send')));
    expect(auth.isLoggedIn, isTrue);
  });

  // Mutation: read the token before ensureSessionReady -> the check 401s.
  test('an expired access token is refreshed before the password is checked, '
      'and the check carries the fresh one', () async {
    var refreshWorks = false;
    String? checkedWith;
    final auth = await restoredSession(
      access: _expiredAccessJwt,
      refreshWorks: () => refreshWorks,
      onRequest: (request) {
        if (request.url.path == '/users/verify-password') {
          checkedWith = request.headers['Authorization'];
        }
      },
    );
    expect(auth.token, _expiredAccessJwt, reason: 'the boot refresh failed');
    refreshWorks = true;

    final deleted = await auth.deleteAccount('right');

    expect(deleted, isTrue);
    expect(checkedWith, 'Bearer $_validAccessJwt');
  });

  test('with no session nothing is called and it throws as it did', () async {
    SharedPreferences.setMockInitialValues({});
    final auth = AuthProvider(
      api: ApiService(
        baseUrl: 'http://t',
        httpClient: MockClient((request) async {
          calls.add('${request.method} ${request.url.path}');
          return http.Response('{}', 404);
        }),
      ),
    );
    addTearDown(auth.dispose);
    var sealed = false;

    await expectLater(
      auth.deleteAccount(
        'pw',
        sealGoodbyes: () async {
          sealed = true;
          return () async {};
        },
      ),
      throwsA(
        isA<Exception>().having(
          (e) => e.toString(),
          'message',
          contains('Not authenticated'),
        ),
      ),
    );

    expect(sealed, isFalse);
    expect(await flowSeen(), isEmpty);
  });
}

import 'dart:async';
import 'dart:convert';

import 'package:fireplace/providers/auth_provider.dart';
import 'package:fireplace/services/api_service.dart';
import 'package:fireplace/services/auth_token_store.dart';
import 'package:fireplace/utils/e2e_persistent_diag.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/passcode_fakes.dart';

// Built at runtime: a literal JWT trips the gitleaks pre-commit gate. The
// signature is never verified client-side.
String _jwt({required int exp, int account = 1}) => [
  base64Url.encode(utf8.encode('{"alg":"HS256","typ":"JWT"}')),
  base64Url.encode(
    utf8.encode('{"sub":$account,"username":"test","tag":"0000","exp":$exp}'),
  ),
  'sig',
].join('.');

final String _savedAccess = _jwt(exp: 9999999999);
final String _refreshedAccess = _jwt(exp: 9999999998);
final String _linkedAccess = _jwt(exp: 9999999997);
final String _expiredAccess = _jwt(exp: 1516239022);

const String _phrase =
    'abandon abandon abandon abandon abandon abandon '
    'abandon abandon abandon abandon abandon about';

http.Response _json(Object body, int status) => http.Response(
  jsonEncode(body),
  status,
  headers: {'Content-Type': 'application/json'},
);

http.Response _freshTokens() => _json({
  'access_token': _refreshedAccess,
  'refresh_token': 'rt-fresh',
}, 201);

http.Response _profile(int account) => _json({
  'id': account,
  'username': 'test',
  'tag': '0000',
  'about': 'about $account',
}, 200);

/// A server whose answers can be held back, so a test decides what lands
/// first.
class _Server {
  /// Whose name and password `/auth/login` takes.
  int account = 1;

  /// When set, the next `/users/me` waits for it.
  Completer<http.Response>? profileGate;

  /// When set, the next `/auth/login` or `/auth/recover` waits for it.
  Completer<http.Response>? signInGate;

  /// How often one of the two was asked.
  int signIns = 0;

  http.Response signedIn() => _json({
    'access_token': _jwt(exp: 9999999996, account: account),
    'refresh_token': 'rt-login-$account',
  }, 201);

  /// When set, the next `/auth/refresh` waits for it.
  Completer<http.Response>? refreshGate;

  /// When set, the next `/auth/logout` waits for it.
  Completer<void>? logoutGate;

  int refreshes = 0;
  int logouts = 0;

  ApiService api() => ApiService(
    baseUrl: 'http://localhost:3999',
    httpClient: MockClient((request) async {
      switch (request.url.path) {
        case '/auth/refresh':
          refreshes++;
          final gate = refreshGate;
          if (gate != null) {
            refreshGate = null;
            return gate.future;
          }
          return _json({
            'access_token': _savedAccess,
            'refresh_token': 'rt-boot',
          }, 201);
        case '/auth/logout':
          logouts++;
          final gate = logoutGate;
          if (gate != null) {
            logoutGate = null;
            await gate.future;
          }
          return http.Response('', 204);
        case '/auth/login' || '/auth/recover':
          signIns++;
          final gate = signInGate;
          signInGate = null;
          return gate?.future ?? signedIn();
        case '/users/me':
          final gate = profileGate;
          profileGate = null;
          return gate?.future ?? _profile(account);
      }
      return http.Response('unexpected ${request.url.path}', 500);
    }),
  );
}

/// Secure storage whose next write waits for [writeGate].
class _HeldKv extends MemorySecureKv {
  Completer<void>? writeGate;

  @override
  Future<void> write(String key, String value) async {
    final gate = writeGate;
    writeGate = null;
    if (gate != null) await gate.future;
    await super.write(key, value);
  }
}

/// Runs the event queue until [done]; no wall-clock wait.
Future<void> _settle(bool Function() done, String what) async {
  for (var i = 0; i < 50 && !done(); i++) {
    await pumpEventQueue();
  }
  expect(done(), isTrue, reason: what);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late SharedPreferences prefs;
  late _Server server;

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'jwt_token': _savedAccess,
      'refresh_token': 'rt-0',
    });
    await E2ePersistentDiag.clear();
    prefs = await SharedPreferences.getInstance();
    server = _Server();
  });

  void expectSignedOut(AuthProvider auth, List<String> pushedTokens) {
    expect(auth.isLoggedIn, isFalse, reason: 'signed in again after logout');
    expect(auth.token, isNull);
    expect(prefs.getString('jwt_token'), isNull);
    expect(
      prefs.getString('refresh_token'),
      isNull,
      reason: 'a live refresh token is back on disk after logout',
    );
    expect(pushedTokens, isEmpty, reason: 'the socket was handed a token');
  }

  // CONT-02: a refresh the server answers after the user logged out carried
  // fresh tokens straight into memory and the store.
  test('a refresh in flight when the user logs out does not sign the app back in', () async {
    final refresh = server.refreshGate = Completer<http.Response>();
    final auth = AuthProvider(api: server.api(), rotateRefreshTokens: true);
    // The boot slide is the refresh in flight.
    await _settle(
      () => auth.isLoggedIn && server.refreshes == 1,
      'boot slide never asked',
    );
    final pushed = <String>[];
    auth.onAccessTokenChanged = pushed.add;

    await auth.logout();
    refresh.complete(_freshTokens());
    await pumpEventQueue();

    expectSignedOut(auth, pushed);
    expect(auth.lastSessionEndReason, 'explicit_logout');
  });

  test('logout does not wait for the server, and nothing refreshes while the server is still being told', () async {
    final auth = AuthProvider(api: server.api(), rotateRefreshTokens: true);
    await _settle(
      () => prefs.getString('refresh_token') == 'rt-boot',
      'boot slide never landed',
    );
    final pushed = <String>[];
    auth
      ..onAccessTokenChanged = pushed.add
      ..setAccessTokenForTest(_expiredAccess);

    final logoutAnswer = server.logoutGate = Completer<void>();
    expect(await auth.logout(), isTrue);
    expectSignedOut(auth, pushed);
    await _settle(() => server.logouts == 1, 'logout never reached the server');

    // The 15-minute tick, or a resume.
    await auth.ensureSessionReady();
    expect(server.refreshes, 1);

    logoutAnswer.complete();
    await pumpEventQueue();
    expectSignedOut(auth, pushed);
    expect(auth.lastSessionEndReason, 'explicit_logout');
  });

  // Mutation: drop the epoch check behind the write in `_persistTokens`.
  test('a logout while a refresh is being stored leaves nothing of it', () async {
    final kv = _HeldKv()
      ..store.addAll({'jwt_token': _savedAccess, 'refresh_token': 'rt-0'});
    final auth = AuthProvider(
      api: server.api(),
      rotateRefreshTokens: true,
      tokenStore: AuthTokenStore(secure: kv, useSecureStorage: true),
    );
    await _settle(
      () => kv.store['refresh_token'] == 'rt-boot',
      'boot slide never landed',
    );
    final pushed = <String>[];
    auth
      ..onAccessTokenChanged = pushed.add
      ..setAccessTokenForTest(_expiredAccess);
    final gate = kv.writeGate = Completer<void>();
    final ready = auth.ensureSessionReady();
    await _settle(() => kv.writeGate == null, 'the refresh was never stored');

    final logout = auth.logout();
    await pumpEventQueue();
    gate.complete();
    await ready;

    expect(await logout, isTrue);
    expectSignedOut(auth, pushed);
    expect(auth.currentUser, isNull);
    expect(kv.store, isEmpty);
  });

  // The logout revoked the token the refresh presented, so its answer is a
  // refusal. That refusal belongs to a session the user already ended.
  test('a refresh refused after logout does not end the session a second time', () async {
    final auth = AuthProvider(api: server.api(), rotateRefreshTokens: true);
    await _settle(
      () => prefs.getString('refresh_token') == 'rt-boot',
      'boot slide never landed',
    );
    auth.setAccessTokenForTest(_expiredAccess);
    final refresh = server.refreshGate = Completer<http.Response>();
    final ready = auth.ensureSessionReady();
    await _settle(() => server.refreshes == 2, 'the refresh never asked');

    await auth.logout();
    refresh.complete(_json({'message': 'Unauthorized'}, 401));
    await ready;
    await pumpEventQueue();

    expect(auth.isLoggedIn, isFalse);
    expect(
      auth.lastSessionEndReason,
      'explicit_logout',
      reason: 'the auth screen names a refused session, not the logout',
    );
    expect(
      E2ePersistentDiag.entries.where((e) => e.contains('AUTH_SESSION_END')),
      isEmpty,
      reason: 'an explicit logout was recorded as an involuntary session end',
    );
  });

  // The link rebind installs a new device-bound session; the old session's
  // refresh still in flight must not overwrite it.
  test('a refresh of the old session does not overwrite a rebound session', () async {
    final refresh = server.refreshGate = Completer<http.Response>();
    final auth = AuthProvider(api: server.api(), rotateRefreshTokens: true);
    await _settle(
      () => auth.isLoggedIn && server.refreshes == 1,
      'boot slide never asked',
    );

    await auth.adoptProvisionedSession({
      'access_token': _linkedAccess,
      'refresh_token': 'rt-linked',
    });
    refresh.complete(_freshTokens());
    await pumpEventQueue();

    expect(auth.token, _linkedAccess);
    expect(prefs.getString('refresh_token'), 'rt-linked');
  });

  // A new account's enrolment replaces its session by itself. That ends
  // nothing: the start that still waits for the profile has to finish.
  // Mutation: let the start compare `_sessionEpoch`.
  test(
    'a start whose session is replaced meanwhile still takes the profile',
    () async {
      final profile = server.profileGate = Completer<http.Response>();
      final auth = AuthProvider(api: server.api(), rotateRefreshTokens: true);
      await _settle(() => auth.isLoggedIn, 'the start never got so far');

      await auth.adoptProvisionedSession({
        'access_token': _linkedAccess,
        'refresh_token': 'rt-linked',
      });
      profile.complete(_profile(1));
      await _settle(
        () => server.refreshes == 1,
        'the start never got to its last step',
      );

      expect(auth.currentUser?.about, 'about 1');
    },
  );

  // The server's answer to a linking or a reset can come after a sign-out.
  // Its callers connect with the new session unless this throws.
  group('a session handed over for an account that is not signed in is '
      'refused', () {
    late _HeldKv kv;
    late AuthProvider auth;

    Future<void> handOver() => auth.adoptProvisionedSession({
      'access_token': _linkedAccess,
      'refresh_token': 'rt-linked',
    });

    setUp(() async {
      kv = _HeldKv()
        ..store.addAll({'jwt_token': _savedAccess, 'refresh_token': 'rt-0'});
      auth = AuthProvider(
        api: server.api(),
        rotateRefreshTokens: true,
        tokenStore: AuthTokenStore(secure: kv, useSecureStorage: true),
      );
      await _settle(
        () => kv.store['refresh_token'] == 'rt-boot',
        'boot slide never landed',
      );
    });

    test('after a sign-out', () async {
      await auth.logout();

      await expectLater(handOver(), throwsStateError);

      expectSignedOut(auth, []);
      expect(kv.store, isEmpty);
    });

    test('when somebody else has signed in since', () async {
      await auth.logout();
      server.account = 2;
      await auth.login('other', 'password');

      await expectLater(handOver(), throwsStateError);

      expect(auth.currentUser?.id, 2);
      expect(kv.store['refresh_token'], 'rt-login-2');
    });

    // Mutation: do not ask again behind the write.
    test('after a sign-out while it is being stored', () async {
      final gate = kv.writeGate = Completer<void>();
      final refused = expectLater(handOver(), throwsStateError);
      await _settle(() => kv.writeGate == null, 'it was never stored');

      final logout = auth.logout();
      gate.complete();
      await refused;

      expect(await logout, isTrue);
      expectSignedOut(auth, []);
      expect(kv.store, isEmpty);
    });
  });

  // The shell is there as soon as the tokens are, the profile comes later.
  group('a logout while a sign-in still asks for the profile', () {
    late AuthProvider auth;
    late Completer<http.Response> profile;
    late Future<bool> signIn;

    setUp(() async {
      await prefs.clear();
      auth = AuthProvider(api: server.api());
      await _settle(() => !auth.isRestoringSession, 'the start never ended');
      profile = server.profileGate = Completer<http.Response>();
      signIn = auth.login('test', 'password');
      await _settle(() => auth.isLoggedIn, 'never signed in');
      await auth.logout();
    });

    test('drops the profile', () async {
      profile.complete(_profile(1));
      await signIn;
      await pumpEventQueue();

      expectSignedOut(auth, []);
      expect(auth.currentUser, isNull);
      expect(auth.isError, isFalse);
    });

    // A sign-in that lost its answer is tried once more.
    test('does not sign in again when the profile is lost', () async {
      profile.completeError(http.ClientException('no network'));
      await signIn;
      await pumpEventQueue();

      expect(server.signIns, 1);
      expectSignedOut(auth, []);
      expect(auth.isError, isFalse);
    });

    test(
      'puts no error on the login screen when it was only being stored',
      () async {
        final kv = _HeldKv();
        final auth = AuthProvider(
          api: server.api(),
          tokenStore: AuthTokenStore(secure: kv, useSecureStorage: true),
        );
        await _settle(() => !auth.isRestoringSession, 'the start never ended');
        final gate = kv.writeGate = Completer<void>();
        final signIn = auth.login('test', 'password');
        await _settle(() => kv.writeGate == null, 'it was never stored');

        final logout = auth.logout();
        gate.complete();
        await signIn;

        expect(await logout, isTrue);
        expectSignedOut(auth, []);
        expect(auth.isError, isFalse);
        expect(kv.store, isEmpty);
      },
    );

    test('puts no profile over the next account', () async {
      server.account = 2;
      expect(await auth.login('other', 'password'), isTrue);
      profile.complete(_profile(1));
      await signIn;
      await pumpEventQueue();

      expect(auth.currentUser?.about, 'about 2');
      expect(prefs.getString('refresh_token'), 'rt-login-2');
      expect(auth.isError, isFalse);
    });
  });

  // A sign-in that lost its profile asks once more, and the shell is there
  // while it does: the person can sign out before that answer.
  for (final (door, ask) in <(String, Future<bool> Function(AuthProvider))>[
    ('login', (auth) => auth.login('test', 'password')),
    (
      'recoverPassword',
      (auth) => auth.recoverPassword('test', _phrase, 'new password'),
    ),
  ]) {
    group('a logout while $door waits for the server', () {
      late AuthProvider auth;
      late Completer<http.Response> answer;
      late Future<bool> asked;

      setUp(() async {
        await prefs.clear();
        auth = AuthProvider(api: server.api());
        await _settle(() => !auth.isRestoringSession, 'the start never ended');
        answer = server.signInGate = Completer<http.Response>();
        asked = ask(auth);
        await _settle(() => server.signIns == 1, '$door never asked');
        await auth.logout();
      });

      test('drops the answer', () async {
        answer.complete(server.signedIn());
        await asked;
        await pumpEventQueue();

        expectSignedOut(auth, []);
        expect(auth.statusCode, isNull);
      });

      test('does not ask again when the answer is lost', () async {
        answer.completeError(http.ClientException('no network'));
        await asked;
        await pumpEventQueue();

        expect(server.signIns, 1);
        expectSignedOut(auth, []);
        expect(auth.statusCode, isNull);
      });
    });
  }

  // A caller in a new session must not wait on, and lose to, the dropped
  // refresh of the session before it.
  test('a new session asks for its own refresh instead of joining a stale one', () async {
    final stale = server.refreshGate = Completer<http.Response>();
    final auth = AuthProvider(api: server.api(), rotateRefreshTokens: true);
    await _settle(
      () => auth.isLoggedIn && server.refreshes == 1,
      'boot slide never asked',
    );
    await auth.logout();
    await auth.login('test', 'password');
    auth.setAccessTokenForTest(_expiredAccess);

    final ready = auth.ensureSessionReady();
    await pumpEventQueue();
    stale.complete(_freshTokens());
    await ready;
    await pumpEventQueue();

    expect(server.refreshes, 2, reason: 'joined the old session refresh');
    expect(auth.token, _savedAccess, reason: 'still on the expired access');
  });
}

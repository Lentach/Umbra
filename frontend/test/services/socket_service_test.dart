import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fireplace/providers/connection_provider.dart';
import 'package:fireplace/services/socket_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Just enough of a socket.io server for one client: it answers the handshake
/// and says `socketReady`, as the backend does once its login check is done.
/// Every other test in this folder puts a fake in place of [SocketService]; only
/// the end-to-end run (`test_e2e`) has the real one too.
class _Server {
  _Server._(this._http) {
    _http.listen(_answer);
  }

  static Future<_Server> start() async =>
      _Server._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final HttpServer _http;

  /// The handshakes it took: the address they came in on, and their `auth`.
  final taken = <({Uri address, Object? auth})>[];

  /// How many of the next handshakes it turns away.
  int turnAway = 0;
  WebSocket? _line;

  String get url => 'http://127.0.0.1:${_http.port}';

  Future<void> _answer(HttpRequest request) async {
    if (turnAway > 0) {
      turnAway--;
      request.response.statusCode = HttpStatus.badGateway;
      await request.response.close();
      return;
    }
    final line = _line = await WebSocketTransformer.upgrade(request);
    line
      ..add(
        '0{"sid":"engine","upgrades":[],"pingInterval":25000,'
        '"pingTimeout":20000,"maxPayload":1000000}',
      )
      ..listen((frame) {
        if (frame is! String || !frame.startsWith('40')) return;
        final auth = frame.substring(2);
        taken.add((
          address: request.uri,
          auth: auth.isEmpty ? null : jsonDecode(auth),
        ));
        line
          ..add('40{"sid":"socket${taken.length}"}')
          ..add('42["socketReady",{"deviceId":1}]');
      });
  }

  /// The line breaks, and the next [handshakes] find nobody.
  Future<void> goAway({required int handshakes}) async {
    turnAway = handshakes;
    await _line?.close();
  }

  Future<void> stop() async {
    await _line?.close();
    await _http.close(force: true);
  }
}

/// The real service, whatever address it is given: the app's own reconnect goes
/// to `AppConfig.baseUrl`, not to the address of the first `connect`.
class _ToServer extends SocketService {
  _ToServer(this.server);
  final _Server server;

  @override
  void connect({required String baseUrl, required String token}) =>
      super.connect(baseUrl: server.url, token: token);
}

void main() {
  late _Server server;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    server = await _Server.start();
  });

  tearDown(() => server.stop());

  // Mutation: `.setQuery({'token': token})` beside or instead of `setAuth`.
  test('the token goes in the handshake, never in the address', () async {
    final service = SocketService()
      ..connect(baseUrl: server.url, token: 'SECRET');
    addTearDown(service.disconnect);
    final connected = Completer<void>();
    service.onConnect(connected.complete);
    await connected.future;

    expect(server.taken.single.auth, {'token': 'SECRET'});
    expect(server.taken.single.address.toString(), isNot(contains('SECRET')));
  });

  // The app's own reconnect tries once per lost line; only the library goes on
  // trying after that. Mutation: `.disableReconnection()` in
  // `SocketService.connect`, as the box socket has it.
  test('a break that outlasts the first tries ends by itself', () async {
    final connection = ConnectionProvider(socketService: _ToServer(server));
    addTearDown(() => connection.disconnect(isLogout: true));
    await connection.connect(1, 'token', server.url);
    await _until(() => server.taken.length == 1);

    await server.goAway(handshakes: 2);

    await _until(() => server.taken.length == 2 && connection.isConnected);
    expect(server.turnAway, 0);
  });
}

/// Waits for [done]; a wait that never ends is a failure of the test itself.
Future<void> _until(bool Function() done) async {
  final deadline = DateTime.now().add(const Duration(seconds: 20));
  while (!done()) {
    if (DateTime.now().isAfter(deadline)) fail('nothing came back in 20 s');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

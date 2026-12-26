import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:socket_io_client/socket_io_client.dart' as io;

import '../../constants/app_constants.dart';
import '../../providers/chat_reconnect_manager.dart';
import '../../utils/e2e_diag_log.dart';
import '../../utils/e2e_persistent_diag.dart';
import 'box_signer.dart';
import 'box_wire.dart';

/// A queue this device may read: its rid and the key that proves it.
class BoxQueueAuth {
  const BoxQueueAuth({required this.rid, required this.key});

  final Uint8List rid;
  final BoxAuthKey key;
}

/// What [BoxClient] needs from ONE socket.io connection. [BoxClient] builds a
/// fresh one for every (re)connect and never reuses a dropped one: each
/// connection has its own namespace socket id, and every signature is bound
/// to that id.
abstract interface class BoxSocket {
  /// The `/box` namespace socket's id while connected — what gets signed.
  String? get id;
  bool get connected;

  /// When the server was last heard on this connection — any packet, its
  /// pings included; null before the first. The server pings every
  /// [kBoxPingInterval], so a socket silent for longer is dead whatever
  /// [connected] says.
  DateTime? get lastHeardAt;
  void onConnect(void Function() handler);
  void onDisconnect(void Function() handler);

  /// [handler] gets what socket.io reports: the server's CONNECT_ERROR data
  /// (`{message: 'Invalid namespace'}` from a backend with no box), or a
  /// transport error.
  void onConnectError(void Function(Object? error) handler);
  void onMsg(void Function(Object? data) handler);
  void emitWithAck(
    String event,
    Map<String, Object?> frame,
    void Function(Object? answer) ack,
  );
  void connect();

  /// Closes the connection and drops every handler; nothing fires afterwards.
  void dispose();
}

typedef BoxSocketFactory = BoxSocket Function(String url);

/// [BoxSocket] over `socket_io_client`: its OWN Manager (`enableForceNew` — a
/// shared one would multiplex `/box` and the account socket over one
/// engine.io connection, design §4.6), no `setAuth` (the box has no account on
/// its path), and NO library reconnection: a reconnect is a new instance
/// driven by [BoxClient]'s own [ChatReconnectManager].
class IoBoxSocket implements BoxSocket {
  IoBoxSocket(String url) : this._(url, const {});

  /// [headers] ride the WebSocket handshake: the wire harness's stand-in for
  /// the proxy's `X-Real-IP`, the address the box throttles on. Native only —
  /// a browser cannot set handshake headers.
  @visibleForTesting
  IoBoxSocket.withHeaders(String url, Map<String, String> headers)
    : this._(url, headers);

  IoBoxSocket._(String url, Map<String, String> headers)
    : _socket = io.io(
        url,
        io.OptionBuilder()
            .setTransports(['websocket'])
            .setExtraHeaders(headers)
            .disableAutoConnect()
            .enableForceNew()
            .disableReconnection()
            .build(),
      ) {
    // The Manager is this socket's own (`enableForceNew`): its engine.io
    // pings and decoded packets are this connection's and nobody else's.
    void heard([Object? _]) => _heard = clock.now();
    _socket.io
      ..on('ping', heard)
      ..on('packet', heard);
  }

  final io.Socket _socket;
  DateTime? _heard;

  @override
  DateTime? get lastHeardAt => _heard;

  /// The engine.io session under this socket, null until connected. The wire
  /// harness asserts it is never the account socket's (design §4.6).
  @visibleForTesting
  String? get engineId => _socket.io.engine?.id;

  @override
  String? get id => _socket.id;

  @override
  bool get connected => _socket.connected;

  @override
  void onConnect(void Function() handler) =>
      _socket.onConnect((_) => handler());

  @override
  void onDisconnect(void Function() handler) =>
      _socket.onDisconnect((_) => handler());

  @override
  void onConnectError(void Function(Object? error) handler) =>
      _socket.onConnectError((error) => handler(error));

  @override
  void onMsg(void Function(Object? data) handler) =>
      _socket.on('msg', (data) => handler(data));

  @override
  void emitWithAck(
    String event,
    Map<String, Object?> frame,
    void Function(Object? answer) ack,
  ) => _socket.emitWithAck(event, frame, ack: (Object? answer) => ack(answer));

  @override
  void connect() => _socket.connect();

  @override
  void dispose() => _socket.dispose();
}

class _Pending {
  final Completer<BoxResult<Map<String, Object?>>> completer =
      Completer<BoxResult<Map<String, Object?>>>();
  Timer? timer;
}

/// What the connection that is up knows about a queue of the resubscribe set.
/// A queue it knows nothing about is owed a question.
enum _Asked {
  /// In a question whose answer has not come.
  waiting,

  /// The box pushes its messages to this connection.
  followed,

  /// Past the per-socket cap (`limit`, E10): only the next connection asks
  /// for it again.
  capped,
}

/// How long [BoxClient] waits before it asks again for the queues whose
/// `subscribe` got no ok, when the box named no time: the first wait of a
/// connection, doubled from miss to miss up to [kBoxAskAgainMax]. The box
/// allows 60 of these frames per address in 15 minutes, for every device
/// behind that address together; so [BoxClient.wake] keeps it too.
const Duration kBoxAskAgain = Duration(seconds: 30);

/// The longest wait [kBoxAskAgain] grows to.
const Duration kBoxAskAgainMax = Duration(minutes: 4);

/// How long [BoxClient] waits before trying again a backend that answered
/// it has NO box (`Invalid namespace`: release N ships the client while the
/// box is still switched off). Still retried, so a later switch-on is picked
/// up without an app restart — within this delay, or at the next
/// [BoxClient.connect] — but at 4 handshakes an hour, not 120.
const Duration kBoxAbsentRetryDelay = Duration(minutes: 15);

/// How often the box's engine.io server pings a connected socket (the
/// socket.io default; the backend sets no `pingInterval`).
const Duration kBoxPingInterval = Duration(seconds: 25);

/// A connected socket that has heard nothing from the server for this long
/// missed a ping: its transport is dead whatever socket.io reports.
const Duration kBoxSilenceLimit = Duration(seconds: 30);

/// How long the box may take to answer a frame that brings a friend a message
/// (#479). On a slow line it takes one long after the usual 15 seconds, and a
/// message given up on then goes a second time. Nothing by then: the connection
/// is replaced.
const Duration kBoxMessageAnswer = Duration(minutes: 2);

/// While a socket heard the server this lately, the box has not given it up:
/// it does so once a ping went unanswered for this long (the socket.io
/// default; the backend sets no `pingTimeout`), and sends a push for what
/// comes only then.
const Duration kBoxHeardLately = Duration(seconds: 20);

/// How long [BoxClient.checkAlive] lets a resumed page process the frames
/// its suspension held back before judging the silence: a live socket's
/// queued ping lands within it.
const Duration kBoxResumeGrace = Duration(seconds: 2);

/// The client of the box (metadata-privacy PR1.2, G3 surface A "Plain RPC";
/// contract `docs/contracts/wire.md` "The box"). Ships DARK: nothing wires it
/// into the app until PR3.1.
///
/// Rules, each one load-bearing:
///  * Every call is one event with a socket.io ACK; the ack IS the answer
///    ([BoxOk] / [BoxRefused]). No answer is [BoxUnknown], never a refusal.
///  * NEVER emit while disconnected: socket.io would park the frame in its
///    `sendBuffer` and send it on the next connection, carrying a signature
///    bound to the dead socket id. Offline answers [BoxUnknownReason.offline]
///    with nothing emitted.
///  * socket.io never fails a pending ack when the connection closes, so this
///    client does: every call in flight answers
///    [BoxUnknownReason.disconnected] the moment the socket drops.
///  * Every connection re-signs `subscribe` for the WHOLE set over its own id,
///    in chunks of [kBoxSubscribeMax]; [BoxState.ready] only once every chunk
///    has answered. A rid refused there is gone (deleted or reaped) and is
///    reported on [lostQueues] — except `limit` (the per-socket cap, E10),
///    which stays in the set for the next connection.
///  * On a ready connection a queue without an ok is OWED, whoever subscribed
///    it: this client asks again, nobody else does (messaging program §10
///    row 26: the callers dropped a refusal, and the device looked connected
///    and got no message until its next connection).
///  * The consumer acks every [BoxDelivery] once it is durably stored — also
///    one it cannot open, or it holds one of the 16 window slots forever.
class BoxClient {
  BoxClient({
    required String baseUrl,
    BoxSigner? signer,
    Duration timeout = const Duration(seconds: 15),
    Duration mediaTimeout = const Duration(minutes: 2),
    BoxSocketFactory? socketFactory,
    http.Client? httpClient,
  }) : _baseUrl = baseUrl,
       _signer = signer ?? boxSigner,
       _timeout = timeout,
       _mediaTimeout = mediaTimeout,
       _socketFactory = socketFactory ?? IoBoxSocket.new,
       _http = httpClient ?? http.Client();

  final String _baseUrl;
  final BoxSigner _signer;
  final Duration _timeout;
  final Duration _mediaTimeout;
  final BoxSocketFactory _socketFactory;
  final http.Client _http;
  final ChatReconnectManager _reconnect = ChatReconnectManager(
    requiresToken: false,
  );

  final StreamController<BoxState> _states =
      StreamController<BoxState>.broadcast(sync: true);
  final StreamController<BoxDelivery> _deliveries =
      StreamController<BoxDelivery>.broadcast(sync: true);
  final StreamController<BoxRefusal> _lost =
      StreamController<BoxRefusal>.broadcast(sync: true);

  /// The resubscribe set: base64url rid → how to prove it.
  final Map<String, BoxQueueAuth> _set = <String, BoxQueueAuth>{};

  /// What became of each queue of [_set] on the connection that is up, by
  /// rid; one that is missing here is owed a question ([_askOwed]). Goes with
  /// the connection: the next one re-signs the whole set.
  final Map<String, _Asked> _asked = <String, _Asked>{};

  /// Runs from a question without an ok to the next one ([_askLater]);
  /// meanwhile no `subscribe` goes out on this connection.
  Timer? _askTimer;

  /// How long the next [_askTimer] runs when the box names no time.
  Duration _nextWait = kBoxAskAgain;

  /// When the last `subscribe` went out, on any connection ([wake]).
  DateTime? _askedAt;

  /// The questions without an ok since the last ok have their line in the
  /// durable log.
  bool _missLogged = false;

  /// [forgetAll] ran: this client subscribes nothing any more.
  bool _retired = false;
  final Set<_Pending> _pending = <_Pending>{};
  BoxSocket? _socket;
  bool _wanted = false;
  BoxState _state = BoxState.offline;

  /// The pending [checkAlive] judgement, if any.
  Timer? _aliveCheck;

  /// Issue #206: while held, no `subscribe` goes out — neither a fresh
  /// connection's re-signing of the set nor a new [subscribe] — so a device
  /// revoked while it was away takes nothing from its queues before the
  /// account socket's connect gate tells it. The transport, its backoff and
  /// every other call run as usual, and a connection that stayed up keeps
  /// what it already subscribed. [releaseSubscribes] asks for what is owed.
  bool _subscribesHeld = false;

  /// A connection that came up while held: it re-signs the set, and turns
  /// [BoxState.ready], at [releaseSubscribes].
  BoxSocket? _heldConnection;

  /// Issue #206: a LOST connection holds the subscribes too, so the next one
  /// re-signs the set only once its owner confirmed the session again — the
  /// account socket may still claim connected while dead, its device revoked
  /// meanwhile. Off by default (a client that follows no account session).
  bool holdOnLoss = false;

  /// Called when a connection came up while the subscribes are held; the
  /// owner answers with [releaseSubscribes] once the session is confirmed.
  void Function()? onHeldConnection;

  /// Called when the box answered a `subscribe` ok: [follows] may have changed.
  void Function()? onSubscribeAnswered;

  Stream<BoxState> get states => _states.stream;
  BoxState get state => _state;

  /// Whether a frame can leave now: the socket stands, its queues followed
  /// already ([BoxState.ready]) or not yet.
  bool get connected => _socket?.connected ?? false;

  /// How many connections there were, this one included.
  int get connection => _connection;
  int _connection = 0;
  Stream<BoxDelivery> get deliveries => _deliveries.stream;
  Stream<BoxRefusal> get lostQueues => _lost.stream;

  /// Whether the box pushes all it holds for this device to this end now: the
  /// connection was heard within [kBoxHeardLately], and no queue waits for an
  /// answer or is owed a question.
  bool get followsAll {
    final heard = _socket?.lastHeardAt;
    return heard != null &&
        clock.now().difference(heard) < kBoxHeardLately &&
        _set.keys.every((rid) {
          final asked = _asked[rid];
          return asked == _Asked.followed || asked == _Asked.capped;
        });
  }

  /// The rids a reconnect re-subscribes.
  Iterable<Uint8List> get subscribed => _set.values.map((q) => q.rid);

  /// Starts (or keeps) a connection; reconnects with backoff until [close].
  void connect() {
    _wanted = true;
    _reconnect
      ..intentionalDisconnect = false
      ..resetAttempts()
      ..cancel();
    if (_socket == null) _open();
  }

  /// The line is good again: a connection that waits for its next try is
  /// opened now, not after up to 30 s in which nothing is sent and nothing
  /// arrives (messaging program §10 row 54). Not within [kBoxAskAgain] of the
  /// last `subscribe`: on a line that keeps breaking every wake costs one, and
  /// the box takes 60 per address in 15 minutes, then none for the rest of
  /// them. The backoff still runs there, and it goes on where it was when the
  /// connection opened here fails.
  void wake() {
    final asked = _askedAt;
    if (!_wanted || _socket != null) return;
    if (asked != null && clock.now().difference(asked) < kBoxAskAgain) return;
    _open();
  }

  /// The app came back from the background (`ConnectionProvider
  /// .ensureReconnectIfNeeded`): replace the connection only if it is DEAD.
  /// A suspended app (an iOS PWA above all) can hold a transport that
  /// socket.io reports connected until its own ping timeout — every call on
  /// it waits out the timeout and fails, and the box hands every message
  /// stored meanwhile to that socket instead of a push. The server pings
  /// every [kBoxPingInterval], so once the page had [kBoxResumeGrace] to
  /// read what its suspension held back, a socket that heard nothing since
  /// the resume and nothing for [kBoxSilenceLimit] is replaced; one silent
  /// for less is judged again when that limit is reached. A live socket is
  /// never touched: the box sees no extra connection and no `subscribe` is
  /// spent (decision 76 rejected cycling the socket on every switch).
  /// Nothing after [close], or while no connection claims to be up (the
  /// reconnect backoff owns that case).
  void checkAlive() {
    _aliveCheck?.cancel();
    final socket = _socket;
    if (!_wanted || socket == null || !socket.connected) return;
    final resumedAt = clock.now();
    void judge() {
      _aliveCheck = null;
      if (!identical(_socket, socket) || !socket.connected) return;
      final heard = socket.lastHeardAt;
      if (heard != null && !heard.isBefore(resumedAt)) return;
      final silent = heard == null
          ? kBoxSilenceLimit
          : clock.now().difference(heard);
      if (silent < kBoxSilenceLimit) {
        _aliveCheck = Timer(kBoxSilenceLimit - silent, judge);
        return;
      }
      E2eDiagLog.add('BOX_SOCKET_DEAD', {'silentS': silent.inSeconds});
      _reconnect
        ..resetAttempts()
        ..cancel();
      if (holdOnLoss) _subscribesHeld = true;
      _drop();
      _open();
    }

    _aliveCheck = Timer(kBoxResumeGrace, judge);
  }

  /// Another page of this browser that followed the same queues is gone. The
  /// box serves the newest subscriber alone and tells nobody when that one
  /// leaves: ask for the whole set again, over the connection that stands. A
  /// connection still coming up does so by itself.
  void takeOver() {
    _asked.clear();
    _askOwed();
  }

  /// Drops the connection and stops reconnecting. The subscribe set is kept:
  /// the next [connect] re-subscribes it.
  void close() {
    _wanted = false;
    _reconnect
      ..intentionalDisconnect = true
      ..cancel();
    _drop();
  }

  /// Holds every `subscribe` until [releaseSubscribes] (issue #206).
  void holdSubscribes() => _subscribesHeld = true;

  /// Ends the hold: a connection that came up meanwhile re-signs the whole
  /// set; one that stayed ready asks for what is owed.
  void releaseSubscribes() {
    if (!_subscribesHeld) return;
    _subscribesHeld = false;
    final waiting = _heldConnection;
    _heldConnection = null;
    if (waiting != null) {
      unawaited(_resubscribe(waiting));
    } else {
      _askOwed();
    }
  }

  /// [close], then releases the streams and the HTTP client.
  void dispose() {
    close();
    _http.close();
    unawaited(_states.close());
    unawaited(_deliveries.close());
    unawaited(_lost.close());
  }

  void _open() {
    final socket = _socketFactory('$_baseUrl/box');
    _socket = socket;
    _setState(BoxState.connecting);
    socket
      ..onConnect(() {
        if (!identical(_socket, socket)) return;
        _connection++;
        if (_subscribesHeld) {
          _heldConnection = socket;
          onHeldConnection?.call();
          return;
        }
        unawaited(_resubscribe(socket));
      })
      ..onDisconnect(() {
        if (identical(_socket, socket)) _lostConnection();
      })
      ..onConnectError((error) {
        if (!identical(_socket, socket)) return;
        _lostConnection(boxAbsent: _namespaceMissing(error));
      })
      ..onMsg((data) {
        if (identical(_socket, socket)) _onMsg(data);
      })
      ..connect();
  }

  /// Fails every call in flight and forgets the socket. Detached BEFORE
  /// disposal: disposing a connected socket fires its own `disconnect`
  /// synchronously, which must not read as a lost connection.
  void _drop() {
    _aliveCheck?.cancel();
    _aliveCheck = null;
    final socket = _socket;
    _socket = null;
    _heldConnection = null;
    _stopAsking();
    _asked.clear();
    for (final pending in _pending.toList()) {
      _settle(pending, const BoxUnknown(BoxUnknownReason.disconnected));
    }
    socket?.dispose();
    _setState(BoxState.offline);
  }

  /// socket.io's CONNECT_ERROR for a namespace the server does not serve —
  /// the backend runs with the box switched off.
  static bool _namespaceMissing(Object? error) =>
      error is Map && error['message'] == 'Invalid namespace';

  /// [boxAbsent]: the backend has no box at all, so the fast attempts would
  /// only open a WebSocket every few seconds for nothing; it is tried again
  /// after [kBoxAbsentRetryDelay] instead.
  void _lostConnection({bool boxAbsent = false}) {
    if (holdOnLoss) _subscribesHeld = true;
    _drop();
    if (!_wanted) return;
    void reopen() {
      if (_wanted && _socket == null) _open();
    }

    if (boxAbsent) {
      _reconnect.scheduleReconnectAfter(kBoxAbsentRetryDelay, reopen);
      return;
    }
    // The shared manager stops after `reconnectMaxAttempts`; the box must
    // not ([connect]'s contract: "until close"). Past the fast attempts it
    // keeps retrying at the manager's ceiling: [wake] comes only with the
    // account socket, which may never have gone (device-found 2026-09-24: a
    // 195 s backend restart left the app with no box).
    if (!_reconnect.onDisconnect(reopen, (_) {})) {
      _reconnect.scheduleReconnectAfter(AppConstants.reconnectMaxDelay, reopen);
    }
  }

  /// A fresh connection: re-sign the whole set over its id. Any chunk that
  /// does not answer [BoxOk] drops the connection, and the reconnect backoff
  /// tries again. A hold that began meanwhile keeps it for the release.
  Future<void> _resubscribe(BoxSocket socket) async {
    final result = await _ask(_set.keys.toList(), _lost.add);
    if (!identical(_socket, socket)) return;
    switch (result) {
      case BoxOk():
        _reconnect.resetAttempts();
        _setState(BoxState.ready);
        // What was subscribed meanwhile, under a hold.
        _askOwed();
      case BoxUnknown(reason: BoxUnknownReason.offline) when _subscribesHeld:
        // The hold began before the set went out (issue #206): the release
        // sends it.
        _heldConnection = socket;
      case BoxRefused() || BoxUnknown():
        _lostConnection();
    }
  }

  /// Asks for every owed queue in one question. Nothing while [_askTimer] runs
  /// or before the connection is ready: the timer and [_resubscribe] each come
  /// back here, and so does the release of a hold, under which [_ask] sends
  /// nothing.
  void _askOwed() {
    if (_askTimer != null || _state != BoxState.ready) return;
    final owed = [
      for (final rid in _set.keys)
        if (!_asked.containsKey(rid)) rid,
    ];
    if (owed.isNotEmpty) unawaited(_ask(owed, _lost.add));
  }

  /// Asks for what is owed once the box may be asked again: after
  /// [retryAfter] when it named a time, else after [_nextWait]. A wait that
  /// runs already is changed only by a time the box names. [why] is for the
  /// log. Before the connection is ready there is no wait: [_resubscribe]
  /// ends it or asks.
  void _askLater(String why, Duration? retryAfter) {
    if (_state != BoxState.ready) return;
    final named = retryAfter != null && retryAfter > Duration.zero;
    if (!named && _askTimer != null) return;
    final wait = named ? retryAfter : _nextWait;
    if (!named) {
      final doubled = _nextWait * 2;
      _nextWait = doubled < kBoxAskAgainMax ? doubled : kBoxAskAgainMax;
    }
    _askTimer?.cancel();
    _askTimer = Timer(wait, () {
      _askTimer = null;
      _askOwed();
    });
    final data = {
      'queues': _set.keys.where((r) => _asked[r] != _Asked.followed).length,
      'code': why,
      'waitS': wait.inSeconds,
    };
    // Durable once per row of misses: the person restarts a device that gets
    // no messages, and the ring goes with it. The repeats of a long outage
    // would push everything else out.
    if (_missLogged) {
      E2eDiagLog.add('BOX_SUBSCRIBE_OWED', data);
    } else {
      _missLogged = true;
      E2ePersistentDiag.record('BOX_SUBSCRIBE_OWED', data);
    }
  }

  void _stopAsking() {
    _askTimer?.cancel();
    _askTimer = null;
  }

  void _setState(BoxState next) {
    if (_state == next) return;
    _state = next;
    if (!_states.isClosed) _states.add(next);
  }

  void _onMsg(Object? data) {
    if (data is! Map) return;
    final rid = boxB64Decode(data['rid'], kBoxRidBytes);
    final id = boxB64Decode(data['id'], kBoxMsgIdBytes);
    final blob = boxB64Decode(data['blob'], kBoxBlobBytes);
    // Unreadable is unackable (no valid id): nothing to hand on.
    if (rid == null || id == null || blob == null) return;
    if (!_deliveries.isClosed) {
      _deliveries.add(BoxDelivery(rid: rid, id: id, blob: blob));
    }
  }

  void _settle(_Pending pending, BoxResult<Map<String, Object?>> result) {
    if (!_pending.remove(pending)) return;
    pending.timer?.cancel();
    pending.completer.complete(result);
  }

  /// One event, one ack. [frame] is built from the id of the socket it goes
  /// out on; null sends nothing after all and answers offline. Signing is
  /// asynchronous, so the socket is checked again once the frame is built: a
  /// frame signed over an id that is gone never goes out. The answer is waited
  /// for as long as usual, or [within], after which the connection is replaced.
  Future<BoxResult<Map<String, Object?>>> _call(
    String event,
    FutureOr<Map<String, Object?>?> Function(String sockId) frame, {
    Duration? within,
  }) async {
    final socket = _socket;
    final sockId = socket?.id;
    if (socket == null || !socket.connected || sockId == null) {
      return const BoxUnknown(BoxUnknownReason.offline);
    }
    final built = frame(sockId);
    final body = built is Future<Map<String, Object?>?> ? await built : built;
    if (!identical(_socket, socket) ||
        !socket.connected ||
        socket.id != sockId) {
      return const BoxUnknown(BoxUnknownReason.disconnected);
    }
    if (body == null) return const BoxUnknown(BoxUnknownReason.offline);
    final pending = _Pending();
    _pending.add(pending);
    pending.timer = Timer(within ?? _timeout, () {
      _settle(pending, const BoxUnknown(BoxUnknownReason.timeout));
      if (within != null && identical(_socket, socket)) _lostConnection();
    });
    socket.emitWithAck(
      event,
      body,
      (answer) => _settle(pending, _readAnswer(answer)),
    );
    return pending.completer.future;
  }

  static BoxResult<Map<String, Object?>> _readAnswer(Object? answer) {
    if (answer is! Map) return const BoxUnknown(BoxUnknownReason.malformed);
    final map = Map<String, Object?>.from(answer);
    if (map['ok'] == true) return BoxOk(map);
    if (map['ok'] != false) return const BoxUnknown(BoxUnknownReason.malformed);
    final retryMs = map['retryAfterMs'];
    return BoxRefused(
      BoxCode.parse(map['code']),
      retryAfter: retryMs is int ? Duration(milliseconds: retryMs) : null,
    );
  }

  Future<String> _sig(
    BoxAuthKey key,
    BoxSignedVerb verb,
    String sockId,
    List<int> fields,
  ) async =>
      boxB64(await _signer.sign(key, boxSignedMessage(verb, sockId, fields)));

  /// Creates a queue owned by [key]. Idempotent per key: a retry after a lost
  /// answer gets the same address back, so retry with the SAME key.
  Future<BoxResult<QueueAddress>> createQueue(
    QueueKind kind,
    BoxAuthKey key,
  ) async {
    final result = await _call(
      'createQueue',
      (sockId) async => {
        'v': 1,
        'kind': kind.name,
        'authPub': boxB64(key.publicKey),
        'sig': await _sig(
          key,
          BoxSignedVerb.createQueue,
          sockId,
          createQueueFields(kind, key.publicKey),
        ),
      },
    );
    return switch (result) {
      BoxOk(:final value) => _address(value),
      BoxRefused(:final code, :final retryAfter) => BoxRefused(
        code,
        retryAfter: retryAfter,
      ),
      BoxUnknown(:final reason) => BoxUnknown(reason),
    };
  }

  static BoxResult<QueueAddress> _address(Map<String, Object?> answer) {
    final rid = boxB64Decode(answer['rid'], kBoxRidBytes);
    final sid = boxB64Decode(answer['sid'], kBoxSidBytes);
    final nid = boxB64Decode(answer['nid'], kBoxNidBytes);
    if (rid == null || sid == null || nid == null) {
      return const BoxUnknown(BoxUnknownReason.malformed);
    }
    return BoxOk(QueueAddress(rid: rid, sid: sid, nid: nid));
  }

  /// Stores one sealed [blob] in the queue [sid] addresses. Unsigned: the sid
  /// is the bearer credential. An unknown or deleted sid ALSO answers
  /// [BoxOk] (the box has no block oracle). [mode] adds the frame's `mode`
  /// (decision 61); without it the frame is today's. [message]: it brings a
  /// friend a message ([kBoxMessageAnswer]).
  Future<BoxResult<void>> send(
    Uint8List sid,
    Uint8List blob, {
    BoxSendMode? mode,
    bool message = false,
  }) async {
    _requireLength(sid, kBoxSidBytes, 'sid');
    _requireLength(blob, kBoxBlobBytes, 'blob');
    final result = await _call(
      'send',
      (_) => {
        'v': 1,
        'sid': boxB64(sid),
        'blob': boxB64(blob),
        'mode': ?mode?.wire,
      },
      within: message ? kBoxMessageAnswer : null,
    );
    return _void(result);
  }

  /// Adds [queues] to the resubscribe set and subscribes them now. The answer
  /// lists the rids the box refused; those are gone and leave the set —
  /// except `limit` (the per-socket cap), which is neither listed nor
  /// dropped. After any other answer the queues are owed and this client asks
  /// again, so no caller has to. Offline says that nothing was asked yet: there
  /// is no connection, subscribes are held ([holdSubscribes]), or the wait
  /// after an earlier question still runs. The next connection, the release or
  /// the end of the wait asks. After [forgetAll] nothing is added or asked.
  Future<BoxResult<List<BoxRefusal>>> subscribe(
    Iterable<BoxQueueAuth> queues,
  ) async {
    if (_retired) return const BoxUnknown(BoxUnknownReason.offline);
    final rids = <String>[];
    for (final q in queues) {
      _requireLength(q.rid, kBoxRidBytes, 'rid');
      final rid = boxB64(q.rid);
      _set[rid] = q;
      rids.add(rid);
    }
    if (_subscribesHeld || _askTimer != null) {
      return const BoxUnknown(BoxUnknownReason.offline);
    }
    return _ask(rids);
  }

  /// Whether the box pushes the messages of [rid] (as the contact record
  /// spells it) to the connection that is up. A new queue it never followed is
  /// not claimed either: it is reaped within a day, so its address must not be
  /// handed out.
  bool follows(String rid) => _asked[rid] == _Asked.followed;

  /// One question for the queues [rids] of the set, [kBoxSubscribeMax] to a
  /// frame, up to the first frame that is not answered [BoxOk]. A queue the
  /// box refuses is gone: it leaves the set and is named in the answer, and to
  /// [gone] for a question no caller waits for. One without an ok is owed
  /// again, and [_askLater] sees to it if the box was reached at all.
  Future<BoxResult<List<BoxRefusal>>> _ask(
    List<String> rids, [
    void Function(BoxRefusal refusal)? gone,
  ]) async {
    final socket = _socket;
    final refused = <BoxRefusal>[];
    for (final rid in rids) {
      _asked.putIfAbsent(rid, () => _Asked.waiting);
    }
    for (var start = 0; start < rids.length; start += kBoxSubscribeMax) {
      final chunk = rids.sublist(
        start,
        min(start + kBoxSubscribeMax, rids.length),
      );
      final answer = await _call(
        'subscribe',
        (sockId) async {
          // Started together: WebCrypto signs them in parallel, a phone in one
          // or two runs on another thread, the web's fallback one per
          // event-loop turn (see [BoxSigner]).
          final sigs = await Future.wait([
            for (final rid in chunk)
              if (_set[rid] case final q?)
                _sig(
                  q.key,
                  BoxSignedVerb.subscribe,
                  sockId,
                  q.rid,
                ).then((sig) => (rid: rid, sig: sig)),
          ]);
          // Asked last, for what the signing took: nothing goes out under a
          // hold (issue #206), and no queue that was forgotten is named, so a
          // device revoked meanwhile asks for none.
          if (_subscribesHeld) return null;
          final subs = [
            for (final (:rid, :sig) in sigs)
              if (_set.containsKey(rid)) {'rid': rid, 'sig': sig},
          ];
          if (subs.isEmpty) return null;
          _askedAt = clock.now();
          return {'v': 1, 'subs': subs};
        },
      );
      // That connection is gone, and what it knew went with it ([_drop]).
      if (!identical(_socket, socket)) {
        return const BoxUnknown(BoxUnknownReason.disconnected);
      }
      // All of it was forgotten: whatever the answer is, nobody waits for it.
      if (!chunk.any(_set.containsKey)) continue;
      final result = _refusedIn(answer);
      switch (result) {
        case BoxOk(value: final answered):
          _nextWait = kBoxAskAgain;
          _missLogged = false;
          for (final rid in chunk) {
            _know(rid, _Asked.followed);
          }
          for (final refusal in answered) {
            // Over the per-socket cap (E10) the queue is still ours: it stays
            // in the set for the next connection and is never reported, since
            // every caller reads a refusal as "gone" and would drop it.
            if (refusal.code == BoxCode.limit) {
              _know(boxB64(refusal.rid), _Asked.capped);
              continue;
            }
            forget(refusal.rid);
            refused.add(refusal);
            gone?.call(refusal);
          }
          onSubscribeAnswered?.call();
        case BoxRefused(:final code, :final retryAfter):
          _owe(rids);
          _askLater(code.wire, retryAfter);
          return result;
        case BoxUnknown(:final reason):
          _owe(rids);
          // Offline, nothing went out: the next connection or the release of
          // the hold asks. A lost connection is about to say so itself.
          if (reason == BoxUnknownReason.timeout ||
              reason == BoxUnknownReason.malformed) {
            _askLater(reason.name, null);
          }
          return result;
      }
    }
    return BoxOk(refused);
  }

  /// Notes what the box said about [rid], unless it was forgotten meanwhile.
  void _know(String rid, _Asked asked) {
    if (_set.containsKey(rid)) _asked[rid] = asked;
  }

  /// Every one of [rids] that still waits for an answer is owed again.
  void _owe(List<String> rids) {
    for (final rid in rids) {
      if (_asked[rid] == _Asked.waiting) _asked.remove(rid);
    }
  }

  /// The rids a `subscribe` [answer] refuses one by one.
  static BoxResult<List<BoxRefusal>> _refusedIn(
    BoxResult<Map<String, Object?>> answer,
  ) {
    switch (answer) {
      case BoxRefused(:final code, :final retryAfter):
        return BoxRefused(code, retryAfter: retryAfter);
      case BoxUnknown(:final reason):
        return BoxUnknown(reason);
      case BoxOk(:final value):
        final entries = value['refused'];
        if (entries is! List) {
          return const BoxUnknown(BoxUnknownReason.malformed);
        }
        final refused = <BoxRefusal>[];
        for (final entry in entries) {
          final rid = entry is Map
              ? boxB64Decode(entry['rid'], kBoxRidBytes)
              : null;
          if (rid == null) return const BoxUnknown(BoxUnknownReason.malformed);
          final code = BoxCode.parse((entry as Map)['code']);
          refused.add(BoxRefusal(rid: rid, code: code));
        }
        return BoxOk(refused);
    }
  }

  /// Drops [rid] from the resubscribe set: nothing asks for it any more.
  /// Local only.
  void forget(Uint8List rid) {
    final key = boxB64(rid);
    _set.remove(key);
    _asked.remove(key);
  }

  /// Empties the resubscribe set for good, on a device that was revoked
  /// (issue #205): no connection and no release of a hold subscribes a queue
  /// any more, nor does a [subscribe] that was still on its way. Local only —
  /// a live subscription stays until the queue is deleted.
  void forgetAll() {
    _retired = true;
    _set.clear();
    _asked.clear();
    _stopAsking();
  }

  /// How this client proves [rid] — held for every queue it subscribed —
  /// or null. Lets a reader ack a delivery on a queue its owner record no
  /// longer holds, so it does not keep one of the 16 window slots.
  BoxQueueAuth? authFor(Uint8List rid) => _set[boxB64(rid)];

  /// Deletes delivered message [id] from [queue]. Acking a gone id is ok.
  Future<BoxResult<void>> ack(BoxQueueAuth queue, Uint8List id) async {
    _requireLength(id, kBoxMsgIdBytes, 'id');
    final result = await _call(
      'ack',
      (sockId) async => {
        'v': 1,
        'rid': boxB64(queue.rid),
        'id': boxB64(id),
        'sig': await _sig(
          queue.key,
          BoxSignedVerb.ack,
          sockId,
          ackFields(queue.rid, id),
        ),
      },
    );
    return _void(result);
  }

  /// Deletes [queue] with its messages and notifier, and forgets it. The box
  /// answers a repeat — a queue already gone — `auth_failed` (an `ok` there
  /// would be an existence oracle), so that answer IS success here.
  Future<BoxResult<void>> deleteQueue(BoxQueueAuth queue) async {
    final result = await _call(
      'deleteQueue',
      (sockId) async => {
        'v': 1,
        'rid': boxB64(queue.rid),
        'sig': await _sig(
          queue.key,
          BoxSignedVerb.deleteQueue,
          sockId,
          queue.rid,
        ),
      },
    );
    if (result case BoxOk() || BoxRefused(code: BoxCode.authFailed)) {
      forget(queue.rid);
      return const BoxOk(null);
    }
    return _void(result);
  }

  /// Notifier step 1: the box pushes a challenge code to [token] and stores
  /// nothing durable. Unsigned and names no queue: one code proves the token
  /// for every queue (owner decision 34).
  Future<BoxResult<void>> challengeNotifier(
    NotifierPlatform platform,
    String token,
  ) async {
    final result = await _call(
      'registerNotifier',
      (_) async => {'v': 1, 'platform': platform.name, 'token': token},
    );
    return switch (result) {
      BoxOk(:final value) when value['state'] == 'challenged' => const BoxOk(
        null,
      ),
      BoxOk() => const BoxUnknown(BoxUnknownReason.malformed),
      BoxRefused(:final code, :final retryAfter) => BoxRefused(
        code,
        retryAfter: retryAfter,
      ),
      BoxUnknown(:final reason) => BoxUnknown(reason),
    };
  }

  /// Notifier step 2: the [code] the push delivered activates every queue in
  /// [queues] (at most [kBoxNotifierBatchMax]), each entry signed by its own
  /// queue key. A code the box never pushed refuses the whole frame
  /// (`auth_failed`); otherwise the answer lists the nids refused alone (the
  /// queue is gone), and every other one is active.
  Future<BoxResult<List<Uint8List>>> activateNotifiers(
    Uint8List code,
    List<({BoxQueueAuth queue, Uint8List nid})> queues,
  ) async {
    _requireLength(code, kBoxCodeBytes, 'code');
    if (queues.isEmpty || queues.length > kBoxNotifierBatchMax) {
      throw ArgumentError.value(queues.length, 'queues', 'not 1..256');
    }
    for (final q in queues) {
      _requireLength(q.nid, kBoxNidBytes, 'nid');
    }
    final result = await _call('registerNotifier', (sockId) async {
      final sigs = await Future.wait([
        for (final q in queues)
          _sig(
            q.queue.key,
            BoxSignedVerb.registerNotifier,
            sockId,
            notifierActivateFields(q.nid, code),
          ),
      ]);
      return {
        'v': 1,
        'code': boxB64(code),
        'queues': [
          for (var i = 0; i < queues.length; i++)
            {'nid': boxB64(queues[i].nid), 'sig': sigs[i]},
        ],
      };
    });
    switch (result) {
      case BoxOk(:final value):
        final entries = value['refused'];
        if (entries is! List) {
          return const BoxUnknown(BoxUnknownReason.malformed);
        }
        final refused = <Uint8List>[];
        for (final entry in entries) {
          final nid = entry is Map
              ? boxB64Decode(entry['nid'], kBoxNidBytes)
              : null;
          if (nid == null) return const BoxUnknown(BoxUnknownReason.malformed);
          refused.add(nid);
        }
        return BoxOk(refused);
      case BoxRefused(:final code, :final retryAfter):
        return BoxRefused(code, retryAfter: retryAfter);
      case BoxUnknown(:final reason):
        return BoxUnknown(reason);
    }
  }

  static BoxResult<void> _void(BoxResult<Map<String, Object?>> result) =>
      switch (result) {
        BoxOk() => const BoxOk(null),
        BoxRefused(:final code, :final retryAfter) => BoxRefused(
          code,
          retryAfter: retryAfter,
        ),
        BoxUnknown(:final reason) => BoxUnknown(reason),
      };

  static void _requireLength(Uint8List bytes, int length, String name) {
    if (bytes.length != length) {
      throw ArgumentError.value(bytes.length, name, 'must be $length bytes');
    }
  }

  /// Uploads [body] (already encrypted and padded to a ladder rung) against
  /// the queue [sid] addresses; its daily budget pays for it. The sid rides
  /// a header, never the URL. An unknown sid still answers an id the box
  /// never stored (no dead-sid oracle).
  Future<BoxResult<BoxMediaRef>> uploadMedia(
    Uint8List sid,
    Uint8List body,
  ) async {
    _requireLength(sid, kBoxSidBytes, 'sid');
    if (!kBoxMediaLadder.contains(body.length)) {
      throw ArgumentError.value(body.length, 'body', 'not a ladder size');
    }
    // Plan D3: only the hash leaves the device now; the secret itself is
    // presented once, by the delete.
    final rng = Random.secure();
    final secret = Uint8List.fromList(
      List<int>.generate(kBoxMediaDeleteSecretBytes, (_) => rng.nextInt(256)),
    );
    final http.Response res;
    try {
      res = await _http
          .post(
            Uri.parse('$_baseUrl/box/media'),
            headers: {
              'Box-Sid': boxB64(sid),
              'Box-Delete-Hash': boxB64(sha256.convert(secret).bytes),
              'Content-Type': 'application/octet-stream',
            },
            body: body,
          )
          .timeout(_mediaTimeout);
    } on TimeoutException {
      return const BoxUnknown(BoxUnknownReason.timeout);
    } on Object {
      return const BoxUnknown(BoxUnknownReason.offline);
    }
    if (res.statusCode == 201) {
      final json = _jsonMap(res.body);
      final id = boxB64Decode(json?['id'], kBoxMediaIdBytes);
      final bucket = json?['bucket'];
      final expiresAt = DateTime.tryParse('${json?['expiresAt']}');
      if (id == null || bucket is! String || expiresAt == null) {
        return const BoxUnknown(BoxUnknownReason.malformed);
      }
      return BoxOk(
        BoxMediaRef(
          id: id,
          bucket: bucket,
          expiresAt: expiresAt,
          deleteSecret: secret,
        ),
      );
    }
    return _httpRefusal(res);
  }

  /// The stored body of media [id]; [BoxCode.notFound] once it expired (or
  /// never existed — the box does not say which).
  Future<BoxResult<Uint8List>> downloadMedia(Uint8List id) async {
    _requireLength(id, kBoxMediaIdBytes, 'id');
    final http.Response res;
    try {
      res = await _http
          .get(Uri.parse('$_baseUrl/box/media/${boxB64(id)}'))
          .timeout(_mediaTimeout);
    } on TimeoutException {
      return const BoxUnknown(BoxUnknownReason.timeout);
    } on Object {
      return const BoxUnknown(BoxUnknownReason.offline);
    }
    if (res.statusCode == 200) return BoxOk(res.bodyBytes);
    if (res.statusCode == 404) return const BoxRefused(BoxCode.notFound);
    return _httpRefusal(res);
  }

  /// Deletes media [id] with the [secret] its upload registered (plan D3):
  /// ok once the box removed it; [BoxCode.notFound] when it is gone already,
  /// was never ours to delete, or the secret is wrong (the box does not say
  /// which).
  Future<BoxResult<void>> deleteMedia(Uint8List id, Uint8List secret) async {
    _requireLength(id, kBoxMediaIdBytes, 'id');
    _requireLength(secret, kBoxMediaDeleteSecretBytes, 'secret');
    final http.Response res;
    try {
      res = await _http
          .delete(
            Uri.parse('$_baseUrl/box/media/${boxB64(id)}'),
            headers: {'Box-Delete-Secret': boxB64(secret)},
          )
          .timeout(_mediaTimeout);
    } on TimeoutException {
      return const BoxUnknown(BoxUnknownReason.timeout);
    } on Object {
      return const BoxUnknown(BoxUnknownReason.offline);
    }
    if (res.statusCode == 204) return const BoxOk(null);
    if (res.statusCode == 404) return const BoxRefused(BoxCode.notFound);
    return _httpRefusal(res);
  }

  static BoxResult<T> _httpRefusal<T>(http.Response res) {
    final json = _jsonMap(res.body);
    final retryMs = json?['retryAfterMs'];
    final retryAfter = retryMs is int ? Duration(milliseconds: retryMs) : null;
    return switch (res.statusCode) {
      413 => const BoxRefused(BoxCode.badSize),
      429 => BoxRefused(BoxCode.parse(json?['error']), retryAfter: retryAfter),
      // 5xx and anything unexpected: the upload may or may not have landed.
      _ => const BoxUnknown(BoxUnknownReason.malformed),
    };
  }

  static Map<String, Object?>? _jsonMap(String body) {
    try {
      final decoded = jsonDecode(body);
      return decoded is Map ? Map<String, Object?>.from(decoded) : null;
    } on FormatException {
      return null;
    }
  }
}

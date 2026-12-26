import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:ed25519_edwards/ed25519_edwards.dart' as ed;
import 'package:fake_async/fake_async.dart';
import 'package:fireplace/services/box/box_client.dart';
import 'package:fireplace/services/box/box_signer.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/utils/e2e_persistent_diag.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../../support/box_fakes.dart';

const _signer = Ed25519BoxSigner();

/// Signs only once [gate] completes: a signature still being made while the
/// connection changes. A test may put another gate up for the next one.
class _GatedSigner implements BoxSigner {
  Completer<void> gate = Completer<void>();

  @override
  BoxAuthKey mint() => _signer.mint();

  @override
  Future<Uint8List> sign(BoxAuthKey key, List<int> message) async {
    await gate.future;
    return _signer.sign(key, message);
  }
}

Uint8List _bytes(int length, int fill) =>
    Uint8List(length)..fillRange(0, length, fill);

/// A queue whose rid is [n] repeated (n < 256), with its own key.
BoxQueueAuth _queue(int n) =>
    BoxQueueAuth(rid: _bytes(kBoxRidBytes, n), key: _signer.mint());

bool _verifies(
  BoxAuthKey key,
  BoxSignedVerb verb,
  String sockId,
  List<int> fields,
  Object? sig,
) => ed.verify(
  ed.PublicKey(key.publicKey),
  boxSignedMessage(verb, sockId, fields),
  boxB64Decode(sig, kBoxSigBytes)!,
);

Map<String, Object?> _ok([Map<String, Object?> extra = const {}]) => {
  'ok': true,
  ...extra,
};

Map<String, Object?> _subscribed([List<Uint8List> refused = const []]) => _ok({
  'refused': [
    for (final rid in refused) {'rid': boxB64(rid), 'code': 'auth_failed'},
  ],
});

/// Just past a timer's deadline.
const Duration _tick = Duration(milliseconds: 1);

void main() {
  late FakeBoxSockets sockets;

  BoxClient client({http.Client? httpClient, BoxSigner signer = _signer}) =>
      BoxClient(
        baseUrl: 'http://box.test',
        signer: signer,
        socketFactory: sockets.call,
        httpClient: httpClient,
      );

  setUp(() => sockets = FakeBoxSockets());

  test(
    'offline, a call emits nothing and answers offline — never a refusal',
    () async {
      final box = client();
      final key = _signer.mint();
      expect(
        await box.createQueue(QueueKind.normal, key),
        isA<BoxUnknown<QueueAddress>>().having(
          (u) => u.reason,
          'reason',
          BoxUnknownReason.offline,
        ),
      );

      box.connect();
      final socket = sockets.last;
      expect(socket.url, 'http://box.test/box');
      expect(box.state, BoxState.connecting);
      // Connecting is not connected: socket.io would buffer this frame and
      // send it later under a signature bound to no live socket id.
      expect(
        await box.createQueue(QueueKind.normal, key),
        isA<BoxUnknown<QueueAddress>>(),
      );
      expect(socket.emitted, isEmpty);
    },
  );

  test(
    'signs every command over the id of the socket it goes out on',
    () async {
      final box = client()..connect();
      final first = sockets.last..serverConnect('S1');
      final key = _signer.mint();
      final address = {
        'rid': boxB64(_bytes(32, 1)),
        'sid': boxB64(_bytes(32, 2)),
        'nid': boxB64(_bytes(16, 3)),
      };
      sockets.respond = (_, f) =>
          f.event == 'createQueue' ? _ok(address) : null;

      final created = await box.createQueue(QueueKind.request, key);
      final frame = first.emitted.single.frame;
      expect(frame.keys.toSet(), {'v', 'kind', 'authPub', 'sig'});
      expect(frame['v'], 1);
      expect(frame['kind'], 'request');
      expect(frame['authPub'], boxB64(key.publicKey));
      expect(
        _verifies(
          key,
          BoxSignedVerb.createQueue,
          'S1',
          createQueueFields(QueueKind.request, key.publicKey),
          frame['sig'],
        ),
        isTrue,
      );
      final value = (created as BoxOk<QueueAddress>).value;
      expect(value.rid, _bytes(32, 1));
      expect(value.sid, _bytes(32, 2));
      expect(value.nid, _bytes(16, 3));
    },
  );

  test(
    'a dropped connection fails every call in flight; a late answer changes nothing',
    () async {
      final box = client()..connect();
      final socket = sockets.last..serverConnect('S1');
      final sent = box.send(_bytes(32, 9), _bytes(kBoxBlobBytes, 7));
      final acked = box.ack(_queue(4), _bytes(16, 5));
      await pumpEventQueue();
      expect(socket.emitted.map((f) => f.event), ['send', 'ack']);

      socket.serverDrop();
      expect(
        await sent,
        isA<BoxUnknown<void>>().having(
          (u) => u.reason,
          'reason',
          BoxUnknownReason.disconnected,
        ),
      );
      expect(await acked, isA<BoxUnknown<void>>());
      expect(box.state, BoxState.offline);
      socket.emitted.first.answer(_ok());
    },
  );

  test(
    'a frame signed while its connection dropped never goes out, on either connection',
    () {
      fakeAsync((clock) {
        final signer = _GatedSigner();
        final box = client(signer: signer)..connect();
        final first = sockets.last..serverConnect('S1');
        clock.flushMicrotasks();
        BoxResult<void>? result;
        unawaited(box.ack(_queue(4), _bytes(16, 5)).then((r) => result = r));
        clock.flushMicrotasks();

        first.serverDrop();
        clock.elapse(const Duration(seconds: 3));
        final second = sockets.last..serverConnect('S2');
        clock.flushMicrotasks();
        expect(second, isNot(same(first)));

        // The signature over S1 is ready only now, with S2 live.
        signer.gate.complete();
        clock.flushMicrotasks();
        expect(
          result,
          isA<BoxUnknown<void>>().having(
            (u) => u.reason,
            'reason',
            BoxUnknownReason.disconnected,
          ),
        );
        expect(first.emitted, isEmpty);
        expect(second.emitted, isEmpty);
      });
    },
  );

  test('a message the box takes after 20 s on a line that lives was taken '
      '(#479)', () {
    fakeAsync((clock) {
      final box = client()..connect();
      final socket = sockets.last..serverConnect('S1');
      BoxResult<void>? result;
      unawaited(
        box
            .send(_bytes(32, 1), _bytes(kBoxBlobBytes, 1), message: true)
            .then((r) => result = r),
      );
      clock.elapse(const Duration(seconds: 20));
      socket.emitted.last.answer({'ok': true});
      clock.flushMicrotasks();
      expect(result, isA<BoxOk<void>>());
      clock.elapse(kBoxMessageAnswer);
      expect(sockets.sockets, hasLength(1), reason: 'the connection stays');
    });
  });

  test('a message nobody answers for two minutes is unknown, and the '
      'connection is replaced (#479)', () {
    fakeAsync((clock) {
      final box = client()..connect();
      sockets.last.serverConnect('S1');
      clock.flushMicrotasks();
      final before = box.connection;
      BoxResult<void>? result;
      unawaited(
        box
            .send(_bytes(32, 1), _bytes(kBoxBlobBytes, 1), message: true)
            .then((r) => result = r),
      );
      clock.elapse(kBoxMessageAnswer - const Duration(seconds: 1));
      expect(result, isNull);
      clock.elapse(const Duration(seconds: 2));
      expect(
        result,
        isA<BoxUnknown<void>>().having(
          (u) => u.reason,
          'reason',
          BoxUnknownReason.timeout,
        ),
      );
      clock.elapse(const Duration(seconds: 3));
      expect(sockets.sockets, hasLength(2));
      sockets.last.serverConnect('S2');
      expect(box.connection, before + 1);
    });
  });

  test('a call nobody answers times out as unknown', () {
    fakeAsync((clock) {
      final box = client()..connect();
      sockets.last.serverConnect('S1');
      BoxResult<void>? result;
      unawaited(
        box
            .send(_bytes(32, 1), _bytes(kBoxBlobBytes, 1))
            .then((r) => result = r),
      );
      clock.elapse(const Duration(seconds: 14));
      expect(result, isNull);
      clock.elapse(const Duration(seconds: 2));
      expect(
        result,
        isA<BoxUnknown<void>>().having(
          (u) => u.reason,
          'reason',
          BoxUnknownReason.timeout,
        ),
      );
    });
  });

  group('checkAlive after a resume', () {
    test(
      'judges a socket silent for less than the limit again at the limit, '
      'and replaces it then if it is still silent',
      () {
        fakeAsync((clock) {
          final box = client()..connect();
          final socket = sockets.last..serverConnect('S1');
          clock
            ..flushMicrotasks()
            ..elapse(const Duration(seconds: 10));

          box.checkAlive();
          clock.elapse(kBoxResumeGrace);
          expect(sockets.sockets, hasLength(1), reason: 'silent 12 s only');

          clock.elapse(
            kBoxSilenceLimit - const Duration(seconds: 12) + _tick,
          );
          expect(socket.disposed, isTrue);
          expect(sockets.sockets, hasLength(2));
          expect(sockets.last.connectCalled, isTrue);
        });
      },
    );

    test('keeps a socket that hears a ping before the limit', () {
      fakeAsync((clock) {
        final box = client()..connect();
        final socket = sockets.last..serverConnect('S1');
        clock
          ..flushMicrotasks()
          ..elapse(const Duration(seconds: 10));

        box.checkAlive();
        clock.elapse(const Duration(seconds: 15));
        socket.serverPing();
        clock.elapse(kBoxSilenceLimit);

        expect(socket.disposed, isFalse);
        expect(sockets.sockets, hasLength(1));
      });
    });
  });

  // Messaging program §10 row 54: the account socket is back seconds after a
  // break, the box waited up to 30 s more, and nothing was sent or received.
  group('wake: the line is good again', () {
    /// A connection that subscribed one queue just now.
    BoxClient subscribed(FakeAsync clock) {
      final box = client();
      unawaited(box.subscribe([_queue(1)]));
      box.connect();
      sockets.last.serverConnect('S1');
      clock.flushMicrotasks();
      sockets.last.emitted.single.answer(_subscribed());
      clock.flushMicrotasks();
      expect(box.state, BoxState.ready);
      return box;
    }

    // Mutation: `_open()` out of `wake`.
    test('opens a connection that waits for its next try at once', () {
      fakeAsync((clock) {
        final box = subscribed(clock);
        clock.elapse(const Duration(minutes: 1));
        sockets.last.serverDrop();
        // Its tries at 1, 3, 7 and 15 s fail; the next is due at 31 s.
        for (final wait in [1, 2, 4, 8]) {
          clock.elapse(Duration(seconds: wait));
          sockets.last.refuseConnection();
        }
        final tries = sockets.sockets.length;
        clock.elapse(const Duration(seconds: 1));
        expect(sockets.sockets, hasLength(tries), reason: 'precondition');

        box.wake();

        expect(sockets.sockets, hasLength(tries + 1));
        sockets.last.serverConnect('S2');
        clock.flushMicrotasks();
        expect(sockets.last.emitted.single.event, 'subscribe');
      });
    });

    // Else a box that is out of order costs a burst of tries at every return
    // of the account socket. Mutation: `connect()` in `wake`.
    test('and when that one fails, the wait goes on where it was', () {
      fakeAsync((clock) {
        final box = subscribed(clock);
        clock.elapse(const Duration(minutes: 1));
        sockets.last.serverDrop();
        for (final wait in [1, 2, 4, 8]) {
          clock.elapse(Duration(seconds: wait));
          sockets.last.refuseConnection();
        }

        box.wake();
        sockets.last.refuseConnection();

        final tries = sockets.sockets.length;
        clock.elapse(const Duration(seconds: 29));
        expect(sockets.sockets, hasLength(tries));
        clock.elapse(const Duration(seconds: 1));
        expect(sockets.sockets, hasLength(tries + 1));
      });
    });

    // A line that breaks every few seconds: each wake would cost one of the
    // 60 `subscribe` frames the box takes per address in 15 minutes.
    // Mutations: drop the floor; `<` to `<=`; stamp `_askedAt` never.
    test('but not within 30 s of the last subscribe: its own wait runs '
        'on', () {
      fakeAsync((clock) {
        final box = subscribed(clock);
        clock.elapse(kBoxAskAgain - const Duration(seconds: 1));
        sockets.last.serverDrop();

        box.wake();
        expect(sockets.sockets, hasLength(1));

        clock.elapse(const Duration(seconds: 1));
        expect(sockets.sockets, hasLength(2), reason: 'the backoff');
        sockets.last.refuseConnection();
        box.wake();
        expect(sockets.sockets, hasLength(3), reason: '30 s are over');
      });
    });

    test('leaves a connection alone that is up or being made', () {
      fakeAsync((clock) {
        final box = subscribed(clock);
        clock.elapse(const Duration(minutes: 1));
        box.wake();
        expect(sockets.sockets, hasLength(1));
        expect(sockets.last.disposed, isFalse);

        sockets.last.serverDrop();
        clock.elapse(const Duration(seconds: 1));
        expect(sockets.sockets, hasLength(2), reason: 'precondition');
        box.wake();
        expect(sockets.sockets, hasLength(2));
        expect(sockets.last.disposed, isFalse);
      });
    });

    test('opens nothing before the first connect, nor after a close', () {
      fakeAsync((clock) {
        final box = client()..wake();
        expect(sockets.sockets, isEmpty);

        box
          ..connect()
          ..close()
          ..wake();
        clock.elapse(const Duration(minutes: 1));
        expect(sockets.sockets, hasLength(1));
      });
    });
  });

  test(
    'each connection re-signs the WHOLE set over its own id, 256 per frame, '
    'and is ready only once every frame answered; a refused rid is lost',
    () {
      fakeAsync((clock) {
        final box = client();
        final queues = [for (var i = 0; i < 300; i++) _queue(i % 256)];
        // Distinct rids: byte 1 carries the high part of i.
        for (var i = 0; i < 300; i++) {
          queues[i].rid[1] = i >> 8;
        }
        final lost = <BoxRefusal>[];
        box.lostQueues.listen(lost.add);
        // Offline: the set keeps them for the connection.
        unawaited(box.subscribe(queues));
        box.connect();
        final first = sockets.last..serverConnect('S1');
        clock.flushMicrotasks();

        expect(first.emitted, hasLength(1));
        final chunk1 = first.emitted[0].frame['subs']! as List<Object?>;
        expect(chunk1, hasLength(256));
        expect(box.state, BoxState.connecting);
        first.emitted[0].answer(_subscribed());
        clock.flushMicrotasks();

        expect(first.emitted, hasLength(2));
        expect(first.emitted[1].frame['subs']! as List<Object?>, hasLength(44));
        expect(box.state, BoxState.connecting);
        final gone = queues[299].rid;
        first.emitted[1].answer(_subscribed([gone]));
        clock.flushMicrotasks();
        expect(box.state, BoxState.ready);
        expect(lost.single.rid, gone);
        expect(lost.single.code, BoxCode.authFailed);

        // The box reconnects by itself (its own reconnect manager, no token)
        // and re-signs over the NEW id; the lost rid is not re-subscribed.
        first.serverDrop();
        expect(box.state, BoxState.offline);
        clock.elapse(const Duration(seconds: 3));
        expect(sockets.sockets, hasLength(2));
        sockets.respond = (_, f) => _subscribed();
        final second = sockets.last..serverConnect('S2');
        clock.flushMicrotasks();
        final resent = [
          for (final f in second.emitted)
            ...(f.frame['subs']! as List<Object?>).cast<Map<String, Object?>>(),
        ];
        expect(resent, hasLength(299));
        expect(resent.map((e) => e['rid']), isNot(contains(boxB64(gone))));
        final entry = resent.first;
        final signedBy = queues.firstWhere(
          (q) => boxB64(q.rid) == entry['rid'],
        );
        expect(
          _verifies(
            signedBy.key,
            BoxSignedVerb.subscribe,
            'S2',
            signedBy.rid,
            entry['sig'],
          ),
          isTrue,
        );
        expect(
          _verifies(
            signedBy.key,
            BoxSignedVerb.subscribe,
            'S1',
            signedBy.rid,
            entry['sig'],
          ),
          isFalse,
        );
        expect(box.state, BoxState.ready);
      });
    },
  );

  test(
    'a rid refused for the per-socket cap (`limit`) is NOT gone: it stays in '
    'the set, is never reported lost, and the next connection offers it again',
    () {
      fakeAsync((clock) {
        final box = client();
        final kept = _queue(1);
        final capped = _queue(2);
        final lost = <BoxRefusal>[];
        box.lostQueues.listen(lost.add);
        unawaited(box.subscribe([kept, capped]));
        box.connect();
        final first = sockets.last..serverConnect('S1');
        clock.flushMicrotasks();
        first.emitted.single.answer(
          _ok({
            'refused': [
              {'rid': boxB64(capped.rid), 'code': 'limit'},
            ],
          }),
        );
        clock.flushMicrotasks();
        expect(box.state, BoxState.ready);
        expect(lost, isEmpty);
        expect(box.subscribed.map(boxB64), contains(boxB64(capped.rid)));

        // An explicit subscribe answers no refusal for it either: a caller
        // reading its list as "gone" would drop a live queue.
        BoxResult<List<BoxRefusal>>? answer;
        unawaited(box.subscribe([capped]).then((r) => answer = r));
        clock.flushMicrotasks();
        first.emitted.last.answer(
          _ok({
            'refused': [
              {'rid': boxB64(capped.rid), 'code': 'limit'},
            ],
          }),
        );
        clock.flushMicrotasks();
        expect(answer, isA<BoxOk<List<BoxRefusal>>>());
        expect((answer! as BoxOk<List<BoxRefusal>>).value, isEmpty);

        first.serverDrop();
        clock.elapse(const Duration(seconds: 3));
        sockets.respond = (_, f) => _subscribed();
        final second = sockets.last..serverConnect('S2');
        clock.flushMicrotasks();
        final resent = [
          for (final f in second.emitted)
            ...(f.frame['subs']! as List<Object?>).cast<Map<String, Object?>>(),
        ];
        expect(resent.map((e) => e['rid']), contains(boxB64(capped.rid)));
      });
    },
  );

  test(
    'a resubscribe the box refuses drops the connection and backs off',
    () {
      fakeAsync((clock) {
        final box = client();
        unawaited(box.subscribe([_queue(1)]));
        sockets.respond = (_, f) => {
          'ok': false,
          'code': 'rate_limited',
          'retryAfterMs': 900,
        };
        box.connect();
        sockets.last.serverConnect('S1');
        clock.flushMicrotasks();
        expect(sockets.last.disposed, isTrue);
        expect(box.state, BoxState.offline);

        sockets.respond = (_, f) => _subscribed();
        clock.elapse(const Duration(seconds: 3));
        sockets.last.serverConnect('S2');
        clock.flushMicrotasks();
        expect(box.state, BoxState.ready);
      });
    },
  );

  // Issue #206. Mutations: re-sign a connection that came up while held;
  // send a subscribe at once under a hold; ask for nothing at the release.
  test(
    'while subscribes are held a fresh connection re-signs nothing and is not '
    'ready, a subscribe on a ready one answers offline, and the release sends '
    'each',
    () async {
      List<Object?> ridsIn(FakeBoxSocket socket) => [
        for (final f in socket.emitted)
          if (f.event == 'subscribe')
            for (final sub in f.frame['subs']! as List<Object?>)
              (sub! as Map<Object?, Object?>)['rid'],
      ];
      sockets.respond = (_, f) => _subscribed();
      final first = _queue(1);
      final later = _queue(2);
      final box = client()..holdSubscribes();
      unawaited(box.subscribe([first]));
      box.connect();
      final socket = sockets.last..serverConnect('S1');
      await pumpEventQueue();
      expect(ridsIn(socket), isEmpty);
      expect(box.state, BoxState.connecting);

      box.releaseSubscribes();
      await pumpEventQueue();
      expect(box.state, BoxState.ready);
      expect(ridsIn(socket), [boxB64(first.rid)]);

      box.holdSubscribes();
      expect(
        await box.subscribe([later]),
        isA<BoxUnknown<List<BoxRefusal>>>(),
      );
      expect(ridsIn(socket), [boxB64(first.rid)]);
      box.releaseSubscribes();
      await pumpEventQueue();
      expect(ridsIn(socket), [boxB64(first.rid), boxB64(later.rid)]);
      expect(box.state, BoxState.ready);
    },
  );

  // Issue #206, a revoked device's retire (`forgetAll`, then release).
  // Mutation: let `forgetAll` keep the set.
  test(
    'a queue subscribed while held and then forgotten is not subscribed at '
    'the release',
    () async {
      sockets.respond = (_, f) => _subscribed();
      final box = client()..connect();
      final socket = sockets.last..serverConnect('S1');
      await pumpEventQueue();
      expect(box.state, BoxState.ready);

      box.holdSubscribes();
      await box.subscribe([_queue(3)]);
      box
        ..forgetAll()
        ..releaseSubscribes();
      await pumpEventQueue();

      expect(socket.emitted.where((f) => f.event == 'subscribe'), isEmpty);
    },
  );

  // Messaging program section 10 row 26: the answer was thrown away, the set
  // already held the queue, and nobody asked again on that connection.
  group('a queue whose subscribe got no ok on a ready connection', () {
    const limited = {
      'ok': false,
      'code': 'rate_limited',
      'retryAfterMs': 900000,
    };
    const broken = {'ok': false, 'code': 'internal'};

    /// What the box answers a `subscribe` now; null leaves it unanswered.
    Object? answer;

    late BoxClient box;
    late FakeBoxSocket socket;

    /// Each `subscribe` that went out: `[second, {rids}]`.
    late List<List<Object?>> asked;

    Set<String> rids(List<BoxQueueAuth> queues) => {
      for (final q in queues) boxB64(q.rid),
    };

    bool follows(BoxQueueAuth queue) => box.follows(boxB64(queue.rid));

    /// A client whose first connection is up and ready, its set empty.
    void ready(FakeAsync clock, {BoxSigner signer = _signer}) {
      answer = _subscribed();
      asked = [];
      sockets.respond = (_, f) {
        if (f.event != 'subscribe') return _ok();
        // A question asked again at once, without end, stops the clock here.
        if (asked.length == 200) throw StateError('asked without end');
        asked.add([
          clock.elapsed.inSeconds,
          {
            for (final s in f.frame['subs']! as List<Object?>)
              (s! as Map<Object?, Object?>)['rid'],
          },
        ]);
        return answer;
      };
      box = client(signer: signer)..connect();
      socket = sockets.last..serverConnect('S1');
      clock.flushMicrotasks();
      expect(box.state, BoxState.ready);
    }

    void subscribe(FakeAsync clock, List<BoxQueueAuth> queues) {
      unawaited(box.subscribe(queues));
      clock.flushMicrotasks();
    }

    test(
      'is asked for again when the time the box named is over, not before, '
      'in ONE frame with every other one, a later one included, and never '
      'again once it is followed',
      () {
        fakeAsync((clock) {
          ready(clock);
          final first = _queue(1);
          final second = _queue(2);
          final late = _queue(3);
          answer = limited;
          subscribe(clock, [first]);
          // Nothing goes out while the limit lasts: the box would refuse it.
          subscribe(clock, [second]);
          clock.elapse(const Duration(seconds: 600));
          subscribe(clock, [late]);
          clock.elapse(const Duration(seconds: 299));
          expect(asked, [
            [
              0,
              rids([first]),
            ],
          ]);
          expect(follows(first), isFalse);

          answer = _subscribed();
          clock.elapse(const Duration(hours: 2));
          expect(asked.skip(1), [
            [
              900,
              rids([first, second, late]),
            ],
          ]);
          expect(
            [first, second, late].map(follows),
            everyElement(isTrue),
          );
          expect(socket.disposed, isFalse, reason: 'the same connection');
        });
      },
    );

    test('a page that followed the same queues is gone: the whole set is asked '
        'for again, once, over the same connection', () {
      fakeAsync((clock) {
        ready(clock);
        final queues = [_queue(1), _queue(2)];
        subscribe(clock, queues);

        box.takeOver();
        clock.elapse(const Duration(minutes: 5));

        expect(asked, [
          [0, rids(queues)],
          [0, rids(queues)],
        ]);
        expect(queues.map(follows), everyElement(isTrue));
        expect(socket.disposed, isFalse);
      });
    });

    test('a page is gone while the connection still comes up: that one asks '
        'for everything by itself, once', () {
      fakeAsync((clock) {
        ready(clock);
        subscribe(clock, [_queue(1)]);
        socket.serverDrop();
        clock.elapse(const Duration(seconds: 30));
        asked.clear();

        box.takeOver();
        sockets.last.serverConnect('S2');
        clock.elapse(const Duration(minutes: 5));

        expect(asked, hasLength(1));
      });
    });

    test(
      'with no time named is asked for after 30 s, then twice as long each '
      'time up to 4 min, and an ok starts over',
      () {
        fakeAsync((clock) {
          ready(clock);
          answer = broken;
          subscribe(clock, [_queue(1)]);
          clock.elapse(const Duration(seconds: 689));
          expect(asked.map((a) => a.first), [0, 30, 90, 210, 450]);
          answer = _subscribed();
          clock.elapse(const Duration(seconds: 11));
          expect(asked.map((a) => a.first).skip(5), [690]);

          answer = broken;
          subscribe(clock, [_queue(2)]);
          clock.elapse(const Duration(seconds: 31));
          expect(asked.map((a) => a.first).skip(6), [700, 730]);
        });
      },
    );

    test(
      'is asked for again after no answer at all, an unreadable one, and a '
      'limit that names no time or none that is left',
      () {
        for (final (Object? bad, int again) in <(Object?, int)>[
          (null, 45),
          (_ok(), 30),
          (
            _ok({
              'refused': [1],
            }),
            30,
          ),
          ({'ok': false, 'code': 'rate_limited'}, 30),
          ({'ok': false, 'code': 'rate_limited', 'retryAfterMs': 0}, 30),
        ]) {
          fakeAsync((clock) {
            ready(clock);
            answer = bad;
            subscribe(clock, [_queue(1)]);
            clock.elapse(const Duration(seconds: 20));
            answer = _subscribed();
            clock.elapse(const Duration(minutes: 5));
            expect(asked.map((a) => a.first), [0, again], reason: '$bad');
          });
        }
      },
    );

    test('three that miss together wait once, and the first wait', () {
      fakeAsync((clock) {
        ready(clock);
        answer = broken;
        final queues = [_queue(1), _queue(2), _queue(3)];
        for (final q in queues) {
          unawaited(box.subscribe([q]));
        }
        clock.flushMicrotasks();
        expect(asked, hasLength(3));
        answer = _subscribed();
        clock.elapse(const Duration(minutes: 10));
        expect(asked.skip(3), [
          [30, rids(queues)],
        ]);
      });
    });

    // A start asks three questions at once.
    test('keeps its wait when another question meanwhile gets its ok', () {
      fakeAsync((clock) {
        ready(clock);
        answer = null;
        final first = _queue(1);
        final second = _queue(2);
        subscribe(clock, [first]);
        subscribe(clock, [second]);
        socket.emitted[0].answer(broken);
        clock.flushMicrotasks();
        socket.emitted[1].answer(_subscribed());
        clock.flushMicrotasks();
        expect((follows(first), follows(second)), (false, true));
        answer = _subscribed();
        clock.elapse(const Duration(minutes: 10));
        expect(asked.skip(2), [
          [
            30,
            rids([first]),
          ],
        ]);
      });
    });

    test('a time the box names replaces a shorter wait that runs already', () {
      fakeAsync((clock) {
        ready(clock);
        answer = null;
        final first = _queue(1);
        final second = _queue(2);
        subscribe(clock, [first]);
        subscribe(clock, [second]);
        socket.emitted[0].answer(broken);
        socket.emitted[1].answer(limited);
        answer = _subscribed();
        clock.elapse(const Duration(hours: 1));
        expect(asked.skip(2), [
          [
            900,
            rids([first, second]),
          ],
        ]);
      });
    });

    // Issue #206: nothing is asked under a session nobody confirmed.
    test('is not asked for while held; a wait that ran out meanwhile leaves '
        'it to the release, which asks once', () {
      fakeAsync((clock) {
        ready(clock);
        answer = broken;
        final first = _queue(1);
        final second = _queue(2);
        subscribe(clock, [first]);
        answer = _subscribed();
        box.holdSubscribes();
        subscribe(clock, [second]);
        clock.elapse(const Duration(minutes: 10));
        expect(asked, hasLength(1));

        box.releaseSubscribes();
        clock.elapse(const Duration(minutes: 10));
        expect(asked.skip(1), [
          [
            600,
            rids([first, second]),
          ],
        ]);
      });
    });

    test('a release does not cut the wait short', () {
      fakeAsync((clock) {
        ready(clock);
        answer = limited;
        final queue = _queue(1);
        subscribe(clock, [queue]);
        answer = _subscribed();
        box
          ..holdSubscribes()
          ..releaseSubscribes();
        clock.elapse(const Duration(seconds: 899));
        expect(asked, hasLength(1));
        clock.elapse(const Duration(hours: 1));
        expect(asked.skip(1), [
          [
            900,
            rids([queue]),
          ],
        ]);
      });
    });

    test('a hold that begins between the wait and the frame keeps the frame '
        'back, and the release sends one', () {
      fakeAsync((clock) {
        final signer = _GatedSigner()..gate.complete();
        ready(clock, signer: signer);
        answer = broken;
        final queue = _queue(1);
        subscribe(clock, [queue]);
        answer = _subscribed();

        signer.gate = Completer<void>();
        clock.elapse(const Duration(seconds: 31));
        box.holdSubscribes();
        signer.gate.complete();
        clock.elapse(const Duration(minutes: 10));
        expect(asked, hasLength(1), reason: 'the hold came first');

        box.releaseSubscribes();
        clock.elapse(const Duration(minutes: 10));
        expect(asked.skip(1), [
          [
            631,
            rids([queue]),
          ],
        ]);
      });
    });

    test('two releases in a row ask once, and a question that waits for its '
        'answer is not asked twice', () {
      fakeAsync((clock) {
        ready(clock);
        final queue = _queue(1);
        final later = _queue(2);
        box.holdSubscribes();
        subscribe(clock, [queue]);
        answer = null;
        box
          ..releaseSubscribes()
          ..releaseSubscribes();
        clock.flushMicrotasks();
        box.holdSubscribes();
        subscribe(clock, [later]);
        box.releaseSubscribes();
        clock.flushMicrotasks();
        expect(asked, [
          [
            0,
            rids([queue]),
          ],
          [
            0,
            rids([later]),
          ],
        ]);
      });
    });

    // A device revoked while it was away: its session ends the hold with an
    // empty set, to delete its queues. Nothing the hold stopped may be on its
    // way by then, a signature in the making included.
    test('what a hold stopped is not asked for when it was forgotten before '
        'the release', () {
      fakeAsync((clock) {
        final signer = _GatedSigner()..gate.complete();
        ready(clock, signer: signer);
        answer = broken;
        subscribe(clock, [_queue(1)]);
        answer = _subscribed();

        signer.gate = Completer<void>();
        box.holdSubscribes();
        subscribe(clock, [_queue(2)]);
        clock.elapse(const Duration(seconds: 31));
        box
          ..forgetAll()
          ..releaseSubscribes();
        signer.gate.complete();
        clock.elapse(const Duration(minutes: 10));
        expect(asked, hasLength(1));
      });
    });

    test(
      'a refusal at the release keeps the connection and is asked again',
      () {
        fakeAsync((clock) {
          ready(clock);
          final queue = _queue(1);
          box.holdSubscribes();
          subscribe(clock, [queue]);
          answer = limited;
          box.releaseSubscribes();
          clock.flushMicrotasks();
          expect(socket.disposed, isFalse);
          expect(box.state, BoxState.ready);

          answer = _subscribed();
          clock.elapse(const Duration(seconds: 900));
          expect(asked.map((a) => a.first), [0, 900]);
          expect(follows(queue), isTrue);
        });
      },
    );

    test('a closed box, a forgotten set and a disposed client leave no wait '
        'behind and ask nothing', () {
      for (final (String what, void Function() end) in [
        ('close', () => box.close()),
        ('forgetAll', () => box.forgetAll()),
        ('dispose', () => box.dispose()),
      ]) {
        fakeAsync((clock) {
          ready(clock);
          answer = limited;
          subscribe(clock, [_queue(1)]);
          expect(clock.pendingTimers, hasLength(1));
          end();
          clock.flushMicrotasks();
          expect(clock.pendingTimers, isEmpty, reason: what);
          clock.elapse(const Duration(hours: 1));
          expect(asked, hasLength(1), reason: what);
        });
      }
    });

    test('an answer in the very turn its connection ends counts for nothing: '
        'no wait is left, and nothing is followed', () {
      fakeAsync((clock) {
        ready(clock);
        final queue = _queue(1);
        answer = null;
        subscribe(clock, [queue]);
        socket.emitted.last.answer(limited);
        box.close();
        clock.flushMicrotasks();
        expect(clock.pendingTimers, isEmpty);

        answer = _subscribed();
        box.connect();
        sockets.last.serverConnect('S2');
        clock.flushMicrotasks();
        expect(follows(queue), isTrue);
        answer = null;
        final second = _queue(2);
        subscribe(clock, [second]);
        sockets.last.emitted.last.answer(_subscribed());
        box.close();
        clock.flushMicrotasks();
        expect(follows(second), isFalse);
      });
    });

    test('one named before the connection is up starts no wait: the connection '
        'asks for it, and the next queue goes out at once', () {
      fakeAsync((clock) {
        ready(clock);
        socket.serverDrop();
        clock.elapse(const Duration(seconds: 5));
        asked.clear();
        final early = _queue(1);
        subscribe(clock, [early]);
        sockets.last.serverConnect('S2');
        clock.flushMicrotasks();
        final next = _queue(2);
        subscribe(clock, [next]);
        expect(asked.map((a) => a.last), [
          rids([early]),
          rids([next]),
        ]);
      });
    });

    for (final (why, bad) in <(String, Object?)>[
      ('rate_limited', limited),
      ('rate_limited', {'ok': false, 'code': 'rate_limited'}),
      ('internal', broken),
      ('timeout', null),
    ]) {
      test('a row of misses ($why, ${bad == limited ? 'with' : 'without'} a '
          'time) leaves one line in the durable log, the next row another', () {
        fakeAsync((clock) {
          unawaited(E2ePersistentDiag.clear());
          List<String> lines() => [
            for (final line in E2ePersistentDiag.entries)
              if (line.contains('BOX_SUBSCRIBE_OWED')) line,
          ];
          ready(clock);
          answer = bad;
          subscribe(clock, [_queue(1)]);
          clock.elapse(const Duration(hours: 6));
          expect(asked.length, greaterThan(20));
          expect(lines(), hasLength(1));
          expect(lines().single, contains('code: $why'));

          answer = _subscribed();
          clock.elapse(const Duration(hours: 1));
          answer = bad;
          subscribe(clock, [_queue(2)]);
          clock.elapse(const Duration(hours: 1));
          expect(lines(), hasLength(2));

          // A set refused at every new connection goes on with that row.
          answer = limited;
          sockets.last.serverDrop();
          for (var i = 0; i < 10; i++) {
            clock.elapse(const Duration(seconds: 31));
            sockets.last.serverConnect('S${i + 2}');
            clock.flushMicrotasks();
            expect(sockets.last.disposed, isTrue);
          }
          expect(lines(), hasLength(2));
        });
      });
    }

    test(
      'a miss without a time after one with a time waits the first wait',
      () {
        fakeAsync((clock) {
          ready(clock);
          answer = limited;
          subscribe(clock, [_queue(1)]);
          clock.elapse(const Duration(seconds: 899));
          answer = broken;
          clock.elapse(const Duration(seconds: 92));
          expect(asked.map((a) => a.first), [0, 900, 930, 990]);
        });
      },
    );

    test('a lost connection ends the wait: the next one asks for the whole '
        'set, once, and starts its waits from the first', () {
      fakeAsync((clock) {
        ready(clock);
        final first = _queue(1);
        final second = _queue(2);
        subscribe(clock, [first]);
        answer = broken;
        subscribe(clock, [second]);
        clock.elapse(const Duration(seconds: 40));
        asked.clear();
        answer = _subscribed();
        socket.serverDrop();
        expect(follows(first), isFalse);
        clock.elapse(const Duration(seconds: 5));
        sockets.last.serverConnect('S2');
        clock.elapse(const Duration(minutes: 10));
        expect(asked, [
          [
            45,
            rids([first, second]),
          ],
        ]);

        answer = broken;
        subscribe(clock, [_queue(3)]);
        final from = clock.elapsed.inSeconds;
        clock.elapse(const Duration(seconds: 31));
        expect(
          [for (final a in asked.skip(1)) (a.first! as int) - from],
          [0, 30],
        );
      });
    });

    test('a queue forgotten while its frame is being signed is not named in '
        'it', () {
      fakeAsync((clock) {
        final signer = _GatedSigner()..gate.complete();
        ready(clock, signer: signer);
        answer = broken;
        final kept = _queue(1);
        final gone = _queue(2);
        subscribe(clock, [kept, gone]);
        answer = _subscribed();
        signer.gate = Completer<void>();
        clock.elapse(const Duration(seconds: 31));
        box.forget(gone.rid);
        signer.gate.complete();
        clock.elapse(const Duration(hours: 1));
        expect(asked.skip(1), [
          [
            31,
            rids([kept]),
          ],
        ]);
        expect(follows(kept), isTrue);
        expect(follows(gone), isFalse);
      });
    });

    // `deviceRevoked` on a live socket: the hold, the emptied set and the
    // release come in one turn, so the hold is over when the signature is
    // ready. The connection must live: the retire deletes the queues over it.
    test('a revoke while a frame is being signed sends nothing, and keeps the '
        'connection', () {
      fakeAsync((clock) {
        final signer = _GatedSigner()..gate.complete();
        ready(clock, signer: signer);
        answer = broken;
        subscribe(clock, [_queue(1)]);
        answer = _subscribed();
        signer.gate = Completer<void>();
        clock.elapse(const Duration(seconds: 31));
        box
          ..holdSubscribes()
          ..forgetAll()
          ..releaseSubscribes();
        signer.gate.complete();
        clock.elapse(const Duration(hours: 1));
        expect(asked, hasLength(1));
        expect(socket.disposed, isFalse);
        expect(clock.pendingTimers, isEmpty);
      });
    });

    test('a set forgotten for good takes no new queue, on this connection or '
        'the next', () {
      fakeAsync((clock) {
        ready(clock);
        subscribe(clock, [_queue(1)]);
        box.forgetAll();
        // What was on its way when the device was revoked: a queue just made.
        subscribe(clock, [_queue(2)]);
        socket.serverDrop();
        clock.elapse(const Duration(seconds: 5));
        sockets.last.serverConnect('S2');
        clock.elapse(const Duration(hours: 1));
        expect(asked, hasLength(1));
        expect(box.subscribed, isEmpty);
        expect(box.state, BoxState.ready);
      });
    });

    test('a queue deleted or forgotten meanwhile is never asked for again, '
        'and an answer that comes late does not bring it back', () {
      fakeAsync((clock) {
        ready(clock);
        answer = limited;
        final kept = _queue(1);
        final deleted = _queue(2);
        subscribe(clock, [kept, deleted]);
        unawaited(box.deleteQueue(deleted));
        clock.flushMicrotasks();
        answer = null;
        clock.elapse(const Duration(seconds: 900));
        expect(asked.last, [
          900,
          rids([kept]),
        ]);

        box.forget(kept.rid);
        socket.emitted.last.answer(_subscribed());
        clock.elapse(const Duration(hours: 1));
        expect(follows(kept), isFalse);
        expect(asked, hasLength(2));

        answer = _subscribed();
        final third = _queue(3);
        final fourth = _queue(4);
        subscribe(clock, [third, fourth]);
        expect(follows(third), isTrue);
        box.forget(third.rid);
        expect(follows(third), isFalse);
        expect(follows(fourth), isTrue);
        box.forgetAll();
        expect(follows(fourth), isFalse);
      });
    });

    test('found gone by the later question, is reported lost', () {
      fakeAsync((clock) {
        ready(clock);
        final lost = <String>[];
        box.lostQueues.listen((r) => lost.add(boxB64(r.rid)));
        answer = broken;
        final kept = _queue(1);
        final gone = _queue(2);
        subscribe(clock, [kept, gone]);
        answer = _subscribed([gone.rid]);
        clock.elapse(const Duration(minutes: 10));
        expect(lost, [boxB64(gone.rid)]);
        expect(asked, hasLength(2));
        expect(follows(gone), isFalse);
        expect(box.subscribed.map(boxB64), [boxB64(kept.rid)]);
      });
    });

    List<BoxQueueAuth> threeHundred() => [
      for (var i = 0; i < 300; i++) _queue(i % 256)..rid[1] = i >> 8,
    ];

    test('a queue forgotten between two frames of a long question is not named '
        'in the second', () {
      fakeAsync((clock) {
        ready(clock);
        final queues = threeHundred();
        answer = null;
        subscribe(clock, queues);
        box.forget(queues.last.rid);
        answer = _subscribed();
        socket.emitted.last.answer(_subscribed());
        clock.flushMicrotasks();
        expect(asked.skip(1), [
          [0, rids(queues.sublist(256, 299))],
        ]);
        expect(follows(queues[298]), isTrue);
      });
    });

    test('only the frame of a long question that got no ok is asked again', () {
      fakeAsync((clock) {
        ready(clock);
        final queues = threeHundred();
        answer = null;
        subscribe(clock, queues);
        socket.emitted.last.answer(_subscribed());
        answer = broken;
        clock.flushMicrotasks();
        expect(asked, hasLength(2));
        answer = _subscribed();
        clock.elapse(const Duration(minutes: 10));
        expect(asked.skip(2), [
          [30, rids(queues.sublist(256))],
        ]);
      });
    });

    for (final (name, miss, at) in [
      ('is refused', broken, 30),
      ('gets no answer', null, 45),
    ]) {
      test('a long question whose first frame $name is asked again whole', () {
        fakeAsync((clock) {
          ready(clock);
          final queues = threeHundred();
          answer = miss;
          subscribe(clock, queues);
          clock.elapse(const Duration(seconds: 16));
          answer = _subscribed();
          clock.elapse(const Duration(minutes: 10));
          expect(asked.skip(1), [
            [at, rids(queues.sublist(0, 256))],
            [at, rids(queues.sublist(256))],
          ]);
        });
      });
    }

    // That connection ends at once: a line naming a wait would be false.
    test('refused while a new connection re-signs the set, leaves no line and '
        'no wait', () {
      fakeAsync((clock) {
        ready(clock);
        subscribe(clock, [_queue(1)]);
        unawaited(E2ePersistentDiag.clear());
        clock.flushMicrotasks();
        answer = limited;
        socket.serverDrop();
        clock.elapse(const Duration(seconds: 5));
        sockets.last.serverConnect('S2');
        clock.flushMicrotasks();
        expect(asked, hasLength(2));
        expect(
          E2ePersistentDiag.entries.where(
            (line) => line.contains('BOX_SUBSCRIBE_OWED'),
          ),
          isEmpty,
        );
        box.close();
        expect(clock.pendingTimers, isEmpty);
      });
    });

    test('followed already, stays so when another subscribe of it misses', () {
      fakeAsync((clock) {
        ready(clock);
        final queue = _queue(1);
        subscribe(clock, [queue]);
        answer = broken;
        subscribe(clock, [queue]);
        expect(follows(queue), isTrue);
        answer = _subscribed();
        clock.elapse(const Duration(hours: 1));
        expect(asked, hasLength(2), reason: 'nothing is owed');
      });
    });

    // The cap (E10) is this connection's: another question changes nothing.
    test('past the cap of the socket is not followed and not asked for again '
        'before the next connection', () {
      fakeAsync((clock) {
        ready(clock);
        final queue = _queue(1);
        answer = _ok({
          'refused': [
            {'rid': boxB64(queue.rid), 'code': 'limit'},
          ],
        });
        subscribe(clock, [queue]);
        box
          ..holdSubscribes()
          ..releaseSubscribes();
        clock.elapse(const Duration(hours: 1));
        expect(asked, hasLength(1));
        expect(follows(queue), isFalse);
      });
    });
  });

  // Issue #206: two ways past the hold on a connection that is not ready yet.
  test('a queue subscribed under a hold while the set is being re-signed is '
      'asked for once the connection is ready', () {
    fakeAsync((clock) {
      final early = _queue(1);
      final late = _queue(2);
      final box = client();
      unawaited(box.subscribe([early]));
      box.connect();
      final socket = sockets.last..serverConnect('S1');
      clock.flushMicrotasks();
      box.holdSubscribes();
      unawaited(box.subscribe([late]));
      box.releaseSubscribes();
      clock.flushMicrotasks();
      expect(socket.emitted, hasLength(1));

      socket.emitted.single.answer(_subscribed());
      clock.flushMicrotasks();
      expect(box.state, BoxState.ready);
      expect(socket.emitted, hasLength(2));
      expect(
        (socket.emitted.last.frame['subs']! as List<Object?>).map(
          (s) => (s! as Map<Object?, Object?>)['rid'],
        ),
        [boxB64(late.rid)],
      );
    });
  });

  test('a revoke while a fresh connection signs its set sends nothing, and the '
      'connection turns ready for the deletes', () {
    fakeAsync((clock) {
      final signer = _GatedSigner();
      final box = client(signer: signer);
      unawaited(box.subscribe([_queue(1)]));
      box.connect();
      final socket = sockets.last..serverConnect('S1');
      clock.flushMicrotasks();
      box
        ..holdSubscribes()
        ..forgetAll()
        ..releaseSubscribes();
      signer.gate.complete();
      clock.elapse(const Duration(seconds: 1));
      expect(socket.emitted, isEmpty);
      expect(socket.disposed, isFalse);
      expect(box.state, BoxState.ready);
    });
  });

  test('a hold that begins while a fresh connection signs its set sends '
      'nothing and keeps the connection; the release re-signs', () {
    fakeAsync((clock) {
      final signer = _GatedSigner();
      final box = client(signer: signer);
      unawaited(box.subscribe([_queue(1)]));
      box.connect();
      final socket = sockets.last..serverConnect('S1');
      clock.flushMicrotasks();
      box.holdSubscribes();
      signer.gate.complete();
      clock.elapse(const Duration(minutes: 1));
      expect(socket.emitted, isEmpty);
      expect(socket.disposed, isFalse);

      sockets.respond = (_, f) => _subscribed();
      box.releaseSubscribes();
      clock.flushMicrotasks();
      expect(socket.emitted, hasLength(1));
      expect(box.state, BoxState.ready);
    });
  });

  test('close() stops reconnecting', () {
    fakeAsync((clock) {
      final box = client()..connect();
      sockets.last.serverDrop();
      box.close();
      clock.elapse(const Duration(minutes: 1));
      expect(sockets.sockets, hasLength(1));
      expect(box.state, BoxState.offline);
    });
  });

  test(
    'a server outage longer than the fast backoff never ends the box: it keeps '
    'retrying until close() (device-found 2026-09-24: a 195 s backend restart '
    'left the app with no box until it was restarted)',
    () {
      fakeAsync((clock) {
        final box = client()..connect();
        // Every attempt refused, well past AppConstants.reconnectMaxAttempts.
        for (var i = 0; i < 12; i++) {
          sockets.last.refuseConnection();
          clock.elapse(const Duration(seconds: 31));
        }
        final attempts = sockets.sockets.length;
        expect(attempts, greaterThan(6), reason: 'still retrying');

        sockets.respond = (_, f) => _subscribed();
        sockets.last.serverConnect('S-back');
        clock.flushMicrotasks();
        expect(box.state, BoxState.ready);

        box.close();
        clock.elapse(const Duration(minutes: 5));
        expect(
          sockets.sockets,
          hasLength(attempts),
          reason: 'close() stops it',
        );
      });
    },
  );

  test(
    'a backend with no box (Invalid namespace) is retried only every '
    'kBoxAbsentRetryDelay, and a later switch-on is still picked up',
    () {
      fakeAsync((clock) {
        final box = client()..connect();
        for (var i = 0; i < 3; i++) {
          final before = sockets.sockets.length;
          sockets.last.refuseConnection({'message': 'Invalid namespace'});
          clock.elapse(kBoxAbsentRetryDelay - const Duration(seconds: 1));
          expect(sockets.sockets, hasLength(before), reason: 'no fast retry');
          clock.elapse(const Duration(seconds: 1));
          expect(
            sockets.sockets,
            hasLength(before + 1),
            reason: 'still retried',
          );
        }

        // Switched on: the next retry connects.
        sockets.respond = (_, f) => _subscribed();
        sockets.last.serverConnect('S-on');
        clock.flushMicrotasks();
        expect(box.state, BoxState.ready);

        // Any other failure keeps the fast cadence.
        final before = sockets.sockets.length;
        sockets.last.serverDrop();
        clock.elapse(const Duration(seconds: 31));
        expect(sockets.sockets.length, greaterThan(before));
      });
    },
  );

  test(
    'deleteQueue reads auth_failed as already gone, and the rid leaves the set',
    () async {
      final box = client();
      final keep = _queue(1);
      final doomed = _queue(2);
      unawaited(box.subscribe([keep, doomed]));
      box.connect();
      sockets.respond = (_, f) => switch (f.event) {
        'deleteQueue' => {'ok': false, 'code': 'auth_failed'},
        _ => _subscribed(),
      };
      sockets.last.serverConnect('S1');
      await pumpEventQueue();

      expect(await box.deleteQueue(doomed), isA<BoxOk<void>>());
      expect(box.subscribed.toList(), [keep.rid]);
      final frame = sockets.last.emitted.last.frame;
      expect(frame.keys.toSet(), {'v', 'rid', 'sig'});
      expect(
        _verifies(
          doomed.key,
          BoxSignedVerb.deleteQueue,
          'S1',
          doomed.rid,
          frame['sig'],
        ),
        isTrue,
      );
    },
  );

  test('msg frames become deliveries; an unreadable one is dropped', () async {
    final box = client()..connect();
    final got = <BoxDelivery>[];
    box.deliveries.listen(got.add);
    sockets.last
      ..serverConnect('S1')
      ..push({
        'rid': boxB64(_bytes(32, 1)),
        'id': boxB64(_bytes(16, 2)),
        'blob': boxB64(_bytes(kBoxBlobBytes, 3)),
      })
      ..push({'rid': boxB64(_bytes(32, 1)), 'id': 'short', 'blob': ''})
      ..push('not a map');
    expect(got, hasLength(1));
    expect(got.single.id, _bytes(16, 2));
    expect(got.single.blob, _bytes(kBoxBlobBytes, 3));
  });

  group('media', () {
    test(
      'the sid rides a header, the body is sent as is, 201 answers a ref',
      () async {
        late http.Request seen;
        final box = client(
          httpClient: MockClient((req) async {
            seen = req;
            return http.Response(
              jsonEncode({
                'id': boxB64(_bytes(32, 8)),
                'bucket': '4k',
                'expiresAt': '2026-10-07T00:00:00.000Z',
              }),
              201,
            );
          }),
        );
        final sid = _bytes(32, 5);
        final result = await box.uploadMedia(sid, _bytes(4096, 1));

        expect(seen.url.toString(), 'http://box.test/box/media');
        expect(seen.url.toString(), isNot(contains(boxB64(sid))));
        expect(seen.headers['Box-Sid'], boxB64(sid));
        expect(seen.bodyBytes, hasLength(4096));
        final ref = (result as BoxOk<BoxMediaRef>).value;
        expect(ref.id, _bytes(32, 8));
        expect(ref.bucket, '4k');
      },
    );

    test(
      'an upload registers only the SHA-256 of a fresh secret, which the ref '
      'hands back for the delete (plan D3)',
      () async {
        late http.Request seen;
        final box = client(
          httpClient: MockClient((req) async {
            seen = req;
            return http.Response(
              jsonEncode({
                'id': boxB64(_bytes(32, 8)),
                'bucket': '4k',
                'expiresAt': '2026-10-07T00:00:00.000Z',
              }),
              201,
            );
          }),
        );
        final ref =
            ((await box.uploadMedia(_bytes(32, 5), _bytes(4096, 1)))
                    as BoxOk<BoxMediaRef>)
                .value;

        final secret = ref.deleteSecret!;
        expect(secret, hasLength(kBoxMediaDeleteSecretBytes));
        expect(
          seen.headers['Box-Delete-Hash'],
          boxB64(sha256.convert(secret).bytes),
        );
        // The secret itself is on the wire nowhere in the upload.
        expect(seen.headers.values, isNot(contains(boxB64(secret))));
        final second =
            ((await box.uploadMedia(_bytes(32, 5), _bytes(4096, 1)))
                    as BoxOk<BoxMediaRef>)
                .value;
        expect(second.deleteSecret, isNot(secret));
      },
    );

    test('a delete presents the secret in a header, never the URL', () async {
      late http.Request seen;
      final box = client(
        httpClient: MockClient((req) async {
          seen = req;
          return http.Response('', 204);
        }),
      );
      final secret = _bytes(32, 9);
      final result = await box.deleteMedia(_bytes(32, 8), secret);

      expect(result, isA<BoxOk<void>>());
      expect(seen.method, 'DELETE');
      expect(
        seen.url.toString(),
        'http://box.test/box/media/${boxB64(_bytes(32, 8))}',
      );
      expect(seen.headers['Box-Delete-Secret'], boxB64(secret));
    });

    test('a delete the box does not honor reads not_found', () async {
      final box = client(
        httpClient: MockClient((_) async => http.Response('', 404)),
      );
      expect(
        await box.deleteMedia(_bytes(32, 8), _bytes(32, 9)),
        isA<BoxRefused<void>>().having((r) => r.code, 'code', BoxCode.notFound),
      );
    });

    test('an off-ladder body is refused before any request', () async {
      final box = client(
        httpClient: MockClient((_) async => fail('no request expected')),
      );
      await expectLater(
        box.uploadMedia(_bytes(32, 5), _bytes(5000, 1)),
        throwsArgumentError,
      );
    });

    test('a spent budget reads quota_exceeded', () async {
      final box = client(
        httpClient: MockClient(
          (_) async =>
              http.Response(jsonEncode({'error': 'quota_exceeded'}), 429),
        ),
      );
      final result = await box.uploadMedia(_bytes(32, 5), _bytes(4096, 1));
      expect(
        result,
        isA<BoxRefused<BoxMediaRef>>().having(
          (r) => r.code,
          'code',
          BoxCode.quotaExceeded,
        ),
      );
    });
  });
}

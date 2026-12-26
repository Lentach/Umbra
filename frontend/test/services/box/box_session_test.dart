import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:fireplace/services/box/box_device_pause.dart';

import 'package:fireplace/services/box/box_client.dart';
import 'package:fireplace/services/box/box_media_frame.dart';
import 'package:fireplace/services/box/box_outbox.dart';
import 'package:fireplace/services/box/box_session.dart';
import 'package:fireplace/services/box/box_signer.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/box/queue_seal.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/box_fakes.dart';

Uint8List _bytes(int length, int fill) =>
    Uint8List(length)..fillRange(0, length, fill);

Map<String, String> _address(int fill) => {
  'rid': boxB64(_bytes(32, fill)),
  'sid': boxB64(_bytes(32, fill + 1)),
  'nid': boxB64(_bytes(16, fill + 2)),
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ContentKv kv;
  late ContactStore store;
  late FakeBoxSockets sockets;
  late BoxSession session;
  late Map<String, String> address;
  late List<Map<String, Object?>> published;
  final seal = QueueSeal(cipher: PointyGcmSealer(), away: hereAway);

  /// Answers the box like a server holding exactly the queues it created;
  /// [gone] rids are refused on subscribe, as a reaped queue is.
  final gone = <String>{};

  /// What the box answers a `send`; null leaves it unanswered.
  Map<String, Object?>? sendAnswer = {'ok': true};

  /// What the box's media route answers.
  var media = (http.Request req) async => http.Response('', 500);
  final mediaRequests = <http.Request>[];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    kv = await PrefsContentKv.open();
    store = ContactStore(
      open: () async => kv,
      lock: <T>(_, action) => action(),
      accepts: (_) => true,
    );
    await store.open(1);
    address = _address(0x10);
    gone.clear();
    sendAnswer = {'ok': true};
    media = (_) async => http.Response('', 500);
    mediaRequests.clear();
    sockets = FakeBoxSockets()
      ..respond = (_, f) => switch (f.event) {
        'createQueue' => {'ok': true, ...address},
        'subscribe' => {
          'ok': true,
          'refused': [
            for (final s in (f.frame['subs']! as List<Object?>))
              if (gone.contains((s! as Map)['rid']))
                {'rid': (s as Map)['rid'], 'code': 'auth_failed'},
          ],
        },
        'send' => sendAnswer,
        _ => {'ok': true},
      };
    published = [];
    session = BoxSession(
      box: BoxClient(
        signer: hereSigner,
        baseUrl: 'http://box.test',
        socketFactory: sockets.call,
        httpClient: MockClient((req) {
          mediaRequests.add(req);
          return media(req);
        }),
      ),
      store: store,
      emit: (event, data) {
        if (event == 'setRequestQueue') {
          published.add(Map<String, Object?>.from(data! as Map));
        }
      },
      seal: seal,
    )..start();
  });

  tearDown(() => session.dispose());

  Future<void> boxUp(String sockId) async {
    sockets.last.serverConnect(sockId);
    await pumpEventQueue();
  }

  /// One connect of an install that holds its identity: `socketReady`, then
  /// E2E ready (it fires once per connect, `initializeE2E`).
  Future<void> accountReady(int? deviceId) async {
    session
      ..accountReady(deviceId)
      ..e2eReady();
    await pumpEventQueue();
  }

  test(
    'a device still on the LINK GATE never publishes: its token names the '
    "primary's device, so a publish would overwrite the primary's request "
    'queue (found live, 2026-09-25)',
    () async {
      await boxUp('S1');
      session.accountReady(1);
      await pumpEventQueue();
      expect(published, isEmpty, reason: 'no identity yet: E2E never ready');
    },
  );

  test(
    "a reconnect under a new device id waits for THAT connect's E2E ready "
    '(the link rebind: identity adopted on the old token, published only '
    'under the new one)',
    () async {
      await boxUp('S1');
      await accountReady(1);
      session
        ..onRequestQueueSet({'success': true})
        ..accountLost()
        ..accountReady(2);
      await pumpEventQueue();
      expect(published, hasLength(1), reason: 'E2E not ready on this connect');

      session.e2eReady();
      await pumpEventQueue();
      expect(published, hasLength(2));
    },
  );

  test(
    'publishes the request queue once BOTH the box and the account socket '
    'are up — box first',
    () async {
      await boxUp('S1');
      expect(published, isEmpty, reason: 'the account socket is not ready');
      await accountReady(2);
      expect(published, [
        {'sid': address['sid'], 'sealPub': store.requestQueue!.sealPub},
      ]);
    },
  );

  test('— account first', () async {
    await accountReady(2);
    expect(published, isEmpty, reason: 'no queue before the box is up');
    await boxUp('S1');
    expect(published.single['sid'], address['sid']);
  });

  test(
    'an accepted publish is not repeated on a same-device reconnect, and is '
    'repeated for a new device id (a reset re-homes the account)',
    () async {
      await boxUp('S1');
      await accountReady(2);
      session
        ..onRequestQueueSet({'success': true})
        ..accountLost();
      await accountReady(2);
      expect(published, hasLength(1));

      session.accountLost();
      await accountReady(5);
      expect(published, hasLength(2));
    },
  );

  test('a refused publish is sent again on the next ready', () async {
    await boxUp('S1');
    await accountReady(2);
    session.onRequestQueueSet({'success': false, 'error': 'internal'});
    await accountReady(2);
    expect(published, hasLength(2));
  });

  // Mutation (BOX-17): `onRequestQueueSet` re-arms only on `rate_limited`:
  // one failed write leaves the request queue unpublished for the connect.
  test(
    'a publish the server failed (internal, or a code this build does not '
    'know) is sent again after kRequestQueueRetry, with no reconnect',
    () async {
      await boxUp('S1');
      await accountReady(2);
      fakeAsync((async) {
        session.onRequestQueueSet({'success': false, 'error': 'internal'});
        async.elapse(kRequestQueueRetry - const Duration(milliseconds: 1));
        expect(published, hasLength(1), reason: 'not before the wait');
        async.elapse(const Duration(milliseconds: 1));
        expect(published, hasLength(2));

        session.onRequestQueueSet({'success': false, 'error': 'later_code'});
        async.elapse(kRequestQueueRetry);
        expect(published, hasLength(3));

        session.onRequestQueueSet({'success': true});
        async.elapse(kRequestQueueRetry);
        expect(published, hasLength(3), reason: 'accepted: nothing owed');
        expect(session.onBox, isTrue);
      });
    },
  );

  test(
    'a publish the server refused for good (invalid_payload, unknown_device) '
    'is not repeated on a timer: the same publish would be refused again',
    () async {
      await boxUp('S1');
      await accountReady(2);
      fakeAsync((async) {
        for (final error in ['invalid_payload', 'unknown_device']) {
          session.onRequestQueueSet({'success': false, 'error': error});
          async.elapse(kRequestQueueRetry * 2);
        }
        expect(published, hasLength(1));
      });
    },
  );

  test(
    'a failed publish owed a retry is dropped with the account socket',
    () async {
      await boxUp('S1');
      await accountReady(2);
      fakeAsync((async) {
        session
          ..onRequestQueueSet({'success': false, 'error': 'internal'})
          ..accountLost();
        async.elapse(kRequestQueueRetry);
        expect(published, hasLength(1));
      });
    },
  );

  test('a rate-limited publish is sent again after retryAfterMs', () async {
    await boxUp('S1');
    await accountReady(2);
    session.onRequestQueueSet({
      'success': false,
      'error': 'rate_limited',
      'retryAfterMs': 5,
    });
    expect(published, hasLength(1));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await pumpEventQueue();
    expect(published, hasLength(2));
  });

  test(
    'an answer lost with the account socket is sent again on the next ready',
    () async {
      await boxUp('S1');
      await accountReady(2);
      session.accountLost();
      await accountReady(2);
      expect(published, hasLength(2));
    },
  );

  test(
    'a request queue the box refuses on a reconnect (reaped) is replaced and '
    'the new address published',
    () async {
      await boxUp('S1');
      await accountReady(2);
      session.onRequestQueueSet({'success': true});
      final first = address;

      gone.add(first['rid']!);
      address = _address(0x40);
      sockets.last.serverDrop();
      await pumpEventQueue();
      // The box's own backoff opens the next connection (~1-2 s).
      for (var i = 0; i < 100 && sockets.sockets.length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      await boxUp('S2');

      expect(published.map((p) => p['sid']), [first['sid'], address['sid']]);
      expect(store.requestQueue?.rid, address['rid']);
    },
    timeout: const Timeout(Duration(seconds: 20)),
  );

  test(
    'a store that opens only after both sockets are ready (web vault booted '
    'locked, then unlocked) still gets its queue published',
    () async {
      store.close();
      await boxUp('S1');
      await accountReady(2);
      expect(published, isEmpty, reason: 'no store, no queue');

      await store.open(1);
      session.storeOpened();
      await pumpEventQueue();
      expect(published.single['sid'], address['sid']);
    },
  );

  group('inbound contact queues (slice (b))', () {
    /// Stores a friend holding one inbound queue with real key material.
    Future<ContactQueue> friendWithQueue(int peer, int fill) async {
      final auth = const Ed25519BoxSigner().mint();
      final seal = QueueSeal.mintKeyPair();
      final queue = ContactQueue(
        rid: boxB64(_bytes(32, fill)),
        sid: boxB64(_bytes(32, fill + 1)),
        nid: boxB64(_bytes(16, fill + 2)),
        authPriv: boxB64(auth.bytes),
        sealPriv: boxB64(seal.privateKey),
        sealPub: boxB64(seal.publicKey),
      );
      await store.update(
        peer,
        (_) => ContactRecord(
          userId: peer,
          username: 'peer$peer',
          tag: '0001',
          state: ContactState.friend,
          queues: [queue],
        ),
      );
      return queue;
    }

    List<String> subscribedRids() => [
      for (final socket in sockets.sockets)
        for (final f in socket.emitted)
          if (f.event == 'subscribe')
            for (final s in f.frame['subs']! as List<Object?>)
              (s! as Map)['rid']! as String,
    ];

    test('once the box is ready, every contact queue is subscribed', () async {
      final a = await friendWithQueue(42, 0x50);
      final b = await friendWithQueue(43, 0x58);
      await boxUp('S1');
      expect(subscribedRids(), containsAll([a.rid, b.rid]));

      // Already in the box's set: a later trigger does not re-sign them.
      final before = subscribedRids().length;
      session.storeOpened();
      await pumpEventQueue();
      expect(subscribedRids(), hasLength(before));
    });

    /// The own queues the box made so far, under [fakeStart].
    var created = 0;

    /// A session of account [userId] under the fake clock, up on [sockId],
    /// with a store of its own. The box answers `subscribe` with [answer], or
    /// as the healthy one while that answers `serve`, and [followed] gets
    /// what it took.
    BoxSession fakeStart(
      FakeAsync clock, {
      required Object? Function() answer,
      required Set<Object?> followed,
      int userId = 1,
      String sockId = 'S1',
    }) {
      // Opened under the fake clock, or its futures end outside of it.
      store = ContactStore(
        open: () async => kv,
        lock: <T>(_, action) => action(),
        accepts: (_) => true,
      );
      unawaited(store.open(userId));
      clock.flushMicrotasks();
      sockets.respond = (_, f) {
        if (f.event == 'createQueue') {
          return {'ok': true, ..._address(0x70 + 8 * created++)};
        }
        if (f.event != 'subscribe') return {'ok': true};
        final given = answer();
        if (given != 'serve') return given;
        final rids = [
          for (final s in f.frame['subs']! as List<Object?>) (s! as Map)['rid'],
        ];
        followed.addAll(rids.where((rid) => !gone.contains(rid)));
        return {
          'ok': true,
          'refused': [
            for (final rid in rids)
              if (gone.contains(rid)) {'rid': rid, 'code': 'auth_failed'},
          ],
        };
      };
      final started = BoxSession(
        box: BoxClient(
          baseUrl: 'http://box.test',
          // The app's own signer keeps a turn across tests.
          signer: const Ed25519BoxSigner(),
          socketFactory: sockets.call,
        ),
        store: store,
        emit: (_, _) {},
        seal: seal,
      )..start();
      sockets.last.serverConnect(sockId);
      clock.flushMicrotasks();
      return started;
    }

    // Program section 10 row 26: what the box may answer instead of ok, each
    // seen from the real server on a connection that stayed up. The device
    // looked connected and no message came until the next connection.
    for (final (way, answer, wait) in <(String, Object?, Duration)>[
      (
        'is refused for the limit',
        {'ok': false, 'code': 'rate_limited', 'retryAfterMs': 900000},
        const Duration(minutes: 15),
      ),
      (
        'is refused for a fault of the server',
        {'ok': false, 'code': 'internal'},
        const Duration(minutes: 1),
      ),
      ('is not answered at all', null, const Duration(minutes: 1)),
    ]) {
      test('a start whose subscribe $way follows every queue later, on the '
          'same connection', () {
        fakeAsync((clock) {
          created = 0;
          var healthy = false;
          final followed = <Object?>{};
          final started = fakeStart(
            clock,
            answer: () => healthy ? 'serve' : answer,
            followed: followed,
          );
          final socket = sockets.last;
          late ContactQueue friend;
          unawaited(friendWithQueue(42, 0x50).then((q) => friend = q));
          clock.flushMicrotasks();
          started.storeOpened();
          clock.elapse(const Duration(seconds: 16));
          expect(followed, isEmpty);
          healthy = true;
          clock.elapse(wait);

          expect(socket.disposed, isFalse, reason: 'the same connection');
          expect(followed, {
            friend.rid,
            store.requestQueue!.rid,
            store.selfQueue!.rid,
          });
          started.dispose();
        });
      });
    }

    for (final sameConnection in [true, false]) {
      test('an own queue the box client finds gone '
          '${sameConnection ? 'on the same connection' : 'on the next one'} '
          'is replaced at once, and once', () {
        fakeAsync((clock) {
          created = 0;
          Object? answer = sameConnection
              ? {'ok': false, 'code': 'internal'}
              : 'serve';
          final followed = <Object?>{};
          final started = fakeStart(
            clock,
            answer: () => answer,
            followed: followed,
          );
          final dead = {store.requestQueue!.rid, store.selfQueue!.rid};
          expect(created, 2);
          gone.addAll(dead);
          followed.clear();
          answer = 'serve';
          if (sameConnection) {
            clock.elapse(const Duration(seconds: 30));
          } else {
            sockets.last.serverDrop();
            clock.elapse(const Duration(seconds: 5));
            sockets.last.serverConnect('S2');
          }
          clock.flushMicrotasks();

          final now = {store.requestQueue!.rid, store.selfQueue!.rid};
          expect(now.intersection(dead), isEmpty);
          expect(followed, now);
          clock.elapse(const Duration(hours: 1));
          expect(created, 4, reason: 'each replaced once');
          started.dispose();
        });
      });
    }

    // The box has ruled: while a wait runs, asking it once more would not even
    // go out, and what a stranger sends to the dead queue is lost.
    test('an own queue found gone while a wait runs is replaced at once', () {
      fakeAsync((clock) {
        created = 0;
        Object? answer = {'ok': false, 'code': 'internal'};
        final started = fakeStart(clock, answer: () => answer, followed: {});
        final dead = {store.requestQueue!.rid, store.selfQueue!.rid};
        gone.addAll(dead);
        answer = null;
        clock.elapse(const Duration(seconds: 30));
        final later = sockets.last.emitted.last;
        expect(later.event, 'subscribe');

        // Another question meets the limit: 15 minutes in which none goes out.
        answer = {'ok': false, 'code': 'rate_limited', 'retryAfterMs': 900000};
        unawaited(friendWithQueue(42, 0x50));
        clock.flushMicrotasks();
        started.storeOpened();
        clock.flushMicrotasks();
        later.answer({
          'ok': true,
          'refused': [
            for (final rid in dead) {'rid': rid, 'code': 'auth_failed'},
          ],
        });
        clock.elapse(const Duration(seconds: 1));
        expect(
          {store.requestQueue!.rid, store.selfQueue!.rid}.intersection(dead),
          isEmpty,
        );
        expect(created, 4);
        started.dispose();
      });
    });

    test('a sign-out while the wait runs leaves no timer, and the next '
        'account asks for its own queues alone', () {
      fakeAsync((clock) {
        created = 0;
        Object? answer = {
          'ok': false,
          'code': 'rate_limited',
          'retryAfterMs': 900000,
        };
        final followed = <Object?>{};
        final first = fakeStart(
          clock,
          answer: () => answer,
          followed: followed,
        );
        clock.elapse(const Duration(minutes: 5));
        first.dispose();
        clock.flushMicrotasks();
        expect(clock.pendingTimers, isEmpty);

        answer = 'serve';
        final second = fakeStart(
          clock,
          answer: () => answer,
          followed: followed,
          userId: 2,
          sockId: 'S2',
        );
        clock.elapse(const Duration(hours: 1));
        expect(followed, {store.requestQueue!.rid, store.selfQueue!.rid});
        second.dispose();
      });
    });

    test('a store that opens late subscribes them then', () async {
      final a = await friendWithQueue(42, 0x50);
      store.close();
      await boxUp('S1');
      expect(subscribedRids(), isNot(contains(a.rid)));

      await store.open(1);
      session.storeOpened();
      await pumpEventQueue();
      expect(subscribedRids(), contains(a.rid));
    });

    // Mutation: `accountLost` drops `_box.holdSubscribes()` (issue #206): a
    // box connection that outlived the account socket subscribes new queues
    // under a session nobody confirmed.
    test('after the account socket dropped, a queue that appears subscribes '
        'nothing until the next socketReady', () async {
      await boxUp('S1');
      await accountReady(2);
      session.accountLost();

      final a = await friendWithQueue(42, 0x50);
      session.storeOpened();
      await pumpEventQueue();
      expect(
        subscribedRids(),
        isNot(contains(a.rid)),
        reason: 'the session is not confirmed',
      );

      await accountReady(2);
      expect(subscribedRids(), contains(a.rid));
    });

    test('a reader wired after deliveries landed is offered them', () async {
      await boxUp('S1');
      await store.journalDelivery(
        rid: 'r',
        id: 'm',
        peerUserId: 42,
        senderDeviceId: 1,
        signal: '2:AQ==',
        receivedAt: DateTime.utc(2026, 9, 24),
      );
      final offered = <String?>[];
      session.consumer = (entry) async {
        offered.add(entry.signal);
        return true;
      };
      await pumpEventQueue();
      expect(offered, ['2:AQ==']);
    });
  });

  group('sending (slice (c))', () {
    final sealKeys = QueueSeal.mintKeyPair();
    final address = ContactOutbound(
      peerDeviceId: 2,
      sid: boxB64(_bytes(32, 0x70)),
      sealPub: boxB64(sealKeys.publicKey),
      idk: null,
    );

    /// Makes [address] a known sibling's self-queue: the positive ungated
    /// lane (decision item 13), so the tests of the sealing and the upload
    /// mechanics can write to it with no permit.
    Future<void> asSiblingAddress() => store.learnSibling(
      address.peerDeviceId,
      sid: address.sid,
      sealPub: address.sealPub,
    );

    Future<void> friend({ContactState state = ContactState.friend}) =>
        store.update(
          42,
          (_) => ContactRecord(
            userId: 42,
            username: 'peer42',
            tag: '0001',
            state: state,
            outbound: [address],
          ),
        );

    List<EmittedFrame> sends() => [
      for (final socket in sockets.sockets)
        for (final f in socket.emitted)
          if (f.event == 'send') f,
    ];

    test(
      "a friend's addresses, per peer device — ALSO while the box is down, "
      'so a covered peer fails the send instead of taking the old path '
      '(decisions 15, 19)',
      () async {
        await friend();
        expect(session.addressesFor(42).keys, [2], reason: 'box not up yet');
        await boxUp('S1');
        sockets.last.serverDrop();
        await pumpEventQueue();
        expect(session.addressesFor(42)[2]?.sid, address.sid);
        expect(
          await session.deliver(address, Uint8List(4)),
          BoxSendOutcome.notSent,
        );
        expect(session.addressesFor(7), isEmpty, reason: 'no record');
      },
    );

    test('a contact who is not a friend has no address to send to', () async {
      await friend(state: ContactState.blocked);
      await boxUp('S1');
      expect(session.addressesFor(42), isEmpty);
    });

    test('a closed contact store has no address to send to', () async {
      await friend();
      await boxUp('S1');
      store.close();
      expect(session.addressesFor(42), isEmpty);
    });

    test(
      'the peers whose lists a connect re-verifies are exactly the friends '
      'holding an address — no lookup for anyone else (decision 21)',
      () async {
        await friend();
        for (final (id, state, outbound) in [
          (43, ContactState.blocked, [address]),
          (44, ContactState.friend, <ContactOutbound>[]),
        ]) {
          await store.update(
            id,
            (_) => ContactRecord(
              userId: id,
              username: 'peer$id',
              tag: '0001',
              state: state,
              outbound: outbound,
            ),
          );
        }
        expect(session.coveredPeers(), [42]);
      },
    );

    test(
      'deliver seals the body to that address: the blob goes to its sid and '
      "opens under its queue's key",
      () async {
        await boxUp('S1');
        await asSiblingAddress();
        final body = Uint8List.fromList([1, 3, 0, 1, 9, 9]);
        expect(await session.deliver(address, body), BoxSendOutcome.taken);

        final frame = sends().single.frame;
        expect(frame['sid'], address.sid);
        final blob = boxB64Decode(frame['blob'], kBoxBlobBytes)!;
        expect(
          await seal.open(sealKeys.privateKey, sealKeys.publicKey, blob),
          body,
        );
      },
    );

    test(
      "deliver without a mode sends exactly today's frame; with one, the "
      'frame carries `mode` (decision 61, E61a)',
      () async {
        await boxUp('S1');
        await asSiblingAddress();
        expect(
          await session.deliver(address, Uint8List(4)),
          BoxSendOutcome.taken,
        );
        expect(
          await session.deliver(address, Uint8List(4), mode: BoxSendMode.live),
          BoxSendOutcome.taken,
        );
        expect(
          await session.deliver(
            address,
            Uint8List(4),
            mode: BoxSendMode.quiet,
          ),
          BoxSendOutcome.taken,
        );

        final frames = [for (final f in sends()) f.frame];
        expect(frames[0].keys, unorderedEquals(['v', 'sid', 'blob']));
        expect(frames[1], containsPair('mode', 'live'));
        expect(frames[2], containsPair('mode', 'quiet'));
      },
    );

    test(
      'a full queue is told apart from every other refusal: it pauses the '
      'device (E93a); and what the box could only not take now, from what it '
      'will never take (E154a)',
      () async {
        await boxUp('S1');
        await asSiblingAddress();
        for (final (code, outcome) in [
          ('queue_full', BoxSendOutcome.full),
          ('rate_limited', BoxSendOutcome.notSent),
          ('quota_exceeded', BoxSendOutcome.notSent),
          ('internal', BoxSendOutcome.notSent),
          ('a code of a later server', BoxSendOutcome.notSent),
          ('invalid_payload', BoxSendOutcome.failed),
          ('bad_size', BoxSendOutcome.failed),
        ]) {
          sendAnswer = {'ok': false, 'code': code};
          expect(
            await session.deliver(address, Uint8List(4)),
            outcome,
            reason: code,
          );
        }
      },
    );

    test(
      'a frame that went out without an answer is told apart from a '
      'refusal: the box may have stored it (F5)',
      () async {
        await boxUp('S1');
        await asSiblingAddress();
        sendAnswer = {'ok': 'stored?'};
        expect(
          await session.deliver(address, Uint8List(4)),
          BoxSendOutcome.unknown,
          reason: 'an answer this client cannot read',
        );

        sendAnswer = null;
        final dropped = session.deliver(address, Uint8List(4));
        await pumpEventQueue();
        expect(sends(), hasLength(2));
        sockets.last.serverDrop();
        expect(
          await dropped,
          BoxSendOutcome.unknown,
          reason: 'emitted, then the socket dropped',
        );

        expect(
          await session.deliver(address, Uint8List(4)),
          BoxSendOutcome.notSent,
          reason: 'no connection: nothing emitted, nothing can arrive',
        );
        expect(sends(), hasLength(2));
      },
    );

    test(
      'every time the box connection turns ready, the session says so: the '
      'first connect and each reconnect (E19n)',
      () async {
        var ready = 0;
        session.onEachReady = () => ready++;
        await boxUp('S1');
        expect(ready, 1);

        sockets.last.serverDrop();
        await pumpEventQueue();
        // The box's own backoff opens the next connection (~1-2 s).
        for (var i = 0; i < 100 && sockets.sockets.length < 2; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        await boxUp('S2');
        expect(ready, 2);
      },
    );

    test('a box that is not connected takes nothing, and nothing is emitted: '
        'that is no refusal (#479)', () async {
      await asSiblingAddress();
      expect(
        await session.deliver(address, Uint8List(4)),
        BoxSendOutcome.notSent,
      );
      expect(sends(), isEmpty);
    });

    test(
      'an address that is not a canonical sid / 32-byte key fails, never a '
      'throw',
      () async {
        await boxUp('S1');
        for (final bad in [
          ContactOutbound(
            peerDeviceId: 2,
            sid: 'short',
            sealPub: address.sealPub,
            idk: null,
          ),
          ContactOutbound(
            peerDeviceId: 2,
            sid: address.sid,
            sealPub: 'short',
            idk: null,
          ),
        ]) {
          expect(
            await session.deliver(bad, Uint8List(4)),
            BoxSendOutcome.failed,
          );
        }
        expect(sends(), isEmpty);
      },
    );

    test(
      'local ids for sends come from the counter deliveries draw on: never '
      'the same id twice',
      () async {
        final sent = await session.nextLocalId();
        final journaled = await store.journalDelivery(
          rid: 'r',
          id: 'm',
          peerUserId: 42,
          senderDeviceId: 1,
          signal: '2:AQ==',
          receivedAt: DateTime.utc(2026, 9, 24),
        );
        final sentAgain = await session.nextLocalId();
        expect(
          {sent, journaled?.localId, sentAgain},
          hasLength(3),
        );
        expect(sent, greaterThanOrEqualTo(kFirstLocalMessageId));
      },
    );

    test('a closed store hands out no local id', () async {
      store.close();
      expect(await session.nextLocalId(), isNull);
    });

    test(
      "uploadMedia puts the framed body on the box against the address's "
      "sid (that queue's budget pays) and answers the box's reference",
      () async {
        await asSiblingAddress();
        final id = _bytes(32, 0x33);
        media = (_) async => http.Response(
          jsonEncode({
            'id': boxB64(id),
            'bucket': 'd14',
            'expiresAt': '2026-10-10T00:00:00.000Z',
          }),
          201,
        );
        final framed = frameMediaToRung(Uint8List.fromList([1, 2, 3]));
        final result = await session.uploadMedia(address, framed);

        final req = mediaRequests.single;
        expect(req.method, 'POST');
        expect(req.headers['Box-Sid'], address.sid);
        expect(req.bodyBytes, framed);
        expect(
          result,
          isA<BoxOk<BoxMediaRef>>().having((r) => r.value.id, 'id', id),
        );
      },
    );

    test('a refused upload is the refusal, not an answer', () async {
      await asSiblingAddress();
      media = (_) async =>
          http.Response(jsonEncode({'error': 'quota_exceeded'}), 429);
      final result = await session.uploadMedia(
        address,
        frameMediaToRung(Uint8List(1)),
      );
      expect(
        result,
        isA<BoxRefused<BoxMediaRef>>().having(
          (r) => r.code,
          'code',
          BoxCode.quotaExceeded,
        ),
      );
    });

    test(
      'an address that is not a canonical sid, or a body that is not a '
      'ladder size, is refused with nothing sent — never a throw',
      () async {
        final bad = ContactOutbound(
          peerDeviceId: 2,
          sid: 'short',
          sealPub: address.sealPub,
          idk: null,
        );
        expect(
          await session.uploadMedia(bad, frameMediaToRung(Uint8List(1))),
          isA<BoxRefused<BoxMediaRef>>(),
        );
        expect(
          await session.uploadMedia(address, Uint8List(5000)),
          isA<BoxRefused<BoxMediaRef>>().having(
            (r) => r.code,
            'code',
            BoxCode.badSize,
          ),
        );
        expect(
          await session.downloadMedia(Uint8List(31)),
          isA<BoxRefused<Uint8List>>(),
        );
        expect(mediaRequests, isEmpty);
      },
    );

    test(
      "downloadMedia fetches the id's body; a 404 (expired, or never there) "
      'is notFound',
      () async {
        final id = _bytes(32, 0x44);
        final body = frameMediaToRung(Uint8List.fromList([7]));
        media = (_) async => http.Response.bytes(body, 200);
        final got = await session.downloadMedia(id);
        expect(mediaRequests.single.url.path, '/box/media/${boxB64(id)}');
        expect(
          got,
          isA<BoxOk<Uint8List>>().having((r) => r.value, 'body', body),
        );

        media = (_) async => http.Response('', 404);
        expect(
          await session.downloadMedia(id),
          isA<BoxRefused<Uint8List>>().having(
            (r) => r.code,
            'code',
            BoxCode.notFound,
          ),
        );
      },
    );
  });

  test('dispose closes the box connection', () async {
    await boxUp('S1');
    session.dispose();
    expect(sockets.last.disposed, isTrue);
  });

  test(
    'a full device is probed after 1 h, then after a wait that doubles up '
    'to 24 h and stays there (E93a)',
    () {
      var now = DateTime.utc(2026, 10, 5, 12);
      withClock(Clock(() => now), () {
        final pause = BoxDevicePause();
        expect(pause.full(1, 3), isTrue);

        // Each probe spent while the queue stays full: the wait before it.
        final waits = <Duration>[];
        var waited = Duration.zero;
        while (waits.length < 8) {
          now = now.add(const Duration(minutes: 1));
          waited += const Duration(minutes: 1);
          if (!pause.admit(1, 3)) continue;
          waits.add(waited);
          waited = Duration.zero;
          expect(pause.admit(1, 3), isFalse, reason: 'one probe per wait');
          expect(pause.full(1, 3), isFalse, reason: 'the pause goes on');
        }
        expect(waits, [
          for (final h in [1, 2, 4, 8, 16, 24, 24, 24]) Duration(hours: h),
        ]);
        expect(pause.admit(2, 3), isTrue, reason: 'paused per account');
        expect(pause.resume(1, 3), isTrue);
        expect(pause.admit(1, 3), isTrue);
        expect(pause.resume(1, 3), isFalse);
      });
    },
  );
}

import 'dart:async';
import 'dart:typed_data';

import 'package:fireplace/services/box/box_client.dart';
import 'package:fireplace/services/box/box_frame.dart';
import 'package:fireplace/services/box/box_inbox.dart';
import 'package:fireplace/services/box/box_signer.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/box/queue_keys.dart';
import 'package:fireplace/services/box/queue_seal.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:fireplace/services/encryption/content_sealer.dart';
import 'package:fireplace/utils/e2e_persistent_diag.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart' show Curve;
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/box_fakes.dart';

/// A [ContentKv] whose writes can be refused, the way a full or failing
/// backend refuses them.
class _RefusingKv implements ContentKv {
  _RefusingKv(this._inner);

  final ContentKv _inner;
  bool refuse = false;

  @override
  Future<void> reload() => _inner.reload();

  @override
  Future<Map<String, Object>?> authoritativeSnapshot() =>
      _inner.authoritativeSnapshot();

  @override
  String? getString(String key) => _inner.getString(key);

  @override
  int? getInt(String key) => _inner.getInt(key);

  @override
  bool containsKey(String key) => _inner.containsKey(key);

  @override
  Set<String> getKeys() => _inner.getKeys();

  @override
  Future<bool> setString(String key, String value) async =>
      !refuse && await _inner.setString(key, value);

  @override
  Future<bool> setInt(String key, int value) async =>
      !refuse && await _inner.setInt(key, value);

  @override
  Future<bool> remove(String key) => _inner.remove(key);
}

/// The real cipher, whose next unseals can be made to THROW.
class _FaultySealer implements ContentSealer {
  final ContentSealer _inner = PointyGcmSealer();
  bool failUnseal = false;

  @override
  Future<Uint8List?> seal(Uint8List key, Uint8List plaintext) =>
      _inner.seal(key, plaintext);

  @override
  Future<Uint8List?> unseal(Uint8List key, Uint8List sealed) async {
    if (failUnseal) throw StateError('unseal');
    return _inner.unseal(key, sealed);
  }
}

/// The platform signer, whose next signatures can be made to THROW.
class _FaultySigner implements BoxSigner {
  bool fail = false;

  @override
  BoxAuthKey mint() => hereSigner.mint();

  @override
  Future<Uint8List> sign(BoxAuthKey key, List<int> message) async {
    if (fail) throw StateError('sign');
    return hereSigner.sign(key, message);
  }
}

Uint8List _bytes(int length, int fill) =>
    Uint8List(length)..fillRange(0, length, fill);

/// A queue this device owns, with real key material.
ContactQueue _queue(int fill) {
  final auth = const Ed25519BoxSigner().mint();
  final seal = QueueSeal.mintKeyPair();
  return ContactQueue(
    rid: boxB64(_bytes(32, fill)),
    sid: boxB64(_bytes(32, fill + 1)),
    nid: boxB64(_bytes(16, fill + 2)),
    authPriv: boxB64(auth.bytes),
    sealPriv: boxB64(seal.privateKey),
    sealPub: boxB64(seal.publicKey),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final cipher = _FaultySealer();
  final signer = _FaultySigner();
  /// While set, no blob is sealed or opened: the work on the other thread is
  /// still under way.
  Completer<void>? held;
  final seal = QueueSeal(
    cipher: cipher,
    away: <I, R>(work, input) async {
      await held?.future;
      return work(input);
    },
  );
  late _RefusingKv kv;
  late ContactStore store;
  late FakeBoxSockets sockets;
  late BoxClient box;
  late BoxInbox inbox;
  late ContactQueue bobQueue;
  late List<BoxInboxEntry> offered;

  /// What the consumer answers: true = finished with it.
  late bool Function(BoxInboxEntry entry) verdict;

  /// What the box answers an `ack` with.
  late Object? ackAnswer;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    kv = _RefusingKv(await PrefsContentKv.open());
    store = ContactStore(
      open: () async => kv,
      lock: <T>(_, action) => action(),
      accepts: (_) => true,
    );
    await store.open(1);
    bobQueue = _queue(0x10);
    await store.update(
      42,
      (_) => ContactRecord(
        userId: 42,
        username: 'bob',
        tag: '0001',
        state: ContactState.friend,
        queues: [bobQueue],
        legacy: const ContactLegacy(conversationId: 900),
      ),
    );
    ackAnswer = {'ok': true};
    sockets = FakeBoxSockets()
      ..respond = (_, f) => switch (f.event) {
        'subscribe' => {'ok': true, 'refused': <Object>[]},
        'ack' => ackAnswer,
        _ => {'ok': true},
      };
    cipher.failUnseal = false;
    signer.fail = false;
    held = null;
    box = BoxClient(
      baseUrl: 'http://box.test',
      signer: signer,
      socketFactory: sockets.call,
    )..connect();
    sockets.last.serverConnect('S1');
    await pumpEventQueue();

    offered = [];
    verdict = (_) => true;
    inbox = BoxInbox(box: box, store: store, seal: seal)
      ..consumer = (entry) async {
        offered.add(entry);
        return verdict(entry);
      }
      ..start();
  });

  tearDown(() {
    inbox.dispose();
    box.dispose();
  });

  Future<Uint8List> sealed(ContactQueue queue, Uint8List body) async =>
      (await seal.seal(boxB64Decode(queue.sealPub, 32)!, body))!;

  Future<Uint8List> signalBlob(
    ContactQueue queue, {
    int device = 3,
    List<int> signal = const [1, 2, 3, 4],
  }) => sealed(
    queue,
    BoxFrame(
      kind: BoxFrameKind.whisper,
      senderDeviceId: device,
      signal: Uint8List.fromList(signal),
    ).encode(),
  );

  Future<void> push(ContactQueue queue, int idFill, Uint8List blob) async {
    sockets.last.push({
      'rid': queue.rid,
      'id': boxB64(_bytes(16, idFill)),
      'blob': boxB64(blob),
    });
    await pumpEventQueue();
    await inbox.idle;
  }

  List<String> ackedIds() => [
    for (final f in sockets.last.emitted)
      if (f.event == 'ack') f.frame['id']! as String,
  ];

  test('a sealed Signal frame is journaled, acked and offered once', () async {
    await push(bobQueue, 1, await signalBlob(bobQueue));

    final entry = offered.single;
    expect(entry.peerUserId, 42);
    expect(entry.senderDeviceId, 3);
    expect(entry.signal, '2:AQIDBA==');
    expect(entry.rid, bobQueue.rid);
    expect(ackedIds(), [boxB64(_bytes(16, 1))]);
    expect(store.pendingInbox, isEmpty, reason: 'consumed');
    expect(
      kv.getKeys().where((k) => k.contains('boxin')),
      isEmpty,
      reason: 'consumed AND acked: nothing left to map',
    );
  });

  test(
    'a delivery the app cannot read yet is still acked — it waits in the '
    'journal, not in the socket window — and drain offers it again',
    () async {
      verdict = (_) => false;
      await push(bobQueue, 1, await signalBlob(bobQueue));
      expect(ackedIds(), hasLength(1));
      expect(store.pendingInbox, hasLength(1));

      verdict = (_) => true;
      await inbox.drain();
      await inbox.idle;
      expect(offered, hasLength(2));
      expect(offered.last.localId, offered.first.localId);
      expect(store.pendingInbox, isEmpty);
    },
  );

  test(
    'a blob pushed AGAIN after it was read (the ack answer was lost) is '
    'acked, never offered a second time',
    () async {
      ackAnswer = 'lost';
      final blob = await signalBlob(bobQueue);
      await push(bobQueue, 1, blob);
      expect(offered, hasLength(1));

      // Pushed again, and that ack's answer is lost too.
      await push(bobQueue, 1, blob);
      expect(offered, hasLength(1), reason: 'Signal must not see it again');

      ackAnswer = {'ok': true};
      await push(bobQueue, 1, blob);
      expect(offered, hasLength(1));
      expect(ackedIds(), hasLength(3));
      expect(kv.getKeys().where((k) => k.contains('boxin')), isEmpty);
    },
  );

  test(
    'an ack the box refused on a LIVE socket is sent again — no redelivery '
    'needed — once the refusal says it may be',
    () async {
      ackAnswer = {'ok': false, 'code': 'rate_limited', 'retryAfterMs': 20};
      await push(bobQueue, 1, await signalBlob(bobQueue));
      expect(offered, hasLength(1));
      expect(ackedIds(), hasLength(1));

      ackAnswer = {'ok': true};
      await Future<void>.delayed(const Duration(milliseconds: 80));
      await inbox.idle;
      expect(ackedIds(), hasLength(2));
      expect(kv.getKeys().where((k) => k.contains('boxin')), isEmpty);
      expect(offered, hasLength(1), reason: 'a re-ack never re-reads');
    },
  );

  test('drain re-acks every journal row the box never confirmed', () async {
    ackAnswer = 'lost';
    await push(bobQueue, 1, await signalBlob(bobQueue));
    ackAnswer = {'ok': true};
    await inbox.drain();
    await inbox.idle;
    await inbox.idle;
    expect(ackedIds(), hasLength(2));
    expect(kv.getKeys().where((k) => k.contains('boxin')), isEmpty);
  });

  test(
    'a slow read never holds the NEXT delivery unacked: acks run ahead of '
    'the reader',
    () async {
      final gate = Completer<void>();
      inbox.consumer = (entry) async {
        offered.add(entry);
        await gate.future;
        return true;
      };
      sockets.last.push({
        'rid': bobQueue.rid,
        'id': boxB64(_bytes(16, 1)),
        'blob': boxB64(await signalBlob(bobQueue, signal: [1])),
      });
      sockets.last.push({
        'rid': bobQueue.rid,
        'id': boxB64(_bytes(16, 2)),
        'blob': boxB64(await signalBlob(bobQueue, signal: [2])),
      });
      for (var i = 0; i < 50 && ackedIds().length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(ackedIds(), hasLength(2), reason: 'both acked while #1 is read');
      expect(offered, hasLength(1), reason: 'reads stay one at a time');

      gate.complete();
      await inbox.idle;
      expect(offered.map((e) => e.signal), ['2:AQ==', '2:Ag==']);
    },
  );

  // Mutation: `_read` weakens its already-consumed guard to
  // `pendingInbox.isEmpty`: a second row still pending lets a consumed one
  // be read again.
  test(
    'a delivery consumed while its read waits in the queue is not read '
    'again, though another row is still pending',
    () async {
      final gate = Completer<void>();
      inbox.consumer = (entry) async {
        offered.add(entry);
        await gate.future;
        // Not finished with: the app cannot read it yet, so it stays pending.
        return false;
      };
      for (final fill in [1, 2]) {
        sockets.last.push({
          'rid': bobQueue.rid,
          'id': boxB64(_bytes(16, fill)),
          'blob': boxB64(await signalBlob(bobQueue, signal: [fill])),
        });
      }
      for (var i = 0; i < 50 && ackedIds().length < 2; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(ackedIds(), hasLength(2));
      expect(offered, hasLength(1), reason: 'the first read holds the reader');

      // The second row is read and stored by another path meanwhile; the
      // first, not finished with, keeps the journal non-empty.
      final second = store.pendingInbox.singleWhere(
        (e) => e.id == boxB64(_bytes(16, 2)),
      );
      await store.markInboxConsumed(second);
      expect(store.pendingInbox, hasLength(1));

      gate.complete();
      await inbox.idle;
      expect(offered.map((e) => e.signal), ['2:AQ==']);
      expect(store.pendingInbox.map((e) => e.signal), ['2:AQ==']);
    },
  );

  test('deliveries are offered in arrival order', () async {
    await push(bobQueue, 1, await signalBlob(bobQueue, signal: [1]));
    await push(bobQueue, 2, await signalBlob(bobQueue, signal: [2]));
    expect(offered.map((e) => e.signal), ['2:AQ==', '2:Ag==']);
    expect(offered.last.localId, offered.first.localId + 1);
  });

  test(
    'onReadsIdle fires once a batch of reads is done, not between them '
    '(one delivered receipt per drain, E61d)',
    () async {
      final gate = Completer<void>();
      final idleAt = <int>[];
      inbox
        ..consumer = (entry) async {
          offered.add(entry);
          await gate.future;
          return true;
        }
        ..onReadsIdle = () => idleAt.add(offered.length);
      for (final fill in [1, 2, 3]) {
        sockets.last.push({
          'rid': bobQueue.rid,
          'id': boxB64(_bytes(16, fill)),
          'blob': boxB64(await signalBlob(bobQueue, signal: [fill])),
        });
      }
      for (var i = 0; i < 50 && ackedIds().length < 3; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      gate.complete();
      await inbox.idle;
      expect(offered, hasLength(3));
      expect(idleAt, [3]);

      await push(bobQueue, 4, await signalBlob(bobQueue, signal: [4]));
      expect(idleAt, [3, 4], reason: 'the next batch ends in its own call');
    },
  );

  test(
    'a dropped blob whose ack the box refused is acked again once allowed — '
    'no journal row remembers it',
    () async {
      ackAnswer = {'ok': false, 'code': 'rate_limited', 'retryAfterMs': 20};
      await push(bobQueue, 1, _bytes(kBoxBlobBytes, 7));
      expect(ackedIds(), hasLength(1));

      ackAnswer = {'ok': true};
      await Future<void>.delayed(const Duration(milliseconds: 80));
      await inbox.idle;
      expect(ackedIds(), hasLength(2));
      expect(offered, isEmpty);
    },
  );

  test('a blob that does not open is acked and dropped', () async {
    final other = _queue(0x40);
    await push(bobQueue, 1, await signalBlob(other));
    await push(bobQueue, 2, _bytes(kBoxBlobBytes, 7));
    expect(offered, isEmpty);
    expect(ackedIds(), hasLength(2));
    expect(kv.getKeys().where((k) => k.contains('boxin')), isEmpty);
  });

  test('a frame this build cannot read is acked and dropped', () async {
    final body = Uint8List.fromList([0x01, 0x10, 0x00, 0x01, 9, 9, 9]);
    await push(bobQueue, 1, await sealed(bobQueue, body));
    expect(offered, isEmpty);
    expect(ackedIds(), hasLength(1));
  });

  test(
    'a frame naming no account on the request queue is acked, not offered',
    () async {
      final request = _queue(0x60);
      await store.claimRequestQueue(request);
      await push(request, 1, await signalBlob(request));
      expect(offered, isEmpty);
      expect(ackedIds(), hasLength(1));
    },
  );

  test(
    'a queue whose record is gone is acked with the key the box client '
    'holds, then no longer followed',
    () async {
      final auth = QueueKeys.authOf(bobQueue)!;
      await box.subscribe([auth]);
      await store.remove(42);
      await push(bobQueue, 1, await signalBlob(bobQueue));
      expect(offered, isEmpty);
      expect(ackedIds(), [boxB64(_bytes(16, 1))]);
      expect(box.subscribed.map(boxB64), isNot(contains(bobQueue.rid)));
    },
  );

  // Opening a blob takes its time on another thread, and the app goes on
  // meanwhile (issue #376).
  group('while a message is being opened', () {
    /// [blob], or Bob's message, is here on [queue] and its opening has begun.
    Future<void> opening({ContactQueue? queue, Uint8List? blob}) async {
      final here = blob ?? await signalBlob(bobQueue);
      held = Completer<void>();
      sockets.last.push({
        'rid': (queue ?? bobQueue).rid,
        'id': boxB64(_bytes(16, 1)),
        'blob': boxB64(here),
      });
      await pumpEventQueue();
    }

    test('the account signs out and another one signs in: the message goes '
        'into neither store and is not acked', () async {
      await opening();
      inbox.dispose();
      store.close();
      await store.open(7);
      held!.complete();
      await pumpEventQueue();
      expect(store.pendingInbox, isEmpty);
      expect(ackedIds(), isEmpty, reason: 'the box keeps it');
    });

    test('the same on the request queue', () async {
      final request = _queue(0x60);
      await store.claimRequestQueue(request);
      final fromOurOtherDevice = await sealed(
        request,
        BoxFrame(
          kind: BoxFrameKind.whisper,
          senderDeviceId: 2,
          senderUserId: 1,
          signal: Uint8List.fromList(const [1, 2, 3, 4]),
        ).encode(),
      );
      await opening(queue: request, blob: fromOurOtherDevice);
      inbox.dispose();
      store.close();
      await store.open(7);
      held!.complete();
      await pumpEventQueue();
      expect(store.pendingInbox, isEmpty);
      expect(ackedIds(), isEmpty, reason: 'the box keeps it');
    });

    // The passcode locks the page: the store closes and the session lives on.
    // No record holds the queue then either, as if the contact were gone.
    test('the store closes: it is not acked, and comes once the store is open '
        'again', () async {
      await opening();
      store.close();
      held!.complete();
      await pumpEventQueue();
      expect(ackedIds(), isEmpty);
      await store.open(1);
      await inbox.drain();
      expect(offered.single.peerUserId, 42);
      expect(ackedIds(), hasLength(1));
    });

    test('its key work fails here and there: it is tried again by itself', () async {
      inbox.dispose();
      const soon = Duration(milliseconds: 40);
      inbox = BoxInbox(box: box, store: store, seal: seal, ackRetry: soon)
        ..consumer = (entry) async {
          offered.add(entry);
          return true;
        }
        ..start();
      addTearDown(() => Curve.agreementCalculator = null);
      final blob = await signalBlob(bobQueue);
      await E2ePersistentDiag.clear();
      Curve.agreementCalculator = (_, _) => throw StateError('memory');
      await push(bobQueue, 1, blob);
      await Future<void>.delayed(soon * 4);
      expect(ackedIds(), isEmpty, reason: 'an error is no answer');
      expect(
        E2ePersistentDiag.entries.where((l) => l.contains('BOX_INBOX_FAILED')),
        hasLength(1),
        reason: 'said once, not for each try',
      );
      Curve.agreementCalculator = null;
      await Future<void>.delayed(soon * 4);
      await inbox.idle;
      expect(offered, hasLength(1));
      expect(ackedIds(), hasLength(1));
    });

    test('its contact is removed: it is acked and nothing of it stays', () async {
      await opening();
      await store.remove(42);
      held!.complete();
      await pumpEventQueue();
      await inbox.idle;
      expect(offered, isEmpty);
      expect(store.pendingInbox, isEmpty);
      expect(ackedIds(), [boxB64(_bytes(16, 1))]);
    });
  });

  test('a queue neither the store nor the box knows is left alone', () async {
    final stranger = _queue(0x70);
    await push(stranger, 1, await signalBlob(stranger));
    expect(offered, isEmpty);
    expect(ackedIds(), isEmpty);
  });

  test(
    'a delivery the journal refused is NOT acked, and is taken by the next '
    'drain once the store writes again',
    () async {
      final blob = await signalBlob(bobQueue);
      kv.refuse = true;
      await push(bobQueue, 1, blob);
      expect(offered, isEmpty);
      expect(ackedIds(), isEmpty);

      kv.refuse = false;
      await inbox.drain();
      await inbox.idle;
      expect(offered, hasLength(1));
      expect(ackedIds(), hasLength(1));
    },
  );

  test(
    'deliveries landing while the store is closed (a passcode re-lock) fill '
    'the whole socket window, and all of them are journaled once it reopens',
    () async {
      store.close();
      for (var i = 1; i <= 17; i++) {
        await push(bobQueue, i, await signalBlob(bobQueue, signal: [i]));
      }
      expect(ackedIds(), isEmpty);

      await store.open(1);
      await inbox.drain();
      await inbox.idle;
      expect(ackedIds(), hasLength(17));
      expect(offered.map((e) => e.signal).toSet(), hasLength(17));
    },
  );

  test(
    'a delivery whose intake THROWS stays held, unacked — the next drain '
    'journals, acks and offers it once',
    () async {
      cipher.failUnseal = true;
      await push(bobQueue, 1, await signalBlob(bobQueue));
      expect(offered, isEmpty);
      expect(ackedIds(), isEmpty, reason: 'not stored: the box must keep it');

      cipher.failUnseal = false;
      await inbox.drain();
      await inbox.idle;
      expect(offered, hasLength(1));
      expect(ackedIds(), [boxB64(_bytes(16, 1))]);
      expect(store.pendingInbox, isEmpty);

      await inbox.drain();
      await inbox.idle;
      expect(offered, hasLength(1), reason: 'held once, not for good');
      expect(ackedIds(), hasLength(1));
    },
  );

  test(
    'a junk blob whose ack THROWS stays held: the next drain acks it, so it '
    'never keeps a slot of the socket window',
    () async {
      signer.fail = true;
      await push(bobQueue, 1, _bytes(kBoxBlobBytes, 7));
      expect(ackedIds(), isEmpty);

      signer.fail = false;
      await inbox.drain();
      await inbox.idle;
      expect(ackedIds(), [boxB64(_bytes(16, 1))]);
      expect(offered, isEmpty);
    },
  );

  test('with no consumer yet, deliveries wait in the journal', () async {
    inbox.consumer = null;
    await push(bobQueue, 1, await signalBlob(bobQueue));
    expect(ackedIds(), hasLength(1));
    expect(store.pendingInbox, hasLength(1));

    inbox.consumer = (entry) async {
      offered.add(entry);
      return true;
    };
    await inbox.drain();
    await inbox.idle;
    expect(offered, hasLength(1));
  });

  group('sibling deliveries (own account, PR3.1 sibling queues)', () {
    Future<Uint8List> accountBlob(
      ContactQueue queue, {
      required int account,
      int device = 2,
    }) => sealed(
      queue,
      BoxFrame(
        kind: BoxFrameKind.preKey,
        senderDeviceId: device,
        senderUserId: account,
        signal: Uint8List.fromList([7, 7]),
      ).encode(),
    );

    test(
      "a frame on this device's SELF-queue is journaled under the OWN "
      'account, acked and offered',
      () async {
        final self = _queue(0x80);
        await store.claimSelfQueue(self);
        await push(self, 1, await signalBlob(self, device: 2));

        final entry = offered.single;
        expect(entry.peerUserId, 1);
        expect(entry.senderDeviceId, 2);
        expect(ackedIds(), hasLength(1));
      },
    );

    test(
      'on the REQUEST queue, a frame naming THIS account is a sibling: '
      'journaled under the own account, acked and offered',
      () async {
        final request = _queue(0x60);
        await store.claimRequestQueue(request);
        await push(request, 1, await accountBlob(request, account: 1));

        final entry = offered.single;
        expect(entry.peerUserId, 1);
        expect(entry.senderDeviceId, 2);
        expect(entry.signal, '3:Bwc=');
        expect(ackedIds(), hasLength(1));
      },
    );

    test(
      "on the REQUEST queue, a stranger's account-bearing frame WITHOUT a "
      'claim is acked and dropped — only a claim-bearing request opens first '
      'contact',
      () async {
        final request = _queue(0x60);
        await store.claimRequestQueue(request);
        await push(request, 1, await accountBlob(request, account: 99));
        expect(offered, isEmpty);
        expect(ackedIds(), hasLength(1));
        expect(kv.getKeys().where((k) => k.contains('boxin')), isEmpty);
      },
    );

    test(
      'an account-bearing frame on a normal contact queue is not a frame '
      'that queue carries: acked and dropped',
      () async {
        await push(bobQueue, 1, await accountBlob(bobQueue, account: 1));
        expect(offered, isEmpty);
        expect(ackedIds(), hasLength(1));
      },
    );

    test(
      'a sibling handoff landing while the store is closed is held unacked, '
      'and journaled under the own account once it reopens',
      () async {
        final request = _queue(0x60);
        await store.claimRequestQueue(request);
        store.close();
        await push(request, 1, await accountBlob(request, account: 1));
        expect(ackedIds(), isEmpty);

        await store.open(1);
        await inbox.drain();
        await inbox.idle;
        expect(offered.single.peerUserId, 1);
        expect(ackedIds(), hasLength(1));
      },
    );

    test(
      'a sibling row whose ack was lost is re-acked by drain with the '
      "request queue's own key",
      () async {
        final request = _queue(0x60);
        await store.claimRequestQueue(request);
        ackAnswer = 'lost';
        await push(request, 1, await accountBlob(request, account: 1));
        ackAnswer = {'ok': true};
        await inbox.drain();
        await inbox.idle;
        await inbox.idle;
        expect(offered.single.peerUserId, 1);
        expect(ackedIds(), hasLength(2));
        expect(kv.getKeys().where((k) => k.contains('boxin')), isEmpty);
      },
    );
  });

  group('first contact on the REQUEST queue (slice (f), E15c–E15e)', () {
    const claim = '{"u":"eve","g":"0007"}';
    late ContactQueue request;

    setUp(() async {
      request = _queue(0x60);
      await store.claimRequestQueue(request);
      // Keep every journaled row pending, so the journal itself is what the
      // tests read.
      verdict = (_) => false;
    });

    Future<void> record(int userId, ContactState state, {bool box = true}) =>
        store.update(
          userId,
          (_) => ContactRecord(
            userId: userId,
            username: 'eve',
            tag: '0007',
            state: state,
            boxOrigin: box
                ? ContactBoxOrigin(at: DateTime.utc(2026, 9, 20))
                : null,
          ),
        );

    Future<void> pushFrom(
      int account, {
      BoxFrameKind kind = BoxFrameKind.preKey,
      String? carriedClaim = claim,
    }) async => push(
      request,
      1,
      await sealed(
        request,
        BoxFrame(
          kind: kind,
          senderDeviceId: 5,
          senderUserId: account,
          signal: Uint8List.fromList([7, 7]),
          carriedClaim: carriedClaim,
        ).encode(),
      ),
    );

    Matcher journaledFrom(int account, {String? carriedClaim = claim}) =>
        equals([
          isA<BoxInboxEntry>()
              .having((e) => e.peerUserId, 'peerUserId', account)
              .having((e) => e.senderDeviceId, 'senderDeviceId', 5)
              .having((e) => e.viaRequestQueue, 'viaRequestQueue', isTrue)
              .having((e) => e.carriedClaim, 'carriedClaim', carriedClaim),
        ]);

    void expectDropped() {
      expect(store.pendingInbox, isEmpty);
      expect(offered, isEmpty);
      expect(ackedIds(), hasLength(1));
      expect(kv.getKeys().where((k) => k.contains('boxin')), isEmpty);
    }

    test(
      "a stranger's claim-bearing PreKey request is journaled with its claim",
      () async {
        await pushFrom(99);
        expect(store.pendingInbox, journaledFrom(99));
        expect(ackedIds(), hasLength(1));
      },
    );

    test(
      "a FORMER contact's claim-bearing PreKey request is journaled",
      () async {
        await record(99, ContactState.former, box: false);
        await pushFrom(99);
        expect(store.pendingInbox, journaledFrom(99));
      },
    );

    test(
      'a claim-bearing PreKey request from a box pendingIn (a resend) is '
      'journaled',
      () async {
        await record(99, ContactState.pendingIn);
        await pushFrom(99);
        expect(store.pendingInbox, journaledFrom(99));
      },
    );

    test(
      "a stranger's claim-bearing WHISPER frame is no request: dropped",
      () async {
        await pushFrom(99, kind: BoxFrameKind.whisper);
        expectDropped();
      },
    );

    test('a claim-bearing request from a BLOCKED account is dropped', () async {
      await record(99, ContactState.blocked);
      await pushFrom(99);
      expectDropped();
    });

    test('a claim-bearing request from a FRIEND is journaled: their goodbye '
        'may be on its way (#381)', () async {
      await record(99, ContactState.friend);
      await pushFrom(99);
      expect(store.pendingInbox, journaledFrom(99));
    });

    test(
      'a claimless account-bearing frame from a box pendingOut (their queue '
      'handoff = the accept, E15d/E15e) is journaled',
      () async {
        await record(99, ContactState.pendingOut);
        await pushFrom(99, carriedClaim: null);
        expect(store.pendingInbox, journaledFrom(99, carriedClaim: null));
      },
    );

    test(
      'a claimless account-bearing frame from a FRIEND (its queue handoff) '
      'is journaled',
      () async {
        await record(99, ContactState.friend);
        await pushFrom(99, carriedClaim: null);
        expect(store.pendingInbox, journaledFrom(99, carriedClaim: null));
      },
    );
  });
}

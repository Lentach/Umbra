import 'dart:async';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:fireplace/services/box/box_client.dart';
import 'package:fireplace/services/box/box_frame.dart';
import 'package:fireplace/services/box/box_outbox.dart';
import 'package:fireplace/services/box/box_session.dart';
import 'package:fireplace/services/box/box_signer.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/box/queue_seal.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:fireplace/services/encryption/content_sealer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/box_fakes.dart';

Uint8List _bytes(int length, int fill) =>
    Uint8List(length)..fillRange(0, length, fill);

/// The real cipher, whose opening waits for [opening] while one is set, and
/// fails with it.
class _SlowCipher implements ContentSealer {
  final ContentSealer _inner = PointyGcmSealer();
  Completer<void>? opening;

  @override
  Future<Uint8List?> seal(Uint8List key, Uint8List plaintext) =>
      _inner.seal(key, plaintext);

  @override
  Future<Uint8List?> unseal(Uint8List key, Uint8List sealed) async {
    await opening?.future;
    return _inner.unseal(key, sealed);
  }
}

/// Whether the box has brought all it held (`BoxSession.caughtUp`): the box
/// never says so, and a message that is still on its way must not count as
/// read.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeBoxSockets sockets;
  late BoxSession session;
  late ContactStore contacts;
  late ContactQueue bobs;
  late DateTime now;
  final cipher = _SlowCipher();
  late QueueSeal seal;

  /// While false, no `subscribe` is answered.
  late bool answering;

  /// What the box answers a `subscribe`.
  late Map<String, Object?> subscribed;

  /// What the box answers an `ack`; null: nothing.
  late Map<String, Object?>? acked;

  /// While false, no `send` is answered.
  late bool taking;

  /// While set, the read of a delivery is under way.
  Completer<void>? reading;

  /// How many were read.
  late int reads;

  /// The session over its fakes, its clock the hand-set [now]; in [fakeTime]
  /// that of the zone, and nothing made outside of it: a future of another zone
  /// never completes there, and the seals and signatures wait for the last one.
  Future<void> build({bool fakeTime = false}) async {
    seal = QueueSeal(cipher: cipher, away: hereAway);
    reads = 0;
    SharedPreferences.setMockInitialValues({});
    final kv = await PrefsContentKv.open();
    final store = contacts = ContactStore(
      open: () async => kv,
      lock: <T>(_, action) => action(),
      accepts: (_) => true,
    );
    await store.open(1);
    final auth = const Ed25519BoxSigner().mint();
    final keys = QueueSeal.mintKeyPair();
    bobs = ContactQueue(
      rid: boxB64(_bytes(32, 0x10)),
      sid: boxB64(_bytes(32, 0x11)),
      nid: boxB64(_bytes(16, 0x12)),
      authPriv: boxB64(auth.bytes),
      sealPriv: boxB64(keys.privateKey),
      sealPub: boxB64(keys.publicKey),
    );
    await store.update(
      42,
      (_) => ContactRecord(
        userId: 42,
        username: 'bob',
        tag: '0001',
        state: ContactState.friend,
        queues: [bobs],
        legacy: const ContactLegacy(conversationId: 900),
      ),
    );
    answering = true;
    subscribed = {'ok': true, 'refused': <Object>[]};
    acked = {'ok': true};
    taking = true;
    reading = null;
    cipher.opening = null;
    now = DateTime.utc(2026, 12, 25, 9);
    var made = 0x40;
    sockets = FakeBoxSockets()
      ..respond = (_, f) => switch (f.event) {
        'createQueue' => {
          'ok': true,
          'rid': boxB64(_bytes(32, made++)),
          'sid': boxB64(_bytes(32, made++)),
          'nid': boxB64(_bytes(16, made++)),
        },
        'subscribe' => answering ? subscribed : null,
        'ack' => acked,
        'send' => taking ? {'ok': true} : null,
        _ => {'ok': true},
      };
    session = BoxSession(
      box: BoxClient(
        signer: fakeTime ? const Ed25519BoxSigner() : hereSigner,
        baseUrl: 'http://box.test',
        socketFactory: sockets.call,
      ),
      store: store,
      emit: (_, _) {},
      seal: seal,
      now: fakeTime ? () => clock.now() : () => now,
    )
      ..consumer = ((_) async {
        await reading?.future;
        reads++;
        return true;
      })
      ..start();
  }

  setUp(build);
  tearDown(() => session.dispose());

  void pass(int seconds) => now = now.add(Duration(seconds: seconds));

  /// The account and the encryption are ready, the box is not connected yet.
  Future<void> signedIn() async {
    session
      ..accountReady(1)
      ..e2eReady();
    await pumpEventQueue();
  }

  Future<void> connected(String sockId) async {
    sockets.last.serverConnect(sockId);
    await pumpEventQueue();
  }

  /// The box answers every `subscribe` it had left open.
  Future<void> answered() async {
    answering = true;
    for (final f in sockets.last.emitted.where((f) => f.event == 'subscribe')) {
      f.answer(subscribed);
    }
    await pumpEventQueue();
  }

  /// Bob's message [n] comes in; its opening waits for [opens].
  Future<void> delivered(int n, {Completer<void>? opens}) async {
    final frame = BoxFrame(
      kind: BoxFrameKind.whisper,
      senderDeviceId: 3,
      signal: Uint8List.fromList(const [1, 2, 3, 4]),
    ).encode();
    final blob = await seal.seal(boxB64Decode(bobs.sealPub, 32)!, frame);
    cipher.opening = opens;
    sockets.last.push({
      'rid': bobs.rid,
      'id': boxB64(_bytes(16, n)),
      'blob': boxB64(blob!),
    });
    await pumpEventQueue();
  }

  test('three seconds after it answered that every queue is followed, however '
      'long that takes', () async {
    await signedIn();
    pass(60);
    expect(session.caughtUp, isNull, reason: 'no connection');

    answering = false;
    await connected('S1');
    pass(60);
    expect(session.caughtUp, isFalse, reason: 'it has not answered');

    await answered();
    expect(session.caughtUp, isFalse, reason: 'what it held comes now');
    pass(2);
    expect(session.caughtUp, isFalse);
    pass(1);
    expect(session.caughtUp, isTrue);
  });

  test('a delivery starts the three seconds again, from the end of its read',
      () async {
    await signedIn();
    await connected('S1');
    pass(3);
    expect(session.caughtUp, isTrue);

    reading = Completer<void>();
    await delivered(1);
    pass(60);
    expect(session.caughtUp, isFalse, reason: 'it is being read');

    reading!.complete();
    await pumpEventQueue();
    expect(session.caughtUp, isFalse);
    pass(3);
    expect(session.caughtUp, isTrue);
  });

  test('one that is still being opened, or could not be taken, is not here',
      () async {
    await signedIn();
    await connected('S1');
    pass(3);

    final opens = Completer<void>();
    await delivered(1, opens: opens);
    pass(60);
    expect(session.caughtUp, isFalse, reason: 'it is being opened');

    opens.completeError(StateError('no memory'));
    await pumpEventQueue();
    pass(60);
    expect(session.caughtUp, isFalse, reason: 'it waits for another try');
  });

  test('a new connection starts them again', () async {
    await signedIn();
    await connected('S1');
    pass(3);
    sockets.last.serverDrop();
    await pumpEventQueue();
    expect(session.caughtUp, isNull);

    session
      ..accountLost()
      ..accountReady(1)
      ..e2eReady()
      ..resume();
    await pumpEventQueue();
    answering = false;
    await connected('S2');
    pass(60);
    expect(session.caughtUp, isNot(isTrue), reason: 'it has not answered');

    await answered();
    expect(session.caughtUp, isFalse);
    pass(3);
    expect(session.caughtUp, isTrue);
  });

  test('a line that was silent for twenty seconds is not believed: the box may '
      'have given it up and sent a push', () async {
    await signedIn();
    await connected('S1');
    pass(3);
    sockets.last.lastHeardAt = clock.now().subtract(
      const Duration(seconds: 20),
    );
    expect(session.caughtUp, isFalse);

    sockets.last.serverPing();
    expect(session.caughtUp, isTrue);
  });

  test('a queue the box would not follow yet still holds its messages, also '
      'while it is asked again and right after its answer', () async {
    await signedIn();
    subscribed = {'ok': false, 'code': 'rate_limited', 'retryAfterMs': 1};
    await connected('S1');
    pass(60);
    expect(session.caughtUp, isFalse, reason: 'refused');

    answering = false;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await pumpEventQueue();
    pass(60);
    expect(session.caughtUp, isFalse, reason: 'asked again');

    subscribed = {'ok': true, 'refused': <Object>[]};
    await answered();
    expect(session.caughtUp, isFalse, reason: 'what it held comes now');
    pass(3);
    expect(session.caughtUp, isTrue);
  });

  test('an ack without an answer holds back what comes after it', () async {
    await signedIn();
    await connected('S1');
    pass(3);
    acked = {'ok': false, 'code': 'rate_limited', 'retryAfterMs': 60000};
    await delivered(1);
    pass(60);
    expect(session.caughtUp, isFalse);
  });

  test('messages the app cannot read yet wait in the journal', () async {
    await connected('S1');
    pass(60);
    expect(session.caughtUp, isFalse, reason: 'no encryption yet');
  });

  group('is told once on each connection, for the messages that wait in line '
      '(#479)', () {
    /// How often it was told, each time with the line as it stood then.
    late List<BoxLine> told;

    /// [body] on a signed-in session built again in fake time, connected as
    /// S1, whose server pings; [answers]: and answers a `subscribe`.
    void inFakeTime(
      void Function(FakeAsync time) body, {
      bool answers = true,
    }) {
      session.dispose();
      fakeAsync((time) {
        unawaited(build(fakeTime: true));
        time.elapse(const Duration(seconds: 1));
        told = [];
        session.onCaughtUp = () => told.add(session.line);
        unawaited(signedIn());
        time.elapse(const Duration(seconds: 1));
        Timer.periodic(
          const Duration(seconds: 5),
          (_) => sockets.last.serverPing(),
        );
        expect(session.line, BoxLine.down);
        answering = answers;
        sockets.last.serverConnect('S1');
        time.elapse(const Duration(milliseconds: 100));
        expect(session.line, BoxLine.reading);
        body(time);
      });
    }

    test('an empty inbox as well; the next connection begins anew', () {
      inFakeTime((time) {
        time.elapse(const Duration(seconds: 2));
        expect(told, isEmpty);
        time.elapse(const Duration(seconds: 2));
        expect(told, [BoxLine.open]);
        unawaited(delivered(1));
        time.elapse(const Duration(minutes: 10));
        expect(reads, 1);
        expect(told, hasLength(1), reason: 'what comes later is no inbox');
        expect(session.line, BoxLine.open);

        sockets.last.serverDrop();
        expect(session.line, BoxLine.down);
        // The box's own backoff opens the next connection.
        time.elapse(const Duration(seconds: 5));
        sockets.last.serverConnect('S2');
        time.elapse(const Duration(milliseconds: 100));
        expect(session.line, BoxLine.reading);
        time.elapse(const Duration(seconds: 4));
        expect(told, [BoxLine.open, BoxLine.open]);
      });
    });

    test('not on a connection that stands while the box has not answered for '
        'our queues yet: that is one being read, not none', () {
      inFakeTime((time) {
        time.elapse(const Duration(seconds: 4));
        expect(told, [BoxLine.open]);
        sockets.last.serverDrop();
        time.elapse(const Duration(seconds: 5));
        answering = false;
        sockets.last.serverConnect('S2');
        time.elapse(const Duration(seconds: 10));
        expect(session.line, BoxLine.reading);
        expect(told, hasLength(1));

        unawaited(answered());
        time.elapse(const Duration(seconds: 5));
        expect(told, [BoxLine.open, BoxLine.open]);
      });
    });

    test('a message to a friend that the box answers after 20 seconds was '
        'taken', () {
      inFakeTime((time) {
        final his = ContactOutbound(
          peerDeviceId: 3,
          sid: boxB64(_bytes(32, 0x21)),
          sealPub: bobs.sealPub,
          idk: null,
        );
        contacts.update(42, (c) => c!.copyWith(outbound: [his])).ignore();
        time.elapse(const Duration(seconds: 5));
        taking = false;
        BoxSendOutcome? answer;
        session
            .deliverFriend(
              his,
              Uint8List(4),
              permit: session.permitFor(42, to: [his]),
            )
            .then((said) => answer = said)
            .ignore();
        time.elapse(const Duration(seconds: 20));
        expect(answer, isNull);
        sockets.last.emitted.last.answer({'ok': true});
        time.elapse(const Duration(seconds: 1));
        expect(answer, BoxSendOutcome.taken);
      });
    });

    test('never for a connection that broke before that', () {
      inFakeTime((time) {
        time.elapse(const Duration(seconds: 2));
        sockets.last.serverDrop();
        time.elapse(const Duration(minutes: 10));
        expect(told, isEmpty);
      });
    });

    test('not while the inbox is still coming in, a message every two seconds '
        'for longer than it may stand still', () {
      inFakeTime((time) {
        for (var n = 1; n <= 40; n++) {
          unawaited(delivered(n));
          time.elapse(const Duration(seconds: 2));
        }
        expect(reads, 40);
        expect(told, isEmpty);
        time.elapse(const Duration(seconds: 2));
        expect(told, [BoxLine.open]);
      });
    });

    void givenUpAfterAMinute(FakeAsync time) {
      time.elapse(const Duration(seconds: 50));
      expect(told, isEmpty);
      time.elapse(const Duration(seconds: 15));
      expect(told, [BoxLine.open]);
    }

    test('an inbox that stands still behind a subscribe without an answer is '
        'given up on after a minute', () {
      inFakeTime(givenUpAfterAMinute, answers: false);
    });

    test('a phone that slept meanwhile did not wait: the minute begins anew', () {
      inFakeTime((time) {
        time.elapse(const Duration(seconds: 2));
        time.elapseBlocking(const Duration(minutes: 10));
        givenUpAfterAMinute(time);
      }, answers: false);
    });

    test('a page that stood still for some seconds was not quiet: what came '
        'meanwhile is read first', () {
      inFakeTime((time) {
        time
          ..elapse(const Duration(seconds: 1))
          ..elapseBlocking(const Duration(seconds: 6))
          // The overdue look comes before what queued up meanwhile.
          ..elapse(Duration.zero);
        expect(told, isEmpty);
        unawaited(delivered(1));
        time.elapse(const Duration(seconds: 2));
        expect(reads, 1);
        expect(told, isEmpty);
        time.elapse(const Duration(seconds: 5));
        expect(told, [BoxLine.open]);
      });
    });

    test('nor does it wait while the app is locked: what comes is read after '
        'that, and not given up on before', () {
      inFakeTime((time) {
        contacts.close();
        time.elapse(const Duration(minutes: 10));
        expect(told, isEmpty);

        unawaited(contacts.open(1).then((_) => session.storeOpened()));
        time.elapse(const Duration(seconds: 1));
        expect(told, isEmpty);
        time.elapse(const Duration(seconds: 5));
        expect(told, [BoxLine.open]);
      });
    });

    test('and so is one behind an ack without an answer, though that is asked '
        'for again and again', () {
      inFakeTime((time) {
        acked = null;
        unawaited(delivered(1));
        // It is read once its ack is given up on: the last thing that comes.
        time.elapse(const Duration(seconds: 16));
        expect(reads, 1);
        givenUpAfterAMinute(time);
        expect(
          sockets.last.emitted.where((f) => f.event == 'ack').length,
          greaterThan(1),
        );
      });
    });

    test('one that never ends is given up on after five minutes', () {
      inFakeTime((time) {
        for (var n = 1; n <= 118; n++) {
          unawaited(delivered(n));
          time.elapse(const Duration(milliseconds: 2500));
        }
        expect(reads, 118);
        expect(told, isEmpty);
        for (var n = 119; n <= 124; n++) {
          unawaited(delivered(n));
          time.elapse(const Duration(milliseconds: 2500));
        }
        expect(told, [BoxLine.open]);
      });
    });
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/box/queue_seal.dart';
import 'package:fireplace/services/device_link/link_crypto.dart' show hkdfSha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart'
    show Curve, DjbECPrivateKey, DjbECPublicKey;

import '../../support/box_fakes.dart';

Uint8List _body(int length) =>
    Uint8List.fromList(List.generate(length, (i) => (i * 7 + 3) & 0xff));

void main() {
  final seal = QueueSeal(cipher: PointyGcmSealer(), away: hereAway);
  final queue = QueueSeal.mintKeyPair();

  test('a blob is exactly 16384 bytes whatever it carries, and opens', () async {
    for (final length in [0, 1, 500, QueueSeal.maxBodyBytes]) {
      final body = _body(length);
      final blob = (await seal.seal(queue.publicKey, body))!;
      expect(blob, hasLength(kBoxBlobBytes));
      expect(await seal.open(queue.privateKey, queue.publicKey, blob), body);
    }
  });

  // Design §4.3, written out once more by hand: a phone and the web, an old app
  // and a new one read each other only while both keep to these very bytes.
  test('a blob is the one every other build writes and reads', () async {
    Uint8List agree(Uint8List priv, Uint8List pub) =>
        Curve.calculateAgreement(DjbECPublicKey(pub), DjbECPrivateKey(priv));
    Uint8List keyOf(Uint8List shared, Uint8List ephPub) {
      final prk = Hmac(sha256, Uint8List(32)).convert(shared).bytes;
      return Uint8List.fromList(
        Hmac(sha256, prk).convert([
          ...ascii.encode('umbra.box.seal.v1'),
          0,
          ...ephPub,
          ...queue.publicKey,
          1,
        ]).bytes,
      );
    }

    final said = [0, 0, 1, 44, ..._body(300)];

    // Theirs, read by us.
    final eph = QueueSeal.mintKeyPair();
    final theirKey = keyOf(agree(eph.privateKey, queue.publicKey), eph.publicKey);
    final frame = Uint8List(16384 - 1 - 32 - 12 - 16)..setAll(0, said);
    final sealed = (await PointyGcmSealer().seal(theirKey, frame))!;
    final theirs = Uint8List.fromList([1, ...eph.publicKey, ...sealed]);
    expect(
      await seal.open(queue.privateKey, queue.publicKey, theirs),
      _body(300),
    );

    // Ours, read by them.
    final ours = (await seal.seal(queue.publicKey, _body(300)))!;
    expect(ours[0], 1);
    final ephPub = ours.sublist(1, 33);
    final ourKey = keyOf(agree(queue.privateKey, ephPub), ephPub);
    final read = (await PointyGcmSealer().unseal(ourKey, ours.sublist(33)))!;
    expect(read.sublist(0, 304), said);
    expect(read.sublist(304), everyElement(0));
  });

  test('a body one byte over the frame is a caller bug', () {
    expect(
      () => seal.seal(queue.publicKey, _body(QueueSeal.maxBodyBytes + 1)),
      throwsArgumentError,
    );
  });

  test('two seals of one body share no bytes past the version', () async {
    final body = _body(64);
    final a = (await seal.seal(queue.publicKey, body))!;
    final b = (await seal.seal(queue.publicKey, body))!;
    expect(a[0], b[0]);
    expect(a.sublist(1, 33), isNot(b.sublist(1, 33)), reason: 'fresh eph');
    expect(a.sublist(33), isNot(b.sublist(33)));
  });

  test('a blob sealed to one queue opens under no other', () async {
    final other = QueueSeal.mintKeyPair();
    final blob = (await seal.seal(queue.publicKey, _body(10)))!;
    expect(await seal.open(other.privateKey, other.publicKey, blob), isNull);
    // The right private key under a claimed public key that is not its own:
    // the KDF binds the recipient's key, so this fails too.
    expect(await seal.open(queue.privateKey, other.publicKey, blob), isNull);
  });

  test('any flipped byte — header, IV, body, padding or tag — refuses', () async {
    final blob = (await seal.seal(queue.publicKey, _body(10)))!;
    for (final at in [0, 1, 32, 33, 45, 60, 9000, kBoxBlobBytes - 1]) {
      final bent = Uint8List.fromList(blob)..[at] ^= 0x01;
      expect(
        await seal.open(queue.privateKey, queue.publicKey, bent),
        isNull,
        reason: 'byte $at',
      );
    }
    expect(
      await seal.open(queue.privateKey, queue.publicKey, blob.sublist(1)),
      isNull,
    );
  });

  test(
    'a low-order ephemeral is refused: its key is one ANYONE can compute',
    () async {
      // X25519 with the all-zero point outputs 32 zero bytes for every private
      // key, so a forger who knows only the PUBLIC seal key derives the same
      // AEAD key the recipient would. Build exactly that blob.
      final zeroEph = Uint8List(32);
      final key = hkdfSha256(
        ikm: Uint8List(32),
        info: Uint8List.fromList([
          ...ascii.encode('umbra.box.seal.v1\x00'),
          ...zeroEph,
          ...queue.publicKey,
        ]),
        length: 32,
      );
      final frame = Uint8List(QueueSeal.frameBytes)
        ..[3] = 5
        ..setRange(4, 9, ascii.encode('forged'.substring(0, 5)));
      final sealed = (await PointyGcmSealer().seal(key, frame))!;
      final forged = Uint8List.fromList([0x01, ...zeroEph, ...sealed]);
      expect(forged, hasLength(kBoxBlobBytes));
      expect(
        await seal.open(queue.privateKey, queue.publicKey, forged),
        isNull,
      );
    },
  );

  test('a low-order seal key from a hostile peer fails the send, not the app', () async {
    expect(await seal.seal(Uint8List(32), _body(10)), isNull);
  });

  // `open` answering null means "not for this key", and the inbox then acks
  // and drops the message: a helper thread that fails must never say so.
  group('the key work on another thread', () {
    tearDown(() => Curve.agreementCalculator = null);

    test('is not done on this one, and opens to the same bytes', () async {
      final away = QueueSeal(cipher: PointyGcmSealer());
      // A static of this isolate only: another one has its own, unset.
      var here = 0;
      Curve.agreementCalculator = (_, _) {
        here++;
        throw StateError('computed on the thread that draws');
      };
      final blob = (await away.seal(queue.publicKey, _body(40)))!;
      expect(
        await away.open(queue.privateKey, queue.publicKey, blob),
        _body(40),
      );
      expect(here, 0);
      // Each isolate draws its own random numbers: one that began from a fixed
      // seed would use the same ephemeral key, and so the same AES key, twice.
      final again = (await away.seal(queue.publicKey, _body(40)))!;
      expect(again.sublist(1, 33), isNot(blob.sublist(1, 33)));
    });

    test(
      'a helper that fails costs no message: the work is done here',
      () async {
        final dead = QueueSeal(
          cipher: PointyGcmSealer(),
          away: <I, R>(work, input) async =>
              throw IsolateSpawnException('out of memory'),
        );
        final blob = (await dead.seal(queue.publicKey, _body(40)))!;
        expect(
          await dead.open(queue.privateKey, queue.publicKey, blob),
          _body(40),
        );
      },
    );

    test(
      'an error that is no refusal is an error, never "not for this key"',
      () async {
        final blob = (await seal.seal(queue.publicKey, _body(40)))!;
        Curve.agreementCalculator = (_, _) => throw StateError('memory');
        await expectLater(
          seal.open(queue.privateKey, queue.publicKey, blob),
          throwsStateError,
        );
        // A failed send is said with null, and the text stays to be sent again.
        expect(await seal.seal(queue.publicKey, _body(40)), isNull);
      },
    );

    test('blobs come out in the order they were asked for', () async {
      final handed = <Completer<void>>[];
      final slow = QueueSeal(
        cipher: PointyGcmSealer(),
        away: <I, R>(work, input) async {
          final gate = Completer<void>();
          handed.add(gate);
          await gate.future;
          return work(input);
        },
      );
      final done = <String>[];
      final first = slow
          .seal(queue.publicKey, _body(1))
          .then((_) => done.add('first'));
      final second = slow
          .seal(queue.publicKey, _body(2))
          .then((_) => done.add('second'));
      // A blob to open does not wait for the ones being sealed.
      final blob = (await seal.seal(queue.publicKey, _body(3)))!;
      final opened = slow
          .open(queue.privateKey, queue.publicKey, blob)
          .then((_) => done.add('opened'));
      await pumpEventQueue();
      expect(handed, hasLength(2), reason: 'the first seal, and the open');
      handed[1].complete();
      await opened;
      handed[0].complete();
      await first;
      await pumpEventQueue();
      handed[2].complete();
      await second;
      expect(done, ['opened', 'first', 'second']);
    });
  });
}

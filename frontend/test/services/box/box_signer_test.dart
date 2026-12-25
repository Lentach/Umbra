import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ed25519_edwards/ed25519_edwards.dart' as ed;
import 'package:fireplace/services/box/box_signer.dart';
import 'package:flutter_test/flutter_test.dart';

/// Whether [signature] is [key]'s over the one byte [message].
bool _signs(BoxAuthKey key, int message, Uint8List signature) => ed.verify(
  ed.PublicKey(key.publicKey),
  Uint8List.fromList([message]),
  signature,
);

void main() {
  // A reconnect signs `subscribe` for every queue of this device, up to 256 at
  // once, and each signature takes 10 to 16 ms on a phone (issue #376).
  test("the app's own signer leaves the thread free while it signs", () async {
    const count = 64;
    final keys = List.generate(count, (_) => boxSigner.mint());
    var over = false;
    final all = Future.wait([
      for (final (i, key) in keys.indexed) boxSigner.sign(key, [i]),
    ]).whenComplete(() => over = true);
    var turns = 0;
    while (!over) {
      await Future<void>.delayed(Duration.zero);
      turns++;
    }
    final signatures = await all;
    for (final (i, key) in keys.indexed) {
      expect(_signs(key, i, signatures[i]), isTrue, reason: 'signature $i');
    }
    // Signed on this thread, one turn is let through for each signature.
    expect(turns, greaterThan(5 * count));
  });

  test(
    'what is asked for together costs one or two runs, not one each',
    () async {
      var runs = 0;
      final signer = AwayBoxSigner(
        away: <I, R>(work, input) async {
          runs++;
          return work(input);
        },
      );
      final keys = List.generate(20, (_) => signer.mint());
      final signatures = await Future.wait([
        for (final (i, key) in keys.indexed) signer.sign(key, [i]),
      ]);
      for (final (i, key) in keys.indexed) {
        expect(_signs(key, i, signatures[i]), isTrue, reason: 'signature $i');
      }
      expect(runs, lessThanOrEqualTo(2));
    },
  );

  test('a signature asked for during a run comes with the next one', () async {
    final gates = <Completer<void>>[];
    final signer = AwayBoxSigner(
      away: <I, R>(work, input) async {
        final gate = Completer<void>();
        gates.add(gate);
        await gate.future;
        return work(input);
      },
    );
    final key = signer.mint();
    final done = <int>[];
    final first = signer.sign(key, [1]).then((s) => done.add(1));
    await pumpEventQueue();
    final late = signer.sign(key, [2]).then((s) {
      expect(_signs(key, 2, s), isTrue);
      done.add(2);
    });
    await pumpEventQueue();
    expect(gates, hasLength(1), reason: 'one run at a time');
    gates[0].complete();
    await first;
    await pumpEventQueue();
    gates[1].complete();
    await late;
    expect(done, [1, 2]);
  });

  test('a helper that fails costs no signature: they are made here', () async {
    final signer = AwayBoxSigner(
      away: <I, R>(work, input) async =>
          throw IsolateSpawnException('out of memory'),
    );
    final keys = List.generate(3, (_) => signer.mint());
    final signatures = await Future.wait([
      for (final (i, key) in keys.indexed) signer.sign(key, [i]),
    ]);
    for (final (i, key) in keys.indexed) {
      expect(_signs(key, i, signatures[i]), isTrue, reason: 'signature $i');
    }
  });
}

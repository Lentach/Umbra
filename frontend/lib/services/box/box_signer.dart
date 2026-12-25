import 'dart:async';
import 'dart:typed_data';

import 'package:ed25519_edwards/ed25519_edwards.dart' as ed;

import '../../utils/e2e_diag_log.dart';
import 'box_signer_stub.dart'
    if (dart.library.js_interop) 'box_signer_web.dart'
    as platform;
import 'crypto_away.dart';

/// A queue's auth key (design §4.3: one Ed25519 key per queue, never the seal
/// key). Stored as [bytes] = seed(32) ‖ publicKey(32), the libsodium/Go
/// layout, so loading a key never pays a scalar multiplication — a reconnect
/// re-signs `subscribe` for every queue this device holds.
class BoxAuthKey {
  BoxAuthKey._(this.bytes);

  /// Throws [ArgumentError] unless [bytes] is 64 long. Copies: the caller's
  /// buffer may be zeroed or reused.
  factory BoxAuthKey.fromBytes(List<int> bytes) {
    if (bytes.length != 64) {
      throw ArgumentError.value(bytes.length, 'bytes', 'must be 64');
    }
    return BoxAuthKey._(Uint8List.fromList(bytes));
  }

  final Uint8List bytes;

  Uint8List get seed => Uint8List.sublistView(bytes, 0, 32);
  Uint8List get publicKey => Uint8List.sublistView(bytes, 32);
}

/// The ONE signature the box verifies: pure Ed25519 (RFC 8032), checked by
/// node `crypto.verify` (`backend/src/box/box-signature.ts`). libsignal's
/// XEdDSA is a different scheme node cannot check.
///
/// Asynchronous because a reconnect signs `subscribe` for every queue this
/// device holds (up to 256 per chunk) and that must never hold the UI: the
/// pure-Dart signature compiled to JS costs ~8–9 ms, so 256 of them in one
/// go froze the web app for ~2 s (measured 2026-09-23, Chromium 153, -O4).
abstract interface class BoxSigner {
  /// A fresh key from a secure random seed.
  BoxAuthKey mint();

  /// The 64-byte signature of [message] under [key].
  Future<Uint8List> sign(BoxAuthKey key, List<int> message);
}

/// This platform's signer: the browser's own Ed25519 on the web (pure Dart
/// where the browser has none), pure Dart on another thread elsewhere.
/// One per process, so the web one imports each key once.
final BoxSigner boxSigner = platform.platformBoxSigner();

class Ed25519BoxSigner implements BoxSigner {
  /// [yields]: every signature waits for the one before it, then for one
  /// event-loop turn. Only one turn is ever pending, so work that arrives
  /// during a burst (a Dart timer, a frame) runs after at most one more
  /// signature. Queued all at once, 256 turns would all run ahead of it.
  const Ed25519BoxSigner({this.yields = false});

  final bool yields;

  /// The last yielding signature asked for; the next one starts after it.
  static Future<void> _last = Future<void>.value();

  @override
  BoxAuthKey mint() => BoxAuthKey.fromBytes(ed.generateKey().privateKey.bytes);

  @override
  Future<Uint8List> sign(BoxAuthKey key, List<int> message) async {
    if (!yields) return _sign(key, message);
    final previous = _last;
    final done = Completer<void>();
    _last = done.future;
    try {
      await previous;
      await Future<void>.delayed(Duration.zero);
      return _sign(key, message);
    } finally {
      done.complete();
    }
  }

  static Uint8List _sign(BoxAuthKey key, List<int> message) => ed.sign(
    ed.PrivateKey(Uint8List.fromList(key.bytes)),
    Uint8List.fromList(message),
  );
}

/// Pure Dart on another thread ([CryptoAway], issue #376: 10 to 16 ms for each
/// signature on a phone). What is asked for while one run is under way is
/// gathered, and the next run signs all of it in the order asked: the 256
/// `subscribe` of a reconnect cost one or two runs.
class AwayBoxSigner implements BoxSigner {
  AwayBoxSigner({CryptoAway away = cryptoAway}) : _away = away;

  final CryptoAway _away;
  final List<
    ({BoxAuthKey key, Uint8List message, Completer<Uint8List> signature})
  >
  _asked = [];
  bool _running = false;

  /// For a run that the other thread could not do: here, with a turn between
  /// the signatures, so that a whole reconnect does not stop the screen.
  static const BoxSigner _here = Ed25519BoxSigner(yields: true);

  @override
  BoxAuthKey mint() => _here.mint();

  @override
  Future<Uint8List> sign(BoxAuthKey key, List<int> message) {
    final signature = Completer<Uint8List>();
    _asked.add((
      key: key,
      message: Uint8List.fromList(message),
      signature: signature,
    ));
    if (!_running) {
      _running = true;
      // After this turn: what is asked for together is signed together.
      scheduleMicrotask(() => unawaited(_run()));
    }
    return signature.future;
  }

  Future<void> _run() async {
    while (_asked.isNotEmpty) {
      final run = [..._asked];
      _asked.clear();
      List<Uint8List>? signatures;
      try {
        signatures = await _away(_signAll, [
          for (final a in run) (key: a.key.bytes, message: a.message),
        ]);
      } on Object catch (e) {
        E2eDiagLog.add('BOX_CRYPTO_HERE', {'error': e.runtimeType.toString()});
      }
      for (final (i, a) in run.indexed) {
        a.signature.complete(
          signatures == null
              ? _here.sign(a.key, a.message)
              : Future.value(signatures[i]),
        );
      }
    }
    _running = false;
  }

  static List<Uint8List> _signAll(
    List<({Uint8List key, Uint8List message})> asked,
  ) => [
    for (final a in asked) ed.sign(ed.PrivateKey(a.key), a.message),
  ];
}

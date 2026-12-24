import 'dart:convert';
import 'dart:typed_data';

import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';

import '../device_link/link_crypto.dart' show hkdfSha256;
import '../encryption/content_sealer.dart';
import 'box_wire.dart';
import 'crypto_away.dart';

/// A queue's X25519 seal key pair, raw 32-byte halves. Minted by the queue's
/// owner at `createQueue`; the private half never leaves the device, the
/// public half travels to the peer beside the sid, inside E2E.
class QueueSealKeyPair {
  const QueueSealKeyPair({required this.privateKey, required this.publicKey});

  final Uint8List privateKey;
  final Uint8List publicKey;
}

/// The outer layer of every box blob (design §4.3): an ECIES seal to the
/// queue's seal key, padded to exactly [kBoxBlobBytes].
///
///   key  = HKDF-SHA256(X25519(eph, sealPub),
///            info = "umbra.box.seal.v1" 0x00 ‖ ephPub ‖ sealPub, 32)
///   blob = 0x01 ‖ ephPub(32) ‖ IV(12) ‖ AES-256-GCM(frame) ‖ tag(16)
///   frame = uint32be(len) ‖ body ‖ zeros, exactly [frameBytes] long
///
/// A fresh ephemeral per blob, so the key never repeats and two seals of the
/// same body share no byte. Binding both public keys into the KDF means a
/// blob sealed to one queue opens under no other. The seal target is the
/// QUEUE's key, never the account identity key: linked devices share the
/// identity, so a revoked device could otherwise open every seal forever.
/// No outer forward secrecy (the Signal ratchet inside carries it).
///
/// The key work of a blob (its ephemeral pair, agreement, HKDF) is pure Dart
/// and takes 23 to 58 ms on a phone, so it is done on another thread
/// ([CryptoAway], issue #376); the AES step is native and stays here. Blobs are
/// sealed one after the other, so two of them leave in the order they were
/// asked for. Opening waits for nothing: the inbox asks for one at a time.
///
/// HKDF is `link_crypto`'s (salt = 32 zero bytes); X25519 is libsignal's
/// `Curve`, the same construction as the link ceremony. The AEAD is a
/// [ContentSealer] seam — production [AesGcmContentSealer]; a test injects a
/// pure-Dart GCM because webcrypto cannot load under `flutter test` here.
class QueueSeal {
  QueueSeal({ContentSealer? cipher, CryptoAway away = cryptoAway})
    : _cipher = cipher ?? AesGcmContentSealer(),
      _away = away;

  final ContentSealer _cipher;
  final CryptoAway _away;
  final CryptoLane _seals = CryptoLane();

  static const int _version = 0x01;
  static const int _keyBytes = 32;
  static const int _ivBytes = 12;
  static const int _tagBytes = 16;
  static const int _headerBytes = 1 + _keyBytes;

  /// The sealed frame: everything the blob does not spend on header, IV, tag.
  static const int frameBytes =
      kBoxBlobBytes - _headerBytes - _ivBytes - _tagBytes;

  /// The longest body one blob carries.
  static const int maxBodyBytes = frameBytes - 4;

  static final Uint8List _info = ascii.encode('umbra.box.seal.v1\x00');

  static QueueSealKeyPair mintKeyPair() {
    final pair = Curve.generateKeyPair();
    return QueueSealKeyPair(
      privateKey: Uint8List.fromList(
        (pair.privateKey as DjbECPrivateKey).privateKey,
      ),
      publicKey: Uint8List.fromList(
        (pair.publicKey as DjbECPublicKey).publicKey,
      ),
    );
  }

  /// [body] sealed to [sealPub] as one [kBoxBlobBytes] blob, or null when it
  /// could not be sealed: a low-order [sealPub] from a hostile peer, or an error
  /// there and here (callers treat null as a failed send, never as empty).
  /// Throws [ArgumentError] for a body over [maxBodyBytes] or a key that is not
  /// 32 bytes: those are caller bugs, not runtime conditions.
  Future<Uint8List?> seal(Uint8List sealPub, Uint8List body) async {
    if (sealPub.length != _keyBytes) {
      throw ArgumentError.value(sealPub.length, 'sealPub', 'must be 32 bytes');
    }
    if (body.length > maxBodyBytes) {
      throw ArgumentError.value(body.length, 'body', 'over $maxBodyBytes');
    }
    return _seals.run(() async {
      final ({Uint8List ephPub, Uint8List key})? minted;
      try {
        minted = await awayOrHere(_away, _mintKey, Uint8List.fromList(sealPub));
      } on Object {
        return null;
      }
      if (minted == null) return null;
      final sealed = await _cipher.seal(minted.key, _frame(body));
      if (sealed == null ||
          sealed.length != _ivBytes + frameBytes + _tagBytes) {
        return null;
      }
      return Uint8List(kBoxBlobBytes)
        ..[0] = _version
        ..setRange(1, _headerBytes, minted.ephPub)
        ..setRange(_headerBytes, kBoxBlobBytes, sealed);
    });
  }

  /// The body of [blob] if it was sealed to this key pair; null for anything
  /// else — another queue's blob, a tampered byte, a wrong size or version.
  ///
  /// Null is an answer about the BLOB: the inbox acks and drops it for that.
  /// Key work that could not be done at all throws, and the blob is kept. The
  /// one exception is the AES step, whose [ContentSealer] says null for an error
  /// of its own too (program §10, row 69).
  Future<Uint8List?> open(
    Uint8List sealPriv,
    Uint8List sealPub,
    Uint8List blob,
  ) async {
    if (blob.length != kBoxBlobBytes || blob[0] != _version) return null;
    if (sealPriv.length != _keyBytes || sealPub.length != _keyBytes) {
      return null;
    }
    final key = await awayOrHere(_away, _agreedKey, (
      priv: Uint8List.fromList(sealPriv),
      pub: Uint8List.fromList(sealPub),
      ephPub: blob.sublist(1, _headerBytes),
    ));
    if (key == null) return null;
    final frame = await _cipher.unseal(
      key,
      Uint8List.sublistView(blob, _headerBytes),
    );
    if (frame == null || frame.length != frameBytes) return null;
    final length =
        (frame[0] << 24) | (frame[1] << 16) | (frame[2] << 8) | frame[3];
    if (length > maxBodyBytes) return null;
    return Uint8List.fromList(Uint8List.sublistView(frame, 4, 4 + length));
  }

  // ---------- The key work, bytes in and bytes out ([CryptoAway]) ----------

  /// A fresh ephemeral and the AEAD key it agrees on with [sealPub]; null when
  /// the point is refused ([_agree]).
  static ({Uint8List ephPub, Uint8List key})? _mintKey(Uint8List sealPub) {
    final eph = mintKeyPair();
    final shared = _agree(eph.privateKey, sealPub);
    if (shared == null) return null;
    return (
      ephPub: eph.publicKey,
      key: _deriveKey(shared, eph.publicKey, sealPub),
    );
  }

  /// The AEAD key a blob with that `ephPub` was sealed under for this key pair; null
  /// when the point is refused ([_agree]).
  static Uint8List? _agreedKey(
    ({Uint8List priv, Uint8List pub, Uint8List ephPub}) k,
  ) {
    final shared = _agree(k.priv, k.ephPub);
    return shared == null ? null : _deriveKey(shared, k.ephPub, k.pub);
  }

  /// X25519 of the two; null for the one refusal the library knows, a
  /// low-order point: `x25519` 0.1.2 throws [ArgumentError] on an all-zero output
  /// (RFC 7748 §6.1's check), and for 32-byte halves on nothing else. Any other
  /// error is no word about the point (memory, a broken build) and goes on up.
  static Uint8List? _agree(Uint8List priv, Uint8List pub) {
    try {
      return Curve.calculateAgreement(
        DjbECPublicKey(pub),
        DjbECPrivateKey(priv),
      );
      // The library's only word for a refused point.
      // ignore: avoid_catching_errors
    } on ArgumentError {
      return null;
    }
  }

  /// The AEAD key. A low-order point never gets here ([_agree]), so no blob is
  /// ever keyed to a value anyone could compute from the public key alone.
  static Uint8List _deriveKey(
    Uint8List shared,
    Uint8List ephPub,
    Uint8List sealPub,
  ) => hkdfSha256(
    ikm: shared,
    info: Uint8List.fromList([..._info, ...ephPub, ...sealPub]),
    length: 32,
  );

  /// `uint32be(length) ‖ body ‖ zeros`, exactly [frameBytes] — the contact
  /// backup's framing (`contact_backup.dart`), to one fixed size.
  static Uint8List _frame(Uint8List body) => Uint8List(frameBytes)
    ..[0] = (body.length >> 24) & 0xff
    ..[1] = (body.length >> 16) & 0xff
    ..[2] = (body.length >> 8) & 0xff
    ..[3] = body.length & 0xff
    ..setRange(4, 4 + body.length, body);
}

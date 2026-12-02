import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:libsignal_protocol_dart/libsignal_protocol_dart.dart';
import 'package:fireplace/services/encryption/signal_stores.dart';

/// In-memory [DualStorage] that parks the next delete of a pending-candidate
/// row until the test releases it.
class _HoldPendingDeleteStorage extends DualStorage {
  _HoldPendingDeleteStorage() : super(const FlutterSecureStorage());

  final Map<String, String> store = {};
  bool armed = false;
  final Completer<void> parked = Completer<void>();
  final Completer<void> _released = Completer<void>();

  void release() => _released.complete();

  @override
  Future<void> write({required String key, required String value}) async {
    store[key] = value;
  }

  @override
  Future<String?> read({required String key}) async => store[key];

  @override
  Future<void> delete({required String key}) async {
    if (armed && key.contains('pending_account_identity_')) {
      armed = false;
      parked.complete();
      await _released.future;
    }
    store.remove(key);
  }

  @override
  Future<Map<String, String>> readAll() async => Map.of(store);
}

/// In-memory [DualStorage] that parks the next write of an ACCOUNT anchor row
/// (before it lands) until the test releases it: a writer caught between its
/// read of the anchor and its write.
class _HoldAnchorWriteStorage extends DualStorage {
  _HoldAnchorWriteStorage() : super(const FlutterSecureStorage());

  final Map<String, String> store = {};
  bool armed = false;
  final Completer<void> parked = Completer<void>();
  final Completer<void> _released = Completer<void>();

  void release() => _released.complete();

  @override
  Future<void> write({required String key, required String value}) async {
    if (armed && key.contains('account_identity_')) {
      armed = false;
      parked.complete();
      await _released.future;
    }
    store[key] = value;
  }

  @override
  Future<String?> read({required String key}) async => store[key];

  @override
  Future<void> delete({required String key}) async {
    store.remove(key);
  }

  @override
  Future<Map<String, String>> readAll() async => Map.of(store);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('ENC-05: a second engine reads the account anchor the first one '
      'advanced, not its own memo of the old one', () async {
    // Two engines (two web tabs) over one store. Fail-before: the second kept
    // the key it read first, so buildSession compared the peer's new bundle
    // to a stale anchor and every send failed closed until a reload.
    FlutterSecureStorage.setMockInitialValues({});
    final tabA = SecureIdentityKeyStore(
      DualStorage(const FlutterSecureStorage()),
      'test_',
    );
    final tabB = SecureIdentityKeyStore(
      DualStorage(const FlutterSecureStorage()),
      'test_',
    );
    const address = SignalProtocolAddress('peer', 1);
    final first = generateIdentityKeyPair().getPublicKey();
    final second = generateIdentityKeyPair().getPublicKey();
    await tabA.saveIdentity(address, first);
    expect(
      (await tabB.getAccountIdentity('peer'))?.serialize(),
      first.serialize(),
    );

    await tabA.stagePendingAccountIdentity('peer', second);
    expect(
      await tabA.promotePendingAccountIdentity(
        'peer',
        expectedIdentityBase64: SecureIdentityKeyStore.encodedOf(second),
      ),
      isTrue,
    );

    expect(
      (await tabB.getAccountIdentity('peer'))?.serialize(),
      second.serialize(),
    );
  });

  test('ENC-03: a candidate a decrypt records while a promote is deleting '
      'the acknowledged one is not erased by that delete', () async {
    final storage = _HoldPendingDeleteStorage();
    final store = SecureIdentityKeyStore(storage, 'test_');
    const address = SignalProtocolAddress('peer', 1);
    final pinned = generateIdentityKeyPair().getPublicKey();
    final shown = generateIdentityKeyPair().getPublicKey();
    final arriving = generateIdentityKeyPair().getPublicKey();
    await store.saveIdentity(address, pinned);
    await store.stagePendingAccountIdentity('peer', shown);

    // The human confirms the candidate they were shown; the promote has
    // pinned it and is deleting the slot when a decrypt presents ANOTHER key.
    storage.armed = true;
    final promote = store.promotePendingAccountIdentity(
      'peer',
      expectedIdentityBase64: SecureIdentityKeyStore.encodedOf(shown),
    );
    await storage.parked.future;
    final decrypt = store.isTrustedIdentity(
      address,
      arriving,
      Direction.receiving,
    );
    await pumpEventQueue();
    storage.release();

    expect(await promote, isTrue);
    expect(await decrypt, isTrue);
    expect(
      (await store.pendingAccountIdentity('peer'))?.serialize(),
      arriving.serialize(),
      reason: 'the new candidate was never shown or promoted; erasing it '
          'leaves the per-device row on a key the anchor refuses',
    );
  });

  group('SecureIdentityKeyStore.isTrustedIdentity', () {
    late SecureIdentityKeyStore store;

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      final storage = DualStorage(const FlutterSecureStorage());
      store = SecureIdentityKeyStore(storage, 'test_');
    });

    test('trusts first-time identity (TOFU)', () async {
      final keyPair = generateIdentityKeyPair();
      final address = SignalProtocolAddress('user1', 1);
      final result = await store.isTrustedIdentity(
          address, keyPair.getPublicKey(), Direction.sending);
      expect(result, isTrue);
    });

    test('trusts same identity seen again', () async {
      final keyPair = generateIdentityKeyPair();
      final address = SignalProtocolAddress('user1', 1);
      await store.saveIdentity(address, keyPair.getPublicKey());
      final result = await store.isTrustedIdentity(
          address, keyPair.getPublicKey(), Direction.sending);
      expect(result, isTrue);
    });

    test('accepts new identity from peer who rotated keys', () async {
      final oldKeyPair = generateIdentityKeyPair();
      final address = SignalProtocolAddress('user1', 1);
      await store.saveIdentity(address, oldKeyPair.getPublicKey());

      // Peer regenerated keys (storage eviction / reinstall)
      final newKeyPair = generateIdentityKeyPair();

      final result = await store.isTrustedIdentity(
          address, newKeyPair.getPublicKey(), Direction.receiving);

      // Rotation is accepted (TOFU with rotation trust) — see signal_stores.dart saveIdentity.
      expect(result, isTrue);
    });

    test('stores updated identity after key rotation so next check also trusts it', () async {
      final oldKeyPair = generateIdentityKeyPair();
      final address = SignalProtocolAddress('user1', 1);
      await store.saveIdentity(address, oldKeyPair.getPublicKey());

      final newKeyPair = generateIdentityKeyPair();
      await store.isTrustedIdentity(
          address, newKeyPair.getPublicKey(), Direction.receiving);

      // The rotated identity must be PERSISTED, not just accepted: getIdentity
      // returns the new key and no longer the old one. Fails if saveIdentity
      // stopped writing the rotated key.
      final stored = await store.getIdentity(address);
      expect(stored, isNotNull);
      expect(stored!.serialize(), newKeyPair.getPublicKey().serialize());
      expect(stored.serialize(),
          isNot(equals(oldKeyPair.getPublicKey().serialize())));
    });

    test('rejects null identity (does not trust or throw)', () async {
      final address = SignalProtocolAddress('user1', 1);
      final result =
          await store.isTrustedIdentity(address, null, Direction.receiving);
      expect(result, isFalse);
    });
  });

  group('first-contact account anchor: stage and saveIdentity', () {
    late _HoldAnchorWriteStorage storage;
    late SecureIdentityKeyStore store;
    late List<String> pinned;
    late IdentityKey k1;
    late IdentityKey k2;
    const anchorRow = 'test_account_identity_peer';

    setUp(() {
      storage = _HoldAnchorWriteStorage();
      store = SecureIdentityKeyStore(storage, 'test_');
      pinned = [];
      store.onAccountPinned = (name, identity) => pinned.add(identity);
      k1 = generateIdentityKeyPair().getPublicKey();
      k2 = generateIdentityKeyPair().getPublicKey();
    });

    String enc(IdentityKey k) => SecureIdentityKeyStore.encodedOf(k);

    test('saveIdentity pins first, stage runs in between: one key stored, '
        'stage reports it truthfully', () async {
      storage.armed = true;
      final saved = store.saveIdentity(
        const SignalProtocolAddress('peer', 2),
        k2,
      );
      await storage.parked.future;
      final staged = store.stageAccountIdentity('peer', k1);
      await pumpEventQueue();
      storage.release();
      final stagedResult = await staged;
      await saved;

      expect(storage.store[anchorRow], enc(k2), reason: 'first writer pins');
      expect(stagedResult, isFalse, reason: 'the stored key is not K1');
      expect(pinned, [enc(k2)], reason: 'one pin, announced once');
      expect(store.accountAnchorSync('peer'), enc(k2));
    });

    test('stage pins first, saveIdentity runs in between: the pin stays '
        "stage's and saveIdentity does not move it", () async {
      storage.armed = true;
      final staged = store.stageAccountIdentity('peer', k1);
      await storage.parked.future;
      final saved = store.saveIdentity(
        const SignalProtocolAddress('peer', 2),
        k2,
      );
      await pumpEventQueue();
      storage.release();
      final stagedResult = await staged;
      await saved;

      expect(storage.store[anchorRow], enc(k1), reason: 'first writer pins');
      expect(stagedResult, isTrue);
      expect(pinned, [enc(k1)], reason: 'one pin, announced once');
      expect(store.accountAnchorSync('peer'), enc(k1));
    });

    test('two concurrent stages with different keys: one wins, the other '
        'returns false and the store is unchanged', () async {
      storage.armed = true;
      final first = store.stageAccountIdentity('peer', k1);
      await storage.parked.future;
      final second = store.stageAccountIdentity('peer', k2);
      await pumpEventQueue();
      storage.release();

      expect([await first, await second], [true, false]);
      expect(storage.store[anchorRow], enc(k1));
      expect(pinned, [enc(k1)]);
    });

    test('sequential paths never wait on themselves: first contact through '
        'isTrustedIdentity, then stage of the same and of another key', () async {
      const address = SignalProtocolAddress('peer', 1);
      expect(
        await store.isTrustedIdentity(address, k1, Direction.receiving),
        isTrue,
      );
      expect(storage.store[anchorRow], enc(k1));
      expect(await store.stageAccountIdentity('peer', k1), isTrue);
      expect(await store.stageAccountIdentity('peer', k2), isFalse);
      expect(storage.store[anchorRow], enc(k1), reason: 'stage never moves');
      await store.saveIdentity(const SignalProtocolAddress('peer', 2), k2);
      expect(storage.store[anchorRow], enc(k1), reason: 'save never moves');
      expect(pinned, [enc(k1)]);
    });
  });
}

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fireplace/services/encryption/content_key_manager.dart';
import 'package:fireplace/services/secure_kv.dart';
import 'package:fireplace/services/encryption/content_sealer.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:fireplace/services/encryption/native_content_store.dart';
import 'package:fireplace/services/encryption/record_db.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/utils/e2e_persistent_diag.dart';

import '../support/native_webcrypto.dart';

/// Secure storage fake with the failure modes the store defends against:
/// throwing enumeration (transient Keystore unavailability) and writes that
/// silently drop (the armed-gate case).
class _FakeSecureKv implements SecureKv {
  final Map<String, String> data = {};
  bool throwOnReadAll = false;
  bool throwOnRead = false;
  bool dropWrites = false;

  /// Runs after a write: the moment a new content key exists.
  void Function()? afterWrite;

  @override
  Future<String?> read(String key) async {
    if (throwOnRead) throw Exception('secure storage unavailable');
    return data[key];
  }

  @override
  Future<void> write(String key, String value) async {
    if (dropWrites) return; // "succeeds" but persists nothing
    data[key] = value;
    afterWrite?.call();
  }

  @override
  Future<void> delete(String key) async {
    data.remove(key);
  }

  @override
  Future<Map<String, String>> readAll() async {
    if (throwOnReadAll) throw Exception('secure storage unavailable');
    return Map.of(data);
  }

  @override
  Future<bool> flush() async => true;
}

/// Deterministic sealer: `[key0, key1] || plaintext`. Wrong key -> null,
/// exactly the contract the state machine depends on. Real-cipher coverage
/// lives in the AesGcmContentSealer group below.
class _MarkerSealer implements ContentSealer {
  int sealCalls = 0;

  /// When set, the NEXT seal parks until it completes — the only way to place
  /// a write mid-flight across a rotation.
  Completer<void>? sealGate;

  /// Models the cipher itself failing (webcrypto throwing), as opposed to a
  /// healthy cipher refusing bytes it did not seal.
  bool cipherDown = false;

  @override
  Future<Uint8List?> seal(Uint8List key, Uint8List plaintext) async {
    sealCalls++;
    final gate = sealGate;
    if (gate != null) {
      sealGate = null;
      await gate.future;
    }
    if (cipherDown) return null;
    return Uint8List.fromList([key[0], key[1], ...plaintext]);
  }

  @override
  Future<Uint8List?> unseal(Uint8List key, Uint8List sealed) async {
    if (cipherDown) return null;
    if (sealed.length < 2 || sealed[0] != key[0] || sealed[1] != key[1]) {
      return null;
    }
    return Uint8List.sublistView(sealed, 2);
  }
}

/// SQLCipher at a damaged page: the rows under [damagedKid] cannot be listed,
/// and nothing works any more on the connection that tried, until the next
/// open.
class _DamagedDb extends InMemoryRecordDb {
  String? damagedKid;
  bool _givenUp = false;

  @override
  Future<List<RecordRow>> rowsByKid(String kid, int limit) async {
    if (kid == damagedKid) _givenUp = true;
    if (_givenUp) throw Exception('out of memory');
    return super.rowsByKid(kid, limit);
  }

  @override
  Future<bool> canListRows(Iterable<String> kids) async =>
      !kids.contains(damagedKid);

  @override
  Future<bool> put(RecordRow row) async => !_givenUp && await super.put(row);

  @override
  Future<void> close() async => _givenUp = false;
}

/// What the app does while a batch is re-sealed: told the key the batch is
/// filed under, and the names of its rows.
typedef _Meanwhile = Future<void> Function(String kid, List<String> rows);

/// The app goes on while a rotation re-seals.
class _BusyDb extends InMemoryRecordDb {
  /// Runs right after a batch was read.
  _Meanwhile? afterRead;

  /// Runs right before a batch is written back.
  _Meanwhile? beforeWrite;

  bool _beforeTheNewKey = false;
  int _writes = 0;

  @override
  Future<bool> canListRows(Iterable<String> kids) async {
    _beforeTheNewKey = true; // it lists rows too, but no batch
    final answer = await super.canListRows(kids);
    _beforeTheNewKey = false;
    return answer;
  }

  @override
  Future<List<RecordRow>> rowsByKid(String kid, int limit) async {
    final found = await super.rowsByKid(kid, limit);
    if (found.isNotEmpty && !_beforeTheNewKey && kid != meta['active_kid']) {
      await afterRead?.call(kid, [for (final row in found) row.k]);
    }
    return found;
  }

  @override
  Future<bool> resealMany(String fromKid, List<RecordRow> batch) async {
    if (++_writes > 20) fail('the pass does not end');
    await beforeWrite?.call(fromKid, [for (final row in batch) row.k]);
    return super.resealMany(fromKid, batch);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late InMemoryRecordDb db;
  late _FakeSecureKv secure;
  late _MarkerSealer sealer;
  NativeContentStore? store;

  setUp(() {
    db = InMemoryRecordDb();
    secure = _FakeSecureKv();
    sealer = _MarkerSealer();
    store = null;
  });

  tearDown(() async {
    // Timers (rotation debounce/deadline) must never leak out of a test.
    await store?.close();
  });

  Future<NativeContentStore> openStore({
    Map<String, Object> prefs = const {},
    bool audioResealOk = true,
    List<(Map<String, Uint8List>, String)>? resealCalls,
    void Function()? onAudioReseal,
    Duration rotationDeadline = const Duration(hours: 2),
  }) async {
    SharedPreferences.setMockInitialValues(prefs);
    final legacy = await SharedPreferences.getInstance();
    return NativeContentStore.open(
      db: db,
      keys: ContentKeyManager(secure),
      legacyPrefs: legacy,
      sealer: sealer,
      audioResealer: (retiring, newKid, newKey) async {
        resealCalls?.add((retiring, newKid));
        onAudioReseal?.call();
        return audioResealOk;
      },
      // Tests drive rotateNow() directly; long timers so nothing fires
      // underneath the test (close() cancels them either way).
      rotationDebounce: const Duration(hours: 1),
      rotationDeadline: rotationDeadline,
    );
  }

  group('arming', () {
    test('fresh open mints a content key, arms it, and seals writes', () async {
      store = await openStore();
      expect(secure.data.keys.where((k) => k.startsWith('fp_content_key_')),
          hasLength(1));

      expect(await store!.setString('e2e_7_decrypted_41', '{"content":"hi"}'),
          isTrue);
      final row = db.rows['e2e_7_decrypted_41']!;
      expect(row.kid, store!.debugActiveKid);
      // The DB bytes must not contain the plaintext.
      expect(utf8.decode(row.sealed!.sublist(2)), '{"content":"hi"}');
      expect(row.text, isNull);
      expect(store!.getString('e2e_7_decrypted_41'), '{"content":"hi"}');
    });

    test('control keys stay cleartext rows; ints carried as ints', () async {
      store = await openStore();
      await store!.setString('e2e_7_purge_pending_v1', '{"ids":[1]}');
      await store!.setInt('e2e_7_retention_epoch_v1', 123);
      expect(db.rows['e2e_7_purge_pending_v1']!.kid, isNull);
      expect(db.rows['e2e_7_purge_pending_v1']!.text, '{"ids":[1]}');
      expect(db.rows['e2e_7_retention_epoch_v1']!.intValue, 123);
      expect(store!.getInt('e2e_7_retention_epoch_v1'), 123);
    });

    test('a write that never persists refuses to arm (armed-gate)', () async {
      secure.dropWrites = true;
      await expectLater(
        openStore(),
        throwsA(isA<ContentStoreUnavailable>()
            .having((e) => e.stage, 'stage', 'mint')),
      );
      // Nothing may believe it is sealed: no rows, no active kid.
      expect(db.rows, isEmpty);
      expect(db.meta.containsKey('active_kid'), isFalse);
    });

    test('sealed records survive a reopen', () async {
      store = await openStore();
      await store!.setString('e2e_7_decrypted_41', '{"content":"hi"}');
      await store!.close();
      store = await openStore();
      expect(store!.getString('e2e_7_decrypted_41'), '{"content":"hi"}');
    });
  });

  group('key loss', () {
    Future<void> seedSealedRecord() async {
      store = await openStore();
      await store!.setString('e2e_7_decrypted_41', '{"content":"hi"}');
      await store!.setString('e2e_7_decrypt_raw_v1_42', '{"c":"x"}');
      await store!.close();
      store = null;
    }

    test('throwing enumeration retires NOTHING and falls back', () async {
      await seedSealedRecord();
      secure.throwOnReadAll = true;
      await expectLater(
        openStore(),
        throwsA(isA<ContentStoreUnavailable>()
            .having((e) => e.stage, 'stage', 'inventory')),
      );
      // Rows untouched, no retired set written.
      expect(db.rows.containsKey('e2e_7_decrypted_41'), isTrue);
      expect(db.rows.containsKey('e2e_7_retired_v1'), isFalse);
    });

    test('empty enumeration with an active kid is unavailability, not loss',
        () async {
      await seedSealedRecord();
      secure.data.clear(); // nothing at all — not even Signal keys
      await expectLater(
        openStore(),
        throwsA(isA<ContentStoreUnavailable>()
            .having((e) => e.stage, 'stage', 'empty-enumeration')),
      );
      expect(db.rows.containsKey('e2e_7_decrypted_41'), isTrue);
      expect(db.rows.containsKey('e2e_7_retired_v1'), isFalse);
    });

    test('genuine key loss retires ids eagerly and keeps the rows', () async {
      await seedSealedRecord();
      secure.data.removeWhere((k, _) => k.startsWith('fp_content_key_'));
      secure.data['sig_something'] = 'still-here'; // other entries exist

      store = await openStore();
      // Retired BEFORE any caller could read: both id-bearing families.
      final retired =
          jsonDecode(store!.getString('e2e_7_retired_v1')!) as List;
      expect(retired, containsAll([41, 42]));
      // Also persisted, so a later session reads it back.
      final dbRetired = jsonDecode(db.rows['e2e_7_retired_v1']!.text!) as List;
      expect(dbRetired, containsAll([41, 42]));
      // Rows kept (bytes recoverable if the key ever reappears), but not
      // served.
      expect(db.rows.containsKey('e2e_7_decrypted_41'), isTrue);
      expect(store!.getString('e2e_7_decrypted_41'), isNull);
      // New writes seal under a fresh key.
      expect(await store!.setString('e2e_7_decrypted_43', '{"c":"new"}'),
          isTrue);
      expect(store!.getString('e2e_7_decrypted_43'), '{"c":"new"}');
    });

    test('corrupt sealed row is retired, kept, and skipped', () async {
      store = await openStore();
      await store!.setString('e2e_7_decrypted_41', '{"content":"hi"}');
      await store!.close();
      // Tamper: flip the key-marker byte so unseal refuses.
      final row = db.rows['e2e_7_decrypted_41']!;
      final bad = Uint8List.fromList(row.sealed!);
      bad[0] ^= 0xff;
      db.rows['e2e_7_decrypted_41'] =
          RecordRow(k: row.k, kid: row.kid, sealed: bad);

      store = await openStore();
      expect(store!.getString('e2e_7_decrypted_41'), isNull);
      expect(db.rows.containsKey('e2e_7_decrypted_41'), isTrue);
      final retired =
          jsonDecode(store!.getString('e2e_7_retired_v1')!) as List;
      expect(retired, contains(41));
    });
  });

  group('legacy migration drain', () {
    test('seeds, serves, seals, and deletes legacy prefs keys', () async {
      store = await openStore(prefs: {
        'e2e_7_decrypted_41': '{"content":"legacy"}',
        'e2e_7_retention_epoch_v1': 555,
        'theme_mode': 'dark', // non-e2e: never touched
      });
      // Served immediately, before any drain completes.
      expect(store!.getString('e2e_7_decrypted_41'), '{"content":"legacy"}');
      expect(store!.getInt('e2e_7_retention_epoch_v1'), 555);

      await store!.debugDrainNow();
      final legacy = await SharedPreferences.getInstance();
      expect(legacy.containsKey('e2e_7_decrypted_41'), isFalse);
      expect(legacy.containsKey('e2e_7_retention_epoch_v1'), isFalse);
      expect(legacy.getString('theme_mode'), 'dark');
      // Migrated record is SEALED in the DB.
      expect(db.rows['e2e_7_decrypted_41']!.kid, isNotNull);
      expect(store!.debugDrainDone, isTrue);
    });

    test('a refused DB write leaves the prefs key for the next drain',
        () async {
      store = await openStore(prefs: {
        'e2e_7_decrypted_41': '{"content":"legacy"}',
      });
      db.failNextWrites = 1;
      await store!.debugDrainNow();
      final legacy = await SharedPreferences.getInstance();
      // Not migrated, NOT deleted — the value has exactly one durable home.
      expect(legacy.getString('e2e_7_decrypted_41'), '{"content":"legacy"}');
      expect(store!.debugDrainDone, isFalse);

      await store!.debugDrainNow();
      expect(legacy.containsKey('e2e_7_decrypted_41'), isFalse);
      expect(db.rows['e2e_7_decrypted_41']!.kid, isNotNull);
      expect(store!.debugDrainDone, isTrue);
    });

    test('DB value wins over a stale legacy copy', () async {
      db.rows['e2e_7_decrypted_41'] = RecordRow(
        k: 'e2e_7_decrypted_41',
        text: null,
        kid: null,
        intValue: null,
      );
      // Simulate an already-migrated record: sealed row in the DB whose
      // prefs twin survived a dropped remove.
      store = await openStore(prefs: {
        'e2e_7_decrypted_50': '{"content":"stale"}',
      });
      await store!.setString('e2e_7_decrypted_50', '{"content":"fresh"}');
      await store!.debugDrainNow();
      expect(store!.getString('e2e_7_decrypted_50'), '{"content":"fresh"}');
      final legacy = await SharedPreferences.getInstance();
      expect(legacy.containsKey('e2e_7_decrypted_50'), isFalse);
    });
  });

  group('rotation', () {
    test('removing a sealed record stamps a durable obligation', () async {
      store = await openStore();
      await store!.setString('e2e_7_decrypted_41', '{"c":"a"}');
      expect(store!.rotationPending, isFalse);
      expect(await store!.remove('e2e_7_decrypted_41'), isTrue);
      expect(store!.rotationPending, isTrue);
      expect(db.meta['shred_gen'], isNotNull); // durable, not in-memory only
    });

    test('removing an unsent box message stamps it too (decision 104)',
        () async {
      store = await openStore();
      const key = 'e2e_7_boxunsent_v1_temp_1760000000000_7';
      await store!.setString(key, '{"content":"unsent words"}');
      expect(await store!.remove(key), isTrue);
      expect(store!.rotationPending, isTrue);
    });

    test('removing a control record does NOT stamp', () async {
      store = await openStore();
      await store!.setInt('e2e_7_retention_epoch_v1', 1);
      await store!.remove('e2e_7_retention_epoch_v1');
      expect(store!.rotationPending, isFalse);
    });

    test(
        'rotation re-seals survivors under a new kid, destroys the old key, '
        'and clears the obligation', () async {
      store = await openStore();
      await store!.setString('e2e_7_decrypted_41', '{"c":"survivor"}');
      await store!.setString('e2e_7_decrypted_42', '{"c":"victim"}');
      final oldKid = store!.debugActiveKid;
      await store!.remove('e2e_7_decrypted_42');

      final resealCalls = <(Map<String, Uint8List>, String)>[];
      // openStore already wired the resealer; drive the rotation directly.
      await store!.rotateNow();

      expect(store!.rotationPending, isFalse);
      expect(store!.debugActiveKid, isNot(oldKid));
      expect(secure.data.containsKey('fp_content_key_$oldKid'), isFalse,
          reason: 'old key destroyed = the shred');
      expect(db.rows['e2e_7_decrypted_41']!.kid, store!.debugActiveKid);
      expect(store!.getString('e2e_7_decrypted_41'), '{"c":"survivor"}');
      expect(resealCalls, isEmpty, reason: 'wired at open, not here');
    });

    test('N deletes before the rotation fire O(1) rotations', () async {
      store = await openStore();
      for (var i = 0; i < 8; i++) {
        await store!.setString('e2e_7_decrypted_$i', '{"c":"$i"}');
      }
      final sealsBefore = sealer.sealCalls;
      for (var i = 0; i < 6; i++) {
        await store!.remove('e2e_7_decrypted_$i');
      }
      // Removing never re-seals anything by itself.
      expect(sealer.sealCalls, sealsBefore);
      await store!.rotateNow();
      expect(store!.rotationPending, isFalse);
      // One rotation: exactly the 2 survivors re-sealed.
      expect(sealer.sealCalls, sealsBefore + 2);
    });

    test('audio reseal failure aborts BEFORE any key is destroyed', () async {
      store = await openStore(audioResealOk: false);
      await store!.setString('e2e_7_decrypted_41', '{"c":"a"}');
      await store!.setString('e2e_7_decrypted_42', '{"c":"b"}');
      final oldKid = store!.debugActiveKid;
      await store!.remove('e2e_7_decrypted_42');
      await store!.rotateNow();
      expect(store!.rotationPending, isTrue, reason: 'obligation survives');
      expect(secure.data.containsKey('fp_content_key_$oldKid'), isTrue,
          reason: 'no key may die while a file could still need it');
      // The record is still readable regardless of which kid holds it now.
      expect(store!.getString('e2e_7_decrypted_41'), '{"c":"a"}');
    });

    test('a purge landing after a rotation leaves the next one owed',
        () async {
      store = await openStore();
      await store!.setString('e2e_7_decrypted_41', '{"c":"a"}');
      await store!.setString('e2e_7_decrypted_42', '{"c":"b"}');
      await store!.remove('e2e_7_decrypted_41');
      await store!.rotateNow();
      expect(store!.rotationPending, isFalse);
      await store!.remove('e2e_7_decrypted_42');
      expect(store!.rotationPending, isTrue);
      await store!.rotateNow();
      expect(store!.rotationPending, isFalse);
    });

    test('pending rotation survives a restart (durable stamp)', () async {
      store = await openStore();
      await store!.setString('e2e_7_decrypted_41', '{"c":"a"}');
      await store!.remove('e2e_7_decrypted_41');
      expect(store!.rotationPending, isTrue);
      await store!.close();

      store = await openStore();
      expect(store!.rotationPending, isTrue,
          reason: 'kill between purge and rotation must not lose the shred');
      await store!.rotateNow();
      expect(store!.rotationPending, isFalse);
    });

    test('a write racing a rotation is never stranded under a dead key',
        () async {
      store = await openStore();
      await store!.setString('e2e_7_decrypted_41', '{"c":"a"}');
      await store!.remove('e2e_7_decrypted_41'); // owes a rotation

      // Park a sealed write inside seal(), then run the whole rotation on top
      // of it: the row's bytes belong to the retiring key, and its label must
      // agree with them or the reseal pass cannot see it.
      final gate = Completer<void>();
      sealer.sealGate = gate;
      final write = store!.setString('e2e_7_decrypted_99', '{"c":"inflight"}');
      await pumpEventQueue();
      final rotation = store!.rotateNow();
      await pumpEventQueue();
      gate.complete();
      expect(await write, isTrue);
      await rotation;

      // The only honest end state: the record survives a reopen. Either the
      // rotation waited for it, or it deferred the shred — never destroyed the
      // key that record was sealed with.
      await store!.close();
      store = await openStore();
      expect(store!.getString('e2e_7_decrypted_99'), '{"c":"inflight"}');
    });

    test('a cipher failure defers the shred instead of destroying keys',
        () async {
      store = await openStore();
      await store!.setString('e2e_7_decrypted_41', '{"c":"survivor"}');
      await store!.setString('e2e_7_decrypted_42', '{"c":"victim"}');
      final oldKid = store!.debugActiveKid;
      await store!.remove('e2e_7_decrypted_42');

      sealer.cipherDown = true; // transient: refuses every unseal AND seal
      await store!.rotateNow();
      expect(secure.data.containsKey('fp_content_key_$oldKid'), isTrue,
          reason: 'an ambiguous decrypt failure is not evidence of corruption');
      expect(store!.rotationPending, isTrue, reason: 'obligation survives');

      sealer.cipherDown = false;
      await store!.rotateNow();
      expect(store!.rotationPending, isFalse);
      expect(secure.data.containsKey('fp_content_key_$oldKid'), isFalse);
      expect(store!.getString('e2e_7_decrypted_41'), '{"c":"survivor"}');
    });

    test('a provably corrupt row is retired, and never blocks the shred',
        () async {
      store = await openStore();
      await store!.setString('e2e_7_decrypted_41', '{"c":"a"}');
      await store!.setString('e2e_7_decrypted_42', '{"c":"b"}');
      final oldKid = store!.debugActiveKid;
      await store!.remove('e2e_7_decrypted_42');
      // Tamper AFTER the view was built, so open-time retirement did not
      // already handle it: the rotation is what must notice.
      final row = db.rows['e2e_7_decrypted_41']!;
      final bad = Uint8List.fromList(row.sealed!);
      bad[0] ^= 0xff;
      db.rows[row.k] = RecordRow(k: row.k, kid: row.kid, sealed: bad);

      await store!.rotateNow();

      expect(store!.rotationPending, isFalse,
          reason: 'corruption cannot block shredding forever');
      expect(secure.data.containsKey('fp_content_key_$oldKid'), isFalse);
      final retired =
          jsonDecode(store!.getString('e2e_7_retired_v1')!) as List;
      expect(retired, contains(41),
          reason: 'renders "no longer stored", never [Decryption failed]');
    });
  });

  // What the app does to a row while it is being re-sealed is newer than the
  // batch that is written back.
  group('a row changed while it is re-sealed', () {
    const kept = 'e2e_7_decrypted_41';
    const target = 'e2e_7_decrypted_43';
    const unsent = 'temp_1760000000000_1_7';
    late _BusyDb busy;
    late EncryptionService app;

    Future<void> open() async {
      store = await openStore();
      app = EncryptionService()..debugSetContentKv(store!);
    }

    setUp(() => db = busy = _BusyDb());

    bool keyExists(String kid) => secure.data.containsKey('fp_content_key_$kid');

    /// Three rows, and a deleted one that makes a rotation owed. Answers the
    /// id of the key they are sealed under.
    Future<String> oweRotation() async {
      await open();
      await store!.setString(kept, '{"c":"kept"}');
      await store!.setString(target, '{"c":"first"}');
      await app.saveBoxUnsent(7, unsent, {
        'c': 10,
        'at': 1760000000000,
        'content': 'words',
        EncryptionService.boxUnsentWaitingKey: 1,
      });
      await store!.setString('e2e_7_decrypted_42', '{"c":"deleted before"}');
      await store!.remove('e2e_7_decrypted_42');
      return store!.debugActiveKid;
    }

    /// More rows than one batch holds, in front of the three.
    Future<List<String>> manyRows() async {
      final names = [for (var i = 0; i < 200; i++) 'e2e_1_decrypted_$i'];
      for (final k in names) {
        await store!.setString(k, '{"c":"first"}');
      }
      return names;
    }

    /// The store holds [texts] (null: no such row), and does after a restart.
    Future<void> expectStored(Map<String, String?> texts) async {
      Map<String, String?> held() => {
        for (final k in texts.keys) k: store!.getString(k),
      };
      expect(held(), texts, reason: 'the app did it');
      await store!.close();
      await open();
      expect(held(), texts, reason: 'after a restart');
    }

    // Sealed under the old key, it would look like the row that was read: the
    // pass has to wait for it before it reads.
    test('an edit already on its way when the pass begins is kept', () async {
      await oweRotation();
      final sealing = sealer.sealGate = Completer<void>();
      final edit = store!.setString(target, '{"c":"edit"}');
      await pumpEventQueue();
      busy.beforeWrite = (_, _) async {
        if (!sealing.isCompleted) sealing.complete();
        await edit;
      };
      final pass = store!.rotateNow();
      await pumpEventQueue();
      if (!sealing.isCompleted) sealing.complete();
      expect(await edit, isTrue);
      await pass;

      await expectStored({target: '{"c":"edit"}'});
    });

    for (final (moment, plan) in <(
      String,
      void Function(_BusyDb, _Meanwhile),
    )>[
      ('after the batch was read', (db, act) => db.afterRead = act),
      ('right before it is written back', (db, act) => db.beforeWrite = act),
    ]) {
      group(moment, () {
        test('a deleted message stays deleted, and is shredded', () async {
          final oldKid = await oweRotation();
          plan(busy, (_, rows) async {
            if (rows.contains(target)) await store!.remove(target);
          });

          await store!.rotateNow();

          expect(keyExists(oldKid), isFalse, reason: 'the key that sealed it');
          final midKid = store!.debugActiveKid;
          expect(store!.rotationPending, isTrue, reason: 'it owes its own');
          await expectStored({target: null, kept: '{"c":"kept"}'});

          await store!.rotateNow();
          expect(store!.rotationPending, isFalse);
          expect(keyExists(midKid), isFalse, reason: 'nor a re-sealed copy');
        });

        test('an edited message keeps the edit', () async {
          final oldKid = await oweRotation();
          plan(busy, (_, _) => store!.setString(target, '{"c":"edit"}'));

          await store!.rotateNow();

          expect(store!.rotationPending, isFalse);
          expect(keyExists(oldKid), isFalse);
          await expectStored({target: '{"c":"edit"}', kept: '{"c":"kept"}'});
        });

        test('a dropped unsent message stays dropped', () async {
          await oweRotation();
          expect((await app.boxUnsentWaiting(7)).keys, [unsent]);
          plan(busy, (_, _) => app.dropBoxUnsent(7, unsent));

          await store!.rotateNow();

          expect(await app.boxUnsentWaiting(7), isEmpty);
          await expectStored({kept: '{"c":"kept"}'});
          expect(await app.boxUnsentWaiting(7), isEmpty);
        });

        test('one deleted and written new is the new one', () async {
          final oldKid = await oweRotation();
          plan(busy, (_, _) async {
            await store!.remove(target);
            await store!.setString(target, '{"c":"second"}');
          });

          await store!.rotateNow();

          expect(keyExists(oldKid), isFalse);
          await expectStored({target: '{"c":"second"}'});
        });

        test('also in the pass after one that stopped half way', () async {
          final first = await oweRotation();
          final texts = <String, String?>{
            for (final k in await manyRows()) k: '{"c":"first"}',
          };
          // One batch moves to the second key, the next one is refused.
          var moved = false;
          busy.beforeWrite = (_, _) async {
            if (moved) busy.failNextWrites = 1;
            moved = true;
          };
          await store!.rotateNow();
          busy.beforeWrite = null;
          final second = store!.debugActiveKid;
          expect(store!.rotationPending, isTrue);

          final under = <String>{};
          plan(busy, (kid, rows) async {
            under.add(kid);
            await store!.remove(rows.first);
            texts[rows.first] = null;
            await store!.setString(rows[1], '{"c":"edit"}');
            texts[rows[1]] = '{"c":"edit"}';
          });
          await store!.rotateNow();

          expect(under, {first, second});
          expect((keyExists(first), keyExists(second)), (false, false));
          await expectStored(texts);
        });

        test('a batch of which nothing is left does not end the pass',
            () async {
          final oldKid = await oweRotation();
          final texts = <String, String?>{
            for (final k in [...await manyRows(), target]) k: '{"c":"first"}',
          };
          var whole = 0;
          plan(busy, (_, rows) async {
            if (whole > 0) return;
            whole = rows.length;
            for (final (i, k) in rows.indexed) {
              texts[k] = i.isEven ? null : '{"c":"edit"}';
              i.isEven
                  ? await store!.remove(k)
                  : await store!.setString(k, '{"c":"edit"}');
            }
          });

          await store!.rotateNow();

          expect(whole, inExclusiveRange(0, texts.length));
          expect(keyExists(oldKid), isFalse, reason: 'the rest moved too');
          await expectStored(texts);
        });
      });
    }
  });

  // "No answer" is not "nothing there": the second is what lets a key go.
  group('a database that does not answer', () {
    const kept = 'e2e_7_decrypted_41';
    const keptText = '{"c":"kept"}';
    const always = 1000;

    setUp(E2ePersistentDiag.clear);

    Set<String> contentKeys() =>
        secure.data.keys.where((k) => k.startsWith('fp_content_key_')).toSet();

    Iterable<String> logged(String text) =>
        E2ePersistentDiag.entries.where((e) => e.contains(text));

    /// One message kept and one deleted, so that a rotation is owed.
    /// Answers the name of the key that has to go in the end.
    Future<String> oweRotation() async {
      await store!.setString(kept, keptText);
      await store!.setString('e2e_7_decrypted_42', '{"c":"deleted"}');
      await store!.remove('e2e_7_decrypted_42');
      return 'fp_content_key_${store!.debugActiveKid}';
    }

    /// A row under the active key that no key opens.
    RecordRow damaged(String k) => RecordRow(
      k: k,
      kid: store!.debugActiveKid,
      sealed: Uint8List.fromList(const [0, 0, 0, 0]),
    );

    /// The database answers again: the old key goes, and after a restart the
    /// message under [k] is still there.
    Future<void> expectHealed(String oldKey, {String k = kept}) async {
      db.failNextReads = 0;
      await store!.rotateNow();
      expect(store!.rotationPending, isFalse);
      expect(contentKeys(), isNot(contains(oldKey)),
          reason: 'without an error the shred still happens');
      await store!.close();
      store = await openStore();
      expect(store!.getString(k), keptText);
    }

    test('before the new key: nothing changes, however often it is tried',
        () async {
      store = await openStore();
      final oldKey = await oweRotation();
      final before = contentKeys();

      db.failNextReads = always;
      for (var i = 0; i < 5; i++) {
        await store!.rotateNow();
      }

      expect(contentKeys(), before,
          reason: 'the old key stays, and no try leaves a new one behind');
      expect(store!.rotationPending, isTrue);
      expect(logged('ROTATION_RETRY'), hasLength(1),
          reason: 'one line, or five tries an hour push the rest out');
      await expectHealed(oldKey);
    });

    test('before the new key: also when only the own connection is dead',
        () async {
      store = await openStore();
      final oldKey = await oweRotation();
      final before = contentKeys();

      db
        ..answerFirst = before.length // the second connection
        ..failNextReads = always;
      await store!.rotateNow();

      expect(contentKeys(), before);
      expect(store!.rotationPending, isTrue);
      await expectHealed(oldKey);
    });

    test('before the new key: the app can still save', () async {
      final damaged = _DamagedDb();
      db = damaged;
      store = await openStore();
      final oldKey = await oweRotation();
      damaged.damagedKid = store!.debugActiveKid;

      await store!.rotateNow();

      expect(contentKeys(), {oldKey});
      const later = 'e2e_7_decrypted_43';
      expect(await store!.setString(later, '{"c":"later"}'), isTrue);
      await store!.close();
      store = await openStore();
      expect(store!.getString(kept), keptText);
      expect(store!.getString(later), '{"c":"later"}');
    });

    test('while the rows are re-sealed: the old key stays', () async {
      final voiceNotes = <(Map<String, Uint8List>, String)>[];
      store = await openStore(resealCalls: voiceNotes);
      final oldKey = await oweRotation();

      // A closed database answers with an Error, not with an Exception.
      db.readError = StateError('the database is closed');
      secure.afterWrite = () => db.failNextReads = always;
      await store!.rotateNow();
      secure.afterWrite = null;

      expect(contentKeys(), contains(oldKey));
      expect(store!.rotationPending, isTrue);
      expect(voiceNotes, isEmpty, reason: 'their turn is after the rows');
      await expectHealed(oldKey);
    });

    test('at the last check: the old key stays for a late row', () async {
      const late = 'e2e_7_decrypted_77';
      late RecordRow lateRow;
      store = await openStore(onAudioReseal: () {
        // Between the rows and the last check.
        if (db.rows.containsKey(late)) return;
        db.rows[late] = lateRow;
        db.failNextReads = 1;
      });
      final oldKey = await oweRotation();
      lateRow = RecordRow(
        k: late,
        kid: store!.debugActiveKid,
        sealed: db.rows[kept]!.sealed,
      );

      await store!.rotateNow();

      expect(contentKeys(), contains(oldKey));
      expect(store!.rotationPending, isTrue);
      await expectHealed(oldKey, k: late);
    });

    for (final (answered, asked) in const [
      (0, 'the active key'),
      (1, 'the shreds owed'),
      (2, 'the shreds done'),
      (3, 'the rows'),
    ]) {
      test('at the start, about $asked: it does not open, the next start does',
          () async {
        store = await openStore();
        await store!.setString(kept, keptText);
        await store!.close();
        final before = contentKeys();

        db
          ..answerFirst = answered
          ..failNextReads = 1;
        Object? refused;
        try {
          store = await openStore();
        } on Object catch (e) {
          refused = e;
        }

        expect(contentKeys(), before, reason: 'no answer is not a new store');
        expect(db.rows.keys, isNot(contains('e2e_7_retired_v1')));
        expect(refused, isNotNull, reason: 'nor is it an empty one');
        store = await openStore();
        expect(store!.getString(kept), keptText);
      });
    }

    test('right after a lost key was replaced: it is still called lost',
        () async {
      store = await openStore();
      await store!.setString(kept, keptText);
      await store!.close();
      secure.data.removeWhere((k, _) => k.startsWith('fp_content_key_'));
      secure.data['sig_something'] = 'still-here'; // other entries exist

      secure.afterWrite = () => db.failNextReads = always;
      store = null;
      try {
        store = await openStore();
      } on Object {
        // The next start says it, then.
      }
      secure.afterWrite = null;
      db.failNextReads = 0;
      store ??= await openStore();

      expect(logged('CONTENT_KEY_LOST'), hasLength(1));
      expect(logged('CONTENT_RECORDS_UNREADABLE'), isEmpty);
    });

    test('the rotation comes back by itself', () {
      fakeAsync((async) {
        unawaited(() async {
          store = await openStore(rotationDeadline: const Duration(minutes: 3));
          await oweRotation();
          db.failNextReads = 1;
        }());
        async.flushMicrotasks();
        expect(db.failNextReads, 1);

        async.elapse(const Duration(minutes: 3));
        expect(db.failNextReads, 0, reason: 'tried, and got no answer');
        expect(store!.rotationPending, isTrue);

        async.elapse(const Duration(minutes: 3));
        expect(store!.rotationPending, isFalse);
      });
    });

    // A batch is 64 rows, asked for in the order of their names.
    test('64 damaged rows in front do not hide a good one', () async {
      store = await openStore();
      final oldKey = await oweRotation();
      for (var i = 0; i < 64; i++) {
        final row = damaged('e2e_7_decrypted_1${100 + i}');
        db.rows[row.k] = row;
      }

      await expectHealed(oldKey);
    });

    test('nor a late one from the last check', () async {
      const late = 'e2e_7_decrypted_77';
      late RecordRow lateRow;
      store = await openStore(
        onAudioReseal: () => db.rows.putIfAbsent(late, () => lateRow),
      );
      final oldKey = await oweRotation();
      lateRow = RecordRow(
        k: late,
        kid: store!.debugActiveKid,
        sealed: db.rows[kept]!.sealed,
      );
      for (var i = 0; i < 64; i++) {
        final row = damaged('e2e_7_decrypted_1${100 + i}');
        db.rows[row.k] = row;
      }

      await store!.rotateNow();

      expect(contentKeys(), contains(oldKey));
      expect(store!.rotationPending, isTrue);
      await expectHealed(oldKey, k: late);
    });
  });

  group('AesGcmContentSealer (real cipher)', () {
    test('round-trip, wrong key, tamper', () async {
      final cipher = AesGcmContentSealer();
      final key = Uint8List.fromList(List.generate(32, (i) => i));
      final other = Uint8List.fromList(List.generate(32, (i) => 99 - i));
      final plain = Uint8List.fromList(utf8.encode('tajna wiadomość 🔥'));

      final Uint8List? sealed;
      try {
        sealed = await cipher.seal(key, plain);
      } catch (e) {
        skipWithoutNativeWebcrypto(e);
        return;
      }
      if (sealed == null) {
        skipWithoutNativeWebcrypto();
        return;
      }
      expect(utf8.decode((await cipher.unseal(key, sealed))!),
          'tajna wiadomość 🔥');
      expect(await cipher.unseal(other, sealed), isNull);
      final tampered = Uint8List.fromList(sealed);
      tampered[tampered.length - 1] ^= 1;
      expect(await cipher.unseal(key, tampered), isNull);
      // IVs must never repeat across seals of the same payload.
      final sealed2 = await cipher.seal(key, plain);
      expect(sealed2!.sublist(0, 12), isNot(sealed.sublist(0, 12)));
    });
  });
}

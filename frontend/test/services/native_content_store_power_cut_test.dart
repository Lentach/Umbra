import 'dart:typed_data';

import 'package:fireplace/services/encryption/content_key_manager.dart';
import 'package:fireplace/services/encryption/content_sealer.dart';
import 'package:fireplace/services/encryption/native_content_store.dart';
import 'package:fireplace/services/encryption/record_db.dart';
import 'package:fireplace/services/secure_kv.dart';
import 'package:fireplace/utils/e2e_persistent_diag.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef _Rows = ({Map<String, RecordRow> rows, Map<String, String> meta});

/// What a power cut can leave: the keys as they were at any write since they
/// were last put on the disk, and the database as at any commit since.
class _Disk {
  /// Both start with something on the disk: other keys, and an empty database.
  List<Map<String, String>> keys = [
    {'sig_x': 'y'},
  ];
  List<_Rows> rows = [(rows: {}, meta: {})];

  /// Every pair a cut can leave, with the step it came after.
  final cuts = <({String after, Map<String, String> keys, _Rows rows})>[];

  void step(String what) {
    for (final k in keys) {
      for (final r in rows) {
        cuts.add((after: what, keys: k, rows: r));
      }
    }
  }

  /// All that happened is on the disk, and no cut has been looked at.
  void settle() {
    keys = [keys.last];
    rows = [rows.last];
    cuts.clear();
  }
}

class _Keys implements SecureKv {
  _Keys(this._disk) : _data = Map.of(_disk.keys.last);

  final _Disk _disk;
  final Map<String, String> _data;

  /// What [flush] answers; with false nothing gets to the disk.
  bool flushes = true;

  void _changed(String what) {
    _disk
      ..keys.add(Map.of(_data))
      ..step(what);
  }

  Set<String> get contentKeys =>
      _data.keys.where((k) => k.startsWith('fp_content_key_')).toSet();

  @override
  Future<String?> read(String key) async => _data[key];

  @override
  Future<Map<String, String>> readAll() async => Map.of(_data);

  @override
  Future<void> write(String key, String value) async {
    _data[key] = value;
    _changed('a key was written');
  }

  @override
  Future<void> delete(String key) async {
    _data.remove(key);
    _changed('a key was destroyed');
  }

  @override
  Future<bool> flush() async {
    if (!flushes) return false;
    _disk
      ..keys = [_disk.keys.last]
      ..step('the keys were put on the disk');
    return true;
  }
}

class _Db extends InMemoryRecordDb {
  _Db(this._disk) {
    rows.addAll(_disk.rows.last.rows);
    meta.addAll(_disk.rows.last.meta);
  }

  final _Disk _disk;

  /// What [checkpoint] answers; with false nothing gets to the disk.
  bool checkpoints = true;

  /// [checkpoints] once a batch was re-sealed.
  bool checkpointsAfterwards = true;

  bool _committed(String what) {
    _disk
      ..rows.add((rows: Map.of(rows), meta: Map.of(meta)))
      ..step(what);
    return true;
  }

  @override
  Future<bool> put(RecordRow row) async =>
      await super.put(row) && _committed('a row was saved');

  @override
  Future<bool> delete(String k) async =>
      await super.delete(k) && _committed('a row was deleted');

  @override
  Future<bool> resealMany(String fromKid, List<RecordRow> batch) async {
    checkpoints = checkpointsAfterwards;
    return await super.resealMany(fromKid, batch) &&
        _committed('a batch was re-sealed');
  }

  @override
  Future<bool> setMeta(String k, String v) async =>
      await super.setMeta(k, v) && _committed('$k was noted');

  @override
  Future<bool> checkpoint() async {
    if (!checkpoints) return false;
    _disk
      ..rows = [_disk.rows.last]
      ..step('the database was put on the disk');
    return true;
  }
}

/// `the first bytes of the key || plaintext`: opens under no other key.
class _Sealer implements ContentSealer {
  static const _mark = 4;

  @override
  Future<Uint8List?> seal(Uint8List key, Uint8List plaintext) async =>
      Uint8List.fromList([...key.take(_mark), ...plaintext]);

  @override
  Future<Uint8List?> unseal(Uint8List key, Uint8List sealed) async {
    for (var i = 0; i < _mark; i++) {
      if (sealed[i] != key[i]) return null;
    }
    return Uint8List.sublistView(sealed, _mark);
  }
}

/// A key or a row is on the disk only once it was put there; until then a
/// power cut takes it back. `lostAfter` looks at every state a cut can leave,
/// after every step: no row may be left that no key opens. A message saved
/// since the last checkpoint can still be missing, that is not covered here.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await E2ePersistentDiag.clear();
  });

  late _Disk disk;
  late _Keys keys;
  late _Db db;
  late NativeContentStore store;

  Future<NativeContentStore> open(RecordDb db, SecureKv keys) async =>
      NativeContentStore.open(
        db: db,
        keys: ContentKeyManager(keys),
        legacyPrefs: await SharedPreferences.getInstance(),
        sealer: _Sealer(),
        audioResealer: (_, _, _) async => true,
        rotationDebounce: const Duration(hours: 1),
        rotationDeadline: const Duration(hours: 1),
      );

  /// The app starts on what the last run left on [disk].
  Future<void> start() async {
    keys = _Keys(disk);
    db = _Db(disk);
    store = await open(db, keys);
  }

  setUp(() => disk = _Disk());
  tearDown(() => store.close());

  /// The steps after which a cut leaves a message that nobody can read, or
  /// one of [texts] missing.
  Future<Set<String>> lostAfter([Map<String, String> texts = const {}]) async {
    expect(disk.cuts, isNotEmpty);
    final lost = <String>{};
    for (final cut in List.of(disk.cuts)) {
      final left = _Disk()
        ..keys = [cut.keys]
        ..rows = [cut.rows];
      final again = await open(_Db(left), _Keys(left));
      final sealed = cut.rows.rows.values.where((r) => r.sealed != null);
      if (sealed.any((r) => again.getString(r.k) == null) ||
          texts.keys.any((k) => again.getString(k) != texts[k])) {
        lost.add(cut.after);
      }
      await again.close();
    }
    return lost;
  }

  const texts = {
    'e2e_7_decrypted_1': '{"c":"one"}',
    'e2e_7_decrypted_2': '{"c":"two"}',
    'e2e_7_decrypted_3': '{"c":"three"}',
  };

  /// [texts] are on the disk, and a deleted message makes a rotation owed.
  Future<void> oweRotation() async {
    await start();
    for (final MapEntry(:key, :value) in texts.entries) {
      await store.setString(key, value);
    }
    await store.setString('e2e_7_decrypted_9', '{"c":"deleted"}');
    await store.remove('e2e_7_decrypted_9');
    disk.settle();
  }

  test('the first message of a new store is there or missing, not unreadable',
      () async {
    await start();
    await store.setString('e2e_7_decrypted_1', '{"c":"one"}');
    expect(await lostAfter(), isEmpty);
  });

  test('a key change costs no message', () async {
    await oweRotation();
    await store.rotateNow();
    expect(store.rotationPending, isFalse);
    expect(keys.contentKeys, hasLength(1));
    expect(await lostAfter(texts), isEmpty);
  });

  test('a new key that is not on the disk seals nothing, and is not kept',
      () async {
    await oweRotation();
    final before = keys.contentKeys;
    keys.flushes = false;

    for (var i = 0; i < 3; i++) {
      await store.rotateNow();
    }

    expect(keys.contentKeys, before);
    expect(store.rotationPending, isTrue);
    expect(E2ePersistentDiag.entries, hasLength(1), reason: 'not one per try');
    expect(await lostAfter(texts), isEmpty);

    keys.flushes = true;
    await store.rotateNow();
    expect(store.rotationPending, isFalse);
    expect(keys.contentKeys, isNot(before));
    expect(await lostAfter(texts), isEmpty);
  });

  test('a disk that takes no rows costs no key and no re-seal per try',
      () async {
    await oweRotation();
    db.checkpoints = false;

    for (var i = 0; i < 3; i++) {
      await store.rotateNow();
    }

    expect(disk.cuts, isEmpty, reason: 'no key and no row was written');
    expect(store.rotationPending, isTrue);
    expect(E2ePersistentDiag.entries, hasLength(1), reason: 'not one per try');
  });

  test('re-sealed rows that are not on the disk keep the old key', () async {
    await oweRotation();
    final before = keys.contentKeys;
    db.checkpointsAfterwards = false;

    await store.rotateNow();

    expect(keys.contentKeys, containsAll(before));
    expect(store.rotationPending, isTrue);
    expect(E2ePersistentDiag.entries.single, contains('{stage: checkpoint}'));
    expect(await lostAfter(texts), isEmpty);

    db
      ..checkpoints = true
      ..checkpointsAfterwards = true;
    await store.rotateNow();
    expect(store.rotationPending, isFalse);
    expect(keys.contentKeys, hasLength(1));
    expect(await lostAfter(texts), isEmpty);
  });
}

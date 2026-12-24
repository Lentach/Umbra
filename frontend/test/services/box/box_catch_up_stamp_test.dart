import 'dart:convert';
import 'dart:typed_data';

import 'package:fireplace/services/box/box_catch_up.dart';
import 'package:fireplace/services/encryption/content_key_manager.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:fireplace/services/encryption/content_sealer.dart';
import 'package:fireplace/services/encryption/native_content_store.dart';
import 'package:fireplace/services/encryption/record_db.dart';
import 'package:fireplace/services/secure_kv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A phone's secure storage.
class _Keys implements SecureKv {
  final Map<String, String> _held = {};

  @override
  Future<String?> read(String key) async => _held[key];

  @override
  Future<void> write(String key, String value) async => _held[key] = value;

  @override
  Future<void> delete(String key) async => _held.remove(key);

  @override
  Future<Map<String, String>> readAll() async => Map.of(_held);

  @override
  Future<bool> flush() async => true;
}

/// Seals nothing: the stamp is not a sealed row.
class _Open implements ContentSealer {
  @override
  Future<Uint8List?> seal(Uint8List key, Uint8List plaintext) async =>
      Uint8List.fromList(plaintext);

  @override
  Future<Uint8List?> unseal(Uint8List key, Uint8List sealed) async => sealed;
}

/// A store with one row of its own, which SharedPreferences does not hold.
class _OneRow extends Fake implements ContentKv {
  _OneRow(this.row);

  final String row;

  @override
  String? getString(String key) => row;
}

/// Where a device keeps when it was last on the box (decision 102), and which
/// row it believes (program §10 row 1). A phone's content store takes every
/// `e2e_` row out of SharedPreferences at each start and keeps the first
/// value it ever took of a row; the builds before the store's mark wrote the
/// stamp to SharedPreferences themselves. Each test is red under a recorded
/// mutant (`scripts/messaging-mutants.mjs`, ids SM). What a tick does with
/// the stamp is in `test/services/messaging/sibling_catch_up_test.dart`.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const user = 7;
  final key = BoxCatchUp.markKey(user);
  final catchUp = BoxCatchUp();
  final first = DateTime.utc(2026, 12, 20, 8);
  final second = DateTime.utc(2026, 12, 24, 8);
  final third = DateTime.utc(2026, 12, 24, 9);

  late SharedPreferences prefs;
  late InMemoryRecordDb db;
  late _Keys keys;
  NativeContentStore? running;

  /// The phone's app starts: the last process is gone, and the encrypted
  /// store opens over the same SharedPreferences and takes the `e2e_` rows
  /// out of it. Hands out that store.
  Future<Future<ContentKv> Function()> coldStart() async {
    await running?.close();
    final store = running = await NativeContentStore.open(
      db: db,
      keys: ContentKeyManager(keys),
      legacyPrefs: prefs,
      sealer: _Open(),
      audioResealer: (_, _, _) async => true,
      rotationDebounce: const Duration(hours: 1),
      rotationDeadline: const Duration(hours: 2),
    );
    await store.debugDrainNow();
    return () async => store;
  }

  /// A build before the mark stamps [at]: straight into SharedPreferences.
  Future<void> stampedBefore(DateTime at) =>
      prefs.setString(key, jsonEncode({'at': at.millisecondsSinceEpoch}));

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    db = InMemoryRecordDb();
    keys = _Keys();
    running = null;
  });

  tearDown(() async => running?.close());

  group('a phone', () {
    test('reads the stamp of its last session at every start', () async {
      final owed = first.subtract(const Duration(hours: 1));
      var store = await coldStart();
      await catchUp.save(store, user, (at: first, owed: null));

      store = await coldStart();
      expect(await catchUp.load(store, user), (at: first, owed: null));
      await catchUp.save(store, user, (at: second, owed: owed));

      store = await coldStart();
      expect(await catchUp.load(store, user), (at: second, owed: owed));
      expect(prefs.containsKey(key), isFalse);
    });

    test('has no stamp in the one its store kept from the builds before the '
        'mark, and reads its own from then on', () async {
      await stampedBefore(first);
      await coldStart();
      await stampedBefore(second);
      var store = await coldStart();
      expect(
        (await store()).getString(key),
        contains('${first.millisecondsSinceEpoch}'),
      );

      expect(await catchUp.load(store, user), (at: null, owed: null));

      await catchUp.save(store, user, (at: third, owed: null));
      store = await coldStart();
      expect(await catchUp.load(store, user), (at: third, owed: null));
    });

    test('forgets its stamp in the store and in SharedPreferences', () async {
      await stampedBefore(first);
      final store = await coldStart();
      await stampedBefore(second);

      expect(await BoxCatchUp.forget(store, user), isTrue);

      expect((await store()).containsKey(key), isFalse);
      expect(prefs.containsKey(key), isFalse);
    });

    test('has not forgotten a stamp its store did not remove', () async {
      final store = await coldStart();
      await catchUp.save(store, user, (at: first, owed: null));
      db.failNextWrites = 1;

      expect(await BoxCatchUp.forget(store, user), isFalse);

      expect((await catchUp.load(store, user)).at, first);
    });
  });

  group('where the store keeps its rows in SharedPreferences', () {
    test('a stamp from the builds before the mark still counts', () async {
      await stampedBefore(first);

      expect(await catchUp.load(PrefsContentKv.open, user), (
        at: first,
        owed: null,
      ));
    });

    test('a stamp is forgotten', () async {
      await catchUp.save(PrefsContentKv.open, user, (at: first, owed: null));

      expect(await BoxCatchUp.forget(PrefsContentKv.open, user), isTrue);

      expect(prefs.containsKey(key), isFalse);
    });
  });

  test('a stamp without the mark does not count when SharedPreferences holds '
      'another one', () async {
    await stampedBefore(second);
    final store = _OneRow(jsonEncode({'at': first.millisecondsSinceEpoch}));

    expect(await catchUp.load(() async => store, user), (
      at: null,
      owed: null,
    ));
  });

  test('a stamp is not forgotten while the store does not open', () async {
    await stampedBefore(first);

    expect(
      await BoxCatchUp.forget(
        () async => throw const ContentStoreUnavailable('db-key'),
        user,
      ),
      isFalse,
    );
  });
}

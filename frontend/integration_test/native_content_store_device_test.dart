import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlcipher_flutter_libs/sqlcipher_flutter_libs.dart';
import 'package:sqlite3/open.dart' as sqlite3_open;
import 'package:sqlite3/sqlite3.dart';

import 'package:fireplace/services/auth_token_store.dart';
import 'package:fireplace/services/encryption/audio_reseal.dart';
import 'package:fireplace/services/encryption/content_db.dart';
import 'package:fireplace/services/encryption/content_key_manager.dart';
import 'package:fireplace/services/encryption/content_kv_opener_stub.dart'
    if (dart.library.io) 'package:fireplace/services/encryption/content_kv_opener_io.dart';
import 'package:fireplace/services/encryption/native_content_store.dart';
import 'package:fireplace/services/encryption/record_db.dart';
import 'package:fireplace/services/encryption/sealed_audio_codec.dart';
import 'package:fireplace/services/iphone_keychain_stub.dart'
    if (dart.library.io) 'package:fireplace/services/iphone_keychain_io.dart';
import 'package:fireplace/services/secure_kv.dart';
import 'package:fireplace/utils/e2e_persistent_diag.dart';
import 'package:fireplace/widgets/audio/voice_player_native.dart';

/// ON-DEVICE acceptance for the Phase 2 encrypted store: the real Keystore of
/// an Android phone or the real Keychain of an iPhone, the SQLCipher the app
/// ships with, real webcrypto. On an iPhone simulator in CI (`ios-build.yml`).
///
///   cd frontend && flutter test integration_test -d `emulator id`
///
/// This is the executable half of the acceptance criteria in
/// docs/plans/2026-07-29-android-phase2-handoff.md; the remaining manual half
/// is the owner smoke checklist (voice play/seek by hand, push, etc.).
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final runId = DateTime.now().millisecondsSinceEpoch;

  // Two tests close the folder of the keys. A run that ended in the middle of
  // one left it closed.
  setUpAll(() async {
    await prepareIphoneKeychain();
    final folder = await _keyFolder();
    if (folder.existsSync()) await _setMode(folder, '771');
  });

  ContentKeyManager realKeys() => ContentKeyManager(
    const FlutterSecureStorageKv(
      FlutterSecureStorage(webOptions: WebOptions(dbName: 'FireplaceE2E')),
    ),
  );

  test('platform opener arms the ENCRYPTED store on a phone', () async {
    expect(keepsSecretsInSecureStorage, isTrue, reason: 'run this on a phone');
    final kv = await openPlatformContentKv();
    // A prefs fallback here means SQLCipher/keystore arming failed on a
    // healthy device — exactly what must never happen silently.
    expect(kv, isA<NativeContentStore>());
    expect((kv as NativeContentStore).debugActiveKid, isNotEmpty);
  });

  test('sealed record: plaintext never appears in the DB file bytes',
      () async {
    final kv = await openPlatformContentKv() as NativeContentStore;
    final marker = 'FIREPLACE_MARKER_$runId';
    final ok = await kv.setString(
      'e2e_990_decrypted_$runId',
      '{"content":"$marker"}',
    );
    expect(ok, isTrue);
    expect(kv.getString('e2e_990_decrypted_$runId'), contains(marker));

    final db = await DriftRecordDb.databaseFile();
    final markerBytes = Uint8List.fromList(marker.codeUnits);
    for (final path in [db.path, '${db.path}-wal']) {
      final f = File(path);
      if (!await f.exists()) continue;
      final bytes = await f.readAsBytes();
      expect(_indexOf(bytes, markerBytes), -1,
          reason: 'plaintext leaked into $path');
    }
    // SQLCipher file: the standard SQLite magic must NOT be readable.
    final head = await File(db.path).openRead(0, 16).first;
    expect(String.fromCharCodes(head).startsWith('SQLite format 3'), isFalse,
        reason: 'DB file is not encrypted');
  });

  test('JWT tokens land in secure storage, never in the preferences',
      () async {
    final store = AuthTokenStore();
    await store.write(access: 'itest-access-$runId', refresh: 'itest-r-$runId');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('jwt_token'), isNull);
    expect(prefs.getString('refresh_token'), isNull);
    final read = await store.read();
    expect(read.access, 'itest-access-$runId');
    expect(read.refresh, 'itest-r-$runId');
    await store.clear();
    final cleared = await store.read();
    expect(cleared.access, isNull);
  });

  test('legacy prefs drain: seeded e2e_ keys are sealed then deleted',
      () async {
    final prefs = await SharedPreferences.getInstance();
    final legacyKey = 'e2e_991_decrypted_$runId';
    await prefs.setString(legacyKey, '{"content":"legacy-$runId"}');

    // A store opened AFTER the legacy write (i.e. the next launch of a
    // pre-Phase-2 install). Fresh components, same real DB/keystore.
    final dbKey = await realKeys().dbKeyHex();
    expect(dbKey, isNotNull);
    final store2 = await NativeContentStore.open(
      db: await DriftRecordDb.open(dbKeyHex: dbKey!.hex),
      keys: realKeys(),
      legacyPrefs: prefs,
      audioResealer: resealAudioCacheFiles,
    );
    expect(store2.getString(legacyKey), '{"content":"legacy-$runId"}');
    await store2.debugDrainNow();
    expect(prefs.containsKey(legacyKey), isFalse,
        reason: 'drain must delete the migrated prefs key');
    expect(store2.getString(legacyKey), '{"content":"legacy-$runId"}');
    await store2.close();
  });

  test('purge stamps rotation; rotation destroys the old key in Keystore',
      () async {
    final keys = realKeys();
    final dbKey = await keys.dbKeyHex();
    final store = await NativeContentStore.open(
      db: await DriftRecordDb.open(dbKeyHex: dbKey!.hex),
      keys: keys,
      legacyPrefs: await SharedPreferences.getInstance(),
      audioResealer: resealAudioCacheFiles,
    );
    final oldKid = store.debugActiveKid;
    await store.setString('e2e_992_decrypted_$runId', '{"c":"victim"}');
    expect(await store.remove('e2e_992_decrypted_$runId'), isTrue);
    expect(store.rotationPending, isTrue);

    await store.rotateNow();
    expect(store.rotationPending, isFalse);
    expect(store.debugActiveKid, isNot(oldKid));
    final inventory = await keys.inventory();
    expect(inventory, isNotNull);
    expect(inventory!.keys.containsKey(oldKid), isFalse,
        reason: 'retired key must be GONE from the real Keystore-backed '
            'storage — that destruction IS the shred');
    await store.close();
  });

  test('the database is open with every setting it relies on', () async {
    final support = await getApplicationSupportDirectory();
    final file = File('${support.path}/fp_itest_settings.db');
    _deleteDb(file);
    final hex = (await realKeys().dbKeyHex())!.hex;
    final db = await DriftRecordDb.connectTo(file, hex);
    addTearDown(() async {
      await db.close();
      _deleteDb(file);
    });
    Future<Object?> setting(String name) async =>
        (await db.customSelect('PRAGMA $name').getSingle()).data.values.single;
    expect(await setting('journal_mode'), 'wal');
    expect(await setting('synchronous'), greaterThanOrEqualTo(1));
    expect(await setting('secure_delete'), 1);
    expect(await setting('checkpoint_fullfsync'), 1);
  });

  test('a closed database answers with an error, never "nothing there"',
      () async {
    final dbKey = await realKeys().dbKeyHex();
    final db = await DriftRecordDb.open(dbKeyHex: dbKey!.hex);
    await db.close();
    await expectLater(db.rowsByKid('k', 64), throwsA(anything));
    await expectLater(db.getMeta('active_kid'), throwsA(anything));
    await expectLater(db.loadAll(), throwsA(anything));
  });

  // The app goes on while the rows are re-sealed. Of the first batch nothing
  // is left; of the later ones some rows change before the batch is written
  // back, and some while it is being written.
  test('what is changed during the re-seal stays so', () async {
    final prefs = await SharedPreferences.getInstance();
    _expectNoOldRecords(prefs);
    final support = await getApplicationSupportDirectory();
    final file = File('${support.path}/fp_itest_busy.db');
    _deleteDb(file);
    final hex = (await realKeys().dbKeyHex())!.hex;
    final keys = ContentKeyManager(
      const FlutterSecureStorageKv(
        FlutterSecureStorage(webOptions: WebOptions(dbName: 'FireplaceE2E')),
      ),
      keyPrefix: 'fp_itest_busy_key_',
    );
    Future<Iterable<String>> kids() async =>
        (await keys.inventory())!.keys.keys;
    Future<ContentDb> connect() => DriftRecordDb.connectTo(file, hex);
    late _BusyDriftDb db;
    Future<NativeContentStore> openStore() async => NativeContentStore.open(
      db: db = _BusyDriftDb(await connect(), connect),
      keys: keys,
      legacyPrefs: prefs,
      audioResealer: (_, _, _) async => true,
      // Only this test starts a rotation.
      rotationDebounce: const Duration(hours: 1),
      rotationDeadline: const Duration(hours: 1),
    );
    var store = await openStore();
    addTearDown(() async {
      await store.close();
      for (final kid in await kids()) {
        await keys.destroyContentKey(kid);
      }
      _deleteDb(file);
    });

    /// What the store has to hold; null: the row is gone.
    final texts = <String, String?>{
      'e2e_995_boxunsent_v1_temp_1760000000000_1_995': '{"content":"unsent"}',
      for (var i = 0; i < 300; i++) 'e2e_995_decrypted_${1000 + i}': '{"c":"$i"}',
    };
    Future<void> expectStored() async {
      Map<String, String?> held() => {
        for (final k in texts.keys) k: store.getString(k),
      };
      expect(held(), texts, reason: 'the app did it');
      await store.close();
      store = await openStore();
      expect(held(), texts, reason: 'after a restart');
    }

    for (final MapEntry(:key, :value) in texts.entries) {
      expect(await store.setString(key, value!), isTrue);
    }
    const before = 'e2e_995_decrypted_1';
    await store.setString(before, '{"c":"deleted before"}');
    await store.remove(before);
    final oldKid = store.debugActiveKid;

    /// Deletes, edits, or deletes and writes new, by [turn].
    Future<void> change(String k, int turn) async {
      if (turn != 1) {
        texts[k] = null;
        expect(await store.remove(k), isTrue);
      }
      if (turn != 0) {
        texts[k] = '{"c":"new $turn"}';
        expect(await store.setString(k, texts[k]!), isTrue);
      }
    }

    var batches = 0;
    final changes = <Future<void>>[];
    db
      ..beforeWrite = (rows) async {
        final whole = batches++ == 0;
        for (var i = 0; i < rows.length; i += whole ? 1 : 8) {
          await change(rows[i], i ~/ (whole ? 1 : 8) % 3);
        }
      }
      ..whileWriting = (rows) {
        if (batches == 1) return; // nothing of it is left
        for (var i = 4; i < rows.length; i += 8) {
          changes.add(change(rows[i], i ~/ 8 % 3));
        }
      };
    await store.rotateNow();
    await Future.wait(changes);
    db
      ..beforeWrite = null
      ..whileWriting = null;

    expect(batches, greaterThan(3));
    expect(changes.length, greaterThan(15));
    expect(await kids(), isNot(contains(oldKid)));
    await expectStored();

    // A row the database refuses in the middle of a batch: nothing of the
    // batch moves, and the next try moves it all.
    final left = [
      for (final MapEntry(:key, :value) in texts.entries)
        if (value != null) key,
    ]..sort();
    await change(left.removeAt(0), 0);
    final kid = store.debugActiveKid;
    Future<int> rowsLeft() async => (await db.rowsByKid(kid, 1000)).length;
    expect(await rowsLeft(), left.length);
    final other = await connect();
    await other.customStatement(
      'CREATE TRIGGER refuse BEFORE UPDATE ON content_records '
      "WHEN old.k = '${left[20]}' BEGIN SELECT RAISE(ABORT, 'no'); END",
    );
    await store.rotateNow();
    expect(E2ePersistentDiag.entries.last, contains('{stage: commit}'));
    expect(await rowsLeft(), left.length);
    await other.customStatement('DROP TRIGGER refuse');
    await other.close();
    await store.rotateNow();
    expect(store.rotationPending, isFalse);
    expect(await kids(), [store.debugActiveKid]);
    await expectStored();
  }, timeout: const Timeout(Duration(minutes: 3)));

  // `SecureKv.flush` against the file itself. A test reads what the system
  // holds of a file; that it is synced too only a real power cut can show.
  group('the file of the keys', () {
    const secure = FlutterSecureStorageKv(
      FlutterSecureStorage(webOptions: WebOptions(dbName: 'FireplaceE2E')),
    );
    late Directory folder;
    late File file;
    setUp(() async {
      folder = await _keyFolder();
      file = File('${folder.path}/FlutterSecureStorage.xml');
    });

    /// Until the end of the test, whatever happens in it.
    Future<void> folderMode(String mode) {
      addTearDown(() => _setMode(folder, '771'));
      return _setMode(folder, mode);
    }
    bool written(String name) {
      try {
        return file.readAsStringSync().contains(name);
      } on FileSystemException {
        return false; // being replaced this moment
      }
    }

    test('flush waits for a write that was only sent off', () async {
      var early = 0;
      for (var i = 0; i < 20; i++) {
        final name = 'fp_itest_flush_${runId}_$i';
        await secure.write(name, 'x');
        if (written(name)) early++;
        expect(await secure.flush(), isTrue);
        expect(written(name), isTrue, reason: 'write $i');
        await secure.delete(name);
      }
      expect(await secure.flush(), isTrue);
      expect(written('fp_itest_flush_$runId'), isFalse);
      // The plugin's two files and no other: a name `flush` got wrong makes
      // one, and an old copy beside them would win at the next start.
      expect(
        folder
            .listSync()
            .map((f) => f.uri.pathSegments.last)
            .where((name) => name.startsWith('FlutterSecure')),
        unorderedEquals([
          'FlutterSecureKeyStorage.xml',
          'FlutterSecureStorage.xml',
        ]),
      );
      debugPrint('written before the flush: $early of 20');
      expect(early, lessThan(20), reason: 'or this test proves nothing');
    });

    test('flush says no when the file cannot be written', () async {
      final name = 'fp_itest_refused_$runId';
      await secure.flush();
      await folderMode('500'); // nothing in it can be renamed or made
      await secure.write(name, 'x');
      expect(await secure.flush(), isFalse);
      await folderMode('771');
      // What was refused is still owed.
      expect(await secure.flush(), isTrue);
      expect(written(name), isTrue);
      await secure.delete(name);
    });

    test('flush says no when the folder cannot be opened', () async {
      await folderMode('300'); // writing still works
      expect(await secure.flush(), isFalse);
      await folderMode('771');
      expect(await secure.flush(), isTrue);
    });

    test('flush says no when nobody answers', () async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      void answers(Future<ByteData?> Function(ByteData?)? handler) =>
          messenger.setMockMessageHandler('fireplace/secure_kv', handler);
      addTearDown(() => answers(null));
      answers((_) async => null);
      expect(await secure.flush(), isFalse);
      answers(null);
      expect(await secure.flush(), isTrue);
    });
  }, skip: Platform.isAndroid ? null : 'an iPhone keeps its keys in no file');

  // The database file without its WAL holds what the last checkpoint wrote.
  // Own file and own keys.
  test('the old key goes only after the checkpoint of the re-sealed rows',
      () async {
    final prefs = await SharedPreferences.getInstance();
    _expectNoOldRecords(prefs);
    final support = await getApplicationSupportDirectory();
    final file = File('${support.path}/fp_itest_disk.db');
    final copy = File('${file.path}.copy');
    _deleteDb(file);
    final hex = (await realKeys().dbKeyHex())!.hex;
    final watched = _WatchedKv(
      const FlutterSecureStorageKv(
        FlutterSecureStorage(webOptions: WebOptions(dbName: 'FireplaceE2E')),
      ),
    );
    final keys = ContentKeyManager(watched, keyPrefix: 'fp_itest_disk_key_');
    Future<Iterable<String>> kids() async =>
        (await keys.inventory())!.keys.keys;
    Future<void> destroyKeys() async {
      for (final kid in await kids()) {
        await keys.destroyContentKey(kid);
      }
    }

    await destroyKeys(); // of a run that was ended
    Future<ContentDb> connect() => DriftRecordDb.connectTo(file, hex);
    final db = _BusyDriftDb(await connect(), connect);
    final store = await NativeContentStore.open(
      db: db,
      keys: keys,
      legacyPrefs: prefs,
      audioResealer: (_, _, _) async => true,
      rotationDebounce: const Duration(hours: 1),
      rotationDeadline: const Duration(hours: 1),
    );
    addTearDown(() async {
      await store.close();
      watched.beforeDelete = null;
      await destroyKeys();
      _deleteDb(file);
      _deleteDb(copy);
    });
    const messages = 100;
    for (var i = 0; i <= messages; i++) {
      await store.setString('e2e_996_decrypted_$i', '{"c":"$i"}');
    }
    await store.remove('e2e_996_decrypted_$messages');
    final oldKid = store.debugActiveKid;
    _useSqlCipher();

    // Another connection still reads the database as it was before the first
    // batch, so the re-sealed rows cannot be put on the disk.
    final reader = sqlite3.open(file.path);
    _unlock(hex)(reader);
    db.beforeWrite = (_) async {
      db.beforeWrite = null;
      reader
        ..execute('BEGIN')
        ..select('SELECT count(*) FROM content_records');
    };
    await store.rotateNow();
    expect(E2ePersistentDiag.entries.last, contains('{stage: checkpoint}'));
    expect(await kids(), unorderedEquals([oldKid, store.debugActiveKid]));
    reader
      ..execute('COMMIT')
      ..dispose();

    final inTheFile = <String, int>{};
    watched.beforeDelete = () {
      if (inTheFile.isNotEmpty) return; // the first key is enough
      file.copySync(copy.path);
      final alone = sqlite3.open(copy.path);
      _unlock(hex)(alone);
      for (final row in alone.select(
        'SELECT kid, count(*) AS n FROM content_records GROUP BY kid',
      )) {
        inTheFile[row['kid'] as String] = row['n'] as int;
      }
      alone.dispose();
    };
    await store.rotateNow();
    expect(store.rotationPending, isFalse);
    expect(inTheFile, {store.debugActiveKid: messages});
    expect(await kids(), [store.debugActiveKid]);
  });

  // The store opens with every message and deleting one works, but "which
  // rows are left under this key?" gets no answer. Own file and own keys: the
  // app's store is not touched.
  test('one damaged page of the index costs no message', () async {
    final prefs = await SharedPreferences.getInstance();
    _expectNoOldRecords(prefs);
    final support = await getApplicationSupportDirectory();
    final file = File('${support.path}/fp_itest_damaged.db');
    _deleteDb(file);
    final hex = (await realKeys().dbKeyHex())!.hex;
    final keys = ContentKeyManager(
      const FlutterSecureStorageKv(
        FlutterSecureStorage(webOptions: WebOptions(dbName: 'FireplaceE2E')),
      ),
      keyPrefix: 'fp_itest_key_',
    );
    Future<Set<String>> kids() async =>
        (await keys.inventory())!.keys.keys.toSet();
    Future<void> dropKeys() async {
      for (final kid in await kids()) {
        await keys.destroyContentKey(kid);
      }
    }

    await dropKeys();
    Future<ContentDb> connect() async => ContentDb(
      NativeDatabase.createInBackground(
        file,
        isolateSetup: _useSqlCipher,
        setup: _unlock(hex),
      ),
    );
    Future<NativeContentStore> openStore() async => NativeContentStore.open(
      db: DriftRecordDb.over(await connect(), connect),
      keys: keys,
      legacyPrefs: prefs,
      audioResealer: (_, _, _) async => true,
    );
    String name(int i) => 'e2e_994_decrypted_${1000 + i}';
    const messages = 600; // the index needs more than one page

    var store = await openStore();
    addTearDown(() async {
      await store.close();
      await dropKeys();
      _deleteDb(file);
    });
    for (var i = 0; i < messages; i++) {
      expect(await store.setString(name(i), '{"c":"$i"}'), isTrue);
    }
    final kid = store.debugActiveKid;
    await store.close();
    _damage(file, _indexPage(file, hex, kid: kid, victim: name(0)));

    store = await openStore();
    expect(await store.remove(name(0)), isTrue);
    for (var i = 0; i < 3; i++) {
      await store.rotateNow();
    }
    expect(await kids(), {kid}, reason: 'the key stays, and no new one');
    expect(store.rotationPending, isTrue);
    // Asked on this connection, the question would have been its end.
    expect(
      await store.setString(name(messages), '{"c":"$messages"}'),
      isTrue,
    );
    await store.close();

    store = await openStore();
    for (var i = 1; i <= messages; i++) {
      expect(store.getString(name(i)), '{"c":"$i"}');
    }
  });

  test('sealed audio codec round-trips on the real native webcrypto',
      () async {
    final key = Uint8List.fromList(List.generate(32, (i) => (i * 7) & 0xff));
    final audio = Uint8List.fromList(List.generate(8192, (i) => i & 0xff));
    final sealed = await SealedAudioCodec.seal(
      kid: 'device-k1',
      keyBytes: key,
      plaintext: audio,
    );
    expect(SealedAudioCodec.kidOf(sealed), 'device-k1');
    expect(await SealedAudioCodec.unseal(bytes: sealed, keyBytes: key), audio);
    final wrong = Uint8List.fromList(List.generate(32, (i) => 255 - i));
    expect(
        await SealedAudioCodec.unseal(bytes: sealed, keyBytes: wrong), isNull);
  });

  test('in-memory audio source: load, duration, seek via the range proxy',
      () async {
    // What the recorder makes, AAC in an MP4: an iPhone's player goes by the
    // type it is told, and the app says `audio/mp4`. This drives the exact
    // StreamAudioSource path sealed voice notes play through.
    final player = NativeVoicePlayer();
    try {
      await player.setAudioBytes(base64Decode(_twoSecondsOfSilence));
      final duration = player.duration;
      expect(duration, isNotNull);
      expect((duration!.inMilliseconds - 2000).abs() < 150, isTrue,
          reason: 'duration $duration should be ~2s');
      // Seek exercises ranged requests against _BytesAudioSource.
      await player.seek(const Duration(seconds: 1));
      debugPrint('audio source ok: duration=$duration');
    } finally {
      await player.dispose();
    }
  });

  // LAST on purpose: it destroys every content key in the real Keystore, so
  // any record an earlier test sealed becomes unreadable after it runs.
  test('content-key loss: history retires, no crash, no [Decryption failed]',
      () async {
    final keys = realKeys();
    final dbKey = await keys.dbKeyHex();
    final store = await NativeContentStore.open(
      db: await DriftRecordDb.open(dbKeyHex: dbKey!.hex),
      keys: keys,
      legacyPrefs: await SharedPreferences.getInstance(),
      audioResealer: resealAudioCacheFiles,
    );
    const uid = 993;
    final id = runId % 100000;
    await store.setString('e2e_${uid}_decrypted_$id', '{"c":"doomed"}');
    await store.close();

    // Simulate the loss the spec's acceptance #3 describes: the Keystore
    // entries are gone while the encrypted DB file survives intact.
    final before = await keys.inventory();
    expect(before, isNotNull);
    for (final kid in before!.keys.keys) {
      expect(await keys.destroyContentKey(kid), isTrue);
    }

    await E2ePersistentDiag.init();
    final reopened = await NativeContentStore.open(
      db: await DriftRecordDb.open(dbKeyHex: dbKey.hex),
      keys: keys,
      legacyPrefs: await SharedPreferences.getInstance(),
      audioResealer: resealAudioCacheFiles,
    );
    // Opened, not crashed, and NOT degraded to a plaintext session.
    expect(reopened.debugActiveKid, isNotEmpty);
    // The record is not served as content — the UI must never hand a consumed
    // ciphertext to live decrypt and end up at a terminal [Decryption failed].
    expect(reopened.getString('e2e_${uid}_decrypted_$id'), isNull);
    // It is retired instead: that is what renders "no longer stored".
    final retired =
        jsonDecode(reopened.getString('e2e_${uid}_retired_v1')!) as List;
    expect(retired, contains(id));
    expect(
      E2ePersistentDiag.entries.any((e) => e.contains('CONTENT_KEY_LOST')),
      isTrue,
      reason: 'field diagnostics must name the loss',
    );
    // New writes still work, under a freshly armed key.
    expect(await reopened.setString('e2e_${uid}_decrypted_1', '{"c":"new"}'),
        isTrue);
    expect(reopened.getString('e2e_${uid}_decrypted_1'), '{"c":"new"}');
    await reopened.close();
  });
}

/// For a test with a store of its own.
void _expectNoOldRecords(SharedPreferences prefs) => expect(
  prefs.getKeys().where(
    (k) => k.startsWith('e2e_') && k != E2ePersistentDiag.storageKey,
  ),
  isEmpty,
  reason: 'a store takes old records over, and this one is thrown away: '
      'run the whole file, the first test takes them into the real one',
);

/// Where the key storage has its file.
Future<Directory> _keyFolder() async => Directory(
  '${(await getApplicationSupportDirectory()).parent.path}/shared_prefs',
);

Future<void> _setMode(Directory folder, String mode) async => expect(
  (await Process.run('chmod', [mode, folder.path])).exitCode,
  0,
);

/// The real key storage, and a look at the file before a key is destroyed.
class _WatchedKv implements SecureKv {
  _WatchedKv(this._real);

  final SecureKv _real;
  void Function()? beforeDelete;

  @override
  Future<String?> read(String key) => _real.read(key);

  @override
  Future<Map<String, String>> readAll() => _real.readAll();

  @override
  Future<void> write(String key, String value) => _real.write(key, value);

  @override
  Future<void> delete(String key) {
    beforeDelete?.call();
    return _real.delete(key);
  }

  @override
  Future<bool> flush() => _real.flush();
}

/// The real database, and what the app does while it writes a batch of a
/// rotation back.
class _BusyDriftDb extends DriftRecordDb {
  _BusyDriftDb(super._db, super._connect) : super.over();

  Future<void> Function(List<String> rows)? beforeWrite;
  void Function(List<String> rows)? whileWriting;

  @override
  Future<bool> resealMany(String fromKid, List<RecordRow> rows) async {
    final names = [for (final row in rows) row.k];
    await beforeWrite?.call(names);
    final written = super.resealMany(fromKid, rows);
    whileWriting?.call(names);
    return written;
  }
}

void _useSqlCipher() => sqlite3_open.open.overrideFor(
  sqlite3_open.OperatingSystem.android,
  openCipherOnAndroid,
);

void Function(Database) _unlock(String hex) =>
    (raw) => raw
      ..execute('PRAGMA key = "x\'$hex\'";')
      ..execute('PRAGMA journal_mode = WAL;');

void _deleteDb(File file) {
  for (final end in ['', '-wal', '-shm']) {
    final f = File('${file.path}$end');
    if (f.existsSync()) f.deleteSync();
  }
}

const _pageBytes = 4096;

void _damage(File file, int page) {
  final f = file.openSync(mode: FileMode.append);
  try {
    f
      ..setPositionSync((page - 1) * _pageBytes + 200)
      ..writeFromSync(List.filled(16, 0));
  } finally {
    f.closeSync();
  }
}

/// The page only the question for the rows of [kid] meets: with it damaged,
/// reading all rows, storing a new one and deleting [victim] still work. That
/// is the good case: with the LAST page of the index damaged the first new
/// row already fails. Found by trying each one on a copy, because the pages
/// of the real file are encrypted.
int _indexPage(
  File file,
  String hex, {
  required String kid,
  required String victim,
}) {
  _useSqlCipher();
  final copy = File('${file.path}.copy');
  bool works(void Function(Database) ask) {
    final db = sqlite3.open(copy.path);
    try {
      _unlock(hex)(db);
      ask(db);
      return true;
    } on SqliteException {
      return false;
    } finally {
      db.dispose();
    }
  }

  try {
    for (var page = file.lengthSync() ~/ _pageBytes; page > 1; page--) {
      _deleteDb(copy);
      file.copySync(copy.path);
      _damage(copy, page);
      final onlyTheQuestionFails =
          works((db) {
            db
              ..select('SELECT * FROM content_records')
              ..select('SELECT * FROM content_meta_rows')
              ..execute(
                'INSERT INTO content_records (k, kid) VALUES (?, ?)',
                ['new', kid],
              )
              ..execute('DELETE FROM content_records WHERE k = ?', [victim]);
          }) &&
          !works(
            (db) => db.select(
              'SELECT * FROM content_records WHERE kid = ? '
              'ORDER BY k LIMIT 64',
              [kid],
            ),
          );
      if (onlyTheQuestionFails) return page;
    }
  } finally {
    _deleteDb(copy);
  }
  throw StateError('no page of its own for the index: too few rows');
}

int _indexOf(Uint8List haystack, Uint8List needle) {
  outer:
  for (var i = 0; i + needle.length <= haystack.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}


/// `ffmpeg -f lavfi -i anullsrc=r=16000:cl=mono -t 2 -c:a aac -b:a 8k`.
const _twoSecondsOfSilence =
    'AAAAHGZ0eXBNNEEgAAACAE00QSBpc29taXNvMgAAAtZtb292AAAAbG12aGQAAAAAAAAAAAAA'
    'AAAAAD6AAAB9AAABAAABAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAA'
    'AAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAAACJXRyYWsAAABcdGtoZAAA'
    'AAMAAAAAAAAAAAAAAAEAAAAAAAB9AAAAAAAAAAAAAAAAAQEAAAAAAQAAAAAAAAAAAAAAAAAA'
    'AAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAACRlZHRzAAAAHGVsc3QAAAAAAAAAAQAA'
    'fQAAAAQAAAEAAAAAAZ1tZGlhAAAAIG1kaGQAAAAAAAAAAAAAAAAAAD6AAACBAFXEAAAAAAAt'
    'aGRscgAAAAAAAAAAc291bgAAAAAAAAAAAAAAAFNvdW5kSGFuZGxlcgAAAAFIbWluZgAAABBz'
    'bWhkAAAAAAAAAAAAAAAkZGluZgAAABxkcmVmAAAAAAAAAAEAAAAMdXJsIAAAAAEAAAEMc3Ri'
    'bAAAAGpzdHNkAAAAAAAAAAEAAABabXA0YQAAAAAAAAABAAAAAAAAAAAAAQAQAAAAAD6AAAAA'
    'AAA2ZXNkcwAAAAADgICAJQABAASAgIAXQBUAAAAAAB9AAAAB/wWAgIAFFAhW5QAGgICAAQIA'
    'AAAgc3R0cwAAAAAAAAACAAAAIAAABAAAAAABAAABAAAAABxzdHNjAAAAAAAAAAEAAAABAAAA'
    'IQAAAAEAAAAUc3RzegAAAAAAAAAEAAAAIQAAABRzdGNvAAAAAAAAAAEAAAMCAAAAGnNncGQB'
    'AAAAcm9sbAAAAAIAAAAB//8AAAAcc2JncAAAAAByb2xsAAAAAQAAACEAAAABAAAAPXVkdGEA'
    'AAA1bWV0YQAAAAAAAAAhaGRscgAAAAAAAAAAbWRpcmFwcGwAAAAAAAAAAAAAAAAIaWxzdAAA'
    'AAhmcmVlAAAAjG1kYXQBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAH'
    'ARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEY'
    'IAcBGCAHARggBwEYIAcBGCAHARggBwEYIAcBGCAHARggBwEYIAc=';

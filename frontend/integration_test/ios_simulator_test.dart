import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:fireplace/services/audio_cache_store.dart';
import 'package:fireplace/services/auth_token_store.dart';
import 'package:fireplace/services/box/box_media_store_io.dart';
import 'package:fireplace/services/encryption/content_db.dart';
import 'package:fireplace/services/encryption/content_kv_opener_stub.dart'
    if (dart.library.io) 'package:fireplace/services/encryption/content_kv_opener_io.dart';
import 'package:fireplace/services/encryption/native_content_store.dart';
import 'package:fireplace/services/iphone_keychain_io.dart';
import 'package:fireplace/services/local_data_eraser.dart';
import 'package:fireplace/services/lock_clock.dart';
import 'package:fireplace/services/passcode_store.dart';
import 'package:fireplace/services/recovery_phrase_export.dart';
import 'package:fireplace/utils/download_utils_io.dart';
import 'package:fireplace/utils/e2e_persistent_diag.dart';
import 'package:fireplace/utils/plaintext_temp_sweep_io.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

/// What only a running iOS app can show: which native libraries it is linked
/// with, where its secrets end up, which folders the plugins write to, and the
/// app's own native half. Runs on an iPhone simulator, in CI
/// (`ios-build.yml`). The app deleted and installed again:
/// `ios_reinstall_test.dart`.
///
///   cd frontend && flutter test integration_test/ios_simulator_test.dart -d `simulator id`
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // So that the whole folder can still be run on an Android phone.
  if (!Platform.isIOS) {
    test('only on an iPhone', () {}, skip: true);
    return;
  }

  test('the SQLite the app is linked with is SQLCipher', () {
    final db = sqlite3.openInMemory();
    addTearDown(db.dispose);

    expect(db.select('PRAGMA cipher_version;'), isNotEmpty);
  });

  test('the message store opens, keeps a row, and its file is not readable '
      'as SQLite', () async {
    final key = List.filled(32, 'a7').join();
    await DriftRecordDb.deleteDatabaseFiles();
    addTearDown(DriftRecordDb.deleteDatabaseFiles);

    var db = await DriftRecordDb.open(dbKeyHex: key);
    expect(await db.setMeta('k', 'v'), isTrue);
    expect(await db.checkpoint(), isTrue);
    await db.close();
    db = await DriftRecordDb.open(dbKeyHex: key);
    expect(await db.getMeta('k'), 'v');
    await db.close();

    final file = await DriftRecordDb.databaseFile();
    final head = await File(file.path).openRead(0, 15).first;
    expect(String.fromCharCodes(head), isNot('SQLite format 3'));
  });

  test("the app lock's clock counts since the phone was started", () async {
    expect(lockClock.sinceStart, isTrue);
    final before = lockClock.nowMs();
    await Future<void>.delayed(const Duration(milliseconds: 300));

    // Not the date, which is some 56 years by now.
    expect(before, inInclusiveRange(1, const Duration(days: 365).inMilliseconds));
    expect(lockClock.nowMs() - before, inInclusiveRange(290, 5000));
    expect(await lockClock.run(), await lockClock.run());
  });

  // Through the app's own classes, with nothing handed in: what is asked is
  // whether an iPhone takes the phones' way.
  group('login, passcode, keys and records', () {
    const words = ['itest-access', 'itest-refresh', 'itest-salt', 'itest-text'];
    const secure = FlutterSecureStorage();

    /// This app's Keychain entries: those kept with [protection], or all.
    Future<Map<String, String>> keychain([String? protection]) =>
        MethodChannelFlutterSecureStorage().readAll(
          options: {
            'accountName': AppleOptions.defaultAccountName,
            'accessibility': ?protection,
          },
        );

    /// One of everything the phone keeps.
    Future<NativeContentStore> fill() async {
      await AuthTokenStore().write(access: words[0], refresh: words[1]);
      await DevicePasscodeStore().saveCredential(
        mode: PasscodeMode.digits6,
        salt: utf8.encode(words[2]),
        verifier: utf8.encode(words[2]),
        iterations: 1,
      );
      await deviceBoxMediaStore().put(1, Uint8List(32), utf8.encode(words[3]));
      await AudioCacheStore.replaceAtomically(
        (await AudioCacheStore.createTarget(1, 1))!,
        utf8.encode(words[3]),
      );
      final store = await openPlatformContentKv() as NativeContentStore;
      expect(await store.setString('e2e_1_decrypted_1', words[3]), isTrue);
      return store;
    }

    setUpAll(() async {
      await prepareIphoneKeychain();
      await E2ePersistentDiag.init(); // or its note of the erase is not kept
    });

    test('lie in the Keychain, bound to this phone, or in SQLCipher', () async {
      await fill();

      final prefs = await SharedPreferences.getInstance();
      final plain = [for (final key in prefs.getKeys()) prefs.get(key)].join(' ');
      for (final word in [...words, base64Encode(utf8.encode(words[2]))]) {
        expect(plain, isNot(contains(word)));
      }
      final all = await keychain();
      expect(
        all.keys,
        containsAll([
          'jwt_token',
          'refresh_token',
          DevicePasscodeStore.saltKey,
          DevicePasscodeStore.verifierKey,
          'fp_content_db_key_v1',
        ]),
      );
      expect(await keychain('first_unlock_this_device'), all);
    });

    // An entry some code wrote before `main` put its class in front.
    test("with the plugin's own protection are found, replaced and deleted", () async {
      Future<void> plant() => MethodChannelFlutterSecureStorage().write(
        key: 'itest-old',
        value: 'old',
        options: const {
          'accountName': AppleOptions.defaultAccountName,
          'accessibility': 'unlocked',
        },
      );

      await plant();
      expect(await keychain('unlocked'), {'itest-old': 'old'});
      expect(await secure.readAll(), contains('itest-old'));
      await secure.write(key: 'itest-old', value: 'new');
      expect(await keychain('unlocked'), isEmpty);
      expect(await secure.read(key: 'itest-old'), 'new');

      await secure.delete(key: 'itest-old');
      await plant();
      await secure.delete(key: 'itest-old');
      expect(await keychain(), isNot(contains('itest-old')));
    });

    test('are all gone after "erase everything"', () async {
      final store = await fill();

      final report = await DeviceLocalDataEraser().eraseEverything();
      await store.close();

      expect(report.failed, isEmpty);
      expect(await keychain(), isEmpty);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getKeys(), {E2ePersistentDiag.storageKey});
      final support = await getApplicationSupportDirectory();
      final left = [
        for (final entry in support.listSync())
          entry.uri.pathSegments.lastWhere((s) => s.isNotEmpty),
      ];
      expect(left.where((name) => name.startsWith('fp_content.db')), isEmpty);
      expect(left, isNot(contains('box_media')));
      expect((await AudioCacheStore.directory())!.existsSync(), isFalse);
    });
  });

  group('the copies the pickers leave', () {
    File put(String name, DateTime modified) =>
        File('${Directory.systemTemp.path}/$name')
          ..writeAsBytesSync([1, 2, 3])
          ..setLastModifiedSync(modified);

    // file_picker empties the folder it copies picked files to.
    test('lie in the folder Dart calls the system temp folder', () async {
      final copy = put('probe.jpg', DateTime.now());

      await FilePicker.clearTemporaryFiles();

      expect(copy.existsSync(), isFalse);
    });

    test('are gone after the next launch, whatever they are called', () async {
      final now = DateTime.now();
      final old = put('IMG_0001.HEIC', now.subtract(const Duration(hours: 1)));
      final fresh = put('IMG_0002.HEIC', now.add(const Duration(hours: 1)));
      addTearDown(fresh.deleteSync);

      await sweepStalePlaintextTempFiles();

      expect(old.existsSync(), isFalse);
      expect(fresh.existsSync(), isTrue, reason: 'picked after the launch');
    });
  });

  group('copied recovery words', () {
    const channel = PlatformRecoveryPhraseExport.channel;

    Future<String> clipboard() async =>
        (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';

    test('leave the clipboard by themselves', () async {
      await channel.invokeMethod<void>('copySensitive', {
        'text': 'alpha beta',
        'lifetimeMs': 1000,
      });
      expect(await clipboard(), 'alpha beta');

      await Future<void>.delayed(const Duration(seconds: 2));

      expect(await clipboard(), isEmpty);
    });

    test('are taken back, but nothing copied after them is', () async {
      Future<void> copyWords() =>
          const PlatformRecoveryPhraseExport().copyWords('alpha beta');

      await copyWords();
      expect(await clipboard(), 'alpha beta');
      await channel.invokeMethod<void>('clearCopied');
      expect(await clipboard(), isEmpty);

      await copyWords();
      await Clipboard.setData(const ClipboardData(text: 'something else'));
      await channel.invokeMethod<void>('clearCopied');
      expect(await clipboard(), 'something else');
    });
  });

  // The last one: nobody is there to close the sheet, so it stays open.
  test('a saved picture is offered in the share sheet, and nothing of it is '
      "written to the app's documents", () async {
    List<File> photosIn(Directory dir) => [
      for (final entry in dir.listSync(recursive: true))
        if (entry is File && entry.path.endsWith('/photo.png')) entry,
    ];

    unawaited(
      saveBytesAsDownload(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9Q'
          'DwADhgGAWjR9awAAAABJRU5ErkJggg==',
        ),
        'photo.png',
      ),
    );
    await Future<void>.delayed(const Duration(seconds: 5));

    expect(photosIn(await getApplicationDocumentsDirectory()), isEmpty);
    // The copy for the sheet goes as soon as the sheet closes or does not
    // open: still there, it is open.
    expect(photosIn(Directory.systemTemp), hasLength(1));
  });
}

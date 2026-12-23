import 'dart:io';

import 'package:fireplace/services/iphone_keychain_io.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';

/// The two halves of the iPhone's Keychain rules that need no iPhone. What the
/// Keychain makes of them: `integration_test/ios_simulator_test.dart` and
/// `integration_test/ios_reinstall_test.dart`.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Mutation: name the protection in a delete, or not in a write.
  test('only a write says how a key is protected', () async {
    const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    final asked = <String, Object?>{};
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          ..setMockMethodCallHandler(channel, (call) async {
            final options = (call.arguments as Map)['options'] as Map;
            expect(options['accountName'], 'service', reason: 'passed on');
            asked[call.method] = options['accessibility'];
            return call.method == 'containsKey' ? true : null;
          });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    const options = {'accessibility': 'unlocked', 'accountName': 'service'};
    final keychain = ThisDeviceKeychain();
    await keychain.write(key: 'k', value: 'v', options: options);
    await keychain.read(key: 'k', options: options);
    await keychain.containsKey(key: 'k', options: options);
    await keychain.delete(key: 'k', options: options);
    await keychain.readAll(options: options);
    await keychain.deleteAll(options: options);

    expect(asked, {
      'write': 'first_unlock_this_device',
      'read': null,
      'containsKey': null,
      'delete': null,
      'readAll': null,
      'deleteAll': null,
    });
  });

  // Mutation: drop the question for the platform. An Android phone's first
  // start would then delete keys, or its stores would ask the iPhone's class.
  test('any other device is left alone', () async {
    final plugin = FlutterSecureStoragePlatform.instance;

    expect(await prepareIphoneKeychain(), isNull);
    expect(FlutterSecureStoragePlatform.instance, same(plugin));
  });

  group('the first start of an installation', () {
    late Directory folder;
    late int deletes;
    late bool refuses;

    setUp(() {
      folder = Directory.systemTemp.createTempSync('keychain_');
      deletes = 0;
      refuses = false;
    });
    tearDown(() => folder.deleteSync(recursive: true));

    File at(String name) => File('${folder.path}/$name');
    Future<String?> start() => forgetKeysOfDeletedApp(
      store: () async => at('fp_content.db'),
      deleteKeys: () async {
        if (refuses) throw const FileSystemException('refused');
        deletes++;
      },
    );

    test('deletes the keys the deleted app left, the next one does not', () async {
      expect(await start(), 'deleted');
      expect(deletes, 1);

      expect(await start(), isNull);
      expect(deletes, 1);
    });

    // Mutation: go by the marker alone.
    for (final name in ['fp_content.db', 'fp_content.db-wal', 'fp_content.db-shm']) {
      test('is none when $name lies there', () async {
        at(name).writeAsBytesSync([1]);

        expect(await start(), 'marked');
        at(name).deleteSync();
        expect(await start(), isNull);
        expect(deletes, 0);
      });
    }

    // Mutation: ask `exists()`, or take a listing that failed for an empty one.
    test('cannot be told from a folder that cannot be read: nothing goes', () async {
      final gone = Directory('${folder.path}/gone');

      final said = await forgetKeysOfDeletedApp(
        store: () async => File('${gone.path}/fp_content.db'),
        deleteKeys: () async => deletes++,
      );

      expect(said, startsWith('failed'));
      expect(deletes, 0);
    });

    // Mutation: ask for the folder outside the `try`: the app would not open.
    test('no folder at all: the app starts, and nothing goes', () async {
      final said = await forgetKeysOfDeletedApp(
        store: () async => throw const FileSystemException('no folder'),
        deleteKeys: () async => deletes++,
      );

      expect(said, startsWith('failed'));
      expect(deletes, 0);
    });

    // Mutation: write the marker first.
    test('comes again when the delete is refused', () async {
      refuses = true;
      expect(await start(), startsWith('failed'));

      refuses = false;
      expect(await start(), 'deleted');
      expect(deletes, 1);
    });
  });
}

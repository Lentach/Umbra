import 'dart:io';
import 'dart:typed_data';

import 'package:fireplace/services/box/box_media_store_io.dart';
import 'package:fireplace/services/messaging/unsent_files.dart';
import 'package:fireplace/services/messaging/unsent_files_io.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/unsent_files_fakes.dart';

/// The encrypted files of attachments that are not on the box yet (#455).
void main() {
  const own = 5;
  const other = 55;
  late Directory root;

  final later = DateTime.now().add(const Duration(days: 1));
  final over = DateTime.now().subtract(const Duration(days: 1));

  setUp(() {
    root = Directory.systemTemp.createTempSync('unsent_files_test');
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  IoUnsentFiles onDevice({int limit = kUnsentFilesLimit}) =>
      IoUnsentFiles(root: () async => root, limit: limit);

  Uint8List bytes(int length, [int fill = 1]) =>
      Uint8List(length)..fillRange(0, length, fill);

  Directory folder(int account) =>
      Directory('${root.path}/box_media/$account/unsent');

  List<String> names(int account) => folder(account).existsSync()
      ? [
          for (final file in folder(account).listSync())
            file.uri.pathSegments.last,
        ]
      : const [];

  final stores = <String, UnsentFiles Function()>{
    'memory': MemoryUnsentFiles.new,
    'the device': onDevice,
  };

  for (final MapEntry(key: name, value: make) in stores.entries) {
    group(name, () {
      late UnsentFiles files;
      setUp(() => files = make());

      test('put, then get gives the bytes; one never put is null', () async {
        expect(
          await files.put(own, 'temp_1_1_5', bytes(3), ends: later),
          isTrue,
        );
        expect(await files.get(own, 'temp_1_1_5'), [1, 1, 1]);
        expect(await files.get(own, 'temp_2_1_5'), isNull);
        expect(await files.get(other, 'temp_1_1_5'), isNull);
      });

      test('a name that begins like another one is another file; so is the '
          'same name of another account', () async {
        await files.put(own, 'temp_1_1_5', bytes(1), ends: later);
        await files.put(own, 'temp_1_1_55', bytes(1, 2), ends: later);
        await files.put(other, 'temp_1_1_5', bytes(1, 3), ends: later);
        expect(await files.get(own, 'temp_1_1_5'), [1]);
        expect(await files.get(own, 'temp_1_1_55'), [2]);
        expect(await files.get(other, 'temp_1_1_5'), [3]);

        await files.drop(own, 'temp_1_1_5');

        expect(await files.get(own, 'temp_1_1_5'), isNull);
        expect(await files.get(own, 'temp_1_1_55'), [2]);
        expect(await files.get(other, 'temp_1_1_5'), [3]);
      });

      test('a second put of one name replaces the first', () async {
        await files.put(own, 'temp_1_1_5', bytes(2), ends: over);
        await files.put(own, 'temp_1_1_5', bytes(2, 2), ends: later);
        expect(await files.get(own, 'temp_1_1_5'), [2, 2]);
      });

      test("clear takes the account's files and nobody else's", () async {
        await files.put(own, 'temp_1_1_5', bytes(1), ends: later);
        await files.put(own, 'temp_2_1_5', bytes(1), ends: later);
        await files.put(other, 'temp_1_1_55', bytes(1), ends: later);

        await files.clear(own);

        expect(await files.get(own, 'temp_1_1_5'), isNull);
        expect(await files.get(own, 'temp_2_1_5'), isNull);
        expect(await files.get(other, 'temp_1_1_55'), [1]);
      });

      test('drop and clear of what was never there do not throw', () async {
        await files.drop(own, 'temp_1_1_5');
        await files.clear(own);
      });
    });
  }

  test('a file outlives the app: another instance reads it', () async {
    await onDevice().put(own, 'temp_1_1_5', bytes(3), ends: later);
    expect(await onDevice().get(own, 'temp_1_1_5'), [1, 1, 1]);
  });

  test('over the limit nothing is written, no half of it either, and what '
      'lay there still lies there', () async {
    final files = onDevice(limit: 10);
    expect(await files.put(own, 'temp_1_1_5', bytes(6), ends: later), isTrue);

    expect(
      await files.put(own, 'temp_2_1_5', bytes(5, 2), ends: later),
      isFalse,
    );
    expect(
      await files.put(own, 'temp_1_1_5', bytes(11, 2), ends: later),
      isFalse,
    );

    expect(await files.get(own, 'temp_1_1_5'), bytes(6));
    expect(names(own), hasLength(1));
    expect(
      await files.put(own, 'temp_1_1_5', bytes(10, 2), ends: later),
      isTrue,
      reason: 'its own older file makes room for it',
    );
  });

  test('what is past its end makes room for a new one', () async {
    final files = onDevice(limit: 10);
    await files.put(own, 'temp_1_1_5', bytes(8), ends: over);
    await files.put(own, 'temp_2_1_5', bytes(2), ends: later);

    expect(await files.put(own, 'temp_3_1_5', bytes(8), ends: later), isTrue);

    expect(await files.get(own, 'temp_1_1_5'), isNull);
    expect(await files.get(own, 'temp_2_1_5'), isNotNull);
  });

  test('a folder that cannot be written: false, not a throw', () async {
    File('${root.path}/box_media').writeAsStringSync('in the way');
    final files = onDevice();
    expect(await files.put(own, 'temp_1_1_5', bytes(1), ends: later), isFalse);
    await files.drop(own, 'temp_1_1_5');
    await files.clear(own);
  });

  test('a write that fails half way leaves nothing behind', () async {
    // A folder stands where the finished file has to go: the rename fails.
    final end = later.millisecondsSinceEpoch;
    Directory('${folder(own).path}/temp_1_1_5.$end/x').createSync(
      recursive: true,
    );
    expect(
      await onDevice().put(own, 'temp_1_1_5', bytes(1), ends: later),
      isFalse,
    );
    expect(names(own).where((name) => name.endsWith('.tmp')), isEmpty);
  });

  test('a file that is there and cannot be read throws: it is not a lost one; '
      'one that cannot be deleted does not', () async {
    // A folder in place of the file: there, and neither read nor deleted.
    final end = later.millisecondsSinceEpoch;
    Directory('${folder(own).path}/temp_1_1_5.$end/x').createSync(
      recursive: true,
    );
    final files = onDevice();
    await expectLater(
      files.get(own, 'temp_1_1_5'),
      throwsA(isA<FileSystemException>()),
    );
    await files.drop(own, 'temp_1_1_5');
  });

  group('the sweep', () {
    test("takes what is past its end, of every account, and leaves what isn't",
        () async {
      final files = onDevice();
      for (final account in [own, other]) {
        await files.put(account, 'temp_2_1_$account', bytes(1), ends: later);
        // Last: a later put would take it away itself.
        await files.put(account, 'temp_1_1_$account', bytes(1), ends: over);
        expect(names(account), hasLength(2));
      }

      await sweepUnsentFiles(root: () async => root);

      for (final account in [own, other]) {
        expect(await files.get(account, 'temp_1_1_$account'), isNull);
        expect(await files.get(account, 'temp_2_1_$account'), isNotNull);
      }
    });

    test('takes a half-written file of an earlier run, not one that is being '
        'written now', () async {
      final now = DateTime.now();
      final end = later.millisecondsSinceEpoch;
      folder(own).createSync(recursive: true);
      final old = File('${folder(own).path}/temp_1_1_5.$end.tmp')
        ..writeAsBytesSync([1])
        ..setLastModifiedSync(now.subtract(const Duration(minutes: 1)));
      final young = File('${folder(own).path}/temp_2_1_5.$end.tmp')
        ..writeAsBytesSync([1])
        ..setLastModifiedSync(now.add(const Duration(seconds: 2)));

      await sweepUnsentFiles(root: () async => root, now: now);

      expect(old.existsSync(), isFalse);
      expect(young.existsSync(), isTrue);
    });

    test('never touches the copies of what was sent, nor their delete '
        'secrets', () async {
      final sent = '${root.path}/box_media/$own/${'a' * 43}';
      File(sent)
        ..createSync(recursive: true)
        ..setLastModifiedSync(over);
      File('$sent.del')
        ..createSync()
        ..setLastModifiedSync(over);
      await onDevice().put(own, 'temp_1_1_5', bytes(1), ends: over);

      await sweepUnsentFiles(root: () async => root);

      expect(File(sent).existsSync(), isTrue);
      expect(File('$sent.del').existsSync(), isTrue);
      expect(names(own), isEmpty);
    });

    test('one file that cannot be deleted does not keep the others; without '
        'any folder it does nothing', () async {
      await sweepUnsentFiles(root: () async => root);

      final end = over.millisecondsSinceEpoch;
      Directory('${folder(own).path}/temp_1_1_5.$end/x').createSync(
        recursive: true,
      );
      final files = onDevice();
      await files.put(other, 'temp_1_1_55', bytes(1), ends: over);
      await files.put(own, 'temp_9_1_5', bytes(1), ends: over);

      await sweepUnsentFiles(root: () async => root);

      expect(await files.get(own, 'temp_9_1_5'), isNull);
      expect(await files.get(other, 'temp_1_1_55'), isNull);
    });
  });

  test('"I forgot the code" and the end of an account take them along', () async {
    final files = onDevice();
    await files.put(own, 'temp_1_1_5', bytes(1), ends: later);
    await files.put(other, 'temp_1_1_55', bytes(1), ends: later);

    await IoBoxMediaStore(root: () async => root).deleteAccount(own);
    expect(await files.get(own, 'temp_1_1_5'), isNull);
    expect(await files.get(other, 'temp_1_1_55'), isNotNull);

    expect(await deleteAllBoxMediaCopies(root: () async => root), isTrue);
    expect(await files.get(other, 'temp_1_1_55'), isNull);
  });
}

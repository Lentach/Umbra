import 'dart:convert';
import 'dart:io';

import 'package:fireplace/utils/download_utils_io.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// A3-MSG-A-04: "Save image" / "Download" put decrypted bytes on the device.
/// They go to ONE subfolder of the app documents directory so the logout and
/// the local-data wipes can delete exactly them, and nothing the app owns.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');

  late Directory docs;

  File saved(String name) => File('${docs.path}/saved_downloads/$name');

  setUp(() {
    docs = Directory.systemTemp.createTempSync('saved_downloads_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, (call) async => docs.path);
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathChannel, null);
    docs.deleteSync(recursive: true);
  });

  test('a saved file lands in the dedicated subfolder, never at the top of '
      'the documents directory', () async {
    await saveBytesAsDownload([1, 2, 3], 'photo.png');

    expect(saved('photo.png').readAsBytesSync(), [1, 2, 3]);
    expect(File('${docs.path}/photo.png').existsSync(), isFalse);
  });

  // Nobody can open an iPhone app's documents, and iCloud backs them up.
  group('iPhone: the share sheet', () {
    const shareChannel = MethodChannel('dev.fluttercommunity.plus/share');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(shareChannel, null);
    });

    for (final (answer, saved) in [
      ('com.apple.UIKit.activity.SaveToCameraRoll', true),
      ('com.apple.DocumentManagerUICore.SaveToFiles', true),
      ('com.apple.UIKit.activity.Message', false),
      ('', false),
    ]) {
      test('answered with "$answer": saved = $saved, and no copy stays',
          () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        late File offered;
        messenger.setMockMethodCallHandler(shareChannel, (call) async {
          final paths = (call.arguments as Map)['paths'] as List;
          offered = File(paths.single as String);
          expect(offered.readAsBytesSync(), [1, 2, 3]);
          return answer;
        });

        expect(await saveBytesAsDownload([1, 2, 3], 'photo.png'), saved);

        expect(offered.uri.pathSegments.last, 'photo.png');
        expect(offered.parent.existsSync(), isFalse);
        expect(docs.listSync(), isEmpty);
      });
    }

    // The sender chooses the name. Mutation: hand it on as it came.
    test('offers a file whose name leads nowhere', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      late File offered;
      messenger.setMockMethodCallHandler(shareChannel, (call) async {
        final paths = (call.arguments as Map)['paths'] as List;
        offered = File(paths.single as String);
        return '';
      });

      await saveBytesAsDownload([1], '../../photo.png');

      expect(offered.parent.parent.path, Directory.systemTemp.path);
      expect(offered.uri.pathSegments.last, 'photo.png');
    });

    test('that cannot open leaves no copy and says so', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      late File offered;
      messenger.setMockMethodCallHandler(shareChannel, (call) async {
        final paths = (call.arguments as Map)['paths'] as List;
        offered = File(paths.single as String);
        throw PlatformException(code: 'error');
      });

      await expectLater(
        saveBytesAsDownload([1], 'photo.png'),
        throwsA(isA<PlatformException>()),
      );
      expect(offered.parent.existsSync(), isFalse);
    });
  });

  // UI-03: a second save under the same name must not replace the first.
  test('a repeated name is saved beside the first as "name (2).ext", then '
      '"(3)"', () async {
    await saveBytesAsDownload([1], 'photo.png');
    await saveBytesAsDownload([2], 'photo.png');
    await saveBytesAsDownload([3], 'photo.png');

    expect(saved('photo.png').readAsBytesSync(), [1]);
    expect(saved('photo (2).png').readAsBytesSync(), [2]);
    expect(saved('photo (3).png').readAsBytesSync(), [3]);
  });

  test('a repeated name with no extension, a dotfile and a multi-dot name '
      'each keep both copies', () async {
    for (final bytes in [1, 2]) {
      await saveBytesAsDownload([bytes], 'notes');
      await saveBytesAsDownload([bytes], '.env');
      await saveBytesAsDownload([bytes], 'a.tar.gz');
    }

    expect(saved('notes').readAsBytesSync(), [1]);
    expect(saved('notes (2)').readAsBytesSync(), [2]);
    expect(saved('.env').readAsBytesSync(), [1]);
    expect(saved('.env (2)').readAsBytesSync(), [2]);
    expect(saved('a.tar.gz').readAsBytesSync(), [1]);
    expect(saved('a.tar (2).gz').readAsBytesSync(), [2]);
  });

  test('a sender name that looks like a suffix never lands on the copy '
      'another download was given', () async {
    await saveBytesAsDownload([1], 'photo.png');
    await saveBytesAsDownload([2], 'photo.png');
    // The sanitiser keeps the last word and replaces the brackets.
    await saveBytesAsDownload([3], 'photo (2).png');
    await saveBytesAsDownload([4], 'photo (2).png');

    expect(saved('photo.png').readAsBytesSync(), [1]);
    expect(saved('photo (2).png').readAsBytesSync(), [2]);
    expect(saved('_2_.png').readAsBytesSync(), [3]);
    expect(saved('_2_ (2).png').readAsBytesSync(), [4]);
  });

  test('two saves of one name started together both survive', () async {
    await Future.wait([
      saveBytesAsDownload([1], 'photo.png'),
      saveBytesAsDownload([2], 'photo.png'),
    ]);

    final first = saved('photo.png').readAsBytesSync();
    final second = saved('photo (2).png').readAsBytesSync();
    expect([first.single, second.single]..sort(), [1, 2]);
  });

  // A file name is at most 255 bytes; the suffix must not push a name over.
  test('a 255-byte name saved twice keeps both copies, the second within the '
      'limit and with its extension', () async {
    final name = '${'a' * 251}.png';
    expect(name.length, 255);

    await saveBytesAsDownload([1], name);
    await saveBytesAsDownload([2], name);
    await saveBytesAsDownload([3], name);

    final names = Directory('${docs.path}/saved_downloads')
        .listSync()
        .map((e) => e.uri.pathSegments.last)
        .toList()
      ..sort();
    expect(names, hasLength(3));
    for (final n in names) {
      expect(utf8.encode(n).length, lessThanOrEqualTo(255));
      expect(n, endsWith('.png'));
    }
    expect(saved(name).readAsBytesSync(), [1]);
    expect(names.where((n) => n.contains(' (2).png')), hasLength(1));
    expect(names.where((n) => n.contains(' (3).png')), hasLength(1));
  });

  test('the suffixed name is cut on a code point, in bytes, and keeps the '
      'extension', () {
    // The sanitiser keeps only ASCII today; the cut must stay right anyway.
    final name = '${'é' * 125}a.png'; // 250 + 1 + 4 = 255 bytes
    expect(utf8.encode(name).length, 255);

    final second = suffixedFileName(name, 2);
    final tenth = suffixedFileName(name, 10);

    for (final n in [second, tenth]) {
      expect(utf8.encode(n).length, lessThanOrEqualTo(255));
      expect(n, endsWith('.png'));
      expect(n.contains('\uFFFD'), isFalse, reason: 'no half code point');
    }
    expect(second, endsWith(' (2).png'));
    expect(tenth, endsWith(' (10).png'));
    expect(suffixedFileName(name, 1), name);
  });

  test('an extension that alone leaves no room is folded into the cut stem',
      () {
    final name = 'a.${'b' * 253}'; // 255 bytes, a huge "extension"
    final second = suffixedFileName(name, 2);

    expect(utf8.encode(second).length, lessThanOrEqualTo(255));
    expect(second, endsWith(' (2)'));
  });

  test('deleting the saved copies removes the subfolder and only what the '
      'old save code wrote', () async {
    await saveBytesAsDownload([1], 'contract.pdf');
    // Before this change both save sites wrote straight into the documents
    // directory; the gallery's name is `image_<messageId>.<ext>` and nothing
    // else in the app writes a name of that shape there.
    File('${docs.path}/image_12.png').writeAsBytesSync([2]);
    File('${docs.path}/image_-3.jpg').writeAsBytesSync([2]);
    // Not the app's save shape: a user-named document from the old code can
    // not be told apart from a file the app owns, so it stays.
    File('${docs.path}/notes.pdf').writeAsBytesSync([3]);
    File('${docs.path}/image_final.png').writeAsBytesSync([3]);
    // The app's own data.
    final audio = File('${docs.path}/audio_cache/7.audio')
      ..createSync(recursive: true)
      ..writeAsBytesSync([4]);

    final ok = await deleteSavedDownloads();

    expect(ok, isTrue);
    expect(Directory('${docs.path}/saved_downloads').existsSync(), isFalse);
    expect(File('${docs.path}/image_12.png').existsSync(), isFalse);
    expect(File('${docs.path}/image_-3.jpg').existsSync(), isFalse);
    expect(File('${docs.path}/notes.pdf').existsSync(), isTrue);
    expect(File('${docs.path}/image_final.png').existsSync(), isTrue);
    expect(audio.existsSync(), isTrue);
  });

  test('with nothing saved the delete is a clean no-op', () async {
    expect(await deleteSavedDownloads(), isTrue);
  });
}

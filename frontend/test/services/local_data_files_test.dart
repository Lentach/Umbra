import 'dart:async';
import 'dart:io';

import 'package:fireplace/services/audio_cache_store.dart';
import 'package:fireplace/services/local_data_files_io.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The files an erase deletes on a phone. That it asks for them there at all:
/// `integration_test/ios_simulator_test.dart`, "erase everything".
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory phone;
  late bool documentsAnswer;
  late bool supportAnswers;

  File put(String name) => File('${phone.path}/$name')
    ..createSync(recursive: true)
    ..writeAsBytesSync([1, 2, 3]);

  Iterable<String> left() => phone
      .listSync(recursive: true)
      .whereType<File>()
      .map((f) => f.path.substring(phone.path.length + 1).replaceAll(r'\', '/'));

  setUp(() {
    phone = Directory.systemTemp.createTempSync('erase_');
    documentsAnswer = true;
    supportAnswers = true;
    var asked = 0;
    messenger.setMockMethodCallHandler(paths, (call) async {
      if (call.method == 'getApplicationSupportDirectory' && !supportAnswers) {
        throw PlatformException(code: 'no folder');
      }
      // The saved files ask first, the voice notes second.
      if (call.method == 'getApplicationDocumentsDirectory' &&
          ++asked > 1 &&
          !documentsAnswer) {
        throw PlatformException(code: 'no folder');
      }
      return phone.path;
    });
    for (final name in [
      'fp_content.db',
      'fp_content.db-wal',
      'box_media/7/copy',
      'saved_downloads/photo.png',
      'audio_cache/7/281474976710656.audio',
    ]) {
      put(name);
    }
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(paths, null);
    phone.deleteSync(recursive: true);
  });

  test('all of them go, and nothing else does', () async {
    put('something_else');

    expect(await deleteLocalMessageStoreFiles(onPhone: true), isTrue);
    expect(left(), ['something_else']);
  });

  // Mutation: delete the voice notes only when everything before them went.
  test('a store that cannot go keeps nothing else here', () async {
    supportAnswers = false;

    expect(await deleteLocalMessageStoreFiles(onPhone: true), isFalse);
    expect(
      left(),
      unorderedEquals([
        'fp_content.db',
        'fp_content.db-wal',
        'box_media/7/copy',
      ]),
    );
  });

  // Mutation: let the voice notes' error out, or do not count it.
  test('voice notes that cannot go keep nothing else here', () async {
    documentsAnswer = false;

    expect(await deleteLocalMessageStoreFiles(onPhone: true), isFalse);
    expect(left(), ['audio_cache/7/281474976710656.audio']);
  });

  // Mutation: wait for the voice notes without a limit.
  test('a seal that never ends does not hold up the erase', () async {
    final sealing = Completer<void>();
    unawaited(AudioCacheStore.exclusive(() => sealing.future));

    expect(
      await deleteLocalMessageStoreFiles(
        onPhone: true,
        voiceNotesLimit: const Duration(milliseconds: 50),
      ),
      isFalse,
    );
    expect(left(), ['audio_cache/7/281474976710656.audio']);

    sealing.complete();
    await AudioCacheStore.exclusive(() async {});
    expect(left(), isEmpty, reason: 'they go as soon as it is their turn');
  });
}

import 'dart:io';

import 'package:fireplace/services/encryption/content_db.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:sqlite3/sqlite3.dart';

/// What only a real iOS build can show: which native libraries the app is
/// linked with. The store is opened by hand here; the app's own opener
/// (`openPlatformContentKv`) has no iPhone path yet. Runs on an iPhone
/// simulator, in CI (`ios-build.yml`):
///
///   cd frontend && flutter test integration_test/ios_simulator_test.dart -d `simulator id`
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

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
    await db.vacuumHint();
    await db.close();
    db = await DriftRecordDb.open(dbKeyHex: key);
    expect(await db.getMeta('k'), 'v');
    await db.close();

    final file = await DriftRecordDb.databaseFile();
    final head = await File(file.path).openRead(0, 15).first;
    expect(String.fromCharCodes(head), isNot('SQLite format 3'));
  });
}

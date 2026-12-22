import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:fireplace/services/encryption/content_db.dart';

/// A database that opens and then refuses every question.
class _RefusingExecutor implements QueryExecutor {
  @override
  SqlDialect get dialect => SqlDialect.sqlite;

  @override
  Future<bool> ensureOpen(QueryExecutorUser user) async => true;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    String statement,
    List<Object?> args,
  ) async => throw Exception('database disk image is malformed');

  @override
  Future<void> close() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);
}

void main() {
  // The store destroys a content key once "no rows" are left under it, and
  // makes a new one when there is "no active key": both have to be answers.
  group('a question the database refuses is an error, not "nothing there"', () {
    late DriftRecordDb db;
    setUp(() => db = DriftRecordDb.over(ContentDb(_RefusingExecutor())));
    tearDown(() => db.close());

    test('loadAll', () => expectLater(db.loadAll(), throwsException));
    test('rowsByKid', () => expectLater(db.rowsByKid('k', 64), throwsException));
    test('getMeta', () => expectLater(db.getMeta('k'), throwsException));
  });
}

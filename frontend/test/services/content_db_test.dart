import 'package:drift/drift.dart';
import 'package:fireplace/services/encryption/content_db.dart';
import 'package:flutter_test/flutter_test.dart';

/// A database that opens and then refuses every question, or finds nothing.
class _Executor implements QueryExecutor {
  _Executor({this.refuses = true});

  final bool refuses;
  final asked = <String>[];
  bool closed = false;
  @override
  SqlDialect get dialect => SqlDialect.sqlite;

  @override
  Future<bool> ensureOpen(QueryExecutorUser user) async => true;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    String statement,
    List<Object?> args,
  ) async {
    asked.add(statement);
    if (refuses) throw Exception('database disk image is malformed');
    return const [];
  }

  @override
  Future<void> close() async => closed = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  // The store destroys a content key once "no rows" are left under it, and
  // makes a new one when there is "no active key": both have to be answers.
  group('a question the database refuses is an error, not "nothing there"', () {
    late _Executor executor;
    late DriftRecordDb db;
    setUp(() {
      executor = _Executor();
      db = DriftRecordDb.over(ContentDb(executor), () => throw StateError(''));
    });
    tearDown(() => db.close());

    test('loadAll', () => expectLater(db.loadAll(), throwsException));
    test(
      'rowsByKid',
      () => expectLater(db.rowsByKid('k', 64), throwsException),
    );
    test('getMeta', () => expectLater(db.getMeta('k'), throwsException));

    // With fewer rows than asked for, damaged ones in front hide a good one.
    test('rowsByKid asks for as many rows as it is told', () async {
      await expectLater(db.rowsByKid('k', 207), throwsException);
      expect(executor.asked.single, contains('LIMIT 207'));
    });
  });

  // SQLCipher gives up a connection that meets a damaged page.
  group('canListRows asks on a connection of its own', () {
    for (final refuses in [true, false]) {
      test(refuses ? 'and hears no' : 'and hears yes', () async {
        final own = _Executor(refuses: false);
        final other = _Executor(refuses: refuses);
        final db = DriftRecordDb.over(
          ContentDb(own),
          () async => ContentDb(other),
        );

        expect(await db.canListRows(['k1', 'k2']), !refuses);

        expect(own.asked, isEmpty);
        expect(other.asked, hasLength(refuses ? 1 : 2));
        expect(other.closed, isTrue);
      });
    }

    test('one that cannot be opened is a no', () async {
      final db = DriftRecordDb.over(
        ContentDb(_Executor(refuses: false)),
        () => throw StateError('no such file'),
      );
      expect(await db.canListRows(['k1']), isFalse);
    });
  });
}

import 'package:drift/drift.dart';
import 'package:fireplace/services/encryption/content_db.dart';
import 'package:fireplace/services/encryption/record_db.dart';
import 'package:flutter_test/flutter_test.dart';

/// A database that opens and then refuses every question, or answers [rows].
class _Executor implements QueryExecutor {
  _Executor({this.refuses = true, this.rows = const []});

  final bool refuses;
  final List<Map<String, Object?>> rows;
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
    return rows;
  }

  @override
  Future<void> close() async => closed = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A database that only writes, and only inside a transaction: it keeps what
/// it is told, and refuses the [refused]th statement.
class _Writer implements TransactionExecutor {
  _Writer({this.refused});

  final int? refused;
  final written = <(String, List<Object?>)>[];
  int begun = 0;
  int sent = 0;
  int rolledBack = 0;

  @override
  SqlDialect get dialect => SqlDialect.sqlite;

  @override
  bool get supportsNestedTransactions => false;

  @override
  Future<bool> ensureOpen(QueryExecutorUser user) async => true;

  @override
  TransactionExecutor beginTransaction() {
    begun++;
    return this;
  }

  @override
  Future<int> runUpdate(String statement, List<Object?> args) async {
    if (begun == 0 || sent > 0) throw StateError('outside the transaction');
    written.add((statement, args));
    if (written.length == refused) throw Exception('disk I/O error');
    return 0; // the row is not there any more
  }

  @override
  Future<void> send() async => sent++;

  @override
  Future<void> rollback() async => rolledBack++;

  @override
  Future<void> close() async {}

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

  // The app deletes and edits rows while a batch of them is re-sealed.
  group('resealMany writes back only what is still under the old key', () {
    final rows = [
      for (final k in ['a', 'b'])
        RecordRow(k: k, kid: 'new', sealed: Uint8List.fromList(k.codeUnits)),
    ];

    test('the question is part of the write, in one transaction', () async {
      final writer = _Writer();
      final db = DriftRecordDb.over(
        ContentDb(writer),
        () => throw StateError(''),
      );

      expect(await db.resealMany('old', rows), isTrue);

      expect((writer.begun, writer.sent, writer.rolledBack), (1, 1, 0));
      expect(writer.written, hasLength(2));
      for (final (i, (statement, args)) in writer.written.indexed) {
        final [sets, asks] = statement.split(' WHERE ');
        expect(sets, startsWith('UPDATE "content_records" SET '));
        expect(asks, contains(' AND '));
        Iterable<String> columns(String part) =>
            RegExp(r'"(\w+)" = \?').allMatches(part).map((m) => m[1]!);
        final set = columns(sets).length;
        expect(Map.fromIterables(columns(sets), args.take(set)), {
          'kid': 'new',
          'v': rows[i].sealed,
        });
        expect(Map.fromIterables(columns(asks), args.skip(set)), {
          'k': rows[i].k,
          'kid': 'old',
        });
      }
      await db.close();
    });

    test('a refused row takes the whole batch back', () async {
      final writer = _Writer(refused: 2);
      final db = DriftRecordDb.over(
        ContentDb(writer),
        () => throw StateError(''),
      );

      expect(await db.resealMany('old', rows), isFalse);

      expect((writer.sent, writer.rolledBack), (0, 1));
      await db.close();
    });
  });

  // A key is destroyed on the strength of a yes.
  for (final (busy, says) in [(0, true), (1, false), (null, false)]) {
    test('a checkpoint that ${switch (busy) {
      0 => 'was done is a yes',
      1 => 'was in the way of a reader is a no',
      _ => 'was refused is a no',
    }}', () async {
      final executor = _Executor(
        refuses: busy == null,
        rows: [
          {'busy': busy, 'log': 7, 'checkpointed': 7},
        ],
      );
      final db = DriftRecordDb.over(
        ContentDb(executor),
        () => throw StateError(''),
      );
      expect(await db.checkpoint(), says);
      expect(executor.asked, ['PRAGMA wal_checkpoint(TRUNCATE);']);
      await db.close();
    });
  }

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

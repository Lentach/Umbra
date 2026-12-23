import 'dart:typed_data';

/// One row of the native content store.
///
/// Exactly one of [sealed]+[kid] (encrypted payload), [text] (cleartext
/// string), or [intValue] is populated, mirroring which `ContentKv` write
/// produced it. `kid` is CLEARTEXT by design: key-loss detection and rotation
/// must find rows by key id without decrypting anything (same trade-off as the
/// sealed-record envelope and the sealed audio header).
class RecordRow {
  const RecordRow({
    required this.k,
    this.kid,
    this.sealed,
    this.text,
    this.intValue,
  });

  final String k;
  final String? kid;

  /// `12-byte IV || AES-256-GCM ciphertext+tag` under the content key [kid].
  final Uint8List? sealed;
  final String? text;
  final int? intValue;
}

/// Minimal persistence surface of the native content store.
///
/// Deliberately this thin: everything with behavior worth testing — sealing,
/// the armed-gate, key-loss retirement, the legacy drain, rotation — lives
/// ABOVE this interface in `NativeContentStore`, so those tests run against
/// [InMemoryRecordDb] with no SQLite on the host. The drift/SQLCipher
/// implementation below it stays too thin to hide logic.
///
/// Every mutation answers whether it committed. `false`/throw both mean
/// "assume it is not there" — callers gate on it exactly like the
/// SharedPreferences commit results. Only [checkpoint] says that what was
/// committed is on the disk.
///
/// A read that could not be answered THROWS; an empty answer means there is
/// nothing. A content key is destroyed on the strength of "no rows left".
abstract class RecordDb {
  /// Every row. Called once at open to build the read view.
  Future<List<RecordRow>> loadAll();

  /// Upsert. Returns whether the write committed.
  Future<bool> put(RecordRow row);

  /// Returns whether the delete committed (deleting an absent key commits).
  Future<bool> delete(String k);

  /// Rows sealed under [kid], at most [limit].
  Future<List<RecordRow>> rowsByKid(String kid, int limit);

  /// Whether the rows of each of [kids] can be listed, asked on a connection
  /// of its own: SQLCipher gives a connection up for good at the first damaged
  /// page it meets, and the app still has to write on this one. It only reads:
  /// two connections that WRITE can damage the file (SQLite before 3.51.3).
  Future<bool> canListRows(Iterable<String> kids);

  /// Writes re-sealed [rows] back, each only where the row is still filed
  /// under [fromKid]: one deleted since it was read is not made again, one
  /// written since is not touched. One transaction, all or nothing. Answers
  /// whether it committed, not how many rows it still found.
  Future<bool> resealMany(String fromKid, List<RecordRow> rows);

  Future<String?> getMeta(String k);

  Future<bool> setMeta(String k, String v);

  Future<bool> removeMeta(String k);

  /// Puts everything committed so far on the disk, and empties the WAL of the
  /// ciphertext it still holds. A commit alone is not there yet: a power cut
  /// can take it back. False when it did not happen, refused or in the way of
  /// another connection.
  Future<bool> checkpoint();

  Future<void> close();
}

/// Hermetic [RecordDb] for tests.
class InMemoryRecordDb implements RecordDb {
  final Map<String, RecordRow> rows = <String, RecordRow>{};
  final Map<String, String> meta = <String, String>{};

  /// Test hook: when positive, that many upcoming mutations refuse to commit.
  int failNextWrites = 0;

  /// Test hook: when positive, that many upcoming reads get no answer, after
  /// the next [answerFirst] ones.
  int failNextReads = 0;
  int answerFirst = 0;

  /// What a read without an answer throws.
  Object readError = Exception('database disk image is malformed');

  bool _takeFailure() {
    if (failNextWrites > 0) {
      failNextWrites--;
      return true;
    }
    return false;
  }

  void _takeReadFailure() {
    if (answerFirst > 0) {
      answerFirst--;
    } else if (failNextReads > 0) {
      failNextReads--;
      Error.throwWithStackTrace(readError, StackTrace.current);
    }
  }

  @override
  Future<List<RecordRow>> loadAll() async {
    _takeReadFailure();
    return rows.values.toList();
  }

  @override
  Future<bool> put(RecordRow row) async {
    if (_takeFailure()) return false;
    rows[row.k] = row;
    return true;
  }

  @override
  Future<bool> delete(String k) async {
    if (_takeFailure()) return false;
    rows.remove(k);
    return true;
  }

  @override
  Future<List<RecordRow>> rowsByKid(String kid, int limit) async {
    _takeReadFailure();
    final matching = rows.values.where((r) => r.kid == kid).toList()
      ..sort((a, b) => a.k.compareTo(b.k));
    return matching.take(limit).toList();
  }

  @override
  Future<bool> canListRows(Iterable<String> kids) async {
    try {
      for (final kid in kids) {
        await rowsByKid(kid, 1);
      }
      return true;
    } on Object {
      return false;
    }
  }

  @override
  Future<bool> resealMany(String fromKid, List<RecordRow> batch) async {
    if (_takeFailure()) return false;
    for (final row in batch) {
      if (rows[row.k]?.kid == fromKid) rows[row.k] = row;
    }
    return true;
  }

  @override
  Future<String?> getMeta(String k) async {
    _takeReadFailure();
    return meta[k];
  }

  @override
  Future<bool> setMeta(String k, String v) async {
    if (_takeFailure()) return false;
    meta[k] = v;
    return true;
  }

  @override
  Future<bool> removeMeta(String k) async {
    if (_takeFailure()) return false;
    meta.remove(k);
    return true;
  }

  @override
  Future<bool> checkpoint() async => true;

  @override
  Future<void> close() async {}
}

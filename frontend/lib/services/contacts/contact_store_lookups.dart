part of 'contact_store.dart';

/// The `boxlook_v1` row: what this install remembers of people beside their
/// records. [at]: when each friend was last looked up by handle for the
/// request queues of its devices. [ended]: who was taken out here, and when
/// (`contact_store_ended.dart`); a build before it reads the row without it
/// and drops it with its next write.
class _LookupBook {
  const _LookupBook(this.at, {this.ended = const {}});

  static const _LookupBook empty = _LookupBook({});

  final Map<int, DateTime> at;
  final Map<int, DateTime> ended;

  _LookupBook withLookups(Map<int, DateTime> at) =>
      _LookupBook(at, ended: ended);

  _LookupBook withEnded(Map<int, DateTime> ended) =>
      _LookupBook(at, ended: ended);

  String encode() => jsonEncode({
    'v': ContactStore.friendLookupVersion,
    'f': _stampsToJson(at),
    if (ended.isNotEmpty) 'end': _stampsToJson(ended),
  });

  static Map<String, int> _stampsToJson(Map<int, DateTime> stamps) => {
    for (final MapEntry(key: id, value: stamp) in stamps.entries)
      '$id': stamp.millisecondsSinceEpoch,
  };

  static Map<int, DateTime> _stampsFromJson(Object? raw) => {
    if (raw is Map<String, dynamic>)
      for (final MapEntry(:key, :value) in raw.entries)
        if ((int.tryParse(key), value) case (
          final int id,
          final int ms,
        ) when ms > 0)
          id: DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
  };

  /// Null = a newer build's row (off limits). Absent or unreadable reads
  /// [empty]: every friend is then asked once more, which costs one lookup and
  /// never withholds one, and nobody counts as taken out.
  static _LookupBook? decode(Object? raw) {
    if (raw is! String) return empty;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return empty;
      final v = decoded['v'];
      if (v is int && v > ContactStore.friendLookupVersion) return null;
      return _LookupBook(
        _stampsFromJson(decoded['f']),
        ended: _stampsFromJson(decoded['end']),
      );
    } on Object {
      return empty;
    }
  }
}

/// When this device last looked each friend up by handle (decision 120, E114n):
/// "at most once per process and once per 24 h per still-unrouted friend" has a
/// per-process half the box session keeps in RAM and this per-24 h half, which
/// must outlive the process — a PWA is opened many times a day, and a friend
/// whose live device never gets a handoff stays owed one every time. One row,
/// `e2e_<uid>_boxlook_v1`, outside `contact_v1_` with the other box rows: it is
/// THIS install's view, so no backup and no history file carries it, and it
/// never leaves the device. Sealed on web: it names the friends this device
/// looked up and whom it took out, and when.
///
/// Same kv, lock, `_generation` close semantics and newer-build refusal as
/// every other row here; never fires [ContactStore.onChanged].
extension ContactStoreFriendLookups on ContactStore {
  /// A NEWER build wrote the row: it is never overwritten, and nothing is
  /// remembered (the per-process bound still holds).
  bool get friendLookupsUnsupported => _lookupRow.unsupported;

  /// When friend [userId] was last looked up here; null when never, or not
  /// remembered.
  DateTime? friendLookedUpAt(int userId) => _lookupRow.book.at[userId];

  /// Friend [userId] was looked up [at]; the last write wins. A stamp later
  /// than [at] is one a clock that has since gone back wrote, and keeping it
  /// would make the friend due at every start until the clock passed it
  /// (`BoxFriendHandoff._lookupDue` counts a stamp from the future as due).
  Future<bool> noteFriendLookup(int userId, DateTime at) => _updateLookups((
    book,
  ) {
    final held = book.at[userId];
    if (held != null && held.isAtSameMomentAs(at)) return book;
    return book.withLookups({...book.at, userId: at});
  });

  /// Every stamp of an account outside [friends] goes (a friendship that
  /// ended, a record that was never a friend). Writes nothing when none does.
  Future<bool> pruneFriendLookups(Set<int> friends) => _updateLookups(
    (book) => book.at.keys.every(friends.contains)
        ? book
        : book.withLookups({
            for (final MapEntry(:key, :value) in book.at.entries)
              if (friends.contains(key)) key: value,
          }),
  );

  /// [ContactStore._updateBook] of the row: the same book handed back, or an
  /// unchanged encoding, writes nothing.
  Future<bool> _updateLookups(
    _LookupBook Function(_LookupBook current) mutate,
  ) => _updateBook(_lookupRow, mutate);
}

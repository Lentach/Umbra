part of 'contact_store.dart';

/// The moment of a mark that names none (an older build's `former` row
/// without a queue): before every friendship made over the box.
final DateTime _longAgo = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

/// "Taken out here" told from "lost here" (messaging program §10 row 47).
///
/// The server's copy of the contacts is older than the store whenever an
/// upload is still owed, for hours or for days. A person it names and this
/// store does not was either taken out here since, or lost with the store.
/// [ContactStore.remove] leaves a mark in the row, and so does every record
/// that ends as `former` without a queue; no mark means lost. Never
/// the other way round: a mark dies with the store it is in (emptied storage,
/// a new database, a new device life, a lost seal key), and then everybody
/// comes back. What outlives a store, such as the noted time of an owed
/// upload, says nothing about it.
extension ContactStoreEnded on ContactStore {
  /// Whether [copied], a contact as the server's copy names it, is missing
  /// here because this device lost it: no record, and not [endedHere].
  bool lost(ContactRecord copied) =>
      !_records.containsKey(copied.userId) &&
      _isLost(copied, _ended[copied.userId]);

  /// Whether [copied] is a person taken out on this device since that
  /// friendship began.
  bool endedHere(ContactRecord copied) {
    final at = _ended[copied.userId];
    return at != null && _outdated(copied, at);
  }

  /// A mark loses against a friendship that began after it: made again on
  /// another device of the account, while this one never heard of it. Its
  /// begin ([ContactBoxOrigin.at]) is asked and no time that moves later; a
  /// friendship from before the box has none, and nobody can make one now.
  /// The two moments may be two devices' clocks: one that is wrong by more
  /// than the friendship is old brings that one person back.
  static bool _outdated(ContactRecord copied, DateTime endedAt) =>
      !(copied.boxOrigin?.at.isAfter(endedAt) ?? false);

  /// A `former` record in a copy (an older build wrote them) is nobody.
  static bool _isLost(ContactRecord copied, DateTime? endedAt) =>
      copied.state != ContactState.former &&
      (endedAt == null || !_outdated(copied, endedAt));

  /// Puts back those of [copy] this device has lost. Decided on the rows as
  /// they are ON DISK inside the lock: a record that landed meanwhile stays,
  /// and so does a mark, another tab's included. False when a write was
  /// refused.
  Future<bool> restore(Iterable<ContactRecord> copy) {
    final byId = {for (final record in copy) record.userId: record};
    return _reconcile(byId.keys, (peerId, current) {
      final copied = byId[peerId]!;
      return current.record ??
          (_isLost(copied, current.endedAt) ? copied : null);
    });
  }

  /// Erases the marks nothing needs any more: older than the box keeps our
  /// goodbye for another device of this account ([kBoxRedeliveryWindow]; its
  /// older copy can name the person until it has read that), and not in
  /// [stillNamed], the people the server's copy names now.
  Future<void> forgetEnded({required Set<int> stillNamed}) async {
    final kv = _kv;
    final userId = _userId;
    if (kv == null || userId == null) return;
    final now = _now();
    final due = [
      for (final MapEntry(key: peerId, value: at) in _ended.entries)
        if (!stillNamed.contains(peerId) &&
            now.difference(at) > kBoxRedeliveryWindow)
          peerId,
    ];
    if (due.isEmpty) return;
    final generation = _generation;
    await _serial(
      () => _lock(ContactStore.lockName(userId), () async {
        if (_generation != generation) return false;
        final rows = await ContactStore._readNamespace(kv, userId);
        for (final peerId in due) {
          final key = ContactStore.recordKey(userId, peerId);
          // Somebody again by now: the row is a record.
          if (ContactStore._decode(rows[key], peerId).endedAt == null) continue;
          if (await kv.remove(key) && _generation == generation) {
            _ended.remove(peerId);
          }
        }
        // Not [_mutated]: the backup carries no mark.
        return true;
      }),
    );
  }

  /// [ended], which became nobody just now, as the mark of it. Its moment is
  /// never before that friendship's own begin, whatever the clock says.
  ContactRecord _markOf(ContactRecord ended) {
    final now = _now();
    final began = ended.boxOrigin?.at;
    return ContactRecord.mark(
      userId: ended.userId,
      at: began != null && began.isAfter(now) ? began : now,
    );
  }

  /// [next], just written, as this session's view of [peerId].
  void _hold(int peerId, ContactRecord next) {
    if (next.isMark) {
      _records.remove(peerId);
      _ended[peerId] = next.boxOrigin!.at;
    } else {
      _records[peerId] = next;
      _ended.remove(peerId);
    }
  }
}

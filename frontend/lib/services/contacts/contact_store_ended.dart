part of 'contact_store.dart';

/// "Taken out here" told from "lost here" (messaging program §10 row 47).
///
/// The server's copy of the contacts is older than the store while an upload
/// is still owed, for hours or for days. A person it names and this store does
/// not was either taken out here since, or lost with the store. Taking
/// somebody out leaves a mark (who, and when); no mark means lost. Never the
/// other way round: the marks lie in the store they speak of and go with it
/// (emptied storage, a new database, a new device life, a lost seal key), and
/// then everybody comes back. What outlives a store, such as the noted time of
/// an owed upload, says nothing about it.
///
/// They lie in the `boxlook_v1` row ([_LookupBook.ended]) and not in the
/// person's own: there a request the person sends afterwards would take the
/// mark's place, and a mark no key opens any more would count as an unreadable
/// contact, which stops every upload of the copy.
extension ContactStoreEnded on ContactStore {
  /// Whether [userId] was taken out here: known for [kBoxRedeliveryWindow] at
  /// least ([forgetEnded]), also once they are a contact again.
  bool tookOut(int userId) => _lookupRow.book.ended.containsKey(userId);

  /// Whether the request of ours that offered the queue [name] went with
  /// [userId], taken out here: the friendship had begun with it, or it still
  /// stood ([ContactBoxOrigin.offered]). A yes to that one, heard late from
  /// another device of ours, is a yes we have gone past (#381). Known as long
  /// as the mark, and only of a request whose name was known here.
  bool isOver(int userId, String name) =>
      _lookupRow.book.over[userId]?.contains(name) ?? false;

  /// Whether [copied], a contact as the server's copy names it, is missing
  /// here because this device lost it. A record held here wins over a mark, in
  /// this question and the next: friends again, or a removal a kill stopped.
  bool lost(ContactRecord copied) =>
      !_records.containsKey(copied.userId) &&
      _mayReturn(copied, _lookupRow.book.ended);

  /// Whether the server's copy still names [copied] although the person was
  /// taken out here: it is older than that.
  bool endedHere(ContactRecord copied) =>
      !_records.containsKey(copied.userId) &&
      !_mayReturn(copied, _lookupRow.book.ended);

  /// A mark holds against everything that began before it, by the begin the
  /// copy names ([ContactBoxOrigin.at], when the request was made) and no time
  /// that moves later: what began after it was made on another device of the
  /// account, and this one never heard of it. A friendship from before the box
  /// names none, and nobody can make one now. The two moments can be two
  /// devices' clocks. One that is wrong by more than lies between them brings
  /// the person back, or keeps a new friendship away until the mark goes.
  static bool _mayReturn(ContactRecord copied, Map<int, DateTime> ended) {
    final at = ended[copied.userId];
    return at == null || (copied.boxOrigin?.at.isAfter(at) ?? false);
  }

  /// Puts back those of [copy] this device has lost, decided on what is ON
  /// DISK inside the lock: a record that landed meanwhile stays, and a person
  /// another tab took out stays out. A copy carries no queue of ours, so there
  /// is nothing of it to announce once more ([ContactStore.reannounceOwn]):
  /// taken for a record of an older build, the friend would be held quiet and
  /// not be handed our address on this connect. False when a write was
  /// refused.
  Future<bool> restore(Iterable<ContactRecord> copy) {
    final kv = _kv;
    final userId = _userId;
    if (kv == null || userId == null) return Future.value(false);
    final generation = _generation;
    return _serial(
      () => _lock(ContactStore.lockName(userId), () async {
        if (_generation != generation) return false;
        final bookKey = ContactStore.friendLookupKey(userId);
        final prefix = ContactStore.keyPrefix(userId);
        final rows = await ContactStore._readWhere(
          kv,
          (k) => k == bookKey || k.startsWith(prefix),
        );
        final ended = _LookupBook.decode(rows[bookKey])?.ended ?? const {};
        var ok = true;
        for (final sent in copy) {
          final copied = sent.copyWith(reannounced: true);
          final key = ContactStore.recordKey(userId, copied.userId);
          final held = ContactStore._decode(rows[key], copied.userId);
          var record = held.record;
          if (record == null) {
            if (held.unsupported || !_mayReturn(copied, ended)) continue;
            if (!await kv.setString(key, jsonEncode(copied.toJson()))) {
              ok = false;
              continue;
            }
            _mutated = true;
            record = copied;
          }
          if (_generation == generation) _records[copied.userId] = record;
        }
        return ok;
      }),
    );
  }

  /// Puts back the contacts a history file names ([restore]), without their
  /// queues: those are the box queues of the phone that wrote the file, and
  /// the notes on them say who knows THAT phone. New ones are made and handed
  /// to the friend as after any restore. The way to the friend stays.
  ///
  /// `back`: how many this device has now and had not before. `goneChats`: the
  /// chats of those who stay out, taken out here or only waiting to go: no
  /// list shows them, so their texts have no place here either. Null when the
  /// store is closed or a write was refused: it can be tried again.
  Future<({int back, Set<int> goneChats})?> restoreFromFile(
    Iterable<ContactRecord> file,
  ) async {
    if (!isOpen) return null;
    final missing = [
      for (final r in file)
        if (r.state != ContactState.former && lost(r))
          r.copyWith(queues: const []),
    ];
    if (missing.isNotEmpty && !await restore(missing)) return null;
    return (
      back: missing.where((r) => _records.containsKey(r.userId)).length,
      goneChats: {
        for (final r in file)
          if (endedHere(r) ||
              (r.state == ContactState.former &&
                  !_records.containsKey(r.userId)))
            ?r.chatId,
      },
    );
  }

  /// Notes that [gone] is taken out, inside the account lock and BEFORE its
  /// record goes, so a kill between the two leaves a contact. The moment is
  /// never before the begin the record names, whatever the clock says. The name
  /// of our request it began with goes into the same write ([isOver]).
  ///
  /// It never stops a removal: a newer build's row is off limits, and a full
  /// disk takes no mark while the record can still go. The person then goes
  /// without one, and an older copy can bring them back.
  Future<void> _markEnded(
    ContentKv kv,
    int userId,
    int generation,
    ContactRecord gone,
  ) async {
    final key = ContactStore.friendLookupKey(userId);
    final now = _now();
    final began = gone.boxOrigin?.at;
    try {
      final book = _LookupBook.decode(
        (await ContactStore._readWhere(kv, (k) => k == key))[key],
      );
      if (book == null) return;
      final marked = book.withEnded({
        ...book.ended,
        gone.userId: began != null && began.isAfter(now) ? began : now,
      });
      final name = gone.boxOrigin?.offered;
      final next = name == null ? marked : marked.withOver(gone.userId, name);
      if (!await kv.setString(key, next.encode())) return;
      if (_generation == generation) _lookupRow.book = next;
    } on Object {
      // A full localStorage throws.
    }
  }

  /// Drops the marks nothing needs any more. One stays for
  /// [kBoxRedeliveryWindow]: so long the box keeps our goodbye for another
  /// device of the account, whose older copy can name the person until it has
  /// read that. After it, one stays only while the server's copy still names
  /// the person ([stillNamed]) and they are no friend again.
  Future<bool> forgetEnded({required Set<int> stillNamed}) {
    final now = _now();
    bool needed(int peerId, DateTime at) =>
        now.difference(at) <= kBoxRedeliveryWindow ||
        stillNamed.contains(peerId) &&
            _records[peerId]?.state != ContactState.friend;
    return _updateLookups(
      (book) => book.ended.entries.every((e) => needed(e.key, e.value))
          ? book
          : book.withEnded({
              for (final MapEntry(:key, :value) in book.ended.entries)
                if (needed(key, value)) key: value,
            }),
    );
  }
}

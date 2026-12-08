part of 'contact_store.dart';

/// The `boxntf_v1` row: the push target this device last registered, the
/// queues (by nid) whose box notifier is ACTIVE under it, the queues the
/// box refused a notifier for, with when (ms since the epoch), and the
/// challenges in a row whose code never reached the app ([noCode]).
class _NotifierBook {
  const _NotifierBook({
    required this.target,
    required this.nids,
    this.refused = const {},
    this.noCode,
  });

  static const _NotifierBook empty = _NotifierBook(target: null, nids: {});

  final String? target;
  final Set<String> nids;
  final Map<String, int> refused;
  final ({String target, int count, int at})? noCode;

  String encode() => jsonEncode({
    'v': ContactStore.notifiersVersion,
    'target': target,
    'nids': nids.toList()..sort(),
    if (refused.isNotEmpty)
      'refused': {
        for (final nid in refused.keys.toList()..sort()) nid: refused[nid],
      },
    if (noCode case final miss?)
      'noCode': {'target': miss.target, 'n': miss.count, 'at': miss.at},
  });

  static ({String target, int count, int at})? _noCode(Object? raw) =>
      switch (raw) {
        {
          'target': final String target,
          'n': final int count,
          'at': final int at,
        }
            when count > 0 =>
          (target: target, count: count, at: at),
        _ => null,
      };

  /// Null = a newer build's row (off limits). Absent or unreadable reads
  /// [empty]: the only cost is one more challenge and activation pass.
  static _NotifierBook? decode(Object? raw) {
    if (raw is! String) return empty;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return empty;
      final v = decoded['v'];
      if (v is int && v > ContactStore.notifiersVersion) return null;
      final target = decoded['target'];
      final nids = decoded['nids'];
      final refused = decoded['refused'];
      final kept = <String, int>{
        if (refused is Map<String, dynamic>)
          for (final MapEntry(:key, :value) in refused.entries)
            if (value is int) key: value,
      };
      final noCode = _noCode(decoded['noCode']);
      if (target is! String || nids is! List) {
        return kept.isEmpty && noCode == null
            ? empty
            : _NotifierBook(
                target: null,
                nids: const {},
                refused: kept,
                noCode: noCode,
              );
      }
      return _NotifierBook(
        target: target,
        nids: {...nids.whereType<String>()},
        refused: kept,
        noCode: noCode,
      );
    } on Object {
      return empty;
    }
  }
}

/// Which of this device's normal inbound queues has an ACTIVE box push
/// notifier, and for which push target (metadata-privacy E9). One row,
/// `e2e_<uid>_boxntf_v1`, outside `contact_v1_` with the other box rows: the
/// target is THIS device's push token, so no backup and no history file may
/// carry it to another install. Without it every launch would challenge
/// every queue again — a push each pass, against a 30 / 15 min budget.
///
/// Same kv, lock, `_generation` close semantics and newer-build refusal as
/// every other row here; never fires [ContactStore.onChanged].
extension ContactStoreNotifiers on ContactStore {
  /// A NEWER build wrote the row: it is never overwritten.
  bool get notifiersUnsupported => _notifierRow.unsupported;

  /// Whether queue [nid]'s notifier was activated under push [target].
  bool notifierActive(String nid, String target) =>
      _notifierRow.book.target == target &&
      _notifierRow.book.nids.contains(nid);

  /// When the box last refused queue [nid] a notifier, or null.
  DateTime? notifierRefusedAt(String nid) {
    final at = _notifierRow.book.refused[nid];
    return at == null ? null : DateTime.fromMillisecondsSinceEpoch(at);
  }

  /// How many challenges in a row ended with no code for push [target], and
  /// when the last one did; null when the last challenge of [target]
  /// delivered.
  ({int count, DateTime at})? notifierNoCode(String target) {
    final miss = _notifierRow.book.noCode;
    if (miss == null || miss.target != target) return null;
    return (
      count: miss.count,
      at: DateTime.fromMillisecondsSinceEpoch(miss.at),
    );
  }

  /// Records one more challenge of [target] whose code never came, at [at]
  /// (a different target starts the count again). False when nothing was
  /// written.
  Future<bool> markNotifierNoCode(String target, DateTime at) =>
      _updateBook(_notifierRow, (current) {
        final before = current.noCode;
        return _NotifierBook(
          target: current.target,
          nids: current.nids,
          refused: current.refused,
          noCode: (
            target: target,
            count: before != null && before.target == target
                ? before.count + 1
                : 1,
            at: at.millisecondsSinceEpoch,
          ),
        );
      });

  /// A code reached the app: the count of [notifierNoCode] starts again.
  /// False when nothing was written.
  Future<bool> clearNotifierNoCode() => _updateBook(
    _notifierRow,
    (current) => _NotifierBook(
      target: current.target,
      nids: current.nids,
      refused: current.refused,
    ),
  );

  /// Records the notifiers of queues [nids] as active under [target], in one
  /// write. A different target on disk means the token changed: every other
  /// nid is stale and dropped. So is any nid no contact record holds any
  /// more (the queue is gone), and the [notifierNoCode] count (a code came).
  /// False when nothing was written (closed, uncommitted, a newer build's
  /// row).
  Future<bool> markNotifiers(Iterable<String> nids, String target) =>
      _updateBook(_notifierRow, (current) {
        final held = _heldNids();
        final active = {
          if (current.target == target) ...current.nids.where(held.contains),
          ...nids,
        };
        return _NotifierBook(
          target: target,
          nids: active,
          refused: {
            for (final MapEntry(:key, :value) in current.refused.entries)
              if (held.contains(key) && !active.contains(key)) key: value,
          },
        );
      });

  /// Records that the box refused queues [nids] a notifier at [at]: they are
  /// not offered again for a while, across launches (each offer costs the
  /// device a push). The refusal of a nid no contact record holds any more
  /// is dropped. False when nothing was written.
  Future<bool> markNotifiersRefused(Iterable<String> nids, DateTime at) =>
      _updateBook(_notifierRow, (current) {
        final held = _heldNids();
        return _NotifierBook(
          target: current.target,
          nids: current.nids,
          noCode: current.noCode,
          refused: {
            for (final MapEntry(:key, :value) in current.refused.entries)
              if (held.contains(key)) key: value,
            for (final nid in nids)
              if (held.contains(nid)) nid: at.millisecondsSinceEpoch,
          },
        );
      });

  Set<String> _heldNids() => {
    for (final record in _records.values)
      for (final queue in record.queues) queue.nid,
  };
}

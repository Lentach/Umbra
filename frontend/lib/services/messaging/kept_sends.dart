import 'dart:async';

import '../encryption/session_cross_context_lock.dart';
import '../encryption_service.dart';
import 'signal_port.dart';

/// The sends of an account that have not gone out yet, as the device keeps
/// them (decision 104): the outbox's one door to them.
///
/// Its writes go one after another, across every tab of the app too. So a
/// change of an entry, which has to read it first, never undoes a write between
/// its reading and its writing, and never brings back an entry deleted there.
final class KeptSends {
  KeptSends(
    this._rows, {
    SessionCrossContextLockRunner lock = runSessionCrossContextLocked,
  }) : _lock = lock;

  final MessageRows _rows;
  final SessionCrossContextLockRunner _lock;
  Future<void> _tail = Future<void>.value();

  /// In ms: when the frames went out first without an answer from the box. The
  /// friend may hold the message with this time. A release that does not know
  /// the key reads past it, as past [redAt].
  static const String triedAt = 'ta';

  /// In ms: when the row turned red. It stands there in the chat.
  static const String redAt = 'ra';

  /// The tempId of the picture these words were written under (#479): they go
  /// after it, and are red with it. A release that does not know the key sends
  /// them in the order they were written.
  static const String under = 'u';

  Future<T> _alone<T>(int own, Future<T> Function() write) {
    final run = _tail.then((_) => _lock('fireplace-kept-sends-$own', write));
    _tail = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  /// The entries of [conversationId], by tempId.
  Future<Map<String, Map<String, dynamic>>> of(
    int own,
    int conversationId,
  ) async => await _rows.boxUnsent(own, conversationId) ?? const {};

  /// The entries waiting to be sent, any chat, by tempId.
  Future<Map<String, Map<String, dynamic>>> waiting(int own) async =>
      await _rows.boxUnsentWaiting(own) ?? const {};

  /// Entry [tempId] of [conversationId] once every write asked for before this
  /// one is done, in this tab and in every other; null when there is none.
  Future<Map<String, dynamic>?> entry(
    int own,
    int conversationId,
    String tempId,
  ) => _alone(own, () async => (await of(own, conversationId))[tempId]);

  /// Keeps [entry] for [tempId]. True when it can be read again: a full or
  /// failing storage says nothing by itself.
  Future<bool> save(int own, String tempId, Map<String, Object?> entry) =>
      _alone(own, () async {
        await _rows.saveBoxUnsent(own, tempId, entry);
        return (await of(own, entry['c']! as int)).containsKey(tempId);
      });

  /// Entry [tempId] of [conversationId] becomes `change(entry)`; a null answer
  /// leaves it as it is. False when there is no such entry any more.
  Future<bool> change(
    int own,
    int conversationId,
    String tempId,
    Map<String, dynamic>? Function(Map<String, dynamic> entry) change,
  ) => _alone(own, () async {
    final entry = (await of(own, conversationId))[tempId];
    if (entry == null) return false;
    final changed = change(entry);
    if (changed != null) await _rows.saveBoxUnsent(own, tempId, changed);
    return true;
  });

  /// Every entry of [conversationId] becomes `change(entry)`, one that is still
  /// being saved as well; a null answer leaves it as it is.
  Future<void> changeEach(
    int own,
    int conversationId,
    Map<String, dynamic>? Function(Map<String, dynamic> entry) change,
  ) => _alone(own, () async {
    for (final MapEntry(key: tempId, value: entry)
        in (await of(own, conversationId)).entries) {
      final changed = change(entry);
      if (changed != null) await _rows.saveBoxUnsent(own, tempId, changed);
    }
  });

  /// [tempId] waits to be sent, at [queuedAt] in the line when given, or no
  /// longer does.
  Future<void> setWaiting(
    int own,
    String tempId, {
    required bool waiting,
    int? queuedAt,
  }) => _alone(
    own,
    () async => _rows.setBoxUnsentWaiting(
      own,
      tempId,
      waiting: waiting,
      queuedAt: queuedAt,
    ),
  );

  /// Whether the storage takes an entry and gives it back now. An entry that
  /// can not be read looks like one that is gone.
  Future<bool> works(int own) async {
    const probe = 'probe';
    final kept = await save(own, probe, {
      'c': -1,
      'at': DateTime.now().millisecondsSinceEpoch,
      // Of no chat, so nobody sends it; one that waits pushes no other entry
      // out of a full family.
      EncryptionService.boxUnsentWaitingKey: 1,
    });
    await drop(own, probe);
    return kept;
  }

  Future<void> drop(int own, String tempId) =>
      _alone(own, () async => _rows.dropBoxUnsent(own, tempId));

  /// Every entry of [own] goes.
  Future<void> clear(int own) =>
      _alone(own, () async => _rows.clearBoxUnsent(own));
}

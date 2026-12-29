import 'dart:async';

import '../box/box_media_url.dart';
import '../encryption/session_cross_context_lock.dart';
import '../encryption_service.dart';
import 'signal_port.dart';
import 'unsent_files.dart';

/// The sends of an account that have not gone out yet, as the device keeps
/// them (decision 104): the outbox's one door to them.
///
/// Its writes go one after another, across every tab of the app too. So a
/// change of an entry, which has to read it first, never undoes a write between
/// its reading and its writing, and never brings back an entry deleted there.
///
/// The encrypted file of an attachment ([UnsentFiles]) goes with its entry,
/// outside that queue: a video must not hold up the next text.
final class KeptSends {
  KeptSends(
    this._rows,
    this._files, {
    SessionCrossContextLockRunner lock = runSessionCrossContextLocked,
  }) : _lock = lock;

  final MessageRows _rows;
  final UnsentFiles _files;
  final SessionCrossContextLockRunner _lock;
  Future<void> _tail = Future<void>.value();

  /// In ms: when the frames went out first without an answer from the box. The
  /// friend may hold the message with this time. A release that does not know
  /// the key reads past it, as past [redAt].
  static const String triedAt = 'ta';

  /// In ms: when the row turned red. It stands there in the chat.
  static const String redAt = 'ra';

  /// What an attachment that is not on the box yet says of itself lies under
  /// this key, not at the entry's top: a release that does not know such files
  /// would send what it finds there, as an EMPTY photo.
  static const String _file = 'file';

  static bool _ofFile(String key) =>
      key.startsWith('media') || const {'w', 'type', 'content'}.contains(key);

  Future<void> _write(int own, String tempId, Map<String, Object?> entry) {
    final onBox = unsentMediaIdOf(entry['mediaUrl'] as String?) == null;
    final top = {...entry}..removeWhere((key, _) => !onBox && _ofFile(key));
    final file = {...entry}..removeWhere((key, _) => !_ofFile(key));
    return Future.value(
      _rows.saveBoxUnsent(own, tempId, {...top, if (!onBox) _file: file}),
    );
  }

  static Map<String, Map<String, dynamic>> _read(
    Map<String, Map<String, dynamic>>? stored,
  ) => {
    for (final MapEntry(key: tempId, value: entry) in (stored ?? {}).entries)
      tempId: {...entry, ...?entry[_file] as Map<String, dynamic>?}
        ..remove(_file),
  };

  Future<T> _alone<T>(int own, Future<T> Function() write) {
    final run = _tail.then((_) => _lock('fireplace-kept-sends-$own', write));
    _tail = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  /// The entries of [conversationId], by tempId.
  Future<Map<String, Map<String, dynamic>>> of(
    int own,
    int conversationId,
  ) async => _read(await _rows.boxUnsent(own, conversationId));

  /// The entries waiting to be sent, any chat, by tempId.
  Future<Map<String, Map<String, dynamic>>> waiting(int own) async =>
      _read(await _rows.boxUnsentWaiting(own));

  /// Keeps [entry] for [tempId]. True when it can be read again: a full or
  /// failing storage says nothing by itself, and may hold an older one still.
  Future<bool> save(int own, String tempId, Map<String, Object?> entry) =>
      _alone(own, () async {
        await _write(own, tempId, entry);
        final kept = (await of(own, entry['c']! as int))[tempId];
        return kept != null && kept['mediaUrl'] == entry['mediaUrl'];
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
    if (changed != null) await _write(own, tempId, changed);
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
      if (changed != null) await _write(own, tempId, changed);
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

  /// The entry of [tempId] goes, and then its file.
  Future<void> drop(int own, String tempId) async {
    await _alone(own, () async => _rows.dropBoxUnsent(own, tempId));
    await _files.drop(own, tempId);
  }

  /// Every entry of [own] goes, and every file.
  Future<void> clear(int own) async {
    await _alone(own, () async => _rows.clearBoxUnsent(own));
    await _files.clear(own);
  }
}

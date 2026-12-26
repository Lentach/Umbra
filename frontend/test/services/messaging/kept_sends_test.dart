import 'package:fireplace/services/messaging/kept_sends.dart';
import 'package:fireplace/services/messaging/signal_port.dart';
import 'package:flutter_test/flutter_test.dart';

/// The storage all tabs share, one write a turn.
class _Storage extends Fake implements MessageRows {
  final Map<String, Map<String, dynamic>> held = {};
  bool full = false;

  @override
  Future<void> saveBoxUnsent(
    int own,
    String tempId,
    Map<String, Object?> entry,
  ) async {
    await null;
    if (!full) held[tempId] = {...entry};
  }

  @override
  Future<Map<String, Map<String, dynamic>>> boxUnsent(int own, int chat) async {
    await null;
    return {
      for (final MapEntry(:key, :value) in held.entries)
        if (value['c'] == chat) key: {...value},
    };
  }

  @override
  Future<void> dropBoxUnsent(int own, String tempId) async {
    await null;
    held.remove(tempId);
  }

  @override
  Future<void> setBoxUnsentWaiting(
    int own,
    String tempId, {
    required bool waiting,
    int? queuedAt,
  }) async {
    await null;
    held[tempId]?['q'] = waiting ? 1 : null;
  }
}

/// One Web Lock for all tabs.
class _Locks {
  Future<void> _tail = Future.value();

  Future<T> run<T>(String name, Future<T> Function() action) {
    final done = _tail.then((_) => action());
    _tail = done.then((_) {}, onError: (_) {});
    return done;
  }
}

void main() {
  late _Storage storage;
  late KeptSends tab;
  late KeptSends otherTab;

  setUp(() {
    storage = _Storage();
    final locks = _Locks();
    tab = KeptSends(storage, lock: locks.run);
    otherTab = KeptSends(storage, lock: locks.run);
  });

  test('a copy says whether the storage took it', () async {
    expect(await tab.save(5, 't1', {'c': 10}), isTrue);
    storage.full = true;
    expect(await tab.save(5, 't2', {'c': 10}), isFalse);
  });

  test('a change undoes no write made while it runs, and brings back nothing '
      'deleted in another tab', () async {
    await tab.save(5, 't1', {'c': 10});
    await tab.save(5, 't2', {'c': 10});

    await Future.wait([
      tab.change(5, 10, 't1', (e) => {...e, 'ta': 7}),
      tab.setWaiting(5, 't1', waiting: true),
      tab.change(5, 10, 't1', (e) => {...e, 'ra': 8}),
      tab.change(5, 10, 't2', (e) => {...e, 'ta': 7}),
      otherTab.drop(5, 't2'),
      tab.change(5, 10, 't2', (e) => {...e, 'ra': 8}),
    ]);

    expect(storage.held, {
      't1': {'c': 10, 'ta': 7, 'q': 1, 'ra': 8},
    });
    expect(await tab.change(5, 10, 't2', (e) => e), isFalse);
  });

  test('a change of every copy of a chat reaches one still being saved', () async {
    final saves = [
      tab.save(5, 't1', {'c': 10}),
      otherTab.save(5, 't2', {'c': 10}),
      tab.save(5, 't3', {'c': 11}),
    ];
    await tab.changeEach(5, 10, (e) => {...e, 'reply': 'no words'});
    await Future.wait(saves);
    expect(storage.held, {
      't1': {'c': 10, 'reply': 'no words'},
      't2': {'c': 10, 'reply': 'no words'},
      't3': {'c': 11},
    });
  });
}

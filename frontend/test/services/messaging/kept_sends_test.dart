import 'dart:typed_data';

import 'package:fireplace/services/box/box_media_url.dart';
import 'package:fireplace/services/messaging/kept_sends.dart';
import 'package:fireplace/services/messaging/signal_port.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/unsent_files_fakes.dart';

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
  Future<Map<String, Map<String, dynamic>>> boxUnsentWaiting(int own) async {
    await null;
    return {
      for (final MapEntry(:key, :value) in held.entries)
        if (value['q'] == 1) key: {...value},
    };
  }

  @override
  Future<void> dropBoxUnsent(int own, String tempId) async {
    await null;
    held.remove(tempId);
  }

  @override
  Future<void> clearBoxUnsent(int own) async => held.clear();

  @override
  Future<void> setBoxUnsentWaiting(
    int own,
    String tempId, {
    required bool waiting,
    int? queuedAt,
  }) async {
    await null;
    held[tempId]?['q'] = waiting ? 1 : null;
    if (queuedAt != null) held[tempId]?['qa'] = queuedAt;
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
  late MemoryUnsentFiles files;
  late KeptSends tab;
  late KeptSends otherTab;

  setUp(() {
    storage = _Storage();
    files = MemoryUnsentFiles();
    final locks = _Locks();
    tab = KeptSends(storage, files, lock: locks.run);
    otherTab = KeptSends(storage, files, lock: locks.run);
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

  group('an attachment that is not on the box yet (#455)', () {
    Map<String, Object?> photo({String? url}) => {
      'c': 10,
      'at': 1000,
      'ttl': 60,
      'replyId': 7,
      'reply': {'content': 'its words'},
      'w': 'wire-1',
      'type': 'IMAGE',
      'content': '',
      'mediaUrl': url ?? unsentMediaUrl('t1'),
      'mediaKey': 'key',
      'mediaIv': 'iv',
      'mediaDuration': 3,
      'mediaWidth': 40,
      'mediaHeight': 30,
      'mediaThumbHash': 'hash',
    };

    test('its address is no address of the box', () {
      final url = unsentMediaUrl('t1');
      expect(isBoxMediaUrl(url), isFalse);
      expect(boxMediaIdOf(url), isNull);
      expect(unsentMediaIdOf(url), 't1');
      expect(unsentMediaIdOf('box:t1'), isNull);
      expect(isKeyedMediaUrl(url), isTrue);
      expect(isKeyedMediaUrl('box:t1'), isTrue);
      expect(isKeyedMediaUrl('https://media.test/a'), isFalse);
    });

    test('is stored so that an older release finds nothing to send, and read '
        'as a whole', () async {
      expect(await tab.save(5, 't1', photo()), isTrue);
      await tab.setWaiting(5, 't1', waiting: true, queuedAt: 7);

      expect(
        storage.held['t1']!.keys,
        unorderedEquals([
          'c',
          'at',
          'ttl',
          'replyId',
          'reply',
          'q',
          'qa',
          'file',
        ]),
      );
      final whole = {...photo(), 'q': 1, 'qa': 7};
      expect(await tab.of(5, 10), {'t1': whole});
      expect(await tab.waiting(5), {'t1': whole});
    });

    test('a change reaches it, and leaves its shape', () async {
      await tab.save(5, 't1', photo());
      await tab.change(5, 10, 't1', (e) => {...e, 'ra': 8});
      await tab.changeEach(5, 10, (e) => {...e, 'reply': 'no words'});
      expect(storage.held['t1'], isNot(contains('w')));
      expect((await tab.of(5, 10))['t1'], {
        ...photo(),
        'ra': 8,
        'reply': 'no words',
      });

      await tab.change(5, 10, 't1', (e) => {...e, 'mediaUrl': 'box:abc'});
      expect(storage.held['t1'], {
        ...photo(url: 'box:abc'),
        'ra': 8,
        'reply': 'no words',
      }, reason: 'on the box now: an older release may send it');
    });

    test('an older entry that lies there still is not the new one', () async {
      await tab.save(5, 't1', photo());
      storage.full = true;
      expect(await tab.save(5, 't1', photo(url: 'box:abc')), isFalse);
      expect((await tab.of(5, 10))['t1'], photo());
    });

    test('its file goes with it, and all files with all entries', () async {
      Future<void> put(int own, String tempId) => files.put(
        own,
        tempId,
        Uint8List(1),
        ends: DateTime(2027),
      );
      await tab.save(5, 't1', photo());
      await put(5, 't1');
      await put(5, 't2');
      await put(5, 't3');
      await put(6, 't1');

      await tab.drop(5, 't1');
      expect(files.held.keys, {(5, 't2'), (5, 't3'), (6, 't1')});

      await tab.clear(5);
      expect(files.held.keys, {(6, 't1')});
    });
  });
}

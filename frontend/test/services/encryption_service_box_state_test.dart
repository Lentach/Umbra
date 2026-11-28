// A3-SVC-C-3, C-4, C-8 — the box's tombstones, parked actions and seen marks.
//
// C-8: the tombstone row keeps a delete for 30 days and 5000 entries; a flipped
// prune comparison would drop every tombstone and bring deleted messages back.
// C-4: both content backends answer `false` to a refused write instead of
// throwing, so a lost tombstone or seen mark must be reported, not assumed.
// C-3: a parked edit holds the edited words, so "delete all local history" and
// a delete-for-everyone of its target must remove it.

import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/utils/e2e_persistent_diag.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// [inner] that answers `false` to every string write while [refuse] is set,
/// as the native and sealed-web stores do when a write is refused.
class _RefusingKv implements ContentKv {
  _RefusingKv(this.inner);

  final ContentKv inner;
  bool refuse = false;

  /// Every key a string write was asked for.
  final List<String> writes = [];

  @override
  Future<void> reload() => inner.reload();

  @override
  Future<Map<String, Object>?> authoritativeSnapshot() =>
      inner.authoritativeSnapshot();

  @override
  String? getString(String key) => inner.getString(key);

  @override
  int? getInt(String key) => inner.getInt(key);

  @override
  bool containsKey(String key) => inner.containsKey(key);

  @override
  Set<String> getKeys() => inner.getKeys();

  @override
  Future<bool> setString(String key, String value) async {
    writes.add(key);
    return refuse ? false : inner.setString(key, value);
  }

  @override
  Future<bool> setInt(String key, int value) => inner.setInt(key, value);

  @override
  Future<bool> remove(String key) => inner.remove(key);
}

const _day = Duration(days: 1);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late EncryptionService service;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    await E2ePersistentDiag.clear();
    await E2ePersistentDiag.init();
    service = EncryptionService();
    await service.initialize(
      1,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
  });

  Future<Map<String, dynamic>> tombstoneRow() async {
    final raw = (await service.contentKv).getString('e2e_1_boxdel_v1');
    return jsonDecode(raw!) as Map<String, dynamic>;
  }

  int msAgo(Duration d) => DateTime.now().subtract(d).millisecondsSinceEpoch;

  group('A3-SVC-C-8: the tombstone row keeps 30 days and 5000 entries', () {
    test('an entry older than 30 days goes, a younger one stays', () async {
      await (await service.contentKv).setString(
        'e2e_1_boxdel_v1',
        jsonEncode({
          '2:too-old': msAgo(_day * 31),
          '2:still-young': msAgo(_day * 29),
        }),
      );

      await service.addBoxTombstone((senderId: 2, wireId: 'fresh'));

      expect(await service.boxTombstoned((senderId: 2, wireId: 'too-old')),
          isFalse);
      expect(await service.boxTombstoned((senderId: 2, wireId: 'still-young')),
          isTrue);
      expect(await service.boxTombstoned((senderId: 2, wireId: 'fresh')),
          isTrue);
    });

    test('past the cap the OLDEST entry goes and the newest 5000 stay',
        () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await (await service.contentKv).setString(
        'e2e_1_boxdel_v1',
        jsonEncode({
          // 5000 entries, `e0` the oldest, all inside the 30 days.
          for (var i = 0; i < 5000; i++) '2:e$i': now - 10 * _day.inMilliseconds + i,
        }),
      );

      await service.addBoxTombstone((senderId: 2, wireId: 'fresh'));

      final row = await tombstoneRow();
      expect(row, hasLength(5000));
      expect(row.containsKey('2:fresh'), isTrue);
      expect(row.containsKey('2:e0'), isFalse, reason: 'the oldest is evicted');
      expect(row.containsKey('2:e1'), isTrue);
    });
  });

  group('A3-SVC-C-4: a refused write is reported, not assumed', () {
    late _RefusingKv kv;

    setUp(() async {
      kv = _RefusingKv(await service.contentKv);
      service.debugSetContentKv(kv);
    });

    bool diagHas(String marker) =>
        E2ePersistentDiag.entries.any((e) => e.contains(marker));

    test('a tombstone the store refuses leaves a diagnostic', () async {
      kv.refuse = true;

      await service.addBoxTombstone((senderId: 2, wireId: 'lost'));

      expect(diagHas('BOX_TOMBSTONE_WRITE_FAILED'), isTrue);
    });

    test('a base seen mark the store refuses is not handed out as saved',
        () async {
      kv.refuse = true;

      expect(await service.boxSeenMarks(), isNull);
      expect(diagHas('BOX_SEEN_WRITE_FAILED'), isTrue);

      // Once the store accepts writes again the base is fixed then, not lost.
      kv.refuse = false;
      expect(await service.boxSeenMarks(), isNotNull);
    });

    test('a parked action the store refuses leaves a diagnostic', () async {
      kv.refuse = true;

      await service.parkBoxAction(
        10,
        (senderId: 2, wireId: 'target'),
        {'e': 'x'},
        receivedAt: DateTime.now(),
      );

      expect(diagHas('BOX_PARKED_WRITE_FAILED'), isTrue);
    });
  });

  group('A3-SVC-C-3: parked edits do not outlive what deletes them', () {
    const target = (senderId: 2, wireId: 'edited-target');

    Future<void> parkEdit() => service.parkBoxAction(
      10,
      target,
      {'c': 'the edited words'},
      receivedAt: DateTime.now(),
    );

    test('"delete all local history" removes the parked actions', () async {
      await parkEdit();
      expect(await service.parkedBoxActions(10, target), isNotEmpty);

      final result = await service.clearDecryptedContentCache();

      expect(result.failedKeys, isEmpty);
      expect(await service.parkedBoxActions(10, target), isEmpty);
      expect(
        (await service.contentKv).containsKey('e2e_1_boxact_v1'),
        isFalse,
        reason: 'the edited words must not stay on disk',
      );
    });

    test('a delete-for-everyone drops what was parked for its target',
        () async {
      await parkEdit();
      await service.parkBoxAction(
        10,
        (senderId: 2, wireId: 'other-target'),
        {'c': 'unrelated'},
        receivedAt: DateTime.now(),
      );

      await service.addBoxTombstone(target);

      expect(await service.parkedBoxActions(10, target), isEmpty);
      expect(
        await service.parkedBoxActions(10, (senderId: 2, wireId: 'other-target')),
        isNotEmpty,
      );
    });
  });

  group('honest ticks R2: the arrival confirmations still owed', () {
    test('are kept per peer, and one leaves only when dropped', () async {
      await service.oweBoxDelivered(1, 2, 'w1');
      await service.oweBoxDelivered(1, 2, 'w2');
      await service.oweBoxDelivered(1, 3, 'w3');
      var owed = await service.boxOwedDelivered(1);
      expect(owed[2]!.keys, unorderedEquals(['w1', 'w2']));
      expect(owed[3]!.keys, ['w3']);

      await service.dropBoxOwedDelivered(1, 2, ['w1']);
      owed = await service.boxOwedDelivered(1);
      expect(owed[2]!.keys, ['w2']);
      expect(owed[3]!.keys, ['w3']);

      await service.dropBoxOwedDelivered(1, 2, ['w2']);
      await service.dropBoxOwedDelivered(1, 3, ['w3']);
      expect(await service.boxOwedDelivered(1), isEmpty);
      expect(
        (await service.contentKv).containsKey('e2e_1_boxowed_v1'),
        isFalse,
      );
    });

    test('an entry older than 30 days is dropped, a younger one kept', () async {
      await withClock(
        Clock.fixed(DateTime.now().subtract(const Duration(days: 31))),
        () => service.oweBoxDelivered(1, 2, 'old'),
      );
      await withClock(
        Clock.fixed(DateTime.now().subtract(const Duration(days: 29))),
        () => service.oweBoxDelivered(1, 2, 'young'),
      );
      final owed = await service.boxOwedDelivered(1);
      expect(owed[2]!.keys, ['young']);
    });

    test('are read for the account the service holds, never another', () async {
      await service.oweBoxDelivered(1, 2, 'w1');
      expect(await service.boxOwedDelivered(7), isEmpty);
    });

    test('"delete all local history" removes the row', () async {
      await service.oweBoxDelivered(1, 2, 'w1');
      final result = await service.clearDecryptedContentCache();
      expect(result.failedKeys, isEmpty);
      expect(await service.boxOwedDelivered(1), isEmpty);
      expect((await service.contentKv).containsKey('e2e_1_boxowed_v1'), isFalse);
    });

    test('what a peer is owed goes when the friendship ends; the others '
        'stay', () async {
      await service.oweBoxDelivered(1, 2, 'w1');
      await service.oweBoxDelivered(1, 3, 'w3');
      await service.dropBoxOwedOfPeer(1, 2);
      final owed = await service.boxOwedDelivered(1);
      expect(owed.containsKey(2), isFalse);
      expect(owed[3]!.keys, ['w3']);
    });

    test('a drain of many messages is ONE write of the record, and every '
        'entry is in it', () async {
      final kv = _RefusingKv(await service.contentKv);
      service.debugSetContentKv(kv);
      kv.writes.clear();

      await Future.wait([
        for (var i = 0; i < 20; i++) service.oweBoxDelivered(1, 2, 'w$i'),
      ]);

      expect(kv.writes.where((k) => k == 'e2e_1_boxowed_v1'), hasLength(1));
      expect((await service.boxOwedDelivered(1))[2], hasLength(20));
    });

    test('an entry owed while a write runs is written too, and read back '
        'after it', () async {
      final first = service.oweBoxDelivered(1, 2, 'a');
      final second = service.oweBoxDelivered(1, 2, 'b');
      await first;
      final third = service.oweBoxDelivered(1, 3, 'c');
      await Future.wait([second, third]);
      final owed = await service.boxOwedDelivered(1);
      expect(owed[2]!.keys, unorderedEquals(['a', 'b']));
      expect(owed[3]!.keys, ['c']);
    });

    test('an unreadable row reads as empty and the next write replaces it',
        () async {
      await (await service.contentKv).setString('e2e_1_boxowed_v1', 'fps1:x');
      expect(await service.boxOwedDelivered(1), isEmpty);
      await service.oweBoxDelivered(1, 2, 'w1');
      expect((await service.boxOwedDelivered(1))[2]!.keys, ['w1']);
    });
  });

  group('honest ticks: a peer message this device alone destroyed', () {
    const a = kFirstLocalMessageId + 1;
    const b = kFirstLocalMessageId + 2;
    const c = kFirstLocalMessageId + 3;

    Future<void> hold(
      EncryptionService on,
      int id,
      int sender,
      String wire,
    ) => on.saveDecryptedContent(
      id,
      {'content': 'x', 'senderId': sender},
      conversationId: 10,
      wire: (senderId: sender, wireId: wire),
    );

    test('a stamp 0.2.112 wrote (a positive int) still reads as a delete for '
        'everyone', () async {
      await (await service.contentKv).setString(
        'e2e_1_boxdel_v1',
        jsonEncode({'2:old': msAgo(_day)}),
      );
      expect(
        await service.boxTombstoneOf((senderId: 2, wireId: 'old')),
        BoxTombstone.everyone,
      );
    });

    test('tombstoneDestroyed marks each PEER box message among the ids as '
        'local, and nothing else: not our own, not a server id', () async {
      await hold(service, a, 2, 'wa');
      await hold(service, b, 1, 'wb'); // our own (or a sibling's copy)
      await hold(service, 9, 2, 'ws'); // a server row, never a box one

      await service.tombstoneDestroyed([a, b, 9]);

      expect(
        await service.boxTombstoneOf((senderId: 2, wireId: 'wa')),
        BoxTombstone.local,
      );
      expect(await service.boxTombstoned((senderId: 1, wireId: 'wb')), isFalse);
      expect(await service.boxTombstoned((senderId: 2, wireId: 'ws')), isFalse);
    });

    test('a whole chat is ONE read and ONE write of the row', () async {
      final kv = _RefusingKv(await service.contentKv);
      service.debugSetContentKv(kv);
      await hold(service, a, 2, 'wa');
      await hold(service, b, 2, 'wb');
      await hold(service, c, 2, 'wc');
      kv.writes.clear();

      await service.tombstoneDestroyed([a, b, c]);

      expect(kv.writes.where((k) => k == 'e2e_1_boxdel_v1'), hasLength(1));
      expect(await tombstoneRow(), hasLength(3));
    });

    test('a delete for everyone is never weakened by a local one, and a '
        'later delete for everyone upgrades a local one', () async {
      await hold(service, a, 2, 'wa');
      await hold(service, b, 2, 'wb');
      await service.addBoxTombstone((senderId: 2, wireId: 'wa'));
      await service.tombstoneDestroyed([a, b]);
      expect(
        await service.boxTombstoneOf((senderId: 2, wireId: 'wa')),
        BoxTombstone.everyone,
      );
      expect(
        await service.boxTombstoneOf((senderId: 2, wireId: 'wb')),
        BoxTombstone.local,
      );

      await service.addBoxTombstone((senderId: 2, wireId: 'wb'));
      expect(
        await service.boxTombstoneOf((senderId: 2, wireId: 'wb')),
        BoxTombstone.everyone,
      );
    });

    test('past the cap a cleared chat evicts LOCAL stamps first: the 5000 '
        'deletes for everyone stay', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      await (await service.contentKv).setString(
        'e2e_1_boxdel_v1',
        jsonEncode({
          for (var i = 0; i < 5000; i++) '2:e$i': now - _day.inMilliseconds + i,
        }),
      );
      await hold(service, a, 2, 'wa');
      await hold(service, b, 2, 'wb');

      await service.tombstoneDestroyed([a, b]);

      final row = await tombstoneRow();
      expect(row, hasLength(5000));
      expect(row.keys.where((k) => k.startsWith('2:e')), hasLength(5000));
      expect(row.containsKey('2:wa') || row.containsKey('2:wb'), isFalse);
    });

    test('the snapshot an import or a catch-up reads holds the deletes for '
        'everyone ONLY: what the person destroyed here alone is theirs to '
        'bring back', () async {
      await hold(service, a, 2, 'wa');
      await service.tombstoneDestroyed([a]);
      await service.addBoxTombstone((senderId: 2, wireId: 'we'));
      final snapshot = await service.boxTombstoneSnapshot();
      expect(snapshot((senderId: 2, wireId: 'wa')), isFalse);
      expect(snapshot((senderId: 2, wireId: 'we')), isTrue);
      expect(snapshot((senderId: 2, wireId: 'other')), isFalse);
      expect(
        await service.boxTombstoned((senderId: 2, wireId: 'wa')),
        isTrue,
        reason: 'a late box copy is still dropped',
      );
    });

    test('"delete all local history" writes NO tombstone and leaves no '
        'residue of who wrote to us', () async {
      await hold(service, a, 2, 'wa');
      await hold(service, b, 1, 'wb');
      await service.clearDecryptedContentCache();
      expect(
        (await service.contentKv).containsKey('e2e_1_boxdel_v1'),
        isFalse,
      );
      expect(await service.boxTombstoned((senderId: 2, wireId: 'wa')), isFalse);
    });

    test('"delete all local history" leaves the deletes for everyone as '
        'they were and adds nothing', () async {
      await service.addBoxTombstone((senderId: 2, wireId: 'we'));
      final before = await tombstoneRow();
      await hold(service, a, 2, 'wa');
      await service.clearDecryptedContentCache();
      expect(await tombstoneRow(), before);
    });

    test('the record cap evicting a peer box message writes no tombstone',
        () async {
      final limited = EncryptionService(decryptedContentCacheLimit: 2);
      await limited.initialize(
        1,
        checkServerIdentity: () async =>
            const ServerIdentityGuard(exists: false),
      );
      await hold(limited, a, 2, 'wa');
      await hold(limited, b, 2, 'wb');
      await hold(limited, c, 2, 'wc');

      expect(await limited.boxTombstoned((senderId: 2, wireId: 'wa')), isFalse);
      expect(await limited.boxTombstoned((senderId: 2, wireId: 'wb')), isFalse);
      expect(await limited.boxTombstoned((senderId: 2, wireId: 'wc')), isFalse);
      expect(
        (await limited.contentKv).containsKey('e2e_1_boxdel_v1'),
        isFalse,
      );
    });
  });

  group('honest ticks R9: which device wrote an own box message', () {
    test('the writer stays on the record through an edit that re-persists '
        'without it, and a later write never replaces it', () async {
      const id = kFirstLocalMessageId + 7;
      await service.saveDecryptedContent(
        id,
        {'content': 'one', 'senderId': 1, 'wh': 3},
        conversationId: 10,
        wire: (senderId: 1, wireId: 'w'),
      );
      await service.saveDecryptedContent(
        id,
        {'content': 'edited', 'senderId': 1},
        conversationId: 10,
      );
      await service.saveDecryptedContent(
        id,
        {'content': 'again', 'senderId': 1, 'wh': 9},
        conversationId: 10,
      );
      final record = (await service.localMessageRecords(10))[id]!;
      expect(record['content'], 'again');
      expect(record['wh'], 3, reason: 'first write wins');
    });

    test('the identity a row was sealed for stays on the record through an '
        'edit or a tick update, and a later write never replaces it',
        () async {
      const id = kFirstLocalMessageId + 8;
      await service.saveDecryptedContent(
        id,
        {'content': 'one', 'senderId': 1, 'sf': 'idk-old'},
        conversationId: 10,
        wire: (senderId: 1, wireId: 'w8'),
      );
      await service.saveDecryptedContent(
        id,
        {'content': 'edited', 'senderId': 1},
        conversationId: 10,
      );
      await service.saveDecryptedContent(
        id,
        {'content': 'again', 'senderId': 1, 'sf': 'idk-new'},
        conversationId: 10,
      );
      final record = (await service.localMessageRecords(10))[id]!;
      expect(record['content'], 'again');
      expect(record['sf'], 'idk-old', reason: 'first write wins');
    });
  });
}

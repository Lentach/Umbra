import 'dart:convert';
import 'dart:typed_data';

import 'package:fireplace/services/box/box_wire.dart';

import 'package:fireplace/models/user_model.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Counts commits so a test can prove an unchanged record writes nothing.
class _CountingKv implements ContentKv {
  _CountingKv(this._inner);

  final ContentKv _inner;
  int writes = 0;
  bool refuse = false;

  @override
  Future<void> reload() => _inner.reload();

  @override
  Future<Map<String, Object>?> authoritativeSnapshot() =>
      _inner.authoritativeSnapshot();

  @override
  String? getString(String key) => _inner.getString(key);

  @override
  int? getInt(String key) => _inner.getInt(key);

  @override
  bool containsKey(String key) => _inner.containsKey(key);

  @override
  Set<String> getKeys() => _inner.getKeys();

  @override
  Future<bool> setString(String key, String value) {
    writes++;
    if (refuse) return Future.value(false);
    return _inner.setString(key, value);
  }

  @override
  Future<bool> setInt(String key, int value) => _inner.setInt(key, value);

  @override
  Future<bool> remove(String key) => _inner.remove(key);
}

ContactRecord _friend(int id, {String name = 'peer'}) => ContactRecord(
  userId: id,
  username: name,
  tag: '0001',
  state: ContactState.friend,
  settings: const ContactSettings(disappearingTimer: 60, muted: true),
  legacy: const ContactLegacy(conversationId: 900),
);

Uint8List _bytes(int length, int fill) =>
    Uint8List(length)..fillRange(0, length, fill);

ContactQueue _queue(int fill) => ContactQueue(
  rid: boxB64(_bytes(32, fill)),
  sid: boxB64(_bytes(32, fill + 1)),
  nid: boxB64(_bytes(16, fill + 2)),
  authPriv: boxB64(_bytes(64, fill + 3)),
  sealPriv: boxB64(_bytes(32, fill + 4)),
  sealPub: boxB64(_bytes(32, fill + 5)),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _CountingKv kv;
  late ContactStore store;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    kv = _CountingKv(await PrefsContentKv.open());
    store = ContactStore(
      open: () async => kv,
      lock: <T>(_, action) => action(),
      accepts: (_) => true,
    );
  });

  test('records round-trip through the store across a re-open', () async {
    await store.open(7);
    await store.update(42, (_) => _friend(42, name: 'bob'));
    await store.setSelf(UserModel(id: 7, username: 'me', tag: '0007'));

    final reopened = ContactStore(
      open: () async => kv,
      lock: <T>(_, action) => action(),
      accepts: (_) => true,
    );
    await reopened.open(7);

    final bob = reopened.byUserId(42)!;
    expect(bob.username, 'bob');
    expect(bob.state, ContactState.friend);
    expect(bob.settings.disappearingTimer, 60);
    expect(bob.settings.muted, isTrue);
    expect(bob.legacy.conversationId, 900);
    expect(reopened.self?.username, 'me');
    // The namespace is the account-deletion sweep's contract.
    expect(kv.getKeys(), contains('e2e_7_contact_v1_42'));
  });

  test(
    'an unreadable row is skipped and kept, never turned into no contacts',
    () async {
      await store.open(7);
      await store.update(1, (_) => _friend(1));
      await store.update(2, (_) => _friend(2));
      // A row a newer build wrote, and a row whose seal key is gone (web).
      await kv.setString(
        'e2e_7_contact_v1_3',
        jsonEncode({'v': 2, 'userId': 3, 'future': true}),
      );
      await kv.setString('e2e_7_contact_v1_4', 'fpc1:lost-kid:garbage');

      await store.open(7);

      expect(store.all.map((r) => r.userId), unorderedEquals([1, 2]));
      expect(store.undeterminedCount, 2);
      expect(
        kv.getString('e2e_7_contact_v1_3'),
        isNotNull,
        reason: 'unreadable is not absent: the row stays on disk',
      );
      expect(kv.getString('e2e_7_contact_v1_4'), isNotNull);
    },
  );

  test('update mutates what is ON DISK, not the in-RAM view', () async {
    // The web branch: ground truth comes from `authoritativeSnapshot()`,
    // not the per-engine cache. Off web the flag is what selects it.
    PrefsContentKv.debugForceAuthoritative = true;
    addTearDown(() => PrefsContentKv.debugForceAuthoritative = false);
    await store.open(7);
    await store.update(5, (_) => _friend(5, name: 'stale'));
    // Another context rewrote the row underneath this store.
    await kv.setString(
      'e2e_7_contact_v1_5',
      jsonEncode(_friend(5, name: 'fresh').toJson()),
    );

    ContactRecord? seen;
    await store.update(5, (current) {
      seen = current;
      return current!.copyWith(state: ContactState.blocked);
    });

    expect(seen?.username, 'fresh');
    expect(store.byUserId(5)?.username, 'fresh');
    expect(store.byUserId(5)?.state, ContactState.blocked);
  });

  test('two un-awaited updates of one peer both survive', () async {
    // The cross-context lock is a pass-through off web; the store's own
    // queue is the only thing between a mute write and a concurrent timer
    // write on the same row.
    await store.open(7);
    await store.update(8, (_) => _friend(8));

    final mute = store.update(
      8,
      (c) => c!.copyWith(settings: c.settings.copyWith(muted: true)),
    );
    final timer = store.update(
      8,
      (c) => c!.copyWith(settings: c.settings.copyWith(disappearingTimer: 5)),
    );
    await Future.wait([mute, timer]);

    final onDisk = ContactRecord.fromJson(
      jsonDecode(kv.getString('e2e_7_contact_v1_8')!) as Map<String, dynamic>,
    );
    expect(onDisk.settings.muted, isTrue);
    expect(onDisk.settings.disappearingTimer, 5);
  });

  test('an unchanged record is not rewritten', () async {
    await store.open(7);
    await store.update(9, (_) => _friend(9));
    final before = kv.writes;

    await store.reconcile([9], (_, current) => current);

    expect(kv.writes, before);
  });

  test('reconcile sweeps by DISK state, not by the RAM view', () async {
    await store.open(7);
    await store.update(1, (_) => _friend(1));
    await store.update(
      2,
      (_) => _friend(2).copyWith(state: ContactState.pendingIn),
    );
    // Peer 2 accepted while this device was offline; the friends list
    // (upsert) and the now-empty requests list (sweep) land back-to-back,
    // before either write applied to RAM.
    final friends = store.reconcile(
      [1, 2],
      (_, cur) => cur!.copyWith(state: ContactState.friend),
    );
    final requests = store.reconcile(
      const [],
      (_, cur) => cur,
      sweep: (r) => r.state == ContactState.pendingIn ? null : r,
    );
    await Future.wait([friends, requests]);

    expect(
      store.byUserId(2)?.state,
      ContactState.friend,
      reason: 'the sweep saw the upsert that ran before it',
    );
    expect(store.byUserId(1)?.state, ContactState.friend);
  });

  test('a row a newer build wrote is neither rewritten nor swept', () async {
    await store.open(7);
    final future = jsonEncode({'v': 2, 'userId': 3, 'secret': 'keep'});
    await kv.setString('e2e_7_contact_v1_3', future);

    await store.reconcile(
      [3],
      (_, cur) => _friend(3),
      sweep: (_) => null,
    );

    expect(kv.getString('e2e_7_contact_v1_3'), future);
    expect(store.byUserId(3), isNull);
  });

  test('a mutation returning null leaves the row untouched', () async {
    await store.open(7);
    final before = kv.writes;

    expect(await store.update(4, (_) => null), isTrue);

    expect(kv.writes, before);
    expect(kv.containsKey('e2e_7_contact_v1_4'), isFalse);
  });

  test('a queued write from a closed session never lands', () async {
    await store.open(7);
    final late = store.update(6, (_) => _friend(6));
    store.close();
    await store.open(8);

    expect(await late, isFalse);
    expect(kv.containsKey('e2e_7_contact_v1_6'), isFalse);
    expect(store.byUserId(6), isNull);
  });

  group('a person taken out', () {
    final began = DateTime.utc(2026, 12);
    final ended = DateTime.utc(2026, 12, 20);
    late DateTime now;

    ContactStore open() => ContactStore(
      open: () async => kv,
      lock: <T>(_, action) => action(),
      accepts: (_) => true,
      now: () => now,
    );

    /// A friend made over the box at [at].
    ContactRecord met(int id, DateTime at) =>
        _friend(id).copyWith(boxOrigin: ContactBoxOrigin(at: at));

    Map<String, dynamic> row(int id) =>
        jsonDecode(kv.getString('e2e_7_contact_v1_$id')!)
            as Map<String, dynamic>;

    setUp(() async {
      now = ended;
      store = open();
      await store.open(7);
      await store.update(11, (_) => met(11, began));
      await store.update(12, (_) => met(12, began));
    });

    test('one write leaves the mark in the row: who and when, and nothing '
        'the record held', () async {
      final before = kv.writes;
      expect(await store.remove(11), isTrue);

      expect(kv.writes, before + 1);
      expect(store.byUserId(11), isNull);
      expect(store.all.map((r) => r.userId), [12]);
      final mark = row(11)
        ..removeWhere((_, v) => v == '' || v is Map && v.isEmpty);
      expect(mark, {
        'v': 1,
        'userId': 11,
        'state': 'former',
        'box': {'at': ended.millisecondsSinceEpoch},
        'ra': true,
      });

      expect(await store.remove(11), isTrue);
      expect(await store.remove(99), isTrue, reason: 'nobody we know');
      expect(kv.writes, before + 1);
      expect(kv.containsKey('e2e_7_contact_v1_99'), isFalse);
    });

    test('a refused write takes nobody out', () async {
      kv.refuse = true;
      expect(await store.remove(11), isFalse);
      expect(store.byUserId(11)?.state, ContactState.friend);
      expect(row(11)['state'], 'friend');
    });

    test('after a restart nobody is there, for every reader; a new record '
        'takes the place of the mark', () async {
      await store.remove(11);
      store = open();
      await store.open(7);

      expect(store.byUserId(11), isNull);
      expect(store.all.map((r) => r.userId), [12]);
      expect(
        store.undeterminedCount,
        0,
        reason: 'an unreadable row would stop every backup upload',
      );
      final swept = <int>[];
      ContactRecord? seen = _friend(0);
      await store.reconcile(
        [11],
        (_, current) {
          seen = current;
          return null;
        },
        sweep: (r) {
          swept.add(r.userId);
          return r;
        },
      );
      expect(seen, isNull);
      expect(swept, [12]);
      expect(store.endedHere(met(11, began)), isTrue, reason: 'mark kept');

      await store.update(11, (_) => met(11, now));
      expect(store.byUserId(11)?.username, 'peer');
      expect(store.endedHere(met(11, began)), isFalse);
      store = open();
      await store.open(7);
      expect(store.byUserId(11)?.state, ContactState.friend);
    });

    test('a hidden record whose last queue is gone becomes the mark', () async {
      await store.update(
        11,
        (r) => r!.copyWith(state: ContactState.former, queues: [_queue(1)]),
      );
      expect(store.byUserId(11)?.queues, hasLength(1));
      await store.update(11, (r) => r!.copyWith(queues: const []));

      expect(store.byUserId(11), isNull);
      expect(row(11)['username'], '');
      expect(store.lost(met(11, began)), isFalse);
    });

    test('a restore brings back who was lost, not who was taken out', () async {
      await store.remove(11);
      final copy = [met(11, began), met(12, began), met(13, began)];
      expect(copy.where(store.lost).map((r) => r.userId), [13]);

      expect(await store.restore(copy), isTrue);
      expect(store.byUserId(11), isNull);
      expect(store.byUserId(13)?.state, ContactState.friend);
    });

    test('a friendship that began after the end is restored; one from before '
        'the box is not', () async {
      await store.remove(11);
      final again = met(11, ended.add(const Duration(minutes: 1)));
      expect(store.lost(_friend(11)), isFalse);
      expect(await store.restore([_friend(11)]), isTrue);
      expect(store.byUserId(11), isNull);

      expect(store.lost(again), isTrue);
      expect(store.endedHere(again), isFalse);
      expect(await store.restore([again]), isTrue);
      expect(store.byUserId(11)?.state, ContactState.friend);
    });

    test('a clock that stood in the future when they met keeps the person '
        'out all the same', () async {
      final future = ended.add(const Duration(days: 900));
      await store.update(11, (_) => met(11, future));
      await store.remove(11);
      expect(store.lost(met(11, future)), isFalse);
    });

    test(
      'what another tab did meanwhile counts, not the view of this one',
      () async {
        final other = open();
        await other.open(7);
        await other.update(14, (_) => met(14, began));
        await other.remove(14);
        await other.update(15, (_) => _friend(15, name: 'newer'));

        expect(
          store.lost(met(14, began)),
          isTrue,
          reason: 'this tab is behind',
        );
        expect(await store.restore([met(14, began), met(15, began)]), isTrue);
        expect(store.byUserId(14), isNull);
        expect(row(14)['state'], 'former');
        expect(store.byUserId(15)?.username, 'newer');

        // Taken out by the other tab while this one still shows the person.
        await other.remove(12);
        now = ended.add(const Duration(hours: 1));
        final before = kv.writes;
        expect(await store.remove(12), isTrue);
        expect(store.byUserId(12), isNull);
        expect(kv.writes, before);

        // The row erased by a tab that still runs a build without marks.
        await kv.remove('e2e_7_contact_v1_11');
        expect(await store.remove(11), isTrue);
        expect(store.byUserId(11), isNull);
        expect(store.lost(met(11, began)), isFalse);
      },
    );

    test("an older build's hidden row without a queue or a moment is nobody "
        'too', () async {
      await kv.setString(
        'e2e_7_contact_v1_16',
        jsonEncode(
          _friend(16).copyWith(state: ContactState.former).toJson(),
        ),
      );
      store = open();
      await store.open(7);
      expect(store.byUserId(16), isNull);
      expect(store.lost(_friend(16)), isFalse);
      expect(store.lost(met(16, began)), isTrue);
    });

    group('the mark goes', () {
      test('30 days later, once the copy names the person no more', () async {
        await store.remove(11);
        now = ended.add(const Duration(days: 30));
        await store.forgetEnded(stillNamed: const {});
        expect(row(11)['state'], 'former', reason: 'not before');

        now = ended.add(const Duration(days: 30, minutes: 1));
        await store.forgetEnded(stillNamed: const {11});
        expect(row(11)['state'], 'former', reason: 'still named');

        var changes = 0;
        store.onChanged = () => changes++;
        await store.forgetEnded(stillNamed: const {12});
        expect(kv.containsKey('e2e_7_contact_v1_11'), isFalse);
        expect(store.lost(met(11, began)), isTrue);
        expect(changes, 0, reason: 'nothing the backup carries changed');
        expect(store.byUserId(12), isNotNull);
      });

      test('never a person another tab made a contact again', () async {
        await store.remove(11);
        final other = open();
        await other.open(7);
        await other.update(11, (_) => met(11, now));

        now = ended.add(const Duration(days: 31));
        await store.forgetEnded(stillNamed: const {});
        expect(row(11)['state'], 'friend');
      });
    });
  });

  test('a backend the platform gate refuses leaves the store closed', () async {
    final refusing = ContactStore(
      open: () async => kv,
      lock: <T>(_, action) => action(),
      accepts: (_) => false,
    );

    await expectLater(
      refusing.open(7),
      throwsA(
        isA<ContactStoreUnavailable>().having(
          (e) => e.stage,
          'stage',
          'backend',
        ),
      ),
    );
    expect(refusing.isOpen, isFalse);
    expect(await refusing.update(1, (_) => _friend(1)), isFalse);
  });

  test('a locked web vault surfaces as the locked stage', () async {
    final locked = ContactStore(
      open: () async =>
          throw const ContentStoreUnavailable('locked', locked: true),
      lock: <T>(_, action) => action(),
      accepts: (_) => true,
    );

    await expectLater(
      locked.open(7),
      throwsA(
        isA<ContactStoreUnavailable>().having(
          (e) => e.stage,
          'stage',
          'locked',
        ),
      ),
    );
  });

  test('records of another account are invisible', () async {
    await store.open(7);
    await store.update(1, (_) => _friend(1));

    await store.open(8);

    expect(store.all, isEmpty);
    expect(store.self, isNull);
  });

  test(
    'onChanged fires for a real change and stays silent for a no-op',
    () async {
      await store.open(7);
      var fired = 0;
      store.onChanged = () => fired++;

      await store.update(42, (_) => _friend(42, name: 'bob'));
      expect(fired, 1);

      // The reconnect shape: the same server list, written through again.
      await store.reconcile([42], (_, _) => _friend(42, name: 'bob'));
      expect(
        fired,
        1,
        reason: 'an unchanged reconcile must not schedule a backup upload',
      );

      await store.update(42, (_) => _friend(42, name: 'robert'));
      expect(fired, 2);

      await store.setSelf(UserModel(id: 7, username: 'me', tag: '0007'));
      expect(fired, 3);
      await store.setSelf(UserModel(id: 7, username: 'me', tag: '0007'));
      expect(fired, 3);
    },
  );

  group('notifier registration', () {
    late ContentKv kv;
    late ContactStore store;

    ContactStore newStore() => ContactStore(
      open: () async => kv,
      lock: <T>(_, action) => action(),
      accepts: (_) => true,
    );

    Future<void> friend(int peer, List<ContactQueue> queues) => store.update(
      peer,
      (_) => ContactRecord(
        userId: peer,
        username: 'peer$peer',
        tag: '0001',
        state: ContactState.friend,
        queues: queues,
      ),
    );

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      kv = await PrefsContentKv.open();
      store = newStore();
      await store.open(1);
    });

    test(
      'a nid whose queue no record holds any more is dropped on the next write',
      () async {
        final a = _queue(0x10);
        final b = _queue(0x20);
        await friend(42, [a]);
        await friend(43, [b]);
        expect(await store.markNotifiers([a.nid], 'T'), isTrue);

        await friend(42, const []);
        expect(await store.markNotifiers([b.nid], 'T'), isTrue);

        final again = newStore();
        await again.open(1);
        expect(again.notifierActive(b.nid, 'T'), isTrue);
        expect(again.notifierActive(a.nid, 'T'), isFalse);
      },
    );

    test(
      'a new target drops every nid registered under the old one: their '
      'notifiers still name the old token',
      () async {
        final a = _queue(0x10);
        final b = _queue(0x20);
        await friend(42, [a]);
        await friend(43, [b]);
        expect(await store.markNotifiers([a.nid], 'T'), isTrue);
        expect(await store.markNotifiers([b.nid], 'U'), isTrue);

        expect(store.notifierActive(b.nid, 'U'), isTrue);
        expect(store.notifierActive(a.nid, 'U'), isFalse);
        expect(store.notifierActive(a.nid, 'T'), isFalse);
      },
    );

    test("a newer build's row is never overwritten", () async {
      final a = _queue(0x10);
      await friend(42, [a]);
      final key = ContactStore.notifiersKey(1);
      final newer = jsonEncode({
        'v': ContactStore.notifiersVersion + 1,
        'target': 'T',
        'nids': <String>[],
      });
      expect(await kv.setString(key, newer), isTrue);
      await store.open(1);

      expect(store.notifiersUnsupported, isTrue);
      expect(await store.markNotifiers([a.nid], 'T'), isFalse);
      expect(kv.getString(key), newer);
    });
  });
}

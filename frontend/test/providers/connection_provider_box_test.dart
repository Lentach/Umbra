import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:fireplace/models/user_model.dart';
import 'package:fireplace/providers/connection_provider.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/providers/friends_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/services/box/box_client.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/device_list/device_list_cache.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/socket_service.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/box_fakes.dart';
import '../support/stamp_aside.dart';

/// The account socket, driven by hand: records handlers so the test can
/// deliver `socketReady` / `requestQueueSet` / a drop.
class _AccountSocket extends SocketService {
  final Map<String, List<void Function(dynamic)>> _handlers = {};
  void Function(dynamic)? _onDisconnect;

  @override
  bool get isConnected => true;
  @override
  void connect({required String baseUrl, required String token}) {}
  @override
  void disconnect() {}
  @override
  void on(String event, void Function(dynamic) callback) =>
      _handlers.putIfAbsent(event, () => []).add(callback);
  @override
  void onConnect(void Function() callback) {}
  @override
  void onDisconnect(void Function(dynamic) callback) =>
      _onDisconnect = callback;

  void serve(String event, Object? payload) {
    for (final handler
        in _handlers[event] ?? const <void Function(dynamic)>[]) {
      handler(payload);
    }
  }

  /// `getServerTime` emits: the liveness probe's question.
  int timeAsks = 0;
  @override
  void getServerTime() => timeAsks++;

  void drop() => _onDisconnect?.call('transport close');
}

class _RecordingConnection extends ConnectionProvider {
  _RecordingConnection({required super.socketService});

  final published = <Object?>[];
  final events = <String>[];

  @override
  void emit(String event, dynamic data) {
    events.add(event);
    if (event == 'setRequestQueue') published.add(data);
  }
}

/// No local-plaintext maintenance: nothing here is about stored messages.
class _QuietEncryption extends EncryptionProvider {
  _QuietEncryption({super.service});

  @override
  Future<void> drainPurgeBacklog() async {}
  @override
  Future<void> sweepDestroyablePlaintext() async {}

  /// What the served list says of the device the material is stamped for.
  bool? stampRevoked = true;
  @override
  Future<bool?> stampedDeviceRevoked(int userId) async => stampRevoked;
}

/// E2E is ready from the start (a connect that finds the account's keys).
class _ReadyEncryption extends _QuietEncryption {
  _ReadyEncryption({super.service});

  @override
  bool get isE2EReady => true;
}

/// Reads every box frame as [inbound] once that is set.
class _ReadingEncryption extends _QuietEncryption {
  _ReadingEncryption({super.service});

  String? inbound;

  @override
  bool get isE2EReady => inbound != null || super.isE2EReady;

  @override
  VerifiedDeviceList? cachedDeviceList(int userId) =>
      const VerifiedDeviceList.notEnrolled();

  @override
  Future<String> decrypt(
    int senderId,
    String ciphertext, {
    int? messageId,
    int deviceId = 1,
    void Function(String? remoteIdentity)? onIdentity,
  }) async => inbound!;
}

/// The queue rids the `subscribe` frames sent on [on] named.
Set<Object?> _ridsSubscribedOn(Iterable<FakeBoxSocket> on) => {
  for (final socket in on)
    for (final f in socket.emitted)
      if (f.event == 'subscribe')
        for (final sub in f.frame['subs']! as List<Object?>)
          (sub! as Map<Object?, Object?>)['rid'],
};

/// The queue rids [socket] sent a `deleteQueue` for.
Set<Object?> _deletedOn(FakeBoxSocket socket) => {
  for (final f in socket.emitted)
    if (f.event == 'deleteQueue') f.frame['rid'],
};

/// A connect whose wait for the contact store is over at once. Not a fake
/// clock: the box signer keeps one chain per process (`Ed25519BoxSigner`), and
/// a signature left on a fake clock stops every later test in this file.
Future<void> _connectPastTheStoreBudget(ConnectionProvider connection) =>
    runZoned(
      () => connection.connect(1, 'token', 'http://api.test'),
      zoneSpecification: ZoneSpecification(
        createTimer: (_, parent, zone, wait, done) => parent.createTimer(
          zone,
          wait == ConnectionProvider.kContactStoreOpenBudget
              ? Duration.zero
              : wait,
          done,
        ),
      ),
    );

/// Counts the device-list lookups the connect asks for (decision 21).
class _CountingMessaging extends MessagingProvider {
  int refreshes = 0;

  /// How often the owed box frames were sent again.
  int resends = 0;

  @override
  void refreshBoxDeviceLists() => refreshes++;

  @override
  void resendOwedFrames() => resends++;
}

/// Counts how often the chat list hears that the box is connected.
class _CountingChats extends ConversationsProvider {
  int boxConnections = 0;

  @override
  void boxConnected() {
    boxConnections++;
    super.boxConnected();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ContentKv kv;
  late ContactStore store;
  late _AccountSocket account;
  late _RecordingConnection connection;
  late _QuietEncryption encryption;
  late _CountingMessaging counting;
  late _CountingChats chats;
  late FakeBoxSockets sockets;
  late List<String> boxUrls;
  // The device id the install's stored session names (every tab shares it).
  int? storedDeviceId;

  final address = {
    'rid': boxB64(Uint8List(32)..fillRange(0, 32, 0x21)),
    'sid': boxB64(Uint8List(32)..fillRange(0, 32, 0x22)),
    'nid': boxB64(Uint8List(16)..fillRange(0, 16, 0x23)),
  };

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    kv = await PrefsContentKv.open();
    account = _AccountSocket();
    sockets = FakeBoxSockets()
      ..respond = (_, f) => switch (f.event) {
        'createQueue' => {'ok': true, ...address},
        'subscribe' => {'ok': true, 'refused': <Object?>[]},
        _ => {'ok': true},
      };
    boxUrls = [];
    storedDeviceId = 2;
    encryption = _QuietEncryption()
      ..storedSessionDeviceId = (() async => storedDeviceId);
    connection = _RecordingConnection(socketService: account)
      ..setProviders(
        encryption: encryption,
        friends: FriendsProvider(),
        conversations: chats = _CountingChats(),
        messaging: counting = _CountingMessaging(),
        contactStore: store = ContactStore(
          open: () async => kv,
          lock: <T>(_, action) => action(),
          accepts: (_) => true,
        ),
        boxClient: (baseUrl) {
          boxUrls.add(baseUrl);
          return BoxClient(signer: hereSigner, baseUrl: baseUrl, socketFactory: sockets.call);
        },
      );
  });

  tearDown(() => connection.disconnect(isLogout: true));

  test(
    "the box opens on the account's server once E2E is ready; the request "
    'queue is published once the account socket is ready, and not again '
    'after the server accepted it',
    () async {
      await connection.connect(1, 'token', 'http://api.test');
      expect(boxUrls, ['http://api.test']);
      account.serve('socketReady', {'deviceId': 2});
      encryption.onE2EReady!();
      expect(sockets.last.url, 'http://api.test/box');
      sockets.last.serverConnect('S1');
      await pumpEventQueue();
      expect(connection.published, [
        {'sid': address['sid'], 'sealPub': isA<String>()},
      ]);

      // Nothing is published before THIS connect's E2E is ready: a link
      // rebind adopts the identity on the old token.
      account
        ..serve('requestQueueSet', {'success': true})
        ..drop()
        ..serve('socketReady', {'deviceId': 2});
      await pumpEventQueue();
      expect(connection.published, hasLength(1));
      encryption.onE2EReady!();
      await pumpEventQueue();
      expect(connection.published, hasLength(1));
    },
  );

  test('a reconnect of the same account keeps its box session', () async {
    await connection.connect(1, 'token', 'http://api.test');
    await connection.connect(1, 'token', 'http://api.test', immediate: true);
    expect(boxUrls, hasLength(1));
  });

  // Mutation: drop `..listsByHandle = isFriend` (or the `friend` state from
  // `keepsDeviceListFor`) in `ConnectionProvider.connect`.
  test('a friend in the contact store is looked up by handle and its list is '
      'kept; anyone else is neither (decision 114, E114a)', () async {
    await connection.connect(1, 'token', 'http://api.test');
    await store.update(
      5,
      (_) => const ContactRecord(
        userId: 5,
        username: 'bob',
        tag: '0005',
        state: ContactState.friend,
      ),
    );
    await store.update(
      6,
      (_) => const ContactRecord(
        userId: 6,
        username: 'eve',
        tag: '0006',
        state: ContactState.former,
      ),
    );

    expect(encryption.listIsByHandle(5), isTrue);
    expect(encryption.keepsDeviceListFor!(5), isTrue);
    expect(encryption.listIsByHandle(6), isFalse, reason: 'no longer a friend');
    expect(encryption.keepsDeviceListFor!(6), isFalse);
    expect(encryption.listIsByHandle(7), isFalse, reason: 'no record at all');
    expect(encryption.keepsDeviceListFor!(7), isFalse);
  });

  // Mutation: drop `isParting` from `..isBoxOnlyPeer` in
  // `ConnectionProvider.connect`.
  test('somebody we removed is asked about by no number while the goodbye to '
      'them is on its way (decision 52)', () async {
    await connection.connect(1, 'token', 'http://api.test');
    expect(encryption.isBoxOnlyPeer!(8), isFalse, reason: 'nobody we know');

    final sent = Completer<void>();
    final goodbye = counting.boxLinks.firstContact!.whileParting(
      8,
      const ContactOutbound(peerDeviceId: 1, sid: 's', sealPub: 'p', idk: null),
      () => sent.future,
    );
    expect(encryption.isBoxOnlyPeer!(8), isTrue);
    expect(encryption.isBoxOnlyPeer!(9), isFalse, reason: 'nobody else is');

    sent.complete();
    await goodbye;
    expect(encryption.isBoxOnlyPeer!(8), isFalse);
  });

  test('logout closes the box; the next account gets its own', () async {
    await connection.connect(1, 'token', 'http://api.test');
    account.serve('socketReady', {'deviceId': 2});
    encryption.onE2EReady!();
    final first = sockets.last;
    connection.disconnect(isLogout: true);
    expect(first.disposed, isTrue);

    await connection.connect(2, 'token', 'http://api.test', immediate: true);
    expect(boxUrls, hasLength(2));
  });

  group('a resume probes the box socket', () {
    const judged = Duration(milliseconds: 100);

    /// A confirmed session whose box connection died in a suspension the
    /// account socket claims to have survived; the resume replaced it.
    Future<({Set<Object?> followed, FakeBoxSocket fresh})> resumed() async {
      await connection.connect(1, 'token', 'http://api.test');
      account.serve('socketReady', {'deviceId': 2});
      encryption.onE2EReady!();
      final suspended = sockets.last..serverConnect('S1');
      await pumpEventQueue();
      final followed = _ridsSubscribedOn([suspended]);
      expect(followed, isNotEmpty, reason: 'the session follows a queue');

      // iOS suspended the page: the box transport died, but socket.io only
      // notices at its ping timeout, so the socket still says connected.
      suspended.lastHeardAt = DateTime.now().subtract(
        const Duration(minutes: 2),
      );
      connection.ensureReconnectIfNeeded();
      await Future<void>.delayed(kBoxResumeGrace + judged);
      await pumpEventQueue();

      expect(suspended.disposed, isTrue);
      expect(sockets.sockets, hasLength(2));
      final fresh = sockets.last;
      expect(fresh.connectCalled, isTrue);
      expect(boxUrls, hasLength(1), reason: 'the box session is kept');
      fresh.serverConnect('S2');
      await pumpEventQueue();
      return (followed: followed, fresh: fresh);
    }

    // Issue #206: the account socket may be as dead as the box one. Mutation:
    // drop the hold from `ensureReconnectIfNeeded`, or the release from
    // `_onServerTime`.
    test(
      'and replaces one that still claims to be connected but has heard no '
      'ping; the new one re-signs the set once the account socket answers',
      () async {
        final (:followed, :fresh) = await resumed();
        expect(_ridsSubscribedOn([fresh]), isEmpty, reason: 'no answer yet');

        account.serve('serverTime', {
          'serverTime': DateTime.now().toUtc().toIso8601String(),
        });
        await pumpEventQueue();
        expect(_ridsSubscribedOn([fresh]), followed);
      },
    );

    test(
      'and a device revoked while suspended re-signs nothing on the new one '
      'and deletes its queues',
      () async {
        final (followed: _, :fresh) = await resumed();

        // The probe heard nothing; the reconnect it forced met the gate.
        account.serve('deviceRevoked', {'deviceId': 2});
        await pumpEventQueue();

        expect(_ridsSubscribedOn([fresh]), isEmpty);
        expect(_deletedOn(fresh), contains(address['rid']));
        expect(fresh.disposed, isTrue);
      },
    );

    test('and keeps one the server pings (decision 76)', () async {
      await connection.connect(1, 'token', 'http://api.test');
      account.serve('socketReady', {'deviceId': 2});
      encryption.onE2EReady!();
      final live = sockets.last..serverConnect('S1');
      await pumpEventQueue();
      live.lastHeardAt = DateTime.now().subtract(const Duration(minutes: 2));

      connection.ensureReconnectIfNeeded();
      // The ping the suspension held back lands once the page runs again.
      live.serverPing();
      await Future<void>.delayed(kBoxResumeGrace + judged);
      await pumpEventQueue();

      expect(live.disposed, isFalse);
      expect(sockets.sockets, hasLength(1));
    });
  });

  test('without a box factory wired nothing is opened', () async {
    final bare = _RecordingConnection(socketService: _AccountSocket())
      ..setProviders(
        encryption: _QuietEncryption(),
        friends: FriendsProvider(),
        conversations: ConversationsProvider(),
        messaging: MessagingProvider(),
      );
    addTearDown(bare.disconnect);
    await bare.connect(1, 'token', 'http://api.test');
    expect(sockets.sockets, isEmpty);
  });

  test(
    'a publish retry still pending at logout never lands on the next '
    "account's socket",
    () async {
      await connection.connect(1, 'token', 'http://api.test');
      account.serve('socketReady', {'deviceId': 2});
      encryption.onE2EReady!();
      sockets.last.serverConnect('S1');
      await pumpEventQueue();
      expect(connection.published, hasLength(1), reason: 'precondition');
      account.serve('requestQueueSet', {
        'success': false,
        'error': 'rate_limited',
        'retryAfterMs': 5,
      });

      connection.disconnect(isLogout: true);
      await connection.connect(2, 'token', 'http://api.test', immediate: true);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await pumpEventQueue();
      expect(
        connection.published,
        hasLength(1),
        reason: "account 1's request sid would be filed under account 2",
      );
    },
  );

  // The code can come on either side of `socketReady`, and each side leaves
  // another half to do: before it the store opens first and E2E starts at the
  // event; after it E2E is ready first and the store opens last. Mutations:
  // drop `_box?.storeOpened()` or `_refreshBoxDeviceLists()` from
  // `_reopenContactStore`.
  for (final early in [true, false]) {
    test(
      'a web vault that booted locked publishes the request queue once the '
      'unlock re-opens the store: the code typed '
      '${early ? 'before' : 'after'} the server was ready',
      () async {
        var locked = true;
        final encryption = _QuietEncryption();
        final lookups = _CountingMessaging();
        final boxes = FakeBoxSockets()..respond = sockets.respond;
        final lockedAccount = _AccountSocket();
        final booted = _RecordingConnection(socketService: lockedAccount)
          ..setProviders(
            encryption: encryption,
            friends: FriendsProvider(),
            conversations: ConversationsProvider(),
            messaging: lookups,
            contactStore: ContactStore(
              open: () async {
                if (locked) {
                  throw const ContentStoreUnavailable(
                    'web-locked',
                    locked: true,
                  );
                }
                return kv;
              },
              lock: <T>(_, action) => action(),
              accepts: (_) => true,
            ),
            boxClient: (baseUrl) =>
                BoxClient(signer: hereSigner, baseUrl: baseUrl, socketFactory: boxes.call),
          );
        addTearDown(() => booted.disconnect(isLogout: true));
        Future<void> unlock() async {
          locked = false;
          await encryption.restoreAfterPasscodeUnlock();
          await pumpEventQueue();
        }

        await booted.connect(1, 'token', 'http://api.test');
        if (early) await unlock();
        lockedAccount.serve('socketReady', {'deviceId': 2});
        await pumpEventQueue();
        // A locked vault parks E2E init, so the box waits for the unlock.
        expect(boxes.sockets, isEmpty);

        encryption.onE2EReady!();
        boxes.last.serverConnect('S1');
        await pumpEventQueue();
        if (!early) {
          expect(booted.published, isEmpty, reason: 'the store is closed');
          final before = lookups.refreshes;
          await unlock();
          expect(lookups.refreshes, before + 1);
        }

        expect(booted.published, [
          {'sid': address['sid'], 'sealPub': isA<String>()},
        ]);
        expect(lookups.refreshes, greaterThan(0));
      },
    );
  }

  // The other way a store opens too late: a slow phone needs more than
  // [ConnectionProvider.kContactStoreOpenBudget], and `connect()` went on
  // without it. What found it closed has to look again, or the chat list says
  // "no chats" and nothing arrives until the next connect. Mutations, one per
  // expectation: drop `hydrateFromStore`, `_refreshBoxDeviceLists` or
  // `_box?.storeOpened()` from the late-open callback in `connect()`.
  test(
    'a store that opens after connect() went on without it: the chats are '
    'listed, the device lists looked up, the request queue published',
    () async {
      await store.open(1);
      await store.update(
        5,
        (_) => const ContactRecord(
          userId: 5,
          username: 'bob',
          tag: '0005',
          state: ContactState.friend,
          legacy: ContactLegacy(conversationId: 10),
        ),
      );
      await store.setSelf(UserModel(id: 1, username: 'alice', tag: '0001'));
      await store.settled;
      final slow = Completer<void>();
      final chats = ConversationsProvider();
      final late = _RecordingConnection(socketService: account)
        ..setProviders(
          encryption: encryption,
          friends: FriendsProvider(),
          conversations: chats,
          messaging: counting,
          contactStore: ContactStore(
            open: () async {
              await slow.future;
              return kv;
            },
            lock: <T>(_, action) => action(),
            accepts: (_) => true,
          ),
          boxClient: (baseUrl) =>
              BoxClient(signer: hereSigner, baseUrl: baseUrl, socketFactory: sockets.call),
        );
      addTearDown(() => late.disconnect(isLogout: true));

      await _connectPastTheStoreBudget(late);
      account.serve('socketReady', {'deviceId': 2});
      encryption.onE2EReady!();
      sockets.last.serverConnect('S1');
      await pumpEventQueue();
      expect(chats.conversations, isEmpty, reason: 'the store is not open yet');
      expect(late.published, isEmpty);
      final lookups = counting.refreshes;

      slow.complete();
      await pumpEventQueue();

      expect(chats.conversations.map((c) => c.id), [10]);
      expect(counting.refreshes, lookups + 1);
      expect(late.published, [
        {'sid': address['sid'], 'sealPub': isA<String>()},
      ]);
    },
  );

  test(
    'the sibling swap is wired: asked once the box, the account socket and '
    'E2E are ready; its answer reaches the session; a change of the OWN '
    "device list asks again, a peer's does not",
    () async {
      final encryption = _QuietEncryption();
      final wired = _RecordingConnection(socketService: account)
        ..setProviders(
          encryption: encryption,
          friends: FriendsProvider(),
          conversations: ConversationsProvider(),
          messaging: MessagingProvider(),
          contactStore: ContactStore(
            open: () async => kv,
            lock: <T>(_, action) => action(),
            accepts: (_) => true,
          ),
          boxClient: (baseUrl) =>
              BoxClient(signer: hereSigner, baseUrl: baseUrl, socketFactory: sockets.call),
        );
      addTearDown(() => wired.disconnect(isLogout: true));
      int asks() =>
          wired.events.where((e) => e == 'getOwnRequestQueues').length;

      await wired.connect(1, 'token', 'http://api.test');
      account.serve('socketReady', {'deviceId': 2});
      await pumpEventQueue();
      expect(asks(), 0, reason: 'E2E is not ready');

      encryption.onE2EReady!();
      sockets.last.serverConnect('S1');
      await pumpEventQueue();
      expect(asks(), 1);

      account.serve('ownRequestQueues', {
        'success': false,
        'error': 'rate_limited',
        'retryAfterMs': 5,
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await pumpEventQueue();
      expect(asks(), 2, reason: 'the answer reached the session');

      account.serve('ownRequestQueues', {
        'success': false,
        'error': 'internal',
      });
      encryption.invalidateDeviceList(42);
      await pumpEventQueue();
      expect(asks(), 2, reason: "a peer's list says nothing about siblings");
      encryption.invalidateDeviceList(1);
      await pumpEventQueue();
      expect(asks(), 3);
    },
  );

  // Issue #205: a device that cannot do E2E duty under its session — the
  // link gate (identity incomplete, stale material) or a server that could
  // not be asked — must not collect messages it can never show.
  group('a device that is not (or no longer) a linked device', () {
    int framesOn(FakeBoxSocket socket, String event) =>
        socket.emitted.where((f) => f.event == event).length;

    // Mutation: start the box in `connect` regardless of E2E.
    test('opens no box while E2E is not ready (the link gate), and opens it '
        'once E2E is', () async {
      await connection.connect(1, 'token', 'http://api.test');
      account.serve('socketReady', {'deviceId': 1});
      await pumpEventQueue();
      expect(
        sockets.sockets,
        isEmpty,
        reason: 'a gated device would subscribe and drain its queues',
      );

      encryption.onE2EReady!();
      await pumpEventQueue();
      expect(sockets.sockets, hasLength(1));
      expect(sockets.last.connectCalled, isTrue);
    });

    test('a reconnect before E2E is ready does not open it either', () async {
      await connection.connect(1, 'token', 'http://api.test');
      await connection.connect(1, 'token', 'http://api.test', immediate: true);
      expect(sockets.sockets, isEmpty);
    });

    // Mutation: drop the retire from `_onOwnDeviceRevoked`.
    test('deviceRevoked deletes every queue this device holds, subscribes '
        'nothing more and closes the box', () async {
      await connection.connect(1, 'token', 'http://api.test');
      account.serve('socketReady', {'deviceId': 2});
      encryption.onE2EReady!();
      final box = sockets.last..serverConnect('S1');
      await pumpEventQueue();
      expect(store.requestQueue, isNotNull, reason: 'the session made one');
      final subscribes = framesOn(box, 'subscribe');

      account.serve('deviceRevoked', {'deviceId': 2});
      await pumpEventQueue();

      expect(_deletedOn(box), contains(address['rid']));
      expect(framesOn(box, 'subscribe'), subscribes);
      expect(box.disposed, isTrue);
    });

    // Mutation: drop `forgetAll` from `retireRevokedDevice`.
    test('deviceRevoked while the box connection is down reconnects it '
        'subscribing no queue, and deletes them', () async {
      await connection.connect(1, 'token', 'http://api.test');
      account.serve('socketReady', {'deviceId': 2});
      encryption.onE2EReady!();
      final first = sockets.last..serverConnect('S1');
      await pumpEventQueue();
      expect(framesOn(first, 'subscribe'), isPositive);
      first.serverDrop();

      account.serve('deviceRevoked', {'deviceId': 2});
      await pumpEventQueue();
      final box = sockets.last;
      expect(box, isNot(same(first)), reason: 'opened again to delete');
      box.serverConnect('S2');
      await pumpEventQueue();

      final resubscribed = [
        for (final f in box.emitted)
          if (f.event == 'subscribe') ...f.frame['subs']! as List<Object?>,
      ];
      expect(resubscribed, isEmpty);
      expect(_deletedOn(box), contains(address['rid']));
      expect(box.disposed, isTrue);
    });

    test('a revoked device that never got E2E opens the box only to delete '
        'its queues, never to subscribe them', () async {
      // A first session left this device's queues in the store.
      await connection.connect(1, 'token', 'http://api.test');
      account.serve('socketReady', {'deviceId': 2});
      encryption.onE2EReady!();
      sockets.last.serverConnect('S1');
      await pumpEventQueue();
      expect(store.requestQueue, isNotNull);
      connection.disconnect(isLogout: true);

      // Signed in again on the link gate; the server says it was revoked.
      encryption.clearAll();
      await connection.connect(1, 'token', 'http://api.test', immediate: true);
      expect(sockets.sockets, hasLength(1), reason: 'the gate opens no box');
      account.serve('deviceRevoked', {'deviceId': 2});
      await pumpEventQueue();
      expect(sockets.sockets, hasLength(2), reason: 'opened only to delete');
      final box = sockets.last..serverConnect('S2');
      await pumpEventQueue();

      expect(_deletedOn(box), contains(address['rid']));
      expect(framesOn(box, 'subscribe'), 0);
      expect(box.disposed, isTrue);
    });

    // Issue #234: revoked while closed, the install starts again online and
    // the boot's refresh answers `Device revoked` — no socket, no session,
    // nothing wired yet. Mutation: drop the retire from
    // `retireRevokedInstall`, or open no store there.
    test('a revoked install that never got a session this launch deletes '
        'its queues from the store, subscribing none', () async {
      // A first launch left this device's queues in the store.
      await connection.connect(1, 'token', 'http://api.test');
      account.serve('socketReady', {'deviceId': 2});
      encryption.onE2EReady!();
      sockets.last.serverConnect('S1');
      await pumpEventQueue();
      expect(store.requestQueue, isNotNull);
      connection.disconnect(isLogout: true);
      await pumpEventQueue();

      // The next launch: a provider nothing was wired into.
      final cold = ConnectionProvider(socketService: _AccountSocket());
      ContactStore? opened;
      unawaited(
        cold.retireRevokedInstall(
          1,
          baseUrl: 'http://api.test',
          store: () => opened = ContactStore(
            open: () async => kv,
            lock: <T>(_, action) => action(),
            accepts: (_) => true,
          ),
          box: (url) => BoxClient(signer: hereSigner, baseUrl: url, socketFactory: sockets.call),
        ),
      );
      await pumpEventQueue();
      final box = sockets.last..serverConnect('S2');
      await pumpEventQueue();

      expect(box.url, 'http://api.test/box');
      expect(_deletedOn(box), contains(address['rid']));
      expect(framesOn(box, 'subscribe'), 0);
      expect(box.disposed, isTrue);
      expect(opened!.isOpen, isFalse, reason: 'closed once done');
    });

    // Review 2026-12-14: the gone-account teardown wipes the keys once its
    // budget runs out; a retire still opening its store must not go on to
    // delete or to write `boxgone_v1` (queue auth keys) after that wipe.
    // Mutation: make `abandonRetire` a no-op.
    test('an abandoned install retire whose store open was still running '
        'deletes nothing and owes nothing', () async {
      await connection.connect(1, 'token', 'http://api.test');
      account.serve('socketReady', {'deviceId': 2});
      encryption.onE2EReady!();
      sockets.last.serverConnect('S1');
      await pumpEventQueue();
      expect(store.requestQueue, isNotNull);
      connection.disconnect(isLogout: true);
      await pumpEventQueue();
      final socketsBefore = sockets.sockets.length;

      final cold = ConnectionProvider(socketService: _AccountSocket());
      final slowOpen = Completer<ContentKv>();
      ContactStore? opened;
      final retiring = cold.retireRevokedInstall(
        1,
        baseUrl: 'http://api.test',
        store: () => opened = ContactStore(
          open: () => slowOpen.future,
          lock: <T>(_, action) => action(),
          accepts: (_) => true,
        ),
        box: (url) => BoxClient(signer: hereSigner, baseUrl: url, socketFactory: sockets.call),
      );
      await pumpEventQueue();

      cold.abandonRetire(1);
      slowOpen.complete(kv);
      await pumpEventQueue();
      for (final socket in sockets.sockets.skip(socketsBefore)) {
        socket.serverConnect('S2');
      }
      await pumpEventQueue();

      for (final socket in sockets.sockets.skip(socketsBefore)) {
        expect(_deletedOn(socket), isEmpty);
      }
      await retiring;
      expect(opened!.isOpen, isFalse);
      expect(
        kv.getString(ContactStore.owedQueueDeletesKey(1)),
        isNull,
        reason: 'no owed row may outlive the wipe that follows',
      );
    });

    // An account deleted elsewhere wipes the keys right after this call. The
    // delete signs with those keys, so the future must end WITH the delete:
    // mutation: return `Future.value()` from the live-box branch.
    test('retiring a live box can be awaited: the future ends only once the '
        'queues are deleted', () async {
      await connection.connect(1, 'token', 'http://api.test');
      account.serve('socketReady', {'deviceId': 2});
      encryption.onE2EReady!();
      final box = sockets.last..serverConnect('S1');
      await pumpEventQueue();
      expect(store.requestQueue, isNotNull);

      var ended = false;
      final retiring = connection
          .retireRevokedInstall(
            1,
            baseUrl: 'http://api.test',
            store: () => throw StateError('a live box needs no store'),
            box: (_) => throw StateError('a live box needs no new client'),
          )
          .then((_) => ended = true);
      expect(ended, isFalse);

      await retiring;
      expect(_deletedOn(box), contains(address['rid']));
    });

    // Mutation: drop the `rehomed` condition in `_onOwnDeviceRevoked`.
    for (final reason in ['reset', 'restored']) {
      test("a $reason eviction of the recovering install's own old id "
          '(rehomed) deletes nothing: another of its tabs holds the same '
          'queues', () async {
        await connection.connect(1, 'token', 'http://api.test');
        account.serve('socketReady', {'deviceId': 2});
        encryption.onE2EReady!();
        final box = sockets.last..serverConnect('S1');
        await pumpEventQueue();

        account.serve('deviceRevoked', {
          'deviceId': 2,
          'reason': reason,
          'rehomed': true,
        });
        await pumpEventQueue();

        expect(_deletedOn(box), isEmpty);
      });

      // Mutation: gate the delete on `reason == null` again.
      test(
        'a $reason eviction of any other device deletes its queues',
        () async {
          await connection.connect(1, 'token', 'http://api.test');
          account.serve('socketReady', {'deviceId': 2});
          encryption.onE2EReady!();
          final box = sockets.last..serverConnect('S1');
          await pumpEventQueue();

          account.serve('deviceRevoked', {
            'deviceId': 2,
            'reason': reason,
            'rehomed': false,
          });
          await pumpEventQueue();

          expect(_deletedOn(box), contains(address['rid']));
        },
      );
    }

    // Mutation: drop the store-owner check from `retireRevokedDevice`.
    test('another account signing in while the delete waits for the box '
        'never loses its queues', () async {
      // Account 1's queues are in the store; account 2's too.
      await connection.connect(2, 'token', 'http://api.test');
      account.serve('socketReady', {'deviceId': 2});
      encryption.onE2EReady!();
      sockets.last.serverConnect('S1');
      await pumpEventQueue();
      expect(store.requestQueue, isNotNull);
      connection.disconnect(isLogout: true);
      encryption.clearAll();
      await connection.connect(1, 'token', 'http://api.test', immediate: true);

      // Account 1 is revoked before its box connects, logs out, and
      // account 2 signs in on the same install at once.
      account.serve('deviceRevoked', {'deviceId': 2});
      await pumpEventQueue();
      final retiring = sockets.last;
      connection.disconnect(isLogout: true);
      await connection.connect(2, 'token', 'http://api.test', immediate: true);
      expect(store.userId, 2);
      retiring.serverConnect('S2');
      await pumpEventQueue();

      expect(_deletedOn(retiring), isEmpty);
      expect(store.requestQueue, isNotNull);
    });

    // Mutation: drop the stored-session check from `_onOwnDeviceRevoked`.
    test('a gate-shaped revoke (no reason) after a sibling tab adopted a '
        'reset session deletes nothing', () async {
      await connection.connect(1, 'token', 'http://api.test');
      account.serve('socketReady', {'deviceId': 2});
      encryption.onE2EReady!();
      final box = sockets.last..serverConnect('S1');
      await pumpEventQueue();

      // Another tab of this install ran the §6.2 reset: the shared session
      // now names its new device; this tab missed the live eviction and
      // reconnects on its old token, which the connect gate refuses.
      storedDeviceId = 7;
      account.serve('deviceRevoked', {'deviceId': 2});
      await pumpEventQueue();

      expect(_deletedOn(box), isEmpty);
      expect(box.disposed, isTrue, reason: 'the box still closes');
    });

    // Issue #208. Mutations: drop the retire from `_startFreshDeviceLife`;
    // close the store before the delete ends; drop `BoxCatchUp.forget`.
    test("a new device life (the link adopt) deletes the old life's queues "
        'from the gate, then closes the store and forgets the catch-up '
        'mark', () async {
      // A first life left this device's queues in the store.
      await connection.connect(1, 'token', 'http://api.test');
      account.serve('socketReady', {'deviceId': 2});
      encryption.onE2EReady!();
      sockets.last.serverConnect('S1');
      await pumpEventQueue();
      expect(store.requestQueue, isNotNull);
      connection.disconnect(isLogout: true);

      // Signed in again on the link gate: no box was started.
      encryption.clearAll();
      await connection.connect(1, 'token', 'http://api.test', immediate: true);
      expect(sockets.sockets, hasLength(1));
      // The first life's catch-up mark, in a row only the encryption layer's
      // store holds.
      final rows = StampAside(await encryption.encryptionService.contentKv)
        ..stamp = '{"v":2,"at":1}';
      encryption.encryptionService.debugSetContentKv(rows);

      final starting = encryption.onFreshDeviceLife!();
      await pumpEventQueue();
      expect(sockets.sockets, hasLength(2), reason: 'opened only to delete');
      final box = sockets.last;
      expect(store.isOpen, isTrue, reason: 'the queue keys are still needed');
      box.serverConnect('S2');
      await starting;

      expect(_deletedOn(box), contains(address['rid']));
      expect(framesOn(box, 'subscribe'), 0);
      expect(store.isOpen, isFalse);
      expect(rows.stamp, isNull);
    });

    // Issue #208. Mutation: drop `onPreviousDeviceLife`'s retire.
    test("an unlinked device's previous life deletes the old life's queues "
        'while still on the gate, before any link, subscribing none', () async {
      FlutterSecureStorage.setMockInitialValues({
        'e2e_1_material_device_v1': '2',
      });
      // A first life, as device 2, left its queues in the store.
      await connection.connect(1, 'token', 'http://api.test');
      account.serve('socketReady', {'deviceId': 2});
      encryption.onE2EReady!();
      sockets.last.serverConnect('S1');
      await pumpEventQueue();
      expect(store.requestQueue, isNotNull);
      connection.disconnect(isLogout: true);

      // Signed in again with the password: the session names device 7.
      storedDeviceId = 7;
      encryption.clearAll();
      await connection.connect(1, 'token', 'http://api.test', immediate: true);
      account.serve('socketReady', {'deviceId': 7});
      await pumpEventQueue();
      expect(sockets.sockets, hasLength(1), reason: 'the gate opens no box');

      await encryption.checkPreviousDeviceLife(1);
      await pumpEventQueue();
      expect(encryption.previousDeviceLife, isTrue, reason: 'precondition');
      expect(sockets.sockets, hasLength(2), reason: 'opened only to delete');
      final box = sockets.last..serverConnect('S2');
      await pumpEventQueue();

      expect(_deletedOn(box), contains(address['rid']));
      expect(framesOn(box, 'subscribe'), 0);
      expect(box.disposed, isTrue);
    });

    // Issue #208 (owner 11-04): a live secondary that signed out and back in
    // was never unlinked; its phrase restore keeps its history, so its
    // queues must outlive the gate. Mutation: drop the
    // `stampedDeviceRevoked` check from `_retirePreviousLifeQueues`.
    test(
      'a live secondary signed back in keeps its queues on the gate',
      () async {
        FlutterSecureStorage.setMockInitialValues({
          'e2e_1_material_device_v1': '2',
        });
        // A first life, as device 2, left its queues in the store.
        await connection.connect(1, 'token', 'http://api.test');
        account.serve('socketReady', {'deviceId': 2});
        encryption.onE2EReady!();
        sockets.last.serverConnect('S1');
        await pumpEventQueue();
        expect(store.requestQueue, isNotNull);
        connection.disconnect(isLogout: true);

        // Signed in again with the password; the list still names device 2.
        encryption
          ..stampRevoked = false
          ..clearAll();
        storedDeviceId = 7;
        await connection.connect(
          1,
          'token',
          'http://api.test',
          immediate: true,
        );
        await encryption.checkPreviousDeviceLife(1);
        account.serve('socketReady', {'deviceId': 7});
        await pumpEventQueue();
        expect(encryption.previousDeviceLife, isTrue, reason: 'precondition');

        expect(
          sockets.sockets,
          hasLength(1),
          reason: 'no box opened to delete',
        );
        expect(store.requestQueue, isNotNull);
      },
    );

    // Issue #208, found driving: the link's reconnect still saw the gate's
    // cached verdict and retired the new life's box, so the re-linked phone
    // took nothing until the app was opened again. Mutation: drop the stamp
    // re-read in front of `_retirePreviousLifeQueues`' take.
    test("the reconnect right after a link keeps the new life's box", () async {
      FlutterSecureStorage.setMockInitialValues({
        'e2e_1_material_device_v1': '2',
      });
      storedDeviceId = 7;
      await connection.connect(1, 'token', 'http://api.test');
      await encryption.checkPreviousDeviceLife(1);
      await pumpEventQueue();
      expect(encryption.previousDeviceLife, isTrue, reason: 'precondition');
      account.serve('socketReady', {'deviceId': 7});
      await pumpEventQueue();
      final retired = sockets.last..serverConnect('S1');
      await pumpEventQueue();
      expect(retired.disposed, isTrue, reason: 'precondition: gate retire');

      // The link adopted device 9: stamp and session agree again, while the
      // provider's verdict is still the gate's until the init re-reads it.
      FlutterSecureStorage.setMockInitialValues({
        'e2e_1_material_device_v1': '9',
      });
      storedDeviceId = 9;
      await connection.connect(1, 'token', 'http://api.test', immediate: true);
      await pumpEventQueue();
      account.serve('socketReady', {'deviceId': 9});
      encryption.onE2EReady!();
      final box = sockets.last..serverConnect('S2');
      await pumpEventQueue();

      expect(identical(box, retired), isFalse);
      expect(box.disposed, isFalse, reason: 'the new life must keep its box');
      expect(_deletedOn(box), isEmpty);
    });
  });

  // Issue #206: a device revoked while it was away hears `deviceRevoked` from
  // the account socket's connect gate, which answers INSTEAD of
  // `socketReady`. Until then the box must re-sign no queue: what it took
  // there would be read into a store that is about to log out, and the
  // queues deleted after. Mutations: drop the hold from `accountLost` or
  // from a new session; drop the release from `accountReady` or from
  // `retireRevokedDevice`; close the box on an account loss again.
  group('the box subscribes only under a session the account socket '
      'confirmed', () {
    /// A first session: confirmed, E2E ready, its queues made.
    Future<FakeBoxSocket> firstSession() async {
      await connection.connect(1, 'token', 'http://api.test');
      account.serve('socketReady', {'deviceId': 2});
      encryption.onE2EReady!();
      final box = sockets.last..serverConnect('S1');
      await pumpEventQueue();
      expect(
        _ridsSubscribedOn([box]),
        contains(address['rid']),
        reason: 'the session follows its request queue',
      );
      return box;
    }

    test('a device revoked while it was away subscribes nothing on its way '
        'back, and deletes its queues', () async {
      final first = await firstSession();
      final opened = sockets.sockets.length;

      // Away: the network went, and both sockets with it.
      account.drop();
      first.serverDrop();
      // Back: the box's own backoff (1 s) runs before any account reconnect.
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      for (final socket in sockets.sockets.skip(opened)) {
        socket.serverConnect('S2');
      }
      await pumpEventQueue();
      expect(
        _ridsSubscribedOn(sockets.sockets.skip(opened)),
        isEmpty,
        reason: "the box's own reconnect waits for the connect gate",
      );
      // Then the account's reconnect.
      final beforeConnect = sockets.sockets.length;
      await connection.connect(1, 'token', 'http://api.test', immediate: true);
      for (final socket in sockets.sockets.skip(beforeConnect)) {
        socket.serverConnect('S3');
      }
      await pumpEventQueue();
      expect(
        _ridsSubscribedOn(sockets.sockets.skip(opened)),
        isEmpty,
        reason: 'the connect gate has not answered yet',
      );

      // The gate answers: revoked.
      account.serve('deviceRevoked', {'deviceId': 2});
      await pumpEventQueue();
      final box = sockets.last..serverConnect('S4');
      await pumpEventQueue();

      expect(_ridsSubscribedOn(sockets.sockets.skip(opened)), isEmpty);
      expect(_deletedOn(box), contains(address['rid']));
      expect(box.disposed, isTrue);
    });

    test(
      'a cold start with E2E ready before the connect gate answers '
      'subscribes nothing; a revoked device then deletes its queues',
      () async {
        await firstSession();
        connection.disconnect(isLogout: true);

        // The next launch: E2E is ready locally before the gate answers.
        await connection.connect(
          1,
          'token',
          'http://api.test',
          immediate: true,
        );
        encryption.onE2EReady!();
        final box = sockets.last..serverConnect('S2');
        await pumpEventQueue();
        expect(_ridsSubscribedOn([box]), isEmpty, reason: 'no gate answer yet');

        account.serve('deviceRevoked', {'deviceId': 2});
        await pumpEventQueue();

        expect(_ridsSubscribedOn([box]), isEmpty);
        expect(_deletedOn(box), contains(address['rid']));
        expect(box.disposed, isTrue);
      },
    );

    test("a live device's box subscribes once the account socket confirms "
        'the session, on a reconnect and on a cold start', () async {
      final first = await firstSession();
      final followed = _ridsSubscribedOn([first]);

      account.drop();
      first.serverDrop();
      await connection.connect(1, 'token', 'http://api.test', immediate: true);
      final back = sockets.last..serverConnect('S2');
      await pumpEventQueue();
      expect(back, isNot(same(first)));
      expect(_ridsSubscribedOn([back]), isEmpty, reason: 'not confirmed yet');
      account.serve('socketReady', {'deviceId': 2});
      await pumpEventQueue();
      expect(_ridsSubscribedOn([back]), followed);

      connection.disconnect(isLogout: true);
      await connection.connect(1, 'token', 'http://api.test', immediate: true);
      encryption.onE2EReady!();
      final cold = sockets.last..serverConnect('S3');
      await pumpEventQueue();
      expect(_ridsSubscribedOn([cold]), isEmpty, reason: 'not confirmed yet');
      account.serve('socketReady', {'deviceId': 2});
      await pumpEventQueue();
      expect(_ridsSubscribedOn([cold]), followed);
    });

    // Decision 76: every reconnect of the box spends `subscribe` frames
    // against the box's per-IP budget, so an account reconnect must not
    // cycle a box connection that stayed up.
    test('an account reconnect keeps a box connection that stayed up, '
        'subscribing nothing again', () async {
      final first = await firstSession();
      final frames = first.emitted.where((f) => f.event == 'subscribe').length;

      account.drop();
      await connection.connect(1, 'token', 'http://api.test', immediate: true);
      account.serve('socketReady', {'deviceId': 2});
      await pumpEventQueue();

      expect(sockets.last, same(first));
      expect(first.disposed, isFalse);
      expect(
        first.emitted.where((f) => f.event == 'subscribe'),
        hasLength(frames),
      );
    });

    /// The box connection dropped while the account socket still claims the
    /// session (it may be as dead), and the box's own backoff brought the
    /// next one up.
    Future<FakeBoxSocket> boxCameBack(FakeBoxSocket first) async {
      final opened = sockets.sockets.length;
      first.serverDrop();
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      expect(sockets.sockets, hasLength(opened + 1), reason: 'the backoff');
      final back = sockets.last..serverConnect('S2');
      await pumpEventQueue();
      return back;
    }

    // Found driving (Android, 11-10): the account socket was a silent dead
    // connection and the box re-signed its set on its own backoff ~20 s
    // before the gate. Mutation: drop `holdOnLoss` from `_lostConnection`,
    // or the release from `_onServerTime`.
    test('a box connection lost under a session that still claims ready '
        're-signs nothing until the server answers on that session', () async {
      final first = await firstSession();
      final followed = _ridsSubscribedOn([first]);

      final asked = account.timeAsks;
      final back = await boxCameBack(first);
      expect(_ridsSubscribedOn([back]), isEmpty, reason: 'not confirmed');
      expect(account.timeAsks, asked + 1, reason: 'the server is asked');

      account.serve('serverTime', {
        'serverTime': DateTime.now().toUtc().toIso8601String(),
      });
      await pumpEventQueue();
      expect(_ridsSubscribedOn([back]), followed);
    });

    test('a box connection that came back on its own, once the server '
        'confirmed the session, sends again what a device is still owed '
        '(E19n), and the chat list hears that its messages come now', () async {
      final first = await firstSession();
      final before = counting.resends;
      final heard = chats.boxConnections;

      final back = await boxCameBack(first);
      expect(counting.resends, before, reason: 'not confirmed yet');
      expect(chats.boxCaughtUp!(), isNull, reason: 'no line yet');

      account.serve('serverTime', {
        'serverTime': DateTime.now().toUtc().toIso8601String(),
      });
      await pumpEventQueue();
      expect(_ridsSubscribedOn([back]), isNotEmpty);
      expect(counting.resends, before + 1);
      expect(chats.boxConnections, heard + 1);
      expect(chats.boxCaughtUp!(), isFalse, reason: 'they may be on their way');
    });

    test('a device revoked while its box connection was down and its account '
        'socket silent re-signs nothing, and deletes its queues', () async {
      final back = await boxCameBack(await firstSession());

      // The probe heard nothing; the reconnect it forced met the gate.
      account.serve('deviceRevoked', {'deviceId': 2});
      await pumpEventQueue();

      expect(_ridsSubscribedOn([back]), isEmpty);
      expect(_deletedOn(back), contains(address['rid']));
      expect(back.disposed, isTrue);
    });

    // Mutation: leave `holdOnLoss` on in `retireRevokedDevice`.
    test('a revoked device whose box drops while it reconnects to delete '
        'still deletes on the next connection', () async {
      final first = await firstSession();
      account.drop();
      first.serverDrop();

      account.serve('deviceRevoked', {'deviceId': 2});
      await pumpEventQueue();
      final failed = sockets.last;
      expect(failed, isNot(same(first)), reason: 'opened to delete');
      failed.serverDrop();
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      final box = sockets.last;
      expect(box, isNot(same(failed)), reason: 'the backoff');
      box.serverConnect('S3');
      await pumpEventQueue();

      expect(_ridsSubscribedOn([box]), isEmpty);
      expect(_deletedOn(box), contains(address['rid']));
    });
  });

  // Program §10 row 54: after a break socket.io brings the account socket back
  // by itself within seconds, past `connect` and its `resume`. The box sat out
  // its own wait, up to 30 s, in which nothing is sent and nothing arrives.
  // Mutation: drop the wake from `BoxSession.accountReady`.
  test('an account socket back on its own opens a box connection that waits '
      'for its next try', () async {
    await connection.connect(1, 'token', 'http://api.test');
    account.serve('socketReady', {'deviceId': 2});
    encryption.onE2EReady!();
    final first = sockets.last..serverConnect('S1');
    await pumpEventQueue();
    account.drop();
    first.serverDrop();
    final opened = sockets.sockets.length;

    // The box's own last `subscribe` is a while ago ([BoxClient.wake]).
    withClock(Clock.fixed(DateTime.now().add(kBoxAskAgain)), () {
      account.serve('socketReady', {'deviceId': 2});
    });
    await pumpEventQueue();

    expect(sockets.sockets, hasLength(opened + 1), reason: 'no wait');
    final back = sockets.last..serverConnect('S2');
    await pumpEventQueue();
    expect(_ridsSubscribedOn([back]), contains(address['rid']));
  });

  // Mutation (MC-08): `_accountReady = true` and `_refreshBoxDeviceLists()`
  // swap places in the `socketReady` handler: the lookup then finds the
  // account not ready and never runs when E2E got there first.
  group('the box device lists are looked up once E2E AND the account socket '
      'are both ready this connect', () {
    test('E2E ready first: nothing until socketReady, then one lookup', () async {
      await connection.connect(1, 'token', 'http://api.test');
      encryption.onE2EReady!();
      await pumpEventQueue();
      expect(counting.refreshes, 0, reason: 'the account socket is not ready');

      account.serve('socketReady', {'deviceId': 2});
      await pumpEventQueue();
      expect(counting.refreshes, 1);
    });

    test('socketReady first: E2E ready then asks for the lookup again', () async {
      await connection.connect(1, 'token', 'http://api.test');
      account.serve('socketReady', {'deviceId': 2});
      await pumpEventQueue();
      final before = counting.refreshes;

      encryption.onE2EReady!();
      await pumpEventQueue();
      expect(counting.refreshes, before + 1);
    });
  });

  // 0.2.80, trap "A chat opened before the socket's first connect ...": a
  // launch with no network opens its chat while `EncryptionService` holds no
  // signed-in user, so the chat reads no stored message; the user is set by
  // the first connect's `initialize`, and only a resume used to read the chat
  // again. Mutation: drop `rereadOpenChat` from the `onE2EReady` hook.
  group('the chat on screen when E2E becomes ready', () {
    const bobChat = 10;
    const bob = ContactRecord(
      userId: 2,
      username: 'bob',
      tag: '0002',
      state: ContactState.friend,
      legacy: ContactLegacy(conversationId: bobChat),
    );
    late EncryptionService service;
    late _ReadingEncryption encryption;
    late ConversationsProvider conversations;
    late MessagingProvider messaging;

    Future<void> signIn(EncryptionService s) => s.initialize(
      1,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );

    Future<void> settle() => pumpEventQueue(times: 200);

    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      // An earlier launch stored a message of Bob's in this chat.
      final earlier = EncryptionService();
      await signIn(earlier);
      await earlier.saveDecryptedContent(
        kFirstLocalMessageId,
        {'content': 'stored hello', 'senderId': 2},
        conversationId: bobChat,
        createdAt: DateTime.now().toUtc().subtract(const Duration(minutes: 1)),
        wire: (senderId: 2, wireId: 'wire-1'),
      );

      // This launch has no network: `service` is not signed in yet.
      service = EncryptionService();
      encryption = _ReadingEncryption(service: service)
        ..storedSessionDeviceId = (() async => storedDeviceId);
      conversations = ConversationsProvider();
      messaging = MessagingProvider()
        ..setEncryptionProvider(encryption)
        ..setConversationsProvider(conversations)
        ..setIncomingMessageSoundEnabledForTest(false);
      store = ContactStore(
        open: () async => kv,
        lock: <T>(_, action) => action(),
        accepts: (_) => true,
      );
      await store.open(1);
      await store.setSelf(UserModel(id: 1, username: 'alice', tag: '0001'));
      await store.update(2, (_) => bob);
      connection = _RecordingConnection(socketService: account)
        ..setProviders(
          encryption: encryption,
          friends: FriendsProvider(),
          conversations: conversations,
          messaging: messaging,
          contactStore: store,
          boxClient: (baseUrl) =>
              BoxClient(signer: hereSigner, baseUrl: baseUrl, socketFactory: sockets.call),
        );
      await connection.connect(1, 'token', 'http://api.test');
      expect(conversations.getConversationById(bobChat), isNotNull);
    });

    /// The chat screen's open, before the first connect's `initialize`.
    Future<void> openOffline() async {
      conversations.openConversation(bobChat);
      messaging.getMessages(bobChat);
      await settle();
      expect(messaging.messages, isEmpty, reason: 'precondition');
    }

    test(
      'shows the stored messages it opened without, with no resume',
      () async {
        await openOffline();

        await signIn(service);
        encryption.onE2EReady!();
        await settle();

        expect(messaging.messages.map((m) => m.content), ['stored hello']);
      },
    );

    test("the chat list's preview of it comes back with no resume", () async {
      expect(
        conversations.lastMessages[bobChat],
        isNull,
        reason: 'precondition',
      );

      await signIn(service);
      encryption.onE2EReady!();
      await settle();

      expect(conversations.lastMessages[bobChat]?.content, 'stored hello');
    });

    // Program §10 row 51: in the wide layout nothing else closes it.
    test('a chat open at the sign-out is not on screen for the next account, '
        'which has the same friend: what comes in it is unread', () async {
      await openOffline();
      connection.disconnect(isLogout: true);
      await settle();
      await connection.connect(8, 'token', 'http://api.test', immediate: true);
      await service.initialize(
        8,
        checkServerIdentity: () async =>
            const ServerIdentityGuard(exists: false),
      );

      encryption.inbound = jsonEncode(
        E2eEnvelope.build(
          'not seen yet',
          msgId: 'wire-8-00001',
          sentAt: DateTime.now().toUtc(),
          ttl: 60,
        ),
      );
      const unseen = kFirstLocalMessageId + 5;
      expect(
        await messaging.consumeBoxEntry(
          BoxInboxEntry(
            rid: 'rid',
            id: 'm1',
            localId: unseen,
            peerUserId: 2,
            senderDeviceId: 1,
            signal: '2:AQID',
            receivedAt: DateTime.now().toUtc(),
            acked: true,
          ),
          bob,
        ),
        isTrue,
      );
      await settle();

      expect(conversations.getUnreadCount(bobChat), 1);
      expect(messaging.messages, isEmpty);
      expect(
        await service.getDecryptedContent(unseen),
        allOf(
          containsPair('content', 'not seen yet'),
          isNot(contains('ttlFrom')),
        ),
        reason: 'its time starts when somebody sees it',
      );
    });

    test(
      'the next connect reads the open chat again without doubling a row',
      () async {
        await openOffline();
        await signIn(service);
        encryption.onE2EReady!();
        await settle();

        encryption.onE2EReady!();
        await settle();

        expect(messaging.messages.map((m) => m.content), ['stored hello']);
      },
    );
  });

  // Decision B (a), review 3 (N18): the app hands the friends our queues
  // again when the account identity was minted while the store is kept: the
  // connect that finds E2E ready and the E2E-ready callback each consume the
  // flag and tell the box.
  group('a minted identity re-announces our queues (decision B a)', () {
    final queueSealed = ContactQueue(
      rid: boxB64(Uint8List(32)..fillRange(0, 32, 0x31)),
      sid: boxB64(Uint8List(32)..fillRange(0, 32, 0x32)),
      nid: boxB64(Uint8List(16)..fillRange(0, 16, 0x33)),
      authPriv: boxB64(Uint8List(64)..fillRange(0, 64, 0x34)),
      sealPriv: boxB64(Uint8List(32)..fillRange(0, 32, 0x35)),
      sealPub: boxB64(Uint8List(32)..fillRange(0, 32, 0x36)),
      ackedBy: const [3],
    );

    /// A friend whose device 3 acknowledged our queue, in the kept store.
    Future<void> keptFriend() async {
      await store.open(1);
      await store.update(
        5,
        (_) => ContactRecord(
          userId: 5,
          username: 'bob',
          tag: '0005',
          state: ContactState.friend,
          queues: [queueSealed],
        ),
      );
    }

    _RecordingConnection wired(EncryptionProvider enc) {
      final conn = _RecordingConnection(socketService: account)
        ..setProviders(
          encryption: enc,
          friends: FriendsProvider(),
          conversations: ConversationsProvider(),
          messaging: MessagingProvider(),
          contactStore: store,
          boxClient: (baseUrl) =>
              BoxClient(signer: hereSigner, baseUrl: baseUrl, socketFactory: sockets.call),
        );
      addTearDown(() => conn.disconnect(isLogout: true));
      return conn;
    }

    test('the E2E-ready callback consumes the flag: the kept queue is handed '
        'again (acknowledgements forgotten)', () async {
      await keptFriend();
      final enc = _QuietEncryption(
        service: EncryptionService()..identityMinted = true,
      )..storedSessionDeviceId = (() async => 2);
      final conn = wired(enc);
      await conn.connect(1, 'token', 'http://api.test');
      account.serve('socketReady', {'deviceId': 2});
      expect(store.byUserId(5)!.queues.first.ackedBy, [3]);

      enc.onE2EReady!();
      await pumpEventQueue(times: 100);

      expect(store.byUserId(5)!.queues.first.ackedBy, isEmpty);
      expect(store.byUserId(5)!.queues.first.sid, queueSealed.sid);
      expect(enc.takeIdentityMinted(), isFalse, reason: 'consumed');
    });

    test('the connect that finds E2E ready consumes the flag too', () async {
      await keptFriend();
      final enc = _ReadyEncryption(
        service: EncryptionService()..identityMinted = true,
      )..storedSessionDeviceId = (() async => 2);
      final conn = wired(enc);

      await conn.connect(1, 'token', 'http://api.test');
      await pumpEventQueue(times: 100);

      expect(store.byUserId(5)!.queues.first.ackedBy, isEmpty);
      expect(enc.takeIdentityMinted(), isFalse, reason: 'consumed');
    });

    test('no identity minted: nothing is forgotten (the one-shot record '
        'flag is the only other writer)', () async {
      await keptFriend();
      // A record this build wrote is already flagged, so only a mint clears.
      final enc = _QuietEncryption(service: EncryptionService())
        ..storedSessionDeviceId = (() async => 2);
      final conn = wired(enc);
      await conn.connect(1, 'token', 'http://api.test');
      account.serve('socketReady', {'deviceId': 2});
      enc.onE2EReady!();
      await pumpEventQueue(times: 100);

      expect(store.byUserId(5)!.queues.first.ackedBy, [3]);
    });
  });
}

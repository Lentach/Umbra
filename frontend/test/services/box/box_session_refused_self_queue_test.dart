import 'dart:typed_data';

import 'package:fireplace/services/box/box_client.dart';
import 'package:fireplace/services/box/box_session.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/box/queue_seal.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/box_fakes.dart';

Uint8List _bytes(int length, int fill) =>
    Uint8List(length)..fillRange(0, length, fill);

/// What the box answers `createQueue` with: a queue that is new each time.
Map<String, Object?> _created(int n) => {
  'ok': true,
  'rid': boxB64(_bytes(32, 0x10 + n * 3)),
  'sid': boxB64(_bytes(32, 0x11 + n * 3)),
  'nid': boxB64(_bytes(16, 0x12 + n * 3)),
};

/// A reconnect whose subscribe refuses this device's own self-queue (the box
/// reaped it, or it was deleted): the session must stop using it and take a
/// replacement, instead of holding the dead queue as its self-queue.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ContactStore store;
  late FakeBoxSockets sockets;
  late BoxSession session;
  final gone = <String>{};
  var created = 0;
  final subscribed = <String>[];

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final kv = await PrefsContentKv.open();
    store = ContactStore(
      open: () async => kv,
      lock: <T>(_, action) => action(),
      accepts: (_) => true,
    );
    await store.open(1);
    gone.clear();
    subscribed.clear();
    created = 0;
    sockets = FakeBoxSockets()
      ..respond = (_, f) => switch (f.event) {
        'createQueue' => _created(created++),
        'subscribe' => {
          'ok': true,
          'refused': [
            for (final s in (f.frame['subs']! as List<Object?>))
              if (gone.contains((s! as Map)['rid']))
                {'rid': (s as Map)['rid'], 'code': 'auth_failed'}
              else
                () {
                  subscribed.add((s as Map)['rid']! as String);
                  return null;
                }(),
          ].nonNulls.toList(),
        },
        _ => {'ok': true},
      };
    session = BoxSession(
      box: BoxClient(signer: hereSigner, baseUrl: 'http://box.test', socketFactory: sockets.call),
      store: store,
      emit: (_, _) {},
      seal: QueueSeal(cipher: PointyGcmSealer(), away: hereAway),
    )..start();
  });

  tearDown(() => session.dispose());

  Future<void> boxUp(String id) async {
    sockets.last.serverConnect(id);
    await pumpEventQueue();
  }

  test('the refused self-queue is replaced by a new one, which is stored '
      'and subscribed — the dead one is not kept', () async {
    await boxUp('S1');
    final dead = store.selfQueue!;
    expect(subscribed, contains(dead.rid));

    gone.add(dead.rid);
    session
      ..close()
      ..resume();
    await pumpEventQueue();
    await boxUp('S2');
    await pumpEventQueue();

    final replacement = store.selfQueue;
    expect(replacement, isNotNull);
    expect(replacement!.rid, isNot(dead.rid), reason: 'the dead queue went');
    expect(subscribed, contains(replacement.rid));
  });
}

import 'dart:typed_data';

import 'package:fireplace/services/box/box_client.dart';
import 'package:fireplace/services/box/box_frame.dart';
import 'package:fireplace/services/box/box_inbox.dart';
import 'package:fireplace/services/box/box_signer.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/box/queue_seal.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/box_fakes.dart';

Uint8List _bytes(int length, int fill) =>
    Uint8List(length)..fillRange(0, length, fill);

/// The order a delivery goes through: JOURNAL it, then ACK it to the box,
/// then READ it. A read queued before the ack answered would decrypt (and
/// advance the Signal ratchet for) a message the box still holds as
/// undelivered; a crash there loses the message from both sides.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final seal = QueueSeal(cipher: PointyGcmSealer(), away: hereAway);
  late ContactStore store;
  late FakeBoxSockets sockets;
  late BoxClient box;
  late BoxInbox inbox;
  late ContactQueue bobQueue;
  final events = <String>[];
  var journalAtAck = -1;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final kv = await PrefsContentKv.open();
    store = ContactStore(
      open: () async => kv,
      lock: <T>(_, action) => action(),
      accepts: (_) => true,
    );
    await store.open(1);
    final auth = const Ed25519BoxSigner().mint();
    final sealKeys = QueueSeal.mintKeyPair();
    bobQueue = ContactQueue(
      rid: boxB64(_bytes(32, 0x10)),
      sid: boxB64(_bytes(32, 0x11)),
      nid: boxB64(_bytes(16, 0x12)),
      authPriv: boxB64(auth.bytes),
      sealPriv: boxB64(sealKeys.privateKey),
      sealPub: boxB64(sealKeys.publicKey),
    );
    await store.update(
      42,
      (_) => ContactRecord(
        userId: 42,
        username: 'bob',
        tag: '0001',
        state: ContactState.friend,
        queues: [bobQueue],
        legacy: const ContactLegacy(conversationId: 900),
      ),
    );
    events.clear();
    journalAtAck = -1;
    // The box does not answer an ack by itself: the test does.
    sockets = FakeBoxSockets()
      ..respond = (_, f) {
        if (f.event == 'ack') {
          events.add('ack sent');
          journalAtAck = store.pendingInbox.length;
          return null;
        }
        return switch (f.event) {
          'subscribe' => {'ok': true, 'refused': <Object>[]},
          _ => {'ok': true},
        };
      };
    box = BoxClient(signer: hereSigner, baseUrl: 'http://box.test', socketFactory: sockets.call)
      ..connect();
    sockets.last.serverConnect('S1');
    await pumpEventQueue();
    inbox = BoxInbox(box: box, store: store, seal: seal)
      ..consumer = (entry) async {
        events.add('read');
        return true;
      }
      ..start();
  });

  tearDown(() {
    inbox.dispose();
    box.dispose();
  });

  Future<void> pushOne() async {
    final body = BoxFrame(
      kind: BoxFrameKind.whisper,
      senderDeviceId: 3,
      signal: Uint8List.fromList(const [1, 2, 3, 4]),
    ).encode();
    final blob = (await seal.seal(boxB64Decode(bobQueue.sealPub, 32)!, body))!;
    sockets.last.push({
      'rid': bobQueue.rid,
      'id': boxB64(_bytes(16, 1)),
      'blob': boxB64(blob),
    });
    await pumpEventQueue();
  }

  test('the journal row is written before the ack goes out, and the read '
      'waits for the ack to be answered', () async {
    await pushOne();

    expect(events, ['ack sent'], reason: 'ack asked, not answered: no read');
    expect(journalAtAck, 1, reason: 'journaled before it was acked');

    sockets.last.emitted.singleWhere((f) => f.event == 'ack').answer({
      'ok': true,
    });
    await pumpEventQueue();
    await inbox.idle;

    expect(events, ['ack sent', 'read']);
    expect(store.pendingInbox, isEmpty, reason: 'read, then consumed');
  });
}

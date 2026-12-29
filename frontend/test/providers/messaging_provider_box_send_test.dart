import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/providers/messaging_provider.dart';
import 'package:fireplace/services/box/box_frame.dart';
import 'package:fireplace/services/box/box_media_fetcher.dart';
import 'package:fireplace/services/box/box_media_store.dart';
import 'package:fireplace/services/box/box_media_url.dart';
import 'package:fireplace/services/box/box_media_frame.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import '../support/box_links.dart';
import '../support/box_send_harness.dart';
import '../support/chat_seed.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late BoxSendHarness h;
  late MessagingProvider provider;
  late ConversationsProvider conversations;
  late ScriptedSendEncryption encryption;
  late ScriptedSendOutbox outbox;
  late List<String> emitted;
  late ReversingMediaCrypto mediaUpload;
  late MemoryBoxMediaStore mediaStore;

  /// The app started again on the same device: a new provider over the
  /// same fakes and the same media store.
  MessagingProvider newProvider() =>
      h.provider = h.newProvider()
        ..boxLinks.wire(
          media: BoxMediaFetcher(
            store: mediaStore,
            download: (id) async => const BoxRefused(BoxCode.notFound),
          ),
        );

  Future<void> setUpWith({int? timer}) async {
    outbox = ScriptedSendOutbox();
    h = await BoxSendHarness.create(
      timer: timer,
      encryption: (store) => encryption = ScriptedSendEncryption(store),
      outbox: outbox,
    );
    conversations = h.conversations;
    mediaUpload = h.crypto;
    emitted = h.emitted;
    mediaStore = MemoryBoxMediaStore();
    provider = h.provider
      ..boxLinks.wire(
        media: BoxMediaFetcher(
          store: mediaStore,
          download: (id) async => const BoxRefused(BoxCode.notFound),
        ),
      );
  }

  setUp(setUpWith);

  Future<void> pump([int turns = 40]) => h.pump(turns);

  /// Bob (2) on devices [live]; every one of [addressed] handed us a queue.
  /// [connected]: the connect's list refresh has run since (E2E ready).
  /// [held]: this device already holds Bob's verified list (kept across
  /// restarts, decision 51); otherwise only the server knows it, and the
  /// connect's refresh looks it up.
  void bob(
    List<int> live, {
    List<int>? addressed,
    List<int> revoked = const [],
    bool connected = true,
    bool held = true,
  }) {
    final list = enrolledList(live, revoked: revoked);
    if (held) {
      encryption.lists[2] = list;
    } else {
      encryption.served[2] = list;
    }
    outbox.addresses[2] = {
      for (final d in addressed ?? live) d: boxAddress(d),
    };
    if (connected) provider.refreshBoxDeviceLists();
  }

  Future<MessageModel> send(String text) async {
    provider.sendMessage(text);
    await pump();
    return provider.messages.last;
  }

  /// The envelope a delivered frame carries.
  Map<String, dynamic> envelopeOf(BoxFrame frame) =>
      jsonDecode(utf8.decode(frame.signal)) as Map<String, dynamic>;

  test(
    'a text to a peer whose every live device has an address goes ONLY over '
    'the box: one frame per device, never a sendMessage (decisions 15-16)',
    () async {
      bob([1, 2]);
      final row = await send('hi over the box');

      expect(emitted, isEmpty);
      expect(
        outbox.delivered.map((d) => d.$1.sid),
        unorderedEquals(['sid-1', 'sid-2']),
      );
      for (final (_, frame) in outbox.delivered) {
        expect(frame.senderDeviceId, 1, reason: 'the sending device');
        expect(frame.kind, BoxFrameKind.preKey);
        final envelope = envelopeOf(frame);
        expect(envelope['content'], 'hi over the box');
        expect(
          envelope['msgId'],
          row.wireId,
          reason: 'one wire id per message',
        );
        expect(envelope['ts'], row.createdAt.millisecondsSinceEpoch);
      }
      expect(isLocalMessageId(row.id), isTrue);
      expect(row.deliveryStatus, MessageDeliveryStatus.sent);
      expect(row.content, 'hi over the box');
      expect(conversations.lastMessages[10]?.id, row.id);
    },
  );

  test(
    'the sent box message is stored under its local id with our wire stamp, '
    'and comes back after a restart as SENT, not delivered',
    () async {
      bob([1]);
      final row = await send('kept');

      final record = await encryption.store.getDecryptedContent(row.id);
      expect(record?['content'], 'kept');
      expect(record?['senderId'], 1);

      provider.dispose();
      provider = newProvider();
      provider.getMessages(10);
      await pump(80);

      final back = provider.messages.singleWhere((m) => m.id == row.id);
      expect(back.content, 'kept');
      expect(back.senderId, 1);
      expect(back.wireId, row.wireId);
      expect(back.deliveryStatus, MessageDeliveryStatus.sent);
    },
  );

  test(
    'a live peer device WITHOUT an address FAILS the whole message — never '
    'split across the box and the server',
    () async {
      bob([1, 2], addressed: [1]);
      final row = await send('mixed');

      expect(outbox.delivered, isEmpty);
      expect(emitted, isEmpty);
      expect(row.deliveryStatus, MessageDeliveryStatus.failed);
      expect(isLocalMessageId(row.id), isFalse);
    },
  );

  ContactOutbound selfQueueOf(int device) => ContactOutbound(
    peerDeviceId: device,
    sid: 'self-$device',
    sealPub: 'self-seal-$device',
    idk: null,
  );

  test(
    'a live device of OUR account with no self-queue address FAILS the '
    'whole message (decision 16): nothing is split, nothing goes to the server',
    () async {
      bob([1]);
      encryption.lists[1] = enrolledList([1, 3, 4]);
      outbox.siblings[3] = selfQueueOf(3);
      final row = await send('siblings');

      expect(outbox.delivered, isEmpty);
      expect(emitted, isEmpty);
      expect(row.deliveryStatus, MessageDeliveryStatus.failed);
    },
  );

  test(
    'every live sibling gets a sent copy in its SELF-queue, encrypted for '
    'that own device, under the same wire id and time, naming the peer '
    'inside E2E; the peer copy names no one; a revoked sibling gets nothing '
    '(E5)',
    () async {
      bob([1, 2]);
      encryption.lists[1] = enrolledList([1, 3, 4], revoked: [5]);
      outbox.siblings.addAll({
        for (final d in [3, 4, 5]) d: selfQueueOf(d),
      });
      final row = await send('to bob, seen on my phone');

      expect(emitted, isEmpty);
      expect(row.deliveryStatus, MessageDeliveryStatus.sent);
      expect(
        outbox.delivered.map((d) => d.$1.sid),
        unorderedEquals(['sid-1', 'sid-2', 'self-3', 'self-4']),
      );
      expect(encryption.encryptCalls, containsAll([(1, 3), (1, 4)]));
      for (final (to, frame) in outbox.delivered) {
        final envelope = envelopeOf(frame);
        expect(frame.senderDeviceId, 1);
        expect(envelope, containsPair('content', 'to bob, seen on my phone'));
        expect(envelope, containsPair('msgId', row.wireId));
        expect(
          envelope,
          containsPair('ts', row.createdAt.millisecondsSinceEpoch),
        );
        if (to.sid.startsWith('self-')) {
          expect(envelope, containsPair('to', 2), reason: to.sid);
        } else {
          expect(envelope, isNot(contains('to')), reason: to.sid);
        }
      }
    },
  );

  /// Where each frame handed to the box went, by sid.
  List<String> sentTo() => [for (final (to, _) in outbox.delivered) to.sid];

  test(
    'a sibling frame the box could not take leaves the row SENT and stored '
    'once, and only that copy is sent again, under the same wire id '
    '(decision 93, E93a)',
    () async {
      bob([1]);
      encryption.lists[1] = enrolledList([1, 3]);
      outbox
        ..siblings[3] = selfQueueOf(3)
        ..refuse.add(3);
      final row = await send('half sent');

      expect(row.deliveryStatus, MessageDeliveryStatus.sent);
      expect(emitted, isEmpty);
      expect(await encryption.store.localMessageRecords(10), hasLength(1));

      outbox
        ..refuse.clear()
        ..delivered.clear();
      provider.refreshBoxDeviceLists();
      await pump();

      expect(sentTo(), ['self-3']);
      expect(envelopeOf(outbox.delivered.single.$2)['msgId'], row.wireId);
      outbox.delivered.clear();
      provider.refreshBoxDeviceLists();
      await pump();
      expect(outbox.delivered, isEmpty, reason: 'taken: owed nothing more');
      expect(await encryption.store.localMessageRecords(10), hasLength(1));
    },
  );

  test(
    'a friend device the box could not take while another took it leaves '
    'the row SENT; only that device is sent it again, same wire id '
    '(decision 93)',
    () async {
      bob([1, 2]);
      outbox.refuse.add(2);
      final row = await send('one of two');

      expect(row.deliveryStatus, MessageDeliveryStatus.sent);
      outbox
        ..refuse.clear()
        ..delivered.clear();
      provider.refreshBoxDeviceLists();
      await pump();

      expect(sentTo(), ['sid-2']);
      expect(envelopeOf(outbox.delivered.single.$2)['msgId'], row.wireId);
      expect(provider.messages.last.deliveryStatus, MessageDeliveryStatus.sent);
      expect(await encryption.store.localMessageRecords(10), hasLength(1));
    },
  );

  test(
    'a friend device whose answer never came, while another took it, is '
    'sent it again with the same wire id, like one that refused (F5)',
    () async {
      bob([1, 2]);
      outbox.unanswered.add(2);
      final row = await send('one of two');

      expect(row.deliveryStatus, MessageDeliveryStatus.sent);
      outbox
        ..unanswered.clear()
        ..delivered.clear();
      provider.refreshBoxDeviceLists();
      await pump();

      expect(sentTo(), ['sid-2']);
      expect(envelopeOf(outbox.delivered.single.$2)['msgId'], row.wireId);
    },
  );

  test(
    'only the friend may be woken: its frames are ordinary, our own '
    "devices' sent copies are quiet — on the first send and on each retry "
    '(decision 91: no card without a message)',
    () async {
      bob([1, 2]);
      encryption.lists[1] = enrolledList([1, 3]);
      outbox
        ..siblings[3] = selfQueueOf(3)
        ..refuse.addAll([2, 3]);
      await send('wake bob only');

      expect(outbox.modes, [
        ('sid-1', null),
        ('sid-2', null),
        ('self-3', BoxSendMode.quiet),
      ]);

      outbox
        ..refuse.clear()
        ..modes.clear();
      provider.refreshBoxDeviceLists();
      await pump();

      expect(
        outbox.modes,
        unorderedEquals([('sid-2', null), ('self-3', BoxSendMode.quiet)]),
      );
    },
  );

  test(
    'a device whose queue is full is owed nothing and paused: nothing is '
    'sealed to it until the probe is due, the wait doubles while it stays '
    'full, and a frame it takes ends the pause (E93a)',
    () async {
      var now = DateTime.now();
      await withClock(Clock(() => now), () async {
        bob([1, 2]);
        encryption.lists[1] = enrolledList([1, 3]);
        outbox
          ..siblings[3] = selfQueueOf(3)
          ..full.addAll([2, 3]);
        final row = await send('phone is off');
        expect(row.deliveryStatus, MessageDeliveryStatus.sent);
        expect(sentTo(), unorderedEquals(['sid-1', 'sid-2', 'self-3']));

        Future<List<String>> after(Duration wait, String text) async {
          now = now.add(wait);
          outbox.delivered.clear();
          encryption.encryptCalls.clear();
          await send(text);
          return sentTo();
        }

        outbox.delivered.clear();
        provider.refreshBoxDeviceLists();
        await pump();
        expect(outbox.delivered, isEmpty, reason: 'a full queue is never owed');

        expect(await after(const Duration(minutes: 59), 'still off'), [
          'sid-1',
        ]);
        expect(
          encryption.encryptCalls,
          isNot(anyOf(contains((1, 3)), contains((2, 2)))),
          reason: 'never sealed: a seal moves its chain on',
        );
        expect(
          await after(const Duration(minutes: 1), 'the probe'),
          unorderedEquals(['sid-1', 'sid-2', 'self-3']),
        );
        expect(
          await after(const Duration(hours: 1, minutes: 59), 'still full'),
          ['sid-1'],
          reason: 'the next probe is two hours after the last',
        );
        outbox.full.clear();
        expect(
          await after(const Duration(minutes: 1), 'back on'),
          unorderedEquals(['sid-1', 'sid-2', 'self-3']),
        );
        expect(
          await after(Duration.zero, 'reads again'),
          unorderedEquals(['sid-1', 'sid-2', 'self-3']),
        );
      });
    },
  );

  test(
    'a frame from a paused device on a queue it holds resumes it at once; '
    'one claiming to be it on the public request queue does not (E93a)',
    () async {
      bob([1, 2]);
      encryption.lists[1] = enrolledList([1, 3]);
      outbox
        ..siblings[3] = selfQueueOf(3)
        ..full.addAll([2, 3]);
      await send('both off');
      outbox.full.clear();

      var n = 0;
      Future<void> hear(
        int user,
        int device, {
        bool self = false,
        bool request = false,
      }) async {
        await provider.consumeBoxEntry(
          BoxInboxEntry(
            rid: 'rid',
            id: 'id-${n++}',
            localId: kFirstLocalMessageId + 900 + n,
            peerUserId: user,
            senderDeviceId: device,
            signal: '3:AAAA',
            receivedAt: DateTime.utc(2026, 10, 5),
            acked: true,
            viaSelfQueue: self,
            viaRequestQueue: request,
          ),
          null,
        );
        await pump();
        outbox.delivered.clear();
      }

      // An own account's frame on the request queue is journaled with
      // neither flag (`BoxInbox._intakeRequest`); a friend's carries
      // `viaRequestQueue`.
      await hear(1, 3);
      await hear(2, 2, request: true);
      await send('not yet');
      expect(sentTo(), ['sid-1'], reason: 'unauthenticated claims');

      await hear(1, 3, self: true);
      await hear(2, 2);
      await send('both read again');
      expect(sentTo(), unorderedEquals(['sid-1', 'sid-2', 'self-3']));
    },
  );

  test(
    'every friend device answering full or failed fails the row, whatever '
    'our own devices took (decision 93)',
    () async {
      bob([1, 2]);
      encryption.lists[1] = enrolledList([1, 3]);
      outbox
        ..siblings[3] = selfQueueOf(3)
        ..refuse.add(1)
        ..full.add(2);
      final row = await send('nobody got it');

      expect(row.deliveryStatus, MessageDeliveryStatus.failed);
      expect(await encryption.store.localMessageRecords(10), isEmpty);
      outbox.delivered.clear();
      provider.refreshBoxDeviceLists();
      await pump();
      expect(outbox.delivered, isEmpty, reason: 'a failed row owes nothing');
    },
  );

  test(
    'a friend whose every device is paused fails the next send with NOTHING '
    'sealed — not to it, not as a sent copy — and nothing delivered; a '
    'retry once the probe is due goes to it (E93a)',
    () async {
      var now = DateTime.now();
      await withClock(Clock(() => now), () async {
        bob([1]);
        encryption.lists[1] = enrolledList([1, 3]);
        outbox
          ..siblings[3] = selfQueueOf(3)
          ..full.add(1);
        expect(
          (await send('fills the pause')).deliveryStatus,
          MessageDeliveryStatus.failed,
        );

        outbox.delivered.clear();
        encryption.encryptCalls.clear();
        final row = await send('while paused');
        expect(row.deliveryStatus, MessageDeliveryStatus.failed);
        expect(encryption.encryptCalls, isEmpty, reason: 'no chain step');
        expect(outbox.delivered, isEmpty);
        expect(emitted, isEmpty);

        now = now.add(const Duration(hours: 1));
        outbox.full.clear();
        await provider.retryFailedMessage(row.tempId!);
        await pump();
        expect(sentTo(), unorderedEquals(['sid-1', 'self-3']));
        expect(
          provider.messages
              .singleWhere((m) => m.tempId == row.tempId)
              .deliveryStatus,
          MessageDeliveryStatus.sent,
        );
      });
    },
  );

  test(
    'a revoked peer device gets nothing, even though it still holds an '
    'address',
    () async {
      bob([1], addressed: [1, 2], revoked: [2]);
      await send('live only');

      expect(outbox.delivered.map((d) => d.$1.peerDeviceId), [1]);
      expect(emitted, isEmpty);
    },
  );

  test(
    'a peer list with no live device is never "sent" to nobody',
    () async {
      bob(const [], addressed: [2], revoked: [2]);
      final row = await send('to whom');

      expect(outbox.delivered, isEmpty);
      expect(emitted, isEmpty);
      expect(row.deliveryStatus, MessageDeliveryStatus.failed);
    },
  );

  test(
    'a covered peer whose list the connect could not verify FAILS the row '
    'with no lookup of its own and nothing delivered; a retry fetches '
    'nothing until the next refresh (decision 21)',
    () async {
      encryption.unverifiable.add(2);
      bob([1], held: false);
      final row = await send('unverified');

      expect(row.deliveryStatus, MessageDeliveryStatus.failed);
      expect(outbox.delivered, isEmpty);
      expect(emitted, isEmpty);
      expect(encryption.forcedFetches, [1, 2], reason: 'the connect only');

      encryption.unverifiable.clear();
      await provider.retryFailedMessage(row.tempId!);
      await pump();
      expect(outbox.delivered, isEmpty, reason: 'a retry fetches nothing');
      expect(encryption.forcedFetches, [1, 2]);

      provider.refreshBoxDeviceLists();
      await provider.retryFailedMessage(row.tempId!);
      await pump();
      expect(outbox.delivered, hasLength(1));
      expect(encryption.forcedFetches, [1, 2, 2]);
    },
  );

  test(
    'a text after a reconnect, before the connect has looked the lists up '
    'again, is refused although the device still holds both lists and the '
    'sessions: the row fails, nothing is delivered, and once the connect has '
    'looked them up the retry goes out (decision 21)',
    () async {
      bob([1, 2]);
      await pump(); // the lists are looked up and the sessions pre-built

      // The account socket reconnects: every lookup of the last connect goes,
      // the held lists and the pre-built sessions stay.
      provider.onConnect(true);
      final row = await send('held, not verified this connect');

      expect(row.deliveryStatus, MessageDeliveryStatus.failed);
      expect(outbox.delivered, isEmpty);
      expect(emitted, isEmpty);

      provider.refreshBoxDeviceLists();
      await provider.retryFailedMessage(row.tempId!);
      await pump();
      expect(outbox.delivered, hasLength(2), reason: 'the control');
    },
  );

  test(
    'a box refusal on EVERY peer device fails the row (retry), stores '
    'nothing, and the retry carries the SAME wire id',
    () async {
      bob([1, 2]);
      outbox.refuse.addAll([1, 2]);
      final failed = await send('try again');

      expect(failed.deliveryStatus, MessageDeliveryStatus.failed);
      expect(emitted, isEmpty);
      final firstWire = envelopeOf(outbox.delivered.first.$2)['msgId'];

      outbox
        ..refuse.clear()
        ..delivered.clear();
      await provider.retryFailedMessage(failed.tempId!);
      await pump();

      final sent = provider.messages.singleWhere(
        (m) => m.content == 'try again',
      );
      expect(sent.deliveryStatus, MessageDeliveryStatus.sent);
      expect(outbox.delivered, hasLength(2));
      for (final (_, frame) in outbox.delivered) {
        expect(envelopeOf(frame)['msgId'], firstWire);
      }
      expect(
        await encryption.store.localMessageRecords(10),
        hasLength(1),
        reason: 'only the attempt that went through is stored',
      );
    },
  );

  test(
    'the retry keeps the wire id across a same-user reconnect — the box is '
    'most often down exactly when the account socket reconnects',
    () async {
      bob([1, 2]);
      outbox.refuse.addAll([1, 2]);
      final failed = await send('after a reconnect');
      final firstWire = envelopeOf(outbox.delivered.first.$2)['msgId'];

      provider
        ..onConnect(true)
        ..refreshBoxDeviceLists();
      outbox
        ..refuse.clear()
        ..delivered.clear();
      await provider.retryFailedMessage(failed.tempId!);
      await pump();

      expect(outbox.delivered, hasLength(2));
      for (final (_, frame) in outbox.delivered) {
        expect(envelopeOf(frame)['msgId'], firstWire);
      }
    },
  );

  test('a same-user reconnect takes back the verdict that the keys '
      'changed', () async {
    bob([1]);
    outbox.refuse.add(1);
    final failed = await send('refused');
    provider.markSendRefusedForIdentityForTest(failed.tempId!);
    expect(provider.sendRefusedForIdentity(failed.tempId), isTrue);

    provider.onConnect(true);
    expect(provider.sendRefusedForIdentity(failed.tempId), isFalse);
  });

  test(
    'a retry whose box route is gone stays failed and never reaches the '
    'server (no sendMessage): device 1 may already hold the message',
    () async {
      bob([1, 2]);
      outbox.refuse.addAll([1, 2]);
      final failed = await send('pinned to the box');

      outbox.addresses[2]!.remove(2);
      await provider.retryFailedMessage(failed.tempId!);
      await pump();

      expect(emitted, isEmpty);
      expect(
        provider.messages
            .singleWhere((m) => m.tempId == failed.tempId)
            .deliveryStatus,
        MessageDeliveryStatus.failed,
      );
    },
  );

  test(
    'a Signal message longer than one frame is refused before ANY device is '
    'sent to — never truncated, never split',
    () async {
      bob([1, 2]);
      encryption.oversize.add(2);
      final row = await send('too long for the box');

      expect(row.deliveryStatus, MessageDeliveryStatus.failed);
      expect(outbox.delivered, isEmpty);
      expect(emitted, isEmpty);
    },
  );

  test(
    'no local id (the store refused) fails before anything goes out',
    () async {
      bob([1]);
      outbox.noLocalId = true;
      final row = await send('nowhere to keep it');

      expect(row.deliveryStatus, MessageDeliveryStatus.failed);
      expect(outbox.delivered, isEmpty);
    },
  );

  /// A fresh provider whose chat opens with an empty server page: box rows
  /// come back only from their records (decision 14).
  Future<void> restart() async {
    provider.dispose();
    provider = newProvider();
    provider.getMessages(10);
    await pump(80);
  }

  test(
    'after a restart, a row brought back from its kept copy and a new send '
    'never share an id: deleting the new one leaves the kept one (release-3 '
    'design §3, one row counter; K30)',
    () async {
      bob([1]);
      outbox.refuse.add(1);
      expect(
        (await send('kept unsent')).deliveryStatus,
        MessageDeliveryStatus.failed,
      );

      await restart();
      final back = provider.messages.singleWhere(
        (m) => m.content == 'kept unsent',
      );
      final fresh = await send('after the restart');

      expect(fresh.id, isNot(back.id));
      provider.deleteMessage(fresh.id, forEveryone: false);
      await pump();
      expect(provider.messages.map((m) => m.content), ['kept unsent']);
    },
  );

  /// Our other device 3, with a self-queue: every box send makes a copy.
  void withSibling() {
    encryption.lists[1] = enrolledList([1, 3]);
    outbox.siblings[3] = selfQueueOf(3);
  }

  test(
    'a text in a chat with a timer goes over the box, its timer in the peer '
    'frame AND the sent copy; our row counts from the send, its record '
    'carries that deadline, and a restart brings both back (E18b, decision '
    '41)',
    () async {
      await setUpWith(timer: 60);
      bob([1]);
      withSibling();
      final row = await send('vanishing');

      expect(emitted, isEmpty);
      expect(
        outbox.delivered.map((d) => d.$1.sid),
        unorderedEquals(['sid-1', 'self-3']),
      );
      for (final (to, frame) in outbox.delivered) {
        expect(envelopeOf(frame), containsPair('ttl', 60), reason: to.sid);
      }
      expect(isLocalMessageId(row.id), isTrue);
      expect(row.disappearAfterSeconds, 60);
      expect(row.expiresAt, row.createdAt.add(const Duration(seconds: 60)));
      final record = await encryption.store.getDecryptedContent(row.id);
      expect(
        record?['_expiresAt'],
        row.expiresAt!.millisecondsSinceEpoch,
        reason: 'the stamp the destruction gate honours',
      );

      await restart();
      final back = provider.messages.singleWhere((m) => m.id == row.id);
      expect(back.disappearAfterSeconds, 60);
      expect(back.expiresAt, row.expiresAt);
    },
  );

  MessageModel quotable(int id, {String? wireId, int senderId = 2}) =>
      MessageModel(
        id: id,
        content: 'the original words',
        senderId: senderId,
        senderUsername: senderId == 2 ? 'bob' : 'alice',
        conversationId: 10,
        // Of today: a disappearing one that nobody read is gone after a day,
        // and a message that is gone is quoted no more.
        createdAt: DateTime.now().subtract(const Duration(minutes: 5)),
        wireId: wireId,
      );

  group('an own message that never went out, deleted (#479)', () {
    /// 'my secret', red here.
    Future<MessageModel> red() async {
      bob([1]);
      await pump();
      outbox.refuse.add(1);
      provider.sendMessage('my secret');
      await pump();
      return provider.messages.single;
    }

    String sentWords() => [
      for (final (_, frame) in outbox.delivered) utf8.decode(frame.signal),
    ].join();

    test('no longer stands over the message being written, and its words go '
        'with no reply', () async {
      final target = await red();
      provider
        ..setReplyingTo(target)
        ..deleteMessage(target.id, forEveryone: false);
      expect(provider.replyingToMessage, isNull);

      outbox
        ..refuse.clear()
        ..delivered.clear();
      provider.sendMessage('an answer');
      await pump();
      expect(sentWords(), allOf(contains('an answer'), isNot(contains('secret'))));
    });

    test('picked before its chat was closed and opened again: no longer stands '
        'over the message being written either', () async {
      final picked = await red();
      provider
        ..setReplyingTo(picked)
        ..clearMessages()
        ..getMessages(10);
      await pump();
      final target = provider.messages.single;
      expect(target.id, isNot(picked.id));
      expect(provider.replyingToMessage, isNotNull);

      provider.deleteMessage(target.id, forEveryone: false);
      expect(provider.replyingToMessage, isNull);
    });

    test('picked while it was on its way, deleted once it was sent: no longer '
        'stands over the message being written', () async {
      bob([1]);
      await pump();
      final answer = outbox.hold = Completer<void>();
      provider.sendMessage('my secret');
      await pump();
      final picked = provider.messages.single;
      expect(picked.id, isNegative);
      provider.setReplyingTo(picked);
      outbox.hold = null;
      answer.complete();
      await pump();
      final sent = provider.messages.single;
      expect(sent.id, isPositive);
      expect(provider.replyingToMessage, isNotNull);

      provider.deleteMessage(sent.id, forEveryone: false);
      await pump();
      expect(provider.replyingToMessage, isNull);
    });

    test('its words go with no reply that waited for it, and leave it here', () async {
      final target = await red();
      provider
        ..setReplyingTo(target)
        ..sendMessage('an answer');
      await pump();
      final reply = provider.messages.last;
      expect(reply.replyTo?.content, 'my secret');

      provider.deleteMessage(target.id, forEveryone: false);
      await pump();
      expect(provider.messages.single.replyTo?.content, isEmpty);
      outbox
        ..refuse.clear()
        ..delivered.clear();
      await provider.retryFailedMessage(reply.tempId!);
      await pump();
      expect(sentWords(), allOf(contains('an answer'), isNot(contains('secret'))));
      expect(
        '${await encryption.store.localMessageRecords(10)}',
        isNot(contains('secret')),
      );
    });

    test('a reply names it, so that deleting it for everyone later takes its '
        'words out of the reply', () async {
      final target = await red();
      provider.setReplyingTo(target);
      outbox.refuse.clear();
      provider.sendMessage('an answer');
      await pump();
      await provider.retryFailedMessage(target.tempId!);
      await pump();
      final sent = provider.messages.singleWhere((m) => m.content == 'my secret');
      final reply = provider.messages.singleWhere((m) => m.content == 'an answer');
      expect(reply.replyTo?.wireId, sent.wireId);
      expect(sent.wireId, isNotNull);
    });

    test('that never got a route is named by its own wire id after a reconnect '
        'too: its words go with no reply', () async {
      bob([1]);
      await pump();
      encryption.unverifiable.add(2);
      provider
        ..onConnect(true)
        ..refreshBoxDeviceLists()
        ..sendMessage('my secret');
      await pump();
      expect(outbox.delivered, isEmpty);

      // The other app and back: the line is looked for again.
      provider
        ..onConnect(true)
        ..refreshBoxDeviceLists();
      await pump();
      provider
        ..setReplyingTo(provider.messages.single)
        ..sendMessage('an answer');
      await pump();

      encryption.unverifiable.clear();
      provider
        ..onConnect(true)
        ..refreshBoxDeviceLists()
        ..clearMessages()
        ..getMessages(10);
      await pump();
      final [target, reply] = provider.messages;
      provider.deleteMessage(target.id, forEveryone: false);
      await pump();
      await provider.retryFailedMessage(reply.tempId!);
      await pump();
      expect(sentWords(), allOf(contains('an answer'), isNot(contains('secret'))));
    });

    test('leaves the chat list as well: the newest one left stands there', () async {
      bob([1]);
      await pump();
      provider.sendMessage('the one before');
      await pump();
      provider.sendMessage('first');
      await pump();
      final first = provider.messages.last;
      outbox.refuse.add(1);
      provider.sendMessage('my secret');
      await pump();
      final secret = provider.messages.last;
      provider.deleteMessage(first.id, forEveryone: false);
      await pump();
      expect(conversations.lastMessages[10]?.content, 'my secret');

      provider.deleteMessage(secret.id, forEveryone: false);
      await pump();
      expect(conversations.lastMessages[10]?.content, 'the one before');
    });

    test('a voice note leaves the chat list as well (#496)', () async {
      bob([1]);
      await pump();
      provider.sendMessage('first');
      await pump();
      outbox.refuse.add(1);
      await provider.sendVoiceMessage(
        recipientId: 2,
        duration: 3,
        localAudioBytes: [1, 2, 3],
      );
      await pump();
      final voice = provider.messages.last;
      expect(conversations.lastMessages[10]?.messageType, MessageType.voice);

      provider.deleteMessage(voice.id, forEveryone: false);
      await pump();
      expect(conversations.lastMessages[10]?.content, 'first');
    });
  });

  test('a reply that did not go out forgets the words of a message deleted '
      'here (#479)', () async {
    bob([1]);
    await pump();
    final original = quotable(kFirstLocalMessageId + 5, wireId: 'wire-00000005');
    provider
      ..seedMessagesForTest(10, [original])
      ..setReplyingTo(original);
    outbox.refuse.add(1);
    provider.sendMessage('an answer');
    await pump();
    expect('${await encryption.store.boxUnsent(1, 10)}', contains('original words'));

    provider.deleteMessage(original.id, forEveryone: false);
    await pump();

    expect(
      '${await encryption.store.boxUnsent(1, 10)}',
      allOf(contains('an answer'), isNot(contains('original words'))),
    );
  });

  test(
    'a reply goes over the box quoting the original by wire id and sender, '
    'with its type and snippet, in the peer frame AND the sent copy — never '
    'a server id; a restart brings the quote back (E18a)',
    () async {
      bob([1]);
      withSibling();
      final original = await send('the original words');
      outbox.delivered.clear();
      provider.setReplyingTo(original);
      final reply = await send('re: that');

      expect(emitted, isEmpty);
      expect(outbox.delivered, hasLength(2));
      for (final (to, frame) in outbox.delivered) {
        expect(envelopeOf(frame)['re'], {
          'w': original.wireId,
          's': 1,
          'k': 'TEXT',
          'x': 'the original words',
        }, reason: to.sid);
      }
      expect(isLocalMessageId(reply.id), isTrue);
      expect(reply.deliveryStatus, MessageDeliveryStatus.sent);
      expect(reply.replyTo?.id, original.id);
      expect(reply.replyTo?.wireId, original.wireId);
      expect(reply.replyTo?.senderId, 1);

      await restart();
      final back = provider.messages.singleWhere((m) => m.id == reply.id);
      expect(back.replyTo?.id, original.id);
      expect(back.replyTo?.content, 'the original words');
      expect(back.replyTo?.wireId, original.wireId);
      expect(back.replyTo?.senderId, 1);
      expect(back.replyTo?.messageType, MessageType.text);
    },
  );

  test(
    'a reply to a message with no wire id (older than PR2.1) sends the '
    'snippet alone, a non-text original its type and no snippet',
    () async {
      bob([1]);
      provider.setReplyingTo(quotable(5));
      await send('re: old');
      expect(envelopeOf(outbox.delivered.single.$2)['re'], {
        's': 2,
        'k': 'TEXT',
        'x': 'the original words',
      });

      outbox.delivered.clear();
      provider.setReplyingTo(
        quotable(6, wireId: 'wire-00000006').copyWith(
          messageType: MessageType.ping,
          content: '',
        ),
      );
      await send('re: ping');
      expect(envelopeOf(outbox.delivered.single.$2)['re'], {
        'w': 'wire-00000006',
        's': 2,
        'k': 'PING',
        'x': '',
      });
    },
  );

  test(
    'a reply to a message that itself disappears sends NO snippet of it — '
    'only its wire id, sender and type — and keeps none on OUR side either: '
    'the sent row and its record carry the quote the wire carried, and a '
    'restart brings back no words (E18a)',
    () async {
      bob([1]);
      final timed = quotable(5, wireId: 'wire-00000005');
      final replies = <MessageModel>[];
      for (final quoted in [
        timed.copyWith(disappearAfterSeconds: 60),
        timed.copyWith(expiresAt: DateTime.now().add(const Duration(hours: 1))),
      ]) {
        outbox.delivered.clear();
        provider.setReplyingTo(quoted);
        final reply = await send('re: fleeting');
        replies.add(reply);
        expect(envelopeOf(outbox.delivered.single.$2)['re'], {
          'w': 'wire-00000005',
          's': 2,
          'k': 'TEXT',
          'x': '',
        });
        expect(reply.replyTo?.content, isEmpty);
        final record = await encryption.store.getDecryptedContent(reply.id);
        expect(record?['replyTo'], containsPair('content', ''));
      }

      await restart();
      for (final reply in replies) {
        final back = provider.messages.singleWhere((m) => m.id == reply.id);
        expect(back.replyTo?.content, isEmpty);
        expect(back.replyTo?.wireId, 'wire-00000005');
        expect(back.replyTo?.senderId, 2);
        expect(back.replyTo?.quotedDisappears, isTrue);
      }
    },
  );

  test(
    'a failed box reply is retried with the quote rebuilt from its row',
    () async {
      bob([1]);
      outbox.refuse.add(1);
      provider.setReplyingTo(quotable(5, wireId: 'wire-00000005'));
      final failed = await send('re: again');
      expect(failed.deliveryStatus, MessageDeliveryStatus.failed);

      outbox
        ..refuse.clear()
        ..delivered.clear();
      await provider.retryFailedMessage(failed.tempId!);
      await pump();

      expect(outbox.delivered, hasLength(1));
      expect(
        envelopeOf(outbox.delivered.single.$2)['re'],
        containsPair('w', 'wire-00000005'),
      );
      expect(emitted, isEmpty);
    },
  );

  test(
    'a reply to a peer the box does not cover FAILS: no frame, nothing on '
    'the socket',
    () async {
      bob([1, 2], addressed: [1]);
      provider.setReplyingTo(quotable(5, wireId: 'wire-00000005'));
      final row = await send('re: no route');

      expect(outbox.delivered, isEmpty);
      expect(emitted, isEmpty);
      expect(row.deliveryStatus, MessageDeliveryStatus.failed);
    },
  );

  test(
    'a reply naming a message this device holds no preview of fails: the '
    'box would have nothing to quote',
    () async {
      bob([1]);
      provider.sendMessage('re: that', replyToMessageId: 5);
      await pump();

      expect(outbox.delivered, isEmpty);
      expect(emitted, isEmpty);
      expect(
        provider.messages.last.deliveryStatus,
        MessageDeliveryStatus.failed,
      );
    },
  );

  test(
    'a send while the connect is still verifying the peer waits for that '
    'lookup and makes none of its own (decision 21)',
    () async {
      final hold = encryption.fetchHold = Completer<void>();
      bob([1], held: false);
      provider.sendMessage('early');
      await pump();
      expect(outbox.delivered, isEmpty);
      expect(
        provider.messages.last.deliveryStatus,
        MessageDeliveryStatus.sending,
      );

      hold.complete();
      await pump();
      expect(outbox.delivered, hasLength(1));
      expect(encryption.forcedFetches, [1, 2]);
    },
  );

  test(
    'a covered peer no connect has verified yet fails the row: no lookup, no '
    'sendMessage',
    () async {
      bob([1], connected: false);
      final row = await send('too soon');

      expect(row.deliveryStatus, MessageDeliveryStatus.failed);
      expect(encryption.forcedFetches, isEmpty);
      expect(outbox.delivered, isEmpty);
      expect(emitted, isEmpty);
    },
  );

  test(
    'a held peer list is never re-verified by a send or by a reconnect '
    '(decision 51): only our own list is looked up per connect, so the '
    'server never learns which friends a connect covers; a device linked '
    'since is announced by its own handoff, not found here',
    () async {
      bob([1]);
      await pump();
      encryption.served[2] = enrolledList([1, 2]);
      await send('one');
      await send('two');
      expect(encryption.forcedFetches, [1]);
      expect(outbox.delivered, hasLength(2));

      provider
        ..onConnect(true)
        ..refreshBoxDeviceLists();
      await send('three');
      expect(encryption.forcedFetches, [1, 1]);
      expect(outbox.delivered, hasLength(3));
      expect(emitted, isEmpty);
    },
  );

  test(
    'a peer device the held list stops naming live — an announcement moved '
    'it (E50e) — gets nothing from the next send, with no lookup',
    () async {
      bob([1, 2]);
      await send('both');
      expect(outbox.delivered, hasLength(2));

      encryption.lists[2] = enrolledList([1], revoked: [2]);
      outbox.delivered.clear();
      await send('only one');
      expect([for (final (to, _) in outbox.delivered) to.peerDeviceId], [1]);
      expect(encryption.forcedFetches, [1]);
    },
  );

  test(
    'a peer list the E2E layer dropped is looked up again by the refresh, '
    'not by the send',
    () async {
      bob([1]);
      await pump();
      encryption.lists.remove(2);
      encryption.served[2] = enrolledList([1]);
      provider.onDeviceListInvalidated(2);
      await send('after a rebuild request');

      expect(outbox.delivered, hasLength(1));
      expect(encryption.forcedFetches, [1, 2]);
    },
  );

  test(
    'a peer list gone from the cache fails the send rather than fetch it',
    () async {
      bob([1]);
      await pump();
      encryption.lists.remove(2);
      final row = await send('no list');

      expect(row.deliveryStatus, MessageDeliveryStatus.failed);
      expect(encryption.fetches, [1, 2]);
      expect(emitted, isEmpty);
    },
  );

  test(
    'our OWN list is looked up by the connect too and never by a send — a '
    'lookup timed by the send names the sender at the moment of the box '
    'frame',
    () async {
      bob([1]);
      await pump();
      encryption.fetches.clear();
      await send('one');
      await send('two');

      expect(outbox.delivered, hasLength(2));
      expect(encryption.fetches, isEmpty);
    },
  );

  test(
    'an account the box covers no peer of looks nothing up at connect — '
    'not even its own list',
    () async {
      bob([1], addressed: []);
      await pump();
      expect(encryption.forcedFetches, isEmpty);
    },
  );

  test(
    "a send waits for our own list's lookup as well as the peer's",
    () async {
      final own = encryption.holdFor[1] = Completer<void>();
      bob([1]);
      provider.sendMessage('mine first');
      await pump();
      expect(outbox.delivered, isEmpty);
      expect(
        provider.messages.last.deliveryStatus,
        MessageDeliveryStatus.sending,
      );

      own.complete();
      await pump();
      expect(outbox.delivered, hasLength(1));
    },
  );

  test(
    'our own list dropped since the connect (deviceListChanged) is looked '
    'up again by the refresh; with none held the send fails, never fetches',
    () async {
      bob([1]);
      await pump();
      encryption.lists.remove(1);
      final row = await send('own list gone');
      expect(row.deliveryStatus, MessageDeliveryStatus.failed);
      expect(encryption.fetches, [1, 2]);

      provider.onDeviceListInvalidated(1);
      await send('own list back');
      expect(outbox.delivered, hasLength(1));
      expect(encryption.forcedFetches, [1, 1]);
    },
  );

  test(
    'a send refused before any frame went out whose route is gone at the '
    'retry stays failed: nothing reaches the server',
    () async {
      bob([1, 2]);
      encryption.oversize.add(2);
      final failed = await send('nothing left the device');

      encryption.oversize.clear();
      outbox.addresses[2]!.remove(2);
      await provider.retryFailedMessage(failed.tempId!);
      await pump();

      expect(outbox.delivered, isEmpty);
      expect(emitted, isEmpty);
      expect(
        provider.messages.last.deliveryStatus,
        MessageDeliveryStatus.failed,
      );
    },
  );

  test(
    'a TEXT that carries a mediaUrl is not sent — the box envelope would '
    'drop the media silently',
    () async {
      bob([1]);
      await provider.encryptAndSendForTest(
        recipientId: 2,
        content: 'with media',
        tempId: 'temp_text_media',
        mediaUrl: '/media/x.bin',
      );
      await pump();

      expect(outbox.delivered, isEmpty);
      expect(emitted, isEmpty);
    },
  );

  test('a media row whose attachment is not on the box is not sent', () async {
    bob([1]);
    await provider.encryptAndSendForTest(
      recipientId: 2,
      content: '',
      tempId: 'temp_img',
      messageType: 'IMAGE',
      mediaUrl: '/media/x.bin',
    );
    await pump();

    expect(outbox.delivered, isEmpty);
    expect(emitted, isEmpty);
  });

  test(
    'a ping goes over the box like a text, typed PING in the peer frame AND '
    'the sent copy, and comes back after a restart as a ping that fires '
    'nothing (decision 43)',
    () async {
      await setUpWith(timer: 30);
      bob([1]);
      withSibling();
      provider.sendPing(2);
      await pump();

      expect(emitted, isEmpty);
      expect(outbox.delivered, hasLength(2));
      for (final (to, frame) in outbox.delivered) {
        final envelope = envelopeOf(frame);
        expect(envelope, containsPair('messageType', 'PING'), reason: to.sid);
        expect(envelope, containsPair('ttl', 30), reason: to.sid);
      }
      final row = provider.messages.single;
      expect(isLocalMessageId(row.id), isTrue);
      expect(row.messageType, MessageType.ping);
      expect(row.deliveryStatus, MessageDeliveryStatus.sent);

      await restart();
      final back = provider.messages.singleWhere((m) => m.id == row.id);
      expect(back.messageType, MessageType.ping);
      expect(back.content, isEmpty);
      expect(provider.showPingEffect, isFalse);
    },
  );

  test(
    'a failed box text, ping or reply is retried under its OWN timer, not '
    "the chat's timer changed since: the retry reuses the wire id, so a "
    'device already holding the message keeps what it has (E18b)',
    () async {
      await setUpWith(timer: 30);
      bob([1, 2]);
      outbox.refuse.addAll([1, 2]);
      final text = await send('first try');
      provider.sendPing(2);
      await pump();
      final ping = provider.messages.last;
      provider.setReplyingTo(quotable(5, wireId: 'wire-00000005'));
      final reply = await send('re: first try');
      for (final row in [text, ping, reply]) {
        expect(row.deliveryStatus, MessageDeliveryStatus.failed);
      }

      seedConversations(conversations, [boxSendConversation(timer: 3600)]);
      outbox.refuse.clear();
      for (final row in [text, ping, reply]) {
        outbox.delivered.clear();
        await provider.retryFailedMessage(row.tempId!);
        await pump();
        expect(outbox.delivered, hasLength(2), reason: row.tempId);
        for (final (_, frame) in outbox.delivered) {
          expect(
            envelopeOf(frame),
            containsPair('ttl', 30),
            reason: row.tempId,
          );
        }
      }
    },
  );

  test(
    'the connect pre-builds a session for exactly the box-covered live '
    'devices with no usable one — never a device that has one, an '
    'unaddressed or revoked device, or this device (decision 38)',
    () async {
      encryption
        ..sessions.addAll({(2, 1), (2, 4), (1, 3)})
        ..markSessionRebuild(2, deviceId: 4)
        ..lists[1] = enrolledList([1, 3, 4, 6], revoked: [7]);
      outbox.siblings.addAll({
        for (final d in [3, 4, 7]) d: selfQueueOf(d),
      });
      bob([1, 2, 3, 4], addressed: [1, 2, 4, 5], revoked: [5]);
      await pump();

      expect(
        encryption.bundleFetches,
        unorderedEquals([(2, 2), (2, 4), (1, 4)]),
      );
    },
  );

  test(
    "a send waits for the connect's pre-build and then fetches nothing: "
    'every bundle fetch lines up with the connect, none with the send',
    () async {
      final build = encryption.buildHold[(2, 2)] = Completer<void>();
      bob([1, 2]);
      await pump();
      expect(encryption.bundleFetches, [(2, 1), (2, 2)]);

      provider.sendMessage('after the pre-build');
      await pump();
      expect(outbox.delivered, isEmpty);
      expect(
        provider.messages.last.deliveryStatus,
        MessageDeliveryStatus.sending,
      );

      build.complete();
      await pump();
      expect(outbox.delivered, hasLength(2));
      expect(provider.messages.last.deliveryStatus, MessageDeliveryStatus.sent);
      expect(encryption.bundleFetches, [(2, 1), (2, 2)]);
    },
  );

  test(
    'a box send to a device whose session is gone FAILS the row and fetches '
    'no bundle; the next connect pre-builds it and the retry goes through '
    '(E38b)',
    () async {
      bob([1, 2]);
      await pump();
      encryption.sessions.remove((2, 2));
      final row = await send('no session');

      expect(row.deliveryStatus, MessageDeliveryStatus.failed);
      expect(outbox.delivered, isEmpty);
      expect(emitted, isEmpty);
      expect(encryption.bundleFetches, [
        (2, 1),
        (2, 2),
      ], reason: 'connect only');

      provider
        ..onConnect(true)
        ..refreshBoxDeviceLists();
      await pump();
      expect(encryption.bundleFetches, [(2, 1), (2, 2), (2, 2)]);

      await provider.retryFailedMessage(row.tempId!);
      await pump();
      expect(outbox.delivered, hasLength(2));
      expect(
        provider.messages
            .singleWhere((m) => m.tempId == row.tempId)
            .deliveryStatus,
        MessageDeliveryStatus.sent,
      );
      expect(encryption.bundleFetches, [(2, 1), (2, 2), (2, 2)]);
    },
  );

  test(
    'a session with a rebuild pending is not usable: the send fails and '
    'fetches nothing',
    () async {
      bob([1]);
      await pump();
      encryption.markSessionRebuild(2);
      final row = await send('stale session');

      expect(row.deliveryStatus, MessageDeliveryStatus.failed);
      expect(outbox.delivered, isEmpty);
      expect(emitted, isEmpty);
      expect(encryption.bundleFetches, [(2, 1)]);
    },
  );

  test(
    "a peer's rebuild request re-runs the pre-build on receipt, so the next "
    'send rides the rebuilt session and fetches nothing',
    () async {
      encryption.onDeviceListInvalidated = provider.onDeviceListInvalidated;
      bob([1]);
      await pump();

      encryption.onSessionRebuildNeeded({'fromUserId': 2});
      await pump();
      expect(encryption.bundleFetches, [(2, 1), (2, 1)]);

      final row = await send('after the rebuild');
      expect(row.deliveryStatus, MessageDeliveryStatus.sent);
      expect(encryption.bundleFetches, [(2, 1), (2, 1)]);
    },
  );

  test(
    'a pre-build that failed fails the send (nothing delivered, never a '
    'fetch of its own), and so does a retry before the next pass; the pass '
    'builds it and the retry goes through',
    () async {
      encryption.unbuildable.add((2, 1));
      bob([1]);
      final row = await send('no bundle yet');

      expect(row.deliveryStatus, MessageDeliveryStatus.failed);
      expect(emitted, isEmpty);
      expect(encryption.bundleFetches, [(2, 1)]);

      encryption.unbuildable.clear();
      await provider.retryFailedMessage(row.tempId!);
      await pump();
      expect(outbox.delivered, isEmpty);
      expect(encryption.bundleFetches, [(2, 1)], reason: 'a retry is a send');

      provider.refreshBoxDeviceLists();
      await provider.retryFailedMessage(row.tempId!);
      await pump();
      expect(outbox.delivered, hasLength(1));
      expect(encryption.bundleFetches, [(2, 1), (2, 1)]);
    },
  );

  group('item 3 / media wiring: attachments over the box', () {
    final photo = List<int>.generate(5000, (i) => i % 251);
    final key1 = base64Encode(List.filled(32, 1));
    final iv1 = base64Encode(List.filled(12, 1));

    MessageModel rowOf(MessageType type) =>
        provider.messages.lastWhere((m) => m.messageType == type);

    Future<bool> sendImage() async {
      // Distinct tempIds (`temp_<ms>_<user>`) between sends.
      await Future<void>.delayed(const Duration(milliseconds: 2));
      final ok = await provider.sendImageMessage(
        XFile.fromData(Uint8List.fromList(photo), name: 'a.jpg'),
        2,
      );
      await pump();
      return ok;
    }

    test(
      'delete-for-everyone of our own attachment deletes its box file with '
      'the secret the upload returned, and that secret is in no frame to a '
      'peer or a sibling (plan D3)',
      () async {
        bob([1, 2]);
        withSibling();
        expect(await sendImage(), isTrue);
        final row = rowOf(MessageType.image);
        final secret = Uint8List(32)..fillRange(0, 32, 0x5a + 1);
        expect(boxB64(secret), isNotEmpty);
        outbox.delivered.clear();

        provider.deleteMessage(row.id, forEveryone: true);
        await pump();

        expect(outbox.deletes, hasLength(1));
        expect(boxB64(outbox.deletes.single.$1), outbox.media.keys.single);
        expect(outbox.deletes.single.$2, secret);
        // The upload's frames are gone from `delivered`; the delete frames
        // (and every earlier frame, re-read below) never hold the secret.
        for (final (_, frame) in outbox.delivered) {
          expect(
            jsonEncode(envelopeOf(frame)),
            isNot(contains(boxB64(secret))),
          );
        }
        expect(provider.messages.where((m) => m.id == row.id), isEmpty);
      },
    );

    test(
      'the local delete-for-everyone is applied even when the box delete '
      'never completes (plan D3)',
      () async {
        bob([1]);
        expect(await sendImage(), isTrue);
        final row = rowOf(MessageType.image);
        outbox.deleteHold = Completer<void>();

        provider.deleteMessage(row.id, forEveryone: true);
        await pump();

        expect(outbox.deletes, hasLength(1));
        expect(provider.messages.where((m) => m.id == row.id), isEmpty);
        outbox.deleteHold!.complete();
      },
    );

    test(
      "a delete for everyone the friend's device did not answer completes "
      "here but leaves the box file to the box's 14-day expiry, though our "
      'sibling took its copy: it may never have reached the friend (E19n)',
      () async {
        bob([1]);
        withSibling();
        expect(await sendImage(), isTrue);
        final row = rowOf(MessageType.image);
        outbox.unanswered.add(1);

        provider.deleteMessage(row.id, forEveryone: true);
        await pump();

        expect(provider.messages.where((m) => m.id == row.id), isEmpty);
        expect(outbox.deletes, isEmpty);
      },
    );

    test(
      'the delete secret is never part of the sent envelopes (plan D3)',
      () async {
        bob([1, 2]);
        withSibling();
        expect(await sendImage(), isTrue);
        final secret = boxB64(Uint8List(32)..fillRange(0, 32, 0x5a + 1));

        expect(outbox.delivered, isNotEmpty);
        for (final (to, frame) in outbox.delivered) {
          final text = jsonEncode(envelopeOf(frame));
          expect(text, isNot(contains(secret)), reason: to.sid);
          expect(text, isNot(contains('eleteSecret')), reason: to.sid);
        }
      },
    );

    test(
      'a sent attachment whose delete secret this device does not hold is '
      'deleted for everyone without a box delete (plan D3)',
      () async {
        bob([1]);
        expect(await sendImage(), isTrue);
        final row = rowOf(MessageType.image);
        final id = Uint8List(kBoxMediaIdBytes)..[0] = 1;
        await mediaStore.delete(1, id);

        provider.deleteMessage(row.id, forEveryone: true);
        await pump();

        expect(outbox.deletes, isEmpty);
        expect(provider.messages.where((m) => m.id == row.id), isEmpty);
      },
    );

    test(
      'an image to a covered peer is uploaded ONCE — framed to a ladder '
      'rung, charged to the first live peer device — and the same id and key '
      'ride in every peer frame and sent copy; nothing reaches /media/upload '
      'or the socket, and a restart brings the row back (E17a, decision 44)',
      () async {
        bob([1, 2]);
        withSibling();
        expect(await sendImage(), isTrue);

        expect(emitted, isEmpty);
        expect(mediaUpload.encrypted, hasLength(1));
        final (to, framed) = outbox.uploads.single;
        expect(to.sid, 'sid-1', reason: 'the first live peer target pays');
        expect(framed.length, 16 * 1024, reason: 'the smallest rung that fits');
        expect(unframeMedia(framed), [
          ...photo.reversed,
          ...List.filled(16, 1),
        ]);
        final id = outbox.media.keys.single;
        expect(
          outbox.delivered.map((d) => d.$1.sid),
          unorderedEquals(['sid-1', 'sid-2', 'self-3']),
        );
        for (final (to, frame) in outbox.delivered) {
          final envelope = envelopeOf(frame);
          expect(envelope, containsPair('boxMedia', id), reason: to.sid);
          expect(envelope, containsPair('messageType', 'IMAGE'));
          expect(envelope, containsPair('mediaKey', key1));
          expect(envelope, containsPair('mediaIv', iv1));
          expect(envelope, isNot(contains('mediaUrl')));
        }
        final row = rowOf(MessageType.image);
        expect(isLocalMessageId(row.id), isTrue);
        expect(row.deliveryStatus, MessageDeliveryStatus.sent);
        expect(row.mediaUrl, 'box:$id');
        expect(row.mediaKey, key1);
        expect(row.mediaIv, iv1);

        await restart();
        final back = provider.messages.singleWhere((m) => m.id == row.id);
        expect(back.messageType, MessageType.image);
        expect(back.mediaUrl, 'box:$id');
        expect(back.mediaKey, key1);
        expect(back.mediaIv, iv1);
      },
    );

    test(
      'a voice note and a file go the same way: one upload each, their '
      'duration and name in the frames',
      () async {
        bob([1]);
        await provider.sendVoiceMessage(
          recipientId: 2,
          duration: 7,
          conversationId: 10,
          localAudioBytes: [1, 2, 3, 4],
        );
        await pump();
        await provider.sendFileMessage(
          [5, 6, 7],
          'plan.pdf',
          'application/pdf',
          2,
        );
        await pump();

        expect(emitted, isEmpty);
        expect(outbox.uploads.map((u) => u.$1.sid), ['sid-1', 'sid-1']);
        final [voice, file] = [
          for (final (_, frame) in outbox.delivered) envelopeOf(frame),
        ];
        expect(voice, containsPair('messageType', 'VOICE'));
        expect(voice, containsPair('mediaDuration', 7));
        expect(file, containsPair('messageType', 'FILE'));
        expect(file, containsPair('content', 'plan.pdf'));
        expect(voice['boxMedia'], isNot(file['boxMedia']));
        final voiceRow = rowOf(MessageType.voice);
        expect(voiceRow.mediaUrl, 'box:${voice['boxMedia']}');
        expect(voiceRow.mediaDuration, 7);
        final fileRow = rowOf(MessageType.file);
        expect(fileRow.mediaUrl, 'box:${file['boxMedia']}');
        expect(fileRow.content, 'plan.pdf');
        expect(fileRow.deliveryStatus, MessageDeliveryStatus.sent);
      },
    );

    test(
      'a refused upload (quota_exceeded, rate_limited) or no answer fails the '
      'row for a retry: no frame, no sendMessage emit (decisions 19, 31)',
      () async {
        bob([1]);
        for (final answer in <BoxResult<BoxMediaRef>>[
          const BoxRefused(BoxCode.quotaExceeded),
          const BoxRefused(
            BoxCode.rateLimited,
            retryAfter: Duration(minutes: 1),
          ),
          const BoxUnknown(BoxUnknownReason.timeout),
        ]) {
          outbox.uploadAnswer = answer;
          expect(await sendImage(), isFalse);
          expect(
            rowOf(MessageType.image).deliveryStatus,
            MessageDeliveryStatus.failed,
          );
        }
        expect(outbox.uploads, hasLength(3));
        expect(outbox.delivered, isEmpty);
        expect(emitted, isEmpty);
      },
    );

    test(
      'an image to a peer the box does not cover — no address, or a live '
      'device without one — FAILS before any upload: nothing on the socket, '
      'nothing in /box/media, and the row waits for its retry',
      () async {
        expect(await sendImage(), isFalse);
        bob([1, 2], addressed: [1]);
        expect(await sendImage(), isFalse);

        final images = provider.messages
            .where((m) => m.messageType == MessageType.image)
            .toList();
        expect(images, hasLength(2));
        for (final image in images) {
          expect(image.deliveryStatus, MessageDeliveryStatus.failed);
        }
        expect(outbox.uploads, isEmpty);
        expect(outbox.delivered, isEmpty);
        expect(emitted, isEmpty);
      },
    );

    test(
      'a retry after a successful upload re-sends the frames only — the same '
      "id, key, IV and wire id, under the row's OWN timer, not the chat's "
      'changed since (E17b, E18d)',
      () async {
        await setUpWith(timer: 30);
        bob([1, 2]);
        outbox.refuse.addAll([1, 2]);
        expect(await sendImage(), isFalse);
        final failed = rowOf(MessageType.image);
        expect(failed.deliveryStatus, MessageDeliveryStatus.failed);
        expect(failed.mediaUrl, startsWith('box:'));
        final first = envelopeOf(outbox.delivered.first.$2);

        seedConversations(conversations, [boxSendConversation(timer: 3600)]);
        outbox
          ..refuse.clear()
          ..delivered.clear();
        await provider.retryFailedMessage(failed.tempId!);
        await pump();

        expect(outbox.uploads, hasLength(1), reason: 'never uploaded again');
        expect(mediaUpload.encrypted, hasLength(1));
        expect(outbox.delivered, hasLength(2));
        for (final (to, frame) in outbox.delivered) {
          final envelope = envelopeOf(frame);
          for (final field in ['boxMedia', 'mediaKey', 'mediaIv', 'msgId']) {
            expect(envelope[field], first[field], reason: '${to.sid} $field');
          }
          expect(envelope, containsPair('ttl', 30), reason: to.sid);
        }
        final sent = rowOf(MessageType.image);
        expect(sent.deliveryStatus, MessageDeliveryStatus.sent);
        expect(sent.mediaUrl, failed.mediaUrl);
        expect(sent.disappearAfterSeconds, 30);
        expect(emitted, isEmpty);
      },
    );

    test(
      'a retry of an upload that never succeeded uploads the SAME ciphertext '
      'under the SAME key and IV — never re-encrypted (E17b)',
      () async {
        bob([1]);
        outbox.uploadAnswer = const BoxRefused(BoxCode.quotaExceeded);
        expect(await sendImage(), isFalse);
        final failed = rowOf(MessageType.image);
        expect(failed.mediaUrl, unsentMediaUrl(failed.tempId!));

        outbox.uploadAnswer = null;
        await provider.retryFailedMessage(failed.tempId!);
        await pump();

        expect(mediaUpload.encrypted, hasLength(1), reason: 'not re-encrypted');
        expect(outbox.uploads, hasLength(2));
        expect(outbox.uploads[1].$2, outbox.uploads[0].$2);
        final envelope = envelopeOf(outbox.delivered.single.$2);
        expect(envelope, containsPair('mediaKey', key1));
        expect(envelope, containsPair('mediaIv', iv1));
        final sent = rowOf(MessageType.image);
        expect(sent.deliveryStatus, MessageDeliveryStatus.sent);
        expect(sent.mediaUrl, 'box:${outbox.media.keys.single}');
        expect(emitted, isEmpty);
      },
    );

    test(
      'a retried upload whose row leaves the open chat meanwhile still goes '
      "under the row's OWN timer, not the chat's changed since (E17b, E18b)",
      () async {
        await setUpWith(timer: 30);
        bob([1]);
        outbox.uploadAnswer = const BoxRefused(BoxCode.quotaExceeded);
        expect(await sendImage(), isFalse);
        final failed = rowOf(MessageType.image);
        expect(failed.disappearAfterSeconds, 30);

        seedConversations(conversations, [boxSendConversation(timer: 3600)]);
        outbox.uploadAnswer = null;
        final hold = outbox.uploadHold = Completer<void>();
        final retry = provider.retryFailedMessage(failed.tempId!);
        await pump();
        expect(outbox.uploads, hasLength(2), reason: 'the upload is in flight');
        // The user leaves the chat: its rows leave the provider.
        provider.clearMessages();
        hold.complete();
        await retry;
        await pump();

        final envelope = envelopeOf(outbox.delivered.single.$2);
        expect(envelope, containsPair('ttl', 30));
        expect(emitted, isEmpty);
      },
    );

    test(
      'an uploaded attachment whose route is gone at the retry stays failed '
      'and never reaches the server, even when no frame went out before: the '
      'server send cannot name a box id (decision 25)',
      () async {
        bob([1, 2]);
        outbox.noLocalId = true;
        expect(await sendImage(), isFalse);
        final failed = rowOf(MessageType.image);
        expect(failed.mediaUrl, startsWith('box:'));
        expect(outbox.delivered, isEmpty);

        outbox
          ..noLocalId = false
          ..addresses[2]!.remove(2);
        await provider.retryFailedMessage(failed.tempId!);
        await pump();

        expect(
          rowOf(MessageType.image).deliveryStatus,
          MessageDeliveryStatus.failed,
        );
        expect(outbox.uploads, hasLength(1));
        expect(outbox.delivered, isEmpty);
        expect(emitted, isEmpty);
      },
    );

    test(
      'a box reply whose row leaves the chat during the upload still quotes '
      'and times it: the frames carry the row as it was when the send '
      'started (E18a, E18b)',
      () async {
        await setUpWith(timer: 30);
        bob([1]);
        provider.setReplyingTo(quotable(5, wireId: 'wire-00000005'));
        outbox.uploadHold = Completer<void>();
        final sending = provider.sendImageMessage(
          XFile.fromData(Uint8List.fromList(photo), name: 'a.jpg'),
          2,
        );
        await pump();
        expect(outbox.uploads, hasLength(1));
        provider.clearMessages();
        outbox.uploadHold!.complete();
        expect(await sending, isTrue);

        final envelope = envelopeOf(outbox.delivered.single.$2);
        expect(envelope['re'], {
          'w': 'wire-00000005',
          's': 2,
          'k': 'TEXT',
          'x': 'the original words',
        });
        expect(envelope, containsPair('ttl', 30));
        expect(emitted, isEmpty);
      },
    );

    test(
      'an attachment that replies goes out with its quote when its chat was '
      'left before the upload began (#479)',
      () async {
        bob([1]);
        await pump();
        provider.setReplyingTo(quotable(5, wireId: 'wire-00000005'));
        final sending = provider.sendImageMessage(
          XFile.fromData(Uint8List.fromList(photo), name: 'a.jpg'),
          2,
        );
        provider.clearMessages();

        final ok = await sending;
        await pump();
        expect(ok, isTrue);
        expect(outbox.uploads, hasLength(1));
        final sent = await encryption.store.localMessageRecords(10);
        expect(
          sent.values.single['replyTo'],
          containsPair('wireId', 'wire-00000005'),
        );
        expect(emitted, isEmpty);
      },
    );

    test(
      'an attachment failed because this connect has not verified the lists '
      'is held for its retry: once they are, the retry uploads it once, '
      'never re-encrypted, and sends it over the box — a voice note with no '
      'second bubble (E17b)',
      () async {
        final dir = Directory.systemTemp.createTempSync('box_voice_');
        addTearDown(() => dir.deleteSync(recursive: true));
        final recording = File('${dir.path}/rec.m4a')
          ..writeAsBytesSync([1, 2, 3, 4]);
        bob([1], connected: false);
        expect(await sendImage(), isFalse);
        await Future<void>.delayed(const Duration(milliseconds: 2));
        await provider.sendVoiceMessage(
          recipientId: 2,
          duration: 7,
          conversationId: 10,
          localAudioPath: recording.path,
        );
        await pump();
        for (final type in [MessageType.image, MessageType.voice]) {
          expect(rowOf(type).deliveryStatus, MessageDeliveryStatus.failed);
        }
        expect(outbox.uploads, isEmpty);

        provider.refreshBoxDeviceLists();
        await pump();
        for (final type in [MessageType.image, MessageType.voice]) {
          await provider.retryFailedMessage(rowOf(type).tempId!);
          await pump();
        }

        expect(outbox.uploads, hasLength(2));
        expect(mediaUpload.encrypted, hasLength(2), reason: 'not re-encrypted');
        expect(
          provider.messages.where((m) => m.messageType == MessageType.voice),
          hasLength(1),
        );
        expect(outbox.delivered, hasLength(2));
        for (final type in [MessageType.image, MessageType.voice]) {
          final sent = rowOf(type);
          expect(sent.deliveryStatus, MessageDeliveryStatus.sent);
          expect(sent.mediaUrl, startsWith('box:'));
        }
        expect(emitted, isEmpty);
      },
    );

    group("a voice note's plaintext recording is deleted once its encrypted "
        'copy is held', () {
      late File recording;

      setUp(() {
        final dir = Directory.systemTemp.createTempSync('box_voice_');
        addTearDown(() => dir.deleteSync(recursive: true));
        recording = File('${dir.path}/rec.m4a')..writeAsBytesSync([1, 2, 3, 4]);
      });

      Future<void> sendVoice() => provider.sendVoiceMessage(
        recipientId: 2,
        duration: 7,
        conversationId: 10,
        localAudioPath: recording.path,
      );

      test('although nothing went up; the retry uploads the copy', () async {
        bob([1]);
        outbox.uploadAnswer = const BoxRefused(BoxCode.quotaExceeded);
        await sendVoice();
        await pump();
        final failed = rowOf(MessageType.voice);
        expect(failed.deliveryStatus, MessageDeliveryStatus.failed);
        expect(recording.existsSync(), isFalse);

        outbox.uploadAnswer = null;
        await provider.retryFailedMessage(failed.tempId!);
        await pump();
        expect(
          rowOf(MessageType.voice).deliveryStatus,
          MessageDeliveryStatus.sent,
        );
      });

      test(
        'when its row left the chat during the upload, even though the '
        'frames then failed: a retry re-sends them, never the recording',
        () async {
          bob([1]);
          outbox
            ..uploadHold = Completer<void>()
            ..refuse.add(1);
          final sending = sendVoice();
          // Reading the recording is real I/O, not a microtask.
          for (var i = 0; i < 1000 && outbox.uploads.isEmpty; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 1));
          }
          expect(outbox.uploads, hasLength(1));
          provider.clearMessages();
          outbox.uploadHold!.complete();
          await sending;
          await pump();
          expect(recording.existsSync(), isFalse);
          expect(outbox.delivered, hasLength(1));
          expect(provider.messages, isEmpty);
        },
      );
    });
  });

  group('decision 104: a box message that did not go out is kept', () {
    const unsentPrefix = 'e2e_1_boxunsent_v1_';

    Future<List<String>> unsentKeys() async =>
        (await encryption.store.contentKv)
            .getKeys()
            .where((k) => k.startsWith(unsentPrefix))
            .toList();

    /// The user leaves the chat and opens it again: its rows leave the
    /// provider, and the first (empty) server page brings them back.
    Future<void> reopenChat() async {
      provider.clearMessages();
      provider.getMessages(10);
      await pump(80);
    }

    MessageModel rowOf(String tempId) =>
        provider.messages.singleWhere((m) => m.tempId == tempId);

    test('a failed one is still shown red, with its words, after leaving '
        'the chat and after a restart', () async {
      bob([1]);
      outbox.refuse.add(1);
      final failed = await send('keep me');
      expect(failed.deliveryStatus, MessageDeliveryStatus.failed);

      await reopenChat();
      expect(
        rowOf(failed.tempId!).deliveryStatus,
        MessageDeliveryStatus.failed,
      );

      await restart();
      final back = rowOf(failed.tempId!);
      expect(back.deliveryStatus, MessageDeliveryStatus.failed);
      expect(back.content, 'keep me');
      expect(back.senderId, 1);
      expect(
        back.createdAt.millisecondsSinceEpoch,
        failed.createdAt.millisecondsSinceEpoch,
      );
    });

    test('one the box never answered (reload mid-deliver) comes back red '
        'after a restart, not lost', () async {
      bob([1]);
      outbox.hold = Completer<void>();
      provider.sendMessage('stuck');
      await pump();
      final stuck = provider.messages.last;
      expect(stuck.deliveryStatus, MessageDeliveryStatus.sending);

      outbox.hold = null;
      await restart();

      expect(rowOf(stuck.tempId!).deliveryStatus, MessageDeliveryStatus.failed);
    });

    test('its retry after a restart re-seals under the SAME wire id and '
        'delivers exactly one frame', () async {
      bob([1]);
      outbox.refuse.add(1);
      final failed = await send('same wire');
      final firstWire = envelopeOf(outbox.delivered.single.$2)['msgId'];

      await restart();
      provider.refreshBoxDeviceLists();
      outbox
        ..refuse.clear()
        ..delivered.clear();
      await provider.retryFailedMessage(failed.tempId!);
      await pump();

      expect(outbox.delivered, hasLength(1));
      expect(envelopeOf(outbox.delivered.single.$2)['msgId'], firstWire);
      expect(
        provider.messages
            .singleWhere((m) => m.content == 'same wire')
            .deliveryStatus,
        MessageDeliveryStatus.sent,
      );
    });

    test('a restored one whose route is gone at the retry stays failed and '
        'never reaches the server', () async {
      bob([1, 2]);
      outbox.refuse.addAll([1, 2]);
      final failed = await send('pinned after a restart');

      await restart();
      outbox.addresses[2]!.remove(2);
      provider.refreshBoxDeviceLists();
      await provider.retryFailedMessage(failed.tempId!);
      await pump();

      expect(
        rowOf(failed.tempId!).deliveryStatus,
        MessageDeliveryStatus.failed,
      );
    });

    test('once it goes through it is no longer kept: a restart shows the '
        'sent message once, no red copy', () async {
      bob([1]);
      outbox.refuse.add(1);
      final failed = await send('then sent');
      outbox.refuse.clear();
      await provider.retryFailedMessage(failed.tempId!);
      await pump();
      expect(await unsentKeys(), isEmpty);

      await restart();
      final rows = provider.messages.where((m) => m.content == 'then sent');
      expect(rows, hasLength(1));
      expect(rows.single.deliveryStatus, MessageDeliveryStatus.sent);
    });

    test('a send with no route is kept as unsent, shown red', () async {
      bob([1, 2], addressed: [1]);
      final failed = await send('no route');

      expect(failed.deliveryStatus, MessageDeliveryStatus.failed);
      expect(outbox.delivered, isEmpty);
      expect(await unsentKeys(), hasLength(1));
    });

    test('one past its own timer is neither shown nor retryable after a '
        'restart, and its words are gone', () async {
      await setUpWith(timer: 60);
      bob([1]);
      outbox.refuse.add(1);
      final failed = await send('vanishing unsent');
      // Two minutes later: rewrite the kept entry's send time.
      final kept = (await encryption.store.boxUnsent(1, 10))[failed.tempId!]!;
      await encryption.store.saveBoxUnsent(1, failed.tempId!, {
        ...kept,
        'at': failed.createdAt.millisecondsSinceEpoch - 120 * 1000,
      });

      await restart();

      expect(
        provider.messages.where((m) => m.tempId == failed.tempId),
        isEmpty,
      );
      expect(await unsentKeys(), isEmpty);
    });

    test('it is never a stored message: nothing a catch-up or history file '
        'reads holds it', () async {
      bob([1]);
      outbox.refuse.add(1);
      await send('not a record');

      expect(await unsentKeys(), hasLength(1));
      expect(await encryption.store.allLocalMessageRecords(), isEmpty);
    });

    test('deleting the failed row drops it for good, and tells the server '
        'nothing', () async {
      bob([1]);
      outbox.refuse.add(1);
      final failed = await send('delete me');

      provider.deleteMessage(failed.id, forEveryone: false);
      await pump();
      expect(
        provider.messages.where((m) => m.tempId == failed.tempId),
        isEmpty,
      );
      expect(emitted, isNot(contains('deleteMessage')));

      await restart();
      expect(
        provider.messages.where((m) => m.tempId == failed.tempId),
        isEmpty,
      );
      expect(await unsentKeys(), isEmpty);
    });

    test('signing out destroys every kept one', () async {
      bob([1]);
      outbox.refuse.add(1);
      await send('gone at logout');
      expect(await unsentKeys(), hasLength(1));

      provider.clearAll();
      await pump();

      expect(await unsentKeys(), isEmpty);
    });

    test('a send that finishes after a sign-out and another sign-in leaves '
        "the next account's rows and cache untouched", () async {
      bob([1]);
      final hold = outbox.hold = Completer<void>();
      provider.sendMessage('old account words');
      await pump();
      expect(outbox.delivered, isNotEmpty, reason: 'the frames are in flight');

      provider
        ..clearAll()
        ..setCurrentUserId(9)
        ..setToken('tok9')
        ..onConnect(false);
      outbox.hold = null;
      hold.complete();
      await pump(80);

      expect(
        provider.messages.where((m) => m.content == 'old account words'),
        isEmpty,
      );
      expect(
        encryption.getCachedDecryption(kFirstLocalMessageId + 40),
        isNull,
        reason: "the old account's plaintext is not in the RAM cache",
      );
    });

    test('a switch of account while the sent record is being stored shows '
        "nothing in the next account's chat", () async {
      bob([1]);
      final hold = encryption.recordHold = Completer<void>();
      provider.sendMessage('old account words');
      await pump();
      expect(outbox.delivered, isNotEmpty);

      provider
        ..clearAll()
        ..setCurrentUserId(9)
        ..setToken('tok9')
        ..onConnect(false);
      encryption.recordHold = null;
      hold.complete();
      await pump(80);

      expect(
        provider.messages.where((m) => m.content == 'old account words'),
        isEmpty,
      );
    });

    test('one a peer device took but whose own copy could not be stored '
        'stays kept: after a restart it is red, not gone', () async {
      bob([1]);
      encryption.recordsUnproven = true;
      final shown = await send('took it, not stored');
      expect(shown.deliveryStatus, MessageDeliveryStatus.sent);
      encryption.recordsUnproven = false;

      await restart();

      expect(rowOf(shown.tempId!).deliveryStatus, MessageDeliveryStatus.failed);
    });

    test('a kept copy of a message whose sent record did land (the app died '
        'before the drop) is not shown again, and goes', () async {
      bob([1]);
      final sent = await send('landed');
      final wire = envelopeOf(outbox.delivered.single.$2)['msgId'] as String;
      await encryption.store.saveBoxUnsent(1, sent.tempId!, {
        'c': 10,
        'at': sent.createdAt.millisecondsSinceEpoch,
        'w': wire,
        'type': 'TEXT',
        'content': 'landed',
      });

      await restart();

      final rows = provider.messages.where((m) => m.content == 'landed');
      expect(rows, hasLength(1));
      expect(rows.single.deliveryStatus, MessageDeliveryStatus.sent);
      await pump();
      expect(await unsentKeys(), isEmpty);
    });

    test(
      'reopening the chat while it is still going adds no second row; '
      'once it goes through there is one sent row and nothing kept',
      () async {
        bob([1]);
        final hold = outbox.hold = Completer<void>();
        provider.sendMessage('in flight');
        await pump();
        final tempId = provider.messages.last.tempId!;

        await reopenChat();
        expect(
          provider.messages.where((m) => m.tempId == tempId),
          hasLength(1),
        );
        expect(rowOf(tempId).deliveryStatus, MessageDeliveryStatus.sending);

        outbox.hold = null;
        hold.complete();
        await pump(80);

        final rows = provider.messages.where((m) => m.content == 'in flight');
        expect(rows, hasLength(1));
        expect(rows.single.deliveryStatus, MessageDeliveryStatus.sent);
        expect(await unsentKeys(), isEmpty);
      },
    );

    test('a kept reply to a message that itself disappears holds none of '
        'its words (E18a)', () async {
      bob([1]);
      outbox.refuse.add(1);
      provider.setReplyingTo(
        quotable(
          5,
          wireId: 'wire-00000005',
        ).copyWith(disappearAfterSeconds: 60),
      );
      final failed = await send('re: fleeting');
      expect(failed.deliveryStatus, MessageDeliveryStatus.failed);

      final kept = await encryption.store.boxUnsent(1, 10);
      final reply = kept[failed.tempId!]!['reply'] as Map;
      expect(reply['content'], '');
      expect(reply['wireId'], 'wire-00000005');

      await restart();
      expect(rowOf(failed.tempId!).replyTo?.content, isEmpty);
    });

    test('a failed attachment comes back after a restart, and its retry '
        're-sends the SAME box id, key, IV, wire id and shape — never a '
        'second upload', () async {
      bob([1]);
      outbox.refuse.add(1);
      await provider.sendVideoMessage(
        List<int>.generate(3000, (i) => i % 251),
        2,
        duration: 4,
        width: 720,
        height: 720,
        thumbHash: 'THASH',
      );
      await pump();
      final first = envelopeOf(outbox.delivered.single.$2);
      expect(first, containsPair('mediaWidth', 720));
      final uploads = outbox.uploads.length;
      final tempId = provider.messages.last.tempId!;

      await restart();
      expect(rowOf(tempId).deliveryStatus, MessageDeliveryStatus.failed);
      provider.refreshBoxDeviceLists();
      outbox
        ..refuse.clear()
        ..delivered.clear();
      await provider.retryFailedMessage(tempId);
      await pump();

      expect(outbox.uploads, hasLength(uploads));
      final again = envelopeOf(outbox.delivered.single.$2);
      for (final key in [
        'msgId',
        'boxMedia',
        'mediaKey',
        'mediaIv',
        'mediaDuration',
        'mediaWidth',
        'mediaHeight',
        'mediaThumbHash',
      ]) {
        expect(first[key], isNotNull, reason: key);
        expect(again[key], first[key], reason: key);
      }
      expect(
        provider.messages
            .singleWhere((m) => m.messageType == MessageType.video)
            .deliveryStatus,
        MessageDeliveryStatus.sent,
      );
    });
  });
}

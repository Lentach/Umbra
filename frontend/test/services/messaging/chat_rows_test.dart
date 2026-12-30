import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/services/api_service.dart';
import 'package:fireplace/services/box/box_device_list_refresh.dart';
import 'package:fireplace/services/box/box_frame.dart';
import 'package:fireplace/services/box/box_media_fetcher.dart';
import 'package:fireplace/services/box/box_media_url.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/messaging/account_scope.dart';
import 'package:fireplace/services/messaging/box_link_holder.dart';
import 'package:fireplace/services/messaging/box_link_slot.dart';
import 'package:fireplace/services/messaging/calm_holds.dart';
import 'package:fireplace/services/messaging/chat_directory.dart';
import 'package:fireplace/services/messaging/chat_rows.dart';
import 'package:fireplace/services/messaging/frame_sender.dart';
import 'package:fireplace/services/messaging/message_outbox.dart';
import 'package:fireplace/services/messaging/open_chat_timeline.dart';
import 'package:fireplace/services/messaging/owed_frames.dart';
import 'package:fireplace/services/messaging/read_chains.dart';
import 'package:fireplace/services/messaging/signal_port.dart';
import 'package:fireplace/services/messaging/signal_sender.dart';
import 'package:fireplace/services/messaging/stored_records.dart';
import 'package:fireplace/services/messaging/timeline.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:fireplace/utils/e2e_persistent_diag.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/box_send_fakes.dart';
import '../../support/chat_seed.dart';
import '../../support/unsent_files_fakes.dart';

/// The record store with every write the chat rows ask of it in [log], by the
/// message's number: a purge, a park or the reads behind a merge can be held.
class _RowsEncryption extends ScriptedSendEncryption {
  _RowsEncryption(super.store, this.log);

  final List<String> log;

  /// How clearing whole chats ends, while set; nothing is removed then.
  Future<PlaintextPurgeResult>? chatsPurge;

  @override
  Future<PlaintextPurgeResult> purgeConversations(
    Iterable<int> conversationIds,
  ) => chatsPurge ?? super.purgeConversations(conversationIds);

  /// Runs once, right after the next record write was asked for.
  void Function()? onStore;

  /// Runs once, after a message was looked up by its wire id and before
  /// whoever looked goes on.
  Future<void> Function()? onWireLooked;

  @override
  Future<int?> wireHolder(WireKey wire) async {
    final id = await super.wireHolder(wire);
    final then = onWireLooked;
    onWireLooked = null;
    await then?.call();
    return id;
  }

  /// The same, after a record was read.
  Future<void> Function()? onRecordRead;

  @override
  Future<Map<String, dynamic>?> getDecryptedContent(int messageId) async {
    final record = await super.getDecryptedContent(messageId);
    final then = onRecordRead;
    onRecordRead = null;
    await then?.call();
    return record;
  }

  /// The same, after the records of one chat were read.
  Future<void> Function()? onChatRead;

  @override
  Future<Map<int, Map<String, dynamic>>> localMessageRecords(
    int conversationId,
  ) async {
    final records = await super.localMessageRecords(conversationId);
    final then = onChatRead;
    onChatRead = null;
    await then?.call();
    return records;
  }

  /// Each read of every chat's records takes the next one: what it read is
  /// answered only once that completes.
  final List<Completer<void>> readHolds = [];

  @override
  Future<Map<int, Map<String, dynamic>>> allLocalMessageRecords() async {
    final hold = readHolds.isEmpty ? null : readHolds.removeAt(0);
    final records = await super.allLocalMessageRecords();
    await hold?.future;
    return records;
  }

  /// While set, a purge waits for it before it removes anything.
  Completer<void>? purgeHold;

  /// What every purge fails with, when set.
  Object? purgeError;

  /// While set, an action is parked only once it completes.
  Completer<void>? parkHold;

  /// Every seen mark asked for, as (chat, newest message seen).
  final List<(int, DateTime)> seen = [];

  @override
  Future<void> saveDecryptedContent(
    int messageId,
    Map<String, dynamic> data, {
    int? conversationId,
    DateTime? createdAt,
    DateTime? expiresAt,
    int? disappearAfterSeconds,
    WireKey? wire,
  }) {
    log.add('store ${messageId - kFirstLocalMessageId}');
    final stored = super.saveDecryptedContent(
      messageId,
      data,
      conversationId: conversationId,
      createdAt: createdAt,
      expiresAt: expiresAt,
      disappearAfterSeconds: disappearAfterSeconds,
      wire: wire,
    );
    if (onStore case final then?) {
      onStore = null;
      then();
    }
    return stored;
  }

  @override
  Future<void> addBoxTombstone(WireKey wire) {
    log.add('tombstone');
    return super.addBoxTombstone(wire);
  }

  @override
  Future<PlaintextPurgeResult> purgeLocalPlaintext(
    Iterable<int> messageIds, {
    int? account,
  }) async {
    log.add('purge ${messageIds.single - kFirstLocalMessageId}');
    await purgeHold?.future;
    if (purgeError case final error?) throw StateError('$error');
    return super.purgeLocalPlaintext(messageIds, account: account);
  }

  @override
  Future<void> parkBoxAction(
    int conversationId,
    WireKey wire,
    Map<String, Object?> action, {
    required DateTime receivedAt,
  }) async {
    log.add('park');
    await parkHold?.future;
    return super.parkBoxAction(
      conversationId,
      wire,
      action,
      receivedAt: receivedAt,
    );
  }

  @override
  Future<void> markBoxChatSeen(int conversationId, DateTime upTo) {
    log.add('seen');
    seen.add((conversationId, upTo));
    return super.markBoxChatSeen(conversationId, upTo);
  }
}

/// The chat list, with [onPinRead] running right after the next look at a
/// chat's pin, before whoever looked goes on.
class _PinWatcher extends ConversationsProvider {
  void Function()? onPinRead;

  @override
  BoxPin? boxPinOf(int conversationId) {
    if (onPinRead case final then?) {
      onPinRead = null;
      scheduleMicrotask(then);
    }
    return super.boxPinOf(conversationId);
  }
}

/// The box attachments asked for, as (how, media id, received at).
class _Media extends Fake implements BoxMediaFetcher {
  final List<(String, String, DateTime)> asked = [];

  @override
  void prefetch(
    int userId,
    Uint8List id, {
    required DateTime receivedAt,
    int? maxBytes,
    void Function(Uint8List ciphertext)? onKept,
  }) => asked.add(('now', boxB64(id), receivedAt));

  @override
  Future<void> prefetchIfMissing(
    int userId,
    Uint8List id, {
    required DateTime receivedAt,
    int? maxBytes,
    void Function(Uint8List ciphertext)? onKept,
  }) async => asked.add(('if missing', boxB64(id), receivedAt));

  @override
  Future<void> forget(int userId, Uint8List id) async {}
}

/// The chat rows' rules (PR 2.4-2 of the messaging refactor, release-4 design
/// §3): which message an action finds, what it may change, what waits in the
/// park, what a delete takes with it, what a chat being shown starts and which
/// stored rows join it. Each test is red under a recorded mutant
/// (`scripts/messaging-mutants.mjs`, ids CR).
///
/// This device is device 1 of account 5. Bob (2) has device 4 and chat 10,
/// Carol (3) has chat 11. A message is named by its number: number 1 is the
/// first local id.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Not 1: the account id must differ from this device's id (1), or a read
  // of one where the other belongs passes every test.
  const own = 5;
  const bob = 2;
  const carol = 3;
  const chat = 10;
  const carolChat = 11;

  late ChatRows rows;
  late ReadChains chains;
  late Timeline timeline;
  late _PinWatcher conversations;
  late _RowsEncryption encryption;
  late EncryptionSignalPort port;
  late StoredRecords records;
  late ShellBox box;
  late _Media media;
  late List<String> log;

  /// How many times the rows said that something shown changed.
  var raises = 0;

  /// The person views this chat (null: the chat list names none).
  late void Function(int? chat) view;

  /// The "read receipts and typing" switch; each look at it is in [log].
  late void Function({required bool on}) receipts;

  /// [at]'s rows become the open chat's rows, and its cache is warm with them.
  late void Function(List<MessageModel> all, {int at}) showChat;

  /// The shell is gone.
  late void Function() dispose;

  late AccountScope account;

  /// Five minutes ago, in whole ms: number n was sent n seconds later.
  late DateTime base;

  Future<void> settle([int turns = 60]) async {
    for (var i = 0; i < turns; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    final service = EncryptionService();
    await service.initialize(
      own,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    await service.markBoxListsReady(DateTime.now().millisecondsSinceEpoch);
    base = DateTime.fromMillisecondsSinceEpoch(
      DateTime.now().millisecondsSinceEpoch,
      isUtc: true,
    ).subtract(const Duration(minutes: 5));
    log = [];
    encryption = _RowsEncryption(service, log)
      ..lists[bob] = enrolledList([4])
      ..sessions.add((bob, 4));
    box = ShellBox()..addresses[bob] = {4: boxAddress(4)};
    media = _Media();
    conversations = _PinWatcher()..setCurrentUserId(own);
    Map<String, dynamic> between(int id, int friend, String name) => {
      ...boxSendConversation(),
      'id': id,
      'userOne': {'id': own, 'username': 'alice', 'tag': '0005'},
      'userTwo': {'id': friend, 'username': name, 'tag': '000$friend'},
    };
    seedConversations(conversations, [
      between(chat, bob, 'bob'),
      between(carolChat, carol, 'carol'),
    ]);
    account = AccountScope()
      ..userId = own
      ..token = 'tok';
    final signal = port = EncryptionSignalPort()..provider = encryption;
    final chats = ConversationsChatDirectory()..provider = conversations;
    records = BoxStoredRecords(
      account: account,
      signal: signal,
      rows: signal,
      chats: chats,
    );

    final links = BoxLinkHolder()
      ..attach(BoxLinks(outbox: box, media: media), alive: null);
    timeline = OpenChatTimeline();
    final lists = BoxDeviceListRefresh(
      users: () => [own, ...box.coveredPeers()],
      fetch: (user) =>
          encryption.getVerifiedDeviceList(user, forceRefresh: true),
    )..refresh();
    final frames = FrameSender(
      account: account,
      signal: signal,
      chats: chats,
      holds: CalmHolds(),
      box: links,
      lists: lists,
    );
    final signals = SignalSender(
      account: account,
      frames: frames,
      box: links,
      owed: signal,
    );
    final owed = OwedFrameLadder(account: account, box: links, frames: frames);
    rows = BoxChatRows(
      account: account,
      rows: signal,
      owed: signal,
      box: links,
      chats: chats,
      timeline: timeline,
      records: records,
      signals: signals,
      chains: chains = ZonedReadChains(),
      outbox: BoxMessageOutbox(
        account: account,
        signal: signal,
        rows: signal,
        box: links,
        chats: chats,
        timeline: timeline,
        frames: frames,
        owed: owed,
        signals: signals,
        api: ApiService(baseUrl: 'http://localhost:3000'),
        records: records,
        sendTimer: (peer, seconds, at, {required refused}) async {},
        mediaCrypto: ReversingMediaCrypto(),
        files: MemoryUnsentFiles(),
      ),
    )..changed.listen(() => raises++);
    view = (c) => chats.activeConversationIdOverride = c;
    receipts = ({required on}) => signals.receiptsAndTyping = () {
      log.add('report');
      return on;
    };
    dispose = () {
      if (account.disposed) return;
      account.dispose();
      signals.reset(SignalReset.dispose);
      lists.reset();
      owed.reset(SendReset.dispose);
      frames.reset(SendReset.dispose);
    };

    showChat = (all, {at = chat}) {
      final now = DateTime.now();
      timeline
        ..openChat(at, all, now)
        ..cacheChat(at, now);
    };
    receipts(on: true);
    view(chat);
    showChat([]);
    await settle();
    log.clear();
    raises = 0;
  });

  tearDown(() async {
    // A read report may still be on its way.
    await settle();
    dispose();
  });

  /// Message number [n]: Bob's text in his chat unless said otherwise.
  MessageModel message(
    int n, {
    int? id,
    int from = bob,
    int at = chat,
    String text = 'hello',
    String? wire,
    int? ttl,
    DateTime? expiresAt,
    DateTime? sentAt,
    MessageModel? quoting,
    MessageDeliveryStatus status = MessageDeliveryStatus.delivered,
    MessageType type = MessageType.text,
    String? mediaUrl,
  }) => MessageModel(
    id: id ?? kFirstLocalMessageId + n,
    content: text,
    senderId: from,
    senderUsername: from == bob ? 'bob' : '',
    conversationId: at,
    createdAt: sentAt ?? base.add(Duration(seconds: n)),
    wireId: wire ?? 'wire-000$n',
    disappearAfterSeconds: ttl,
    expiresAt: expiresAt,
    deliveryStatus: status,
    messageType: type,
    mediaUrl: mediaUrl,
    mediaKey: mediaUrl == null ? null : 'key',
    mediaIv: mediaUrl == null ? null : 'iv',
    replyTo: quoting == null
        ? null
        : ReplyToPreview(
            id: quoting.id,
            content: quoting.content,
            senderUsername: quoting.senderUsername,
            messageType: quoting.messageType,
            wireId: quoting.wireId,
            senderId: quoting.senderId,
          ),
  );

  WireKey wireOf(MessageModel m) => (senderId: m.senderId, wireId: m.wireId!);

  Future<void> store(MessageModel m) => records.persist(m);

  Future<Map<String, dynamic>?> recordOf(MessageModel m) =>
      encryption.store.getDecryptedContent(m.id);

  MessageModel? shown(MessageModel m) => timeline.rowById(m.id);

  MessageModel? cached(MessageModel m) =>
      timeline.cached(m.conversationId).where((c) => c.id == m.id).firstOrNull;

  /// What was written and asked since here is what a test looks at.
  void begin() {
    log.clear();
    raises = 0;
  }

  /// [actor] does [type] to the message [target] names, received [cameAt],
  /// else now.
  Future<void> act(
    String type,
    MessageModel target, {
    int actor = bob,
    DateTime? at,
    DateTime? cameAt,
    String? emoji,
    bool? on,
    String content = '',
  }) async {
    final now = cameAt ?? DateTime.now().toUtc();
    final plaintext = jsonEncode(
      E2eEnvelope.buildAction(
        type,
        targetSender: target.senderId,
        targetWire: target.wireId!,
        sentAt: at ?? now,
        emoji: emoji,
        on: on,
        content: content,
      ),
    );
    expect(
      await rows.takeAction(
        E2eEnvelope.parse(plaintext),
        plaintext,
        actor: actor,
        peer: bob,
        conversationId: target.conversationId,
        receivedAt: now,
      ),
      isTrue,
      reason: 'an action is always finished with',
    );
    await settle();
  }

  Future<void> react(
    MessageModel target,
    String emoji, {
    bool on = true,
    int actor = bob,
    DateTime? at,
  }) => act(
    E2eEnvelope.typeReact,
    target,
    actor: actor,
    at: at,
    emoji: emoji,
    on: on,
  );

  Future<void> edit(
    MessageModel target,
    String content, {
    DateTime? at,
    DateTime? cameAt,
  }) => act(
    E2eEnvelope.typeEdit,
    target,
    at: at,
    cameAt: cameAt,
    content: content,
  );

  Future<int> parkedFor(MessageModel m) async =>
      (await encryption.store.parkedBoxActions(
        m.conversationId,
        wireOf(m),
      )).length;

  /// The wire ids of each read receipt the box was handed, in order.
  List<List<String>> reported() => [
    for (final (_, BoxFrame(:signal)) in box.delivered)
      if (E2eEnvelope.parseReceipt(utf8.decode(signal)) case final receipt?
          when receipt.kind == E2eReceiptKind.read)
        receipt.wireIds,
  ];

  group('a held message', () {
    // Where it can be held alone, and how it gets there.
    <String, Future<void> Function(List<MessageModel> all)>{
      'among the open rows': (all) async => showChat(all),
      'unsaved': (all) async => all.forEach(timeline.holdUnsaved),
      'in the warm cache of its chat': (all) async {
        showChat(all);
        showChat([], at: carolChat);
      },
      'in its record': (all) async {
        for (final m in all) {
          await store(m);
        }
      },
    }.forEach((place, hold) {
      test('$place is found by its sender AND its wire id, in its own chat '
          'alone', () async {
        final ours = message(1, from: own, wire: 'wire-same');
        final bobs = message(2, wire: 'wire-same');
        await hold([ours, bobs]);

        final found = await rows.held(wireOf(bobs), chat);
        expect(found?.id, bobs.id);
        expect(found?.senderUsername, 'bob');
        expect((await rows.held(wireOf(ours), chat))?.id, ours.id);
        expect(await rows.held(wireOf(bobs), carolChat), isNull);
        expect(
          await rows.held((senderId: carol, wireId: 'wire-same'), chat),
          isNull,
        );
      });
    });

    test('under an id that is not local is no target', () async {
      final row = message(1, id: 77);
      await store(row);
      expect(await rows.held(wireOf(row), chat), isNull, reason: 'its record');

      timeline.holdUnsaved(row);
      expect(await rows.held(wireOf(row), chat), isNull, reason: 'in RAM');
    });

    test(
      'is held no more once it is deleted here, whatever still has it',
      () async {
        final row = message(1);
        await store(row);
        timeline.holdUnsaved(row);
        encryption.purgeHold = Completer();
        rows.deleteHere(row.id, chat);

        expect(await rows.held(wireOf(row), chat), isNull, reason: 'in RAM');
        timeline.releaseUnsaved(row.id);
        expect(await recordOf(row), isNotNull, reason: 'the purge still runs');
        expect(
          await rows.held(wireOf(row), chat),
          isNull,
          reason: 'its record',
        );
      },
    );
  });

  group('two changes of a message whose chat is not open', () {
    test('the second one read its record before the first was '
        'written', () async {
      final m = message(1);
      await store(m);
      encryption.onRecordRead = () => act(
        E2eEnvelope.typeEdit,
        m,
        at: m.createdAt.add(const Duration(seconds: 1)),
        content: 'new',
      );
      await act(E2eEnvelope.typeReact, m, emoji: 'A', on: true);
      final record = (await recordOf(m))!;
      expect(record['content'], 'new');
      expect(record['reactions'], {
        'A': [bob],
      });
    });

    test('it is edited while the words of a deleted quote are taken out of '
        'it', () async {
      final quoted = message(1, text: 'secret');
      final reply = message(2, quoting: quoted);
      await store(reply);
      encryption.onChatRead = () => act(
        E2eEnvelope.typeEdit,
        reply,
        at: reply.createdAt.add(const Duration(seconds: 1)),
        content: 'new',
      );
      await rows.deleteForEveryone(chat, wireOf(quoted));
      final record = (await recordOf(reply))!;
      expect(record['content'], 'new');
      expect((record['replyTo'] as Map<String, dynamic>)['content'], '');
    });
  });

  group('a row that changed', () {
    test('is shown everywhere it is held, in the chat list and in the quotes '
        'of it, and is not written', () async {
      final quoted = message(1, text: 'old');
      final reply = message(2, from: own, quoting: quoted);
      encryption.cacheDecryption(quoted.id, quoted);
      showChat([quoted, reply]);
      conversations.updateLastMessage(chat, quoted);
      begin();

      rows.show(quoted, (row) => row.copyWith(content: 'new'));

      expect(shown(quoted)?.content, 'new');
      expect(cached(quoted)?.content, 'new');
      expect(conversations.lastMessages[chat]?.content, 'new');
      expect(shown(reply)?.replyTo?.content, 'new');
      expect(raises, 1);
      expect(log, isEmpty);
    });

    test('does not become the last message of its chat when it is an older '
        'one', () {
      final row = message(1);
      final last = message(2);
      showChat([row, last]);
      conversations.updateLastMessage(chat, last);

      rows.show(row, (row) => row.copyWith(content: 'new'));

      expect(conversations.lastMessages[chat]?.id, last.id);
    });

    test(
      'and was deleted here meanwhile is neither shown nor written',
      () async {
        final row = message(1);
        await store(row);
        showChat([row]);
        rows.deleteHere(row.id, chat);
        await settle();
        begin();

        await rows.update(row, (row) => row.copyWith(content: 'edited'));

        expect(raises, 0);
        expect(log, isEmpty);
        expect(await recordOf(row), isNull);
      },
    );
  });

  group('a received action', () {
    test('that names no message is finished with all the same', () async {
      const plaintext = '{"t":"react"}';

      expect(
        await rows.takeAction(
          E2eEnvelope.parse(plaintext),
          plaintext,
          actor: bob,
          peer: bob,
          conversationId: chat,
          receivedAt: base,
        ),
        isTrue,
      );
    });

    test(
      "that edits or deletes a message is the message's sender's alone",
      () async {
        final ours = message(1, from: own);
        await store(ours);
        showChat([ours]);
        begin();

        await edit(ours, 'pwned');
        await act(E2eEnvelope.typeDelete, ours);

        expect(shown(ours)?.content, 'hello');
        expect(log, isEmpty);
      },
    );

    test(
      'edits a text within 15 minutes of its send, the newest edit last',
      () async {
        final row = message(1, text: 'first');
        showChat([row]);
        await edit(row, 'second', at: base.add(const Duration(minutes: 2)));
        expect(shown(row)?.content, 'second');

        await edit(row, 'older', at: base.add(const Duration(minutes: 1)));
        await edit(row, 'same time', at: base.add(const Duration(minutes: 2)));
        await edit(row, '  ', at: base.add(const Duration(minutes: 3)));
        await edit(row, 'x' * 20000, at: base.add(const Duration(minutes: 3)));

        expect(shown(row)?.content, 'second');
        expect((await recordOf(row))?['content'], 'second');

        final old = message(
          2,
          text: 'first',
          sentAt: base.subtract(const Duration(minutes: 11)),
        );
        final photo = message(
          3,
          type: MessageType.image,
          mediaUrl: boxMediaUrl(boxB64(Uint8List(kBoxMediaIdBytes))),
          text: '',
        );
        showChat([old, photo]);
        await edit(old, 'too late');
        await edit(photo, 'a caption');

        expect(shown(old)?.content, 'first');
        expect(shown(photo)?.content, '');
      },
    );

    test('is dated no later than it came, so an edit from a clock that runs '
        'ahead does not win over the next one', () async {
      final row = message(1);
      showChat([row]);
      final came = base.add(const Duration(minutes: 1));

      await edit(
        row,
        'new',
        at: came.add(const Duration(minutes: 2)),
        cameAt: came,
      );
      expect(shown(row)?.content, 'new');
      await edit(
        row,
        'newer',
        at: came.add(const Duration(minutes: 1)),
        cameAt: came.add(const Duration(seconds: 1)),
      );

      expect(shown(row)?.content, 'newer');
    });

    test('takes off the reaction it names and no other; one that changes '
        'nothing writes nothing', () async {
      final row = message(1);
      // One tap: an `off` may come in several envelopes, one for each emoji
      // the friend may hold.
      final tap = base.add(const Duration(minutes: 1));
      showChat([row]);
      await react(row, '👍', at: tap);
      expect(shown(row)?.reactions, {
        '👍': [bob],
      });
      begin();

      await react(row, '👍', at: tap);
      await react(row, '❤️', at: tap, on: false);
      expect(shown(row)?.reactions, {
        '👍': [bob],
      });
      expect(log, isEmpty);

      await react(row, '❤️');
      await react(row, '👍', actor: own);
      expect(shown(row)?.reactions, {
        '❤️': [bob],
        '👍': [own],
      });
    });

    test('an older reaction of the same person that comes late changes '
        'nothing, on their newer one or on none (E19p)', () async {
      final row = message(1);
      DateTime second(int n) => base.add(Duration(minutes: 1, seconds: n));
      showChat([row]);
      await react(row, '❤️', at: second(2));
      await react(row, '👍', at: second(1));
      expect(shown(row)?.reactions, {
        '❤️': [bob],
      });
      await react(row, '👍', at: second(1), actor: own);
      await react(row, '❤️', at: second(4), on: false);
      await react(row, '❤️', at: second(3));
      expect(shown(row)?.reactions, {
        '👍': [own],
      });
    });

    test('a reaction whose time lies ahead counts as the moment it came, also '
        'from our own other device', () async {
      final row = message(1);
      showChat([row]);
      final came = base.add(const Duration(minutes: 1));
      for (final actor in [own, bob]) {
        await act(
          E2eEnvelope.typeReact,
          row,
          actor: actor,
          at: came.add(const Duration(minutes: 3)),
          cameAt: came,
          emoji: '👍',
          on: true,
        );
      }
      expect(shown(row)?.reactionTimes, {
        own: came.millisecondsSinceEpoch,
        bob: came.millisecondsSinceEpoch,
      });
    });

    test('a reaction taken off on one device goes whatever another one put on '
        'before that, and what the other one still sends comes too '
        'late (E19p)', () async {
      final row = message(1);
      DateTime second(int n) => base.add(Duration(minutes: 1, seconds: n));
      showChat([row]);
      await react(row, '👍', at: second(1));
      await react(row, '❤️', at: second(2));
      await react(row, '👍', at: second(3), on: false);
      expect(shown(row)?.reactions, isEmpty);

      final other = message(2);
      showChat([row, other]);
      await react(other, '👍', at: second(3), on: false);
      await react(other, '👍', at: second(1));
      expect(shown(other)?.reactions, isEmpty);
    });
  });

  group('an action that comes before its message', () {
    test('waits, is applied oldest first on the row the last one left, and '
        'waits no more', () async {
      final row = message(1, text: 'first');
      final t = base.add(const Duration(minutes: 1));
      // Two reactions of one person: only their order says which one stays.
      await react(row, '👍', at: t.add(const Duration(seconds: 2)));
      await react(row, '❤️', at: t.add(const Duration(seconds: 1)));
      await edit(row, 'second', at: t);
      expect(await parkedFor(row), 3);
      await store(row);
      showChat([row]);

      await rows.applyParked(row);

      expect(shown(row)?.content, 'second');
      expect(shown(row)?.reactions, {
        '👍': [bob],
      });
      expect(await parkedFor(row), 0);
    });

    test('is applied the same way in a chat nobody has open, whose row is its '
        'record alone', () async {
      final row = message(1, text: 'first');
      await react(row, '👍');
      await edit(row, 'second');
      await store(row);

      await rows.applyParked(row);

      final record = await recordOf(row);
      expect(record?['content'], 'second');
      expect(record?['reactions'], {
        '👍': [bob],
      });
    });

    test(
      'that is not sound is passed over, and the others are applied',
      () async {
        final row = message(1);
        await encryption.store.parkBoxAction(chat, wireOf(row), {
          'a': bob,
          't': E2eEnvelope.typeReact,
          'ts': base.millisecondsSinceEpoch,
        }, receivedAt: DateTime.now());
        await react(row, '👍');
        showChat([row]);

        await rows.applyParked(row);

        expect(shown(row)?.reactions, {
          '👍': [bob],
        });
      },
    );

    test('does not wait for a message that can never land here', () async {
      final carols = message(1, from: carol);
      await react(carols, '👍');
      expect(await parkedFor(carols), 0, reason: 'of neither party');

      final gone = message(2);
      await rows.deleteForEveryone(chat, wireOf(gone));
      await react(gone, '👍');
      expect(await parkedFor(gone), 0, reason: 'deleted for everyone');

      final elsewhere = message(3, at: carolChat);
      await store(elsewhere);
      final named = message(3);
      await react(named, '👍');
      expect(await parkedFor(named), 0, reason: "another chat's message");

      final old = message(4, id: 77);
      timeline.addRow(old);
      await react(old, '👍');
      expect(await parkedFor(old), 0, reason: 'known, not as a box message');
      showChat([old]);
      showChat([], at: carolChat);
      await react(old, '👍');
      expect(await parkedFor(old), 0, reason: 'known in the warm cache');
    });

    test('is applied at once when the message landed while it was being '
        'parked', () async {
      final row = message(1);
      final hold = encryption.parkHold = Completer();
      final reacting = react(row, '👍');
      await settle();
      expect(log, ['park']);
      showChat([row]);
      hold.complete();
      await reacting;

      expect(shown(row)?.reactions, {
        '👍': [bob],
      });
    });
  });

  group("a chat's pin", () {
    BoxPin? pin() => conversations.boxPinOf(chat);
    int? onBanner() => conversations.getConversationById(chat)?.pinnedMessageId;

    Future<void> pinBy(MessageModel target, Duration after) => act(
      E2eEnvelope.typePin,
      target,
      at: base.add(after),
      on: true,
    );

    test('shows the message of the newest pin, and an unpin takes it off '
        'whatever it names', () async {
      final first = message(1);
      final second = message(2);
      showChat([first, second]);

      await pinBy(first, const Duration(minutes: 2));
      expect(onBanner(), first.id);
      await pinBy(second, const Duration(minutes: 1));
      expect(onBanner(), first.id, reason: 'an older pin that came late');

      await act(
        E2eEnvelope.typePin,
        message(9),
        at: base.add(const Duration(minutes: 3)),
        on: false,
      );
      expect(pin()?.pinned, isFalse);
      expect(onBanner(), isNull);
    });

    test(
      'is found among the stored messages once, when they are read',
      () async {
        final row = message(1);
        await store(row);
        conversations.applyBoxPin(
          chat,
          BoxPin(at: base, senderId: bob, wireId: row.wireId),
        );
        expect(onBanner(), isNull);
        await rows.mergeStored(chat);
        expect(onBanner(), row.id);
        var told = 0;
        conversations.addListener(() => told++);

        await rows.mergeStored(chat);

        expect(told, 0);
      },
    );

    test('pinned anew while its message was looked for keeps the new '
        'one', () async {
      final row = message(1);
      await store(row);
      conversations.applyBoxPin(
        chat,
        BoxPin(at: base, senderId: bob, wireId: row.wireId),
      );
      final unpinned = BoxPin(at: base.add(const Duration(minutes: 1)));
      conversations.onPinRead = () => rows.takePin(chat, unpinned);

      await rows.mergeStored(chat);

      expect(pin()?.pinned, isFalse);
      expect(onBanner(), isNull);
    });

    test('whose account signed out while its message was looked for is not '
        'put on the chat of the next one', () async {
      final row = message(1);
      await store(row);
      conversations
        ..applyBoxPin(
          chat,
          BoxPin(at: base, senderId: bob, wireId: row.wireId),
        )
        ..onPinRead = conversations.clearAll;

      await rows.mergeStored(chat);

      expect(pin(), isNull);

      // The next account's own pin in that chat, older than the first one's.
      final older = BoxPin(
        at: base.subtract(const Duration(days: 1)),
        senderId: carol,
        wireId: 'wire-theirs',
      );
      conversations
        ..applyBoxPin(
          chat,
          BoxPin(at: base, senderId: bob, wireId: row.wireId),
        )
        ..onPinRead = () => conversations.applyBoxPin(chat, older);

      await rows.mergeStored(chat);

      expect(pin()?.wire, older.wire);
    });
  });

  group('an action kept from before that finds a message whose timer waits for '
      'the encryption (#456)', () {
    late MessageModel fleeting;
    setUp(() async {
      fleeting = message(1, text: 'secret', ttl: 3600);
      await store(fleeting);
      encryption.ready = false;
      port.early = EarlyRecords.open;
    });

    test('is done to its record, and its words do not come up in a reply that '
        'quotes it', () async {
      final reply = message(
        2,
        text: 'yes',
        // A quote kept without the words, which are looked up.
        quoting: message(1, text: 'Encrypted message', ttl: 3600),
      );
      showChat([reply]);

      await react(fleeting, '👍', actor: own);

      expect((await recordOf(fleeting))?['reactions'], isNotEmpty);
      expect(shown(reply)?.replyTo?.content, 'Encrypted message');

      // Once everything may be shown they are there for it.
      encryption.ready = true;
      await react(fleeting, '❤️', actor: own);
      expect(shown(reply)?.replyTo?.content, 'secret');
    });

    test('pins it, and the banner does not show it yet', () async {
      showChat([]);

      await act(E2eEnvelope.typePin, fleeting, actor: own, on: true);

      final conversation = conversations.getConversationById(chat);
      expect(conversations.boxPinOf(chat)?.wireId, fleeting.wireId);
      expect(conversation?.pinnedMessageId, isNull);
      expect(conversation?.pinnedMessagePreview, isNull);
    });
  });

  group('an action whose message was being looked up when another account '
      'signed in, which holds a message of its own under that local id, leaves '
      'that one alone (program §10 row 27):', () {
    late MessageModel mine;
    late MessageModel theirs;

    /// The other account signs in, its message in the chat on screen.
    Future<void> signIn() async {
      chains.reset(ReadReset.signOut);
      await encryption.store.initialize(
        own + 1,
        checkServerIdentity: () async =>
            const ServerIdentityGuard(exists: false),
      );
      await store(theirs);
      showChat([theirs]);
    }

    /// Bob's edit or delete of [mine], in a read of his.
    Future<void> read(Future<void> Function() action) =>
        chains.run(bob, action);

    setUp(() async {
      mine = message(1);
      theirs = message(1, wire: 'wire-theirs', text: 'theirs');
      await store(mine);
    });

    <String, void Function()>{
      'its id found': () => encryption.onWireLooked = signIn,
      'its record read': () => encryption.onRecordRead = signIn,
    }.forEach((moment, hold) {
      test('an edit, $moment', () async {
        hold();

        await read(() => edit(mine, 'new'));

        expect((await recordOf(theirs))?['content'], 'theirs');
        expect(shown(theirs)?.content, 'theirs');
      });

      test('a delete for everyone, $moment', () async {
        hold();

        await read(() => act(E2eEnvelope.typeDelete, mine));

        expect((await recordOf(theirs))?['content'], 'theirs');
        expect(shown(theirs), isNotNull);
      });
    });

    test('and an edit that finds no message does not wait with its words in '
        "the other account's park", () async {
      encryption.onWireLooked = signIn;

      await read(() => edit(message(9), 'words'));

      expect(await parkedFor(message(9)), 0);
    });
  });

  group('a delete for everyone', () {
    test('is noted before anything is removed, and an unsaved row goes with '
        'it', () async {
      final row = message(1);
      await store(row);
      showChat([row]);
      timeline.holdUnsaved(row);
      begin();

      await rows.deleteForEveryone(chat, wireOf(row));
      await settle();

      expect(log, ['tombstone', 'purge 1']);
      expect(shown(row), isNull);
      expect(timeline.unsaved(row.id), isNull);
      expect(await recordOf(row), isNull);
    });

    test('of a message this device never held takes its words out of the '
        'replies to it, shown and stored, and leaves a quote of another '
        'sender alone', () async {
      final quoted = message(1, text: 'secret', wire: 'wire-same');
      final ours = message(2, from: own, text: 'mine', wire: 'wire-same');
      final reply = message(3, from: own, quoting: quoted);
      final other = message(4, quoting: ours);
      final closed = message(5, quoting: quoted);
      for (final m in [reply, other, closed]) {
        await store(m);
      }
      showChat([reply, other]);
      begin();

      await rows.deleteForEveryone(chat, wireOf(quoted));

      expect(raises, 1);
      expect(shown(reply)?.replyTo?.content, '');
      expect(shown(reply)?.replyTo?.id, 0);
      expect(shown(other)?.replyTo?.content, 'mine');
      for (final m in [reply, closed]) {
        final quote = (await recordOf(m))!['replyTo'] as Map<String, dynamic>;
        expect(quote['content'], '', reason: '${m.id}');
      }
      final kept = (await recordOf(other))!['replyTo'] as Map<String, dynamic>;
      expect(kept['content'], 'mine');
    });

    test(
      'takes the pin of it off at the time of the pin, and no other pin',
      () async {
        final row = message(1);
        final other = message(2);
        showChat([row, other]);
        final at = base.add(const Duration(minutes: 1));
        rows.takePin(
          chat,
          BoxPin(at: at, senderId: bob, wireId: row.wireId),
          shown: row,
        );

        await rows.deleteForEveryone(chat, wireOf(other));
        expect(conversations.boxPinOf(chat)?.wire, wireOf(row));

        await rows.deleteForEveryone(chat, wireOf(row));
        expect(conversations.boxPinOf(chat)?.pinned, isFalse);
        expect(conversations.boxPinOf(chat)?.at, at);
        expect(
          conversations.getConversationById(chat)?.pinnedMessageId,
          isNull,
        );
      },
    );
  });

  group('a message deleted here', () {
    test('leaves the chat list the newest message still held, nothing in an '
        'empty chat, and its preview when that one was not deleted', () {
      final first = message(1);
      final second = message(2);
      final third = message(3);
      showChat([first, second, third]);
      conversations.updateLastMessage(chat, third);

      rows.deleteHere(third.id, chat);
      expect(conversations.lastMessages[chat]?.id, second.id);

      rows.deleteHere(first.id, chat);
      expect(conversations.lastMessages[chat]?.id, second.id);

      rows.deleteHere(second.id, chat);
      expect(conversations.lastMessages, isNot(contains(chat)));
      expect(timeline.hasCache(chat), isFalse);

      // Carol's chat is not the open one: none of its rows is held here.
      final newest = message(5, from: carol, at: carolChat);
      conversations.updateLastMessage(carolChat, newest);
      rows.deleteHere(kFirstLocalMessageId + 4, carolChat);
      expect(conversations.lastMessages[carolChat]?.id, newest.id);
    });

    test('leaves the later stored one of two sent in the same millisecond, as '
        'the chat shows them', () {
      final at = base.add(const Duration(seconds: 1));
      final all = [message(1, sentAt: at), message(2, sentAt: at), message(3)];
      showChat(all);
      conversations.updateLastMessage(chat, all[2]);
      rows.deleteHere(all[2].id, chat);
      expect(conversations.lastMessages[chat]?.id, all[1].id);
    });

    // Program §10 row 25: the rows of such a chat are in the store alone.
    group('in a chat that is not open', () {
      /// Carol's messages [all] are stored and the newest is the chat list's.
      Future<void> stored(List<MessageModel> all) async {
        for (final m in all) {
          await store(m);
        }
        conversations.updateLastMessage(carolChat, all.last);
      }

      MessageModel carols(int n, {int? ttl, DateTime? sentAt}) =>
          message(n, from: carol, at: carolChat, ttl: ttl, sentAt: sentAt);

      int? preview() => conversations.lastMessages[carolChat]?.id;

      test('deleted for everyone, leaves the chat list the newest stored '
          'one', () async {
        final all = [carols(1), carols(2), carols(3)];
        await stored(all);
        await rows.deleteForEveryone(carolChat, wireOf(all[2]));
        await settle();
        expect(preview(), all[1].id);
        await rows.deleteForEveryone(carolChat, wireOf(all[1]));
        await settle();
        expect(preview(), all[0].id);
        await rows.deleteForEveryone(carolChat, wireOf(all[0]));
        await settle();
        expect(conversations.lastMessages, isNot(contains(carolChat)));
      });

      test('its text is gone from the chat list at once', () async {
        final all = [carols(1), carols(2)];
        await stored(all);
        rows.deleteHere(all[1].id, carolChat);
        expect(preview(), isNull);
        await settle();
        expect(preview(), all[0].id);
      });

      test('no message that has run out is shown again', () async {
        final old = base.subtract(const Duration(days: 2));
        final all = [
          carols(1),
          carols(2, ttl: 60, sentAt: old.add(const Duration(days: 1))),
          carols(3),
        ];
        await stored([carols(1, sentAt: old), all[1], all[2]]);
        rows.deleteHere(all[2].id, carolChat);
        await settle();
        expect(preview(), all[0].id);
      });

      test('one deleted for everyone whose record outlived that is not shown '
          'again', () async {
        final all = [carols(1), carols(2), carols(3)];
        await stored(all);
        await encryption.addBoxTombstone(wireOf(all[1]));
        rows.deleteHere(all[2].id, carolChat);
        await settle();
        expect(preview(), all[0].id);
      });

      test('two deleted in one turn leave the one before them', () async {
        final all = [carols(1), carols(2), carols(3)];
        await stored(all);
        rows
          ..deleteHere(all[2].id, carolChat)
          ..deleteHere(all[1].id, carolChat);
        await settle();
        expect(preview(), all[0].id);
      });

      test('the last ones of two chats that run out in one moment leave each '
          'chat its own older one', () async {
        MessageModel ranOut(MessageModel m) => m.copyWith(expiresAt: base);
        final bobs = [message(1), ranOut(message(2, ttl: 60))];
        final hers = [carols(3), ranOut(carols(4, ttl: 60))];
        for (final m in bobs) {
          await store(m);
        }
        await stored(hers);
        conversations.updateLastMessage(chat, bobs[1]);
        rows.showLastLeft([chat, carolChat]);
        await settle();
        expect(conversations.lastMessages[chat]?.id, bobs[0].id);
        expect(preview(), hers[0].id);
      });

      test('one of several chats cleared together leaves nothing until their '
          'purge is over', () async {
        final purge = Completer<PlaintextPurgeResult>();
        encryption.chatsPurge = purge.future;
        rows.purge([chat, carolChat]);
        final all = [carols(1), carols(2)];
        await stored(all);
        rows.deleteHere(all[1].id, carolChat);
        await settle();
        expect(preview(), isNull);
        purge.complete(const PlaintextPurgeResult.empty());
        await settle();
        expect(preview(), all[0].id);
      });

      test('one of a chat whose purge failed leaves the one before '
          'it', () async {
        encryption.chatsPurge = Future.error(StateError('disk full'));
        rows.purge([carolChat]);
        final all = [carols(1), carols(2)];
        await stored(all);
        rows.deleteHere(all[1].id, carolChat);
        await settle();
        expect(preview(), all[0].id);
      });

      // The rows of a cleared chat are not marked deleted one by one, and
      // chat ids mean something else in another account.
      for (final (what, meanwhile) in <(String, void Function())>[
        (
          'the chat is cleared',
          () => conversations.updateLastMessage(carolChat, null),
        ),
        (
          'all stored messages are wiped',
          () => conversations.onLocalHistoryWiped(),
        ),
        ('the account signs out', () => conversations.clearAll()),
        ('another one signs in', () => conversations.onConnect(false)),
        (
          'the chat is deleted',
          () => conversations.deleteConversation(carolChat),
        ),
        (
          'the friend is removed',
          () => conversations.removeConversationsForUser(carol),
        ),
      ]) {
        test('nothing comes back when $what while the records are '
            'read', () async {
          final all = [carols(1), carols(2)];
          await stored(all);
          rows.deleteHere(all[1].id, carolChat);
          meanwhile();
          await settle();
          expect(preview(), isNull);
        });
      }

      test('one that arrives while the records are read stays the last one, '
          'whatever its clock says', () async {
        final all = [carols(1), carols(2)];
        await stored(all);
        rows.deleteHere(all[1].id, carolChat);
        final arrived = carols(3, sentAt: base);
        conversations.updateLastMessage(carolChat, arrived);
        await settle();
        expect(preview(), arrived.id);
      });

      test('a newer one a catch-up brings while the records are read '
          'stays', () async {
        final all = [carols(1), carols(2)];
        await stored(all);
        rows.deleteHere(all[1].id, carolChat);
        final brought = carols(3);
        conversations.applyNewerLastMessages({carolChat: brought});
        expect(conversations.rowTimeOf(carolChat), brought.createdAt);
        await settle();
        expect(preview(), brought.id);
      });

      // The first answer was read before the chat was cleared, or under the
      // account that left.
      for (final (what, meanwhile) in <(String, void Function())>[
        (
          'the chat was cleared',
          () => conversations.updateLastMessage(carolChat, null),
        ),
        ('another account signed in', () => conversations.onConnect(false)),
      ]) {
        test('an answer read before $what does not settle the question asked '
            'after it', () async {
          final all = [carols(1), carols(2)];
          await stored(all);
          final before = Completer<void>();
          final after = Completer<void>();
          encryption.readHolds.addAll([before, after]);
          rows.deleteHere(all[1].id, carolChat);
          await settle();
          meanwhile();
          final late = carols(3);
          conversations.updateLastMessage(carolChat, late);
          rows.deleteHere(late.id, carolChat);
          await settle();

          before.complete();
          await settle();
          expect(preview(), isNull);
          after.complete();
          await settle();
        });
      }

      test('one edited while the records are read is shown with its new '
          'words', () async {
        final all = [carols(1), carols(2)];
        await stored(all);
        final hold = Completer<void>();
        encryption.readHolds.add(hold);
        rows.deleteHere(all[1].id, carolChat);
        await settle();
        await rows.update(all[0], (row) => row.copyWith(content: 'new'));
        hold.complete();
        await settle();
        expect(conversations.lastMessages[carolChat]?.content, 'new');
      });

      test('its countdown is not lost when the chat is opened while the '
          'records are read', () async {
        final all = [carols(1, ttl: 60), carols(2)];
        await stored(all);
        final hold = Completer<void>();
        encryption.readHolds.add(hold);
        rows.deleteHere(all[1].id, carolChat);
        await settle();
        showChat([all[0]], at: carolChat);
        view(carolChat);
        rows.startCountdowns(carolChat);
        hold.complete();
        await settle();
        expect(preview(), all[0].id);
        expect(conversations.lastMessages[carolChat]?.expiresAt, isNotNull);
      });

      test('one that runs out while the records are read is not '
          'shown', () async {
        final dying = carols(
          2,
          ttl: 60,
        ).copyWith(expiresAt: wholeMsNow().add(const Duration(seconds: 1)));
        final all = [carols(1), dying, carols(3)];
        await stored(all);
        final hold = Completer<void>();
        encryption.readHolds.add(hold);
        rows.deleteHere(all[2].id, carolChat);
        await Future<void>.delayed(const Duration(milliseconds: 1100));
        hold.complete();
        await settle();
        expect(preview(), all[0].id);
      });

      // A chat without a last message sorts by the day it was made.
      for (final (what, left) in [
        ('the one before it', 1),
        ('nothing', null),
      ]) {
        test('its chat keeps its place in the list while the records are read '
            'and moves once, when $what is left', () async {
          conversations.updateLastMessage(chat, message(5));
          final last = carols(9);
          await stored([if (left != null) carols(left), last]);
          List<int> order() => [
            for (final c in conversations.sortedConversations) c.id,
          ];
          expect(order(), [carolChat, chat]);
          final told = <List<int>>[];
          conversations.addListener(() => told.add(order()));

          rows.deleteHere(last.id, carolChat);
          await settle();

          expect(told, [
            [carolChat, chat],
            [chat, carolChat],
          ]);
          expect(preview(), left == null ? isNull : carols(left).id);
        });
      }

      for (final everywhere in [false, true]) {
        test('one deleted ${everywhere ? 'for everyone' : 'here'} while the '
            'records are read for the one after it is never shown', () async {
          final all = [carols(1), carols(2), carols(3)];
          await stored(all);
          final hold = Completer<void>();
          encryption.readHolds.add(hold);
          final shown = <int?>[];
          conversations.addListener(() => shown.add(preview()));

          rows.deleteHere(all[2].id, carolChat);
          await settle();
          everywhere
              ? await rows.deleteForEveryone(carolChat, wireOf(all[1]))
              : rows.deleteHere(all[1].id, carolChat);
          hold.complete();
          await settle();

          expect(shown, [null, all[0].id]);
        });
      }
    });

    test(
      'takes its words out of the replies to it, shown and stored',
      () async {
        final quoted = message(1, text: 'secret');
        final reply = message(2, from: own, quoting: quoted);
        await store(reply);
        showChat([quoted, reply]);

        rows.deleteHere(quoted.id, chat);
        await settle();

        expect(shown(reply)?.replyTo?.content, '');
        final quote =
            (await recordOf(reply))!['replyTo'] as Map<String, dynamic>;
        expect(quote['content'], '');
      },
    );

    test('whose record could not be purged is on record, and nothing else '
        'comes of the error (program §10 row 24)', () async {
      await E2ePersistentDiag.clear();
      encryption.purgeError = 'disk full';
      final row = message(1);
      showChat([row]);
      final escaped = <Object>[];

      runZonedGuarded(
        () => rows.deleteHere(row.id, chat),
        (error, _) => escaped.add(error),
      );
      await settle();

      expect(escaped, isEmpty);
      expect(
        [
          for (final line in E2ePersistentDiag.entries)
            if (line.contains(' PLAINTEXT_PURGE_THREW | '))
              line.split(' | ').last,
        ],
        ['{error: Bad state: disk full}'],
      );
    });
  });

  // The chat list has a copy of its own. The read mark brings it the deadline
  // too, but only once a device took the receipt.
  test('a countdown starts in the chat list as well when the friend cannot be '
      'told that his message was read', () async {
    final row = message(1, ttl: 60);
    await store(row);
    showChat([row]);
    conversations.updateLastMessage(chat, row);
    box.refuse.add(4);

    rows.markRead(chat);
    await settle();

    expect(shown(row)?.deliveryStatus, MessageDeliveryStatus.delivered);
    expect(conversations.lastMessages[chat]?.expiresAt, isNotNull);
  });

  test('a countdown that starts on an older message leaves the chat list its '
      'last one', () async {
    final older = message(1, ttl: 60);
    final newest = message(2, from: own);
    showChat([older, newest]);
    conversations.updateLastMessage(chat, newest);

    rows.startCountdowns(chat);
    await settle();

    expect(shown(older)?.expiresAt, isNotNull);
    expect(conversations.lastMessages[chat]?.id, newest.id);
  });

  group('a countdown that starts while another change of the row is on its way '
      'stays, in the chat and in the record (program §10 row 23):', () {
    Future<void> expectCounting(MessageModel row) async {
      expect(shown(row)?.expiresAt, isNotNull);
      if (cached(row) case final copy?) expect(copy.expiresAt, isNotNull);
      expect((await recordOf(row))?['ttlFrom'], isA<int>());
    }

    test('the chat is opened with messages waiting and the switch off, which '
        'marks them read', () async {
      receipts(on: false);
      final waiting = [for (var n = 1; n <= 3; n++) message(n, ttl: 60)];
      for (final row in waiting) {
        await store(row);
      }

      await rows.mergeStored(chat);
      await settle();

      for (final row in waiting) {
        await expectCounting(row);
        expect(shown(row)?.deliveryStatus, MessageDeliveryStatus.read);
        expect((await recordOf(row))?['tick'], 'read');
      }
    });

    test('an edit arrives', () async {
      final row = message(1, ttl: 60);
      await store(row);
      showChat([row]);

      final edited = edit(row, 'new');
      rows.startCountdowns(chat);
      await edited;

      expect(shown(row)?.content, 'new');
      await expectCounting(row);
    });

    test('a reaction arrives', () async {
      final row = message(1, ttl: 60);
      await store(row);
      showChat([row]);

      final reacted = react(row, '👍');
      rows.startCountdowns(chat);
      await reacted;

      expect(shown(row)?.reactions, {
        '👍': [bob],
      });
      await expectCounting(row);
    });

    test('the message it quotes is deleted for everyone', () async {
      final quoted = message(1, from: own, text: 'secret');
      final replies = [
        for (var n = 2; n <= 3; n++) message(n, ttl: 60, quoting: quoted),
      ];
      for (final row in replies) {
        await store(row);
      }
      showChat(replies);
      // The words left the chat; the replies' records are written one by one.
      encryption.onStore = () => rows.startCountdowns(chat);

      await rows.deleteForEveryone(chat, wireOf(quoted));
      await settle();

      for (final row in replies) {
        expect(shown(row)?.replyTo?.content, '');
        await expectCounting(row);
      }
    });
  });

  group('a chat being shown', () {
    test(
      'starts its countdowns, then reports it read, then marks it seen; '
      'its stored rows, merged in later, are reported and marked first',
      () async {
        final row = message(1, ttl: 60);
        await store(row);
        showChat([row]);
        begin();

        rows.markRead(chat);
        expect(log, ['store 1', 'report', 'seen']);
        await settle();

        final late = message(2, ttl: 60);
        await store(late);
        conversations.applyBoxPin(
          chat,
          BoxPin(at: base, senderId: bob, wireId: late.wireId),
        );
        begin();
        conversations.addListener(() {
          final pinned = conversations
              .getConversationById(chat)
              ?.pinnedMessageId;
          if (pinned != null) log.add('pin');
        });

        await rows.mergeStored(chat);

        expect(log.take(4), ['report', 'seen', 'store 2', 'pin']);
        expect(shown(late)?.expiresAt, isNotNull);
      },
    );

    test('in a hidden app starts, reports and marks nothing', () async {
      final row = message(1, ttl: 60);
      await store(row);
      showChat([row]);
      conversations.setClientVisible(false);
      begin();

      rows
        ..markRead(chat)
        ..reportShown()
        ..shownAgain()
        ..startCountdowns(chat);
      await rows.mergeStored(chat);
      await settle();

      expect(shown(row)?.expiresAt, isNull);
      expect(reported(), isEmpty);
      expect(encryption.seen, isEmpty);
    });

    test('is read as a whole once the app is visible again', () async {
      final row = message(1, ttl: 60);
      await store(row);
      showChat([row]);
      conversations.setClientVisible(false);
      begin();
      rows.markRead(chat);
      expect(log, isEmpty);

      conversations.setClientVisible(true);
      rows.shownAgain();
      expect(log, ['store 1', 'report', 'seen']);
      await settle();
      expect(shown(row)?.expiresAt, isNotNull);
    });

    test('is not read then when its rows are only left over', () async {
      final row = message(1, ttl: 60);
      await store(row);
      showChat([row]);
      view(null);
      begin();

      rows.shownAgain();
      await settle();

      expect(log, isEmpty);
      expect(shown(row)?.expiresAt, isNull);
      expect(encryption.seen, isEmpty);
    });

    test(
      'while another chat is on screen starts, reports and marks nothing',
      () async {
        final row = message(1, ttl: 60);
        showChat([row]);
        view(carolChat);
        begin();

        rows.markRead(chat);
        await settle();

        expect(shown(row)?.expiresAt, isNull);
        expect(reported(), isEmpty);
        expect(encryption.seen, isEmpty);
      },
    );

    test('is the one last opened while the chat list names none', () async {
      final row = message(1);
      showChat([row]);
      view(null);

      rows.reportShown();
      await settle();

      expect(reported(), [
        [row.wireId],
      ]);
    });

    test('names each message of the friend not reported yet, once, and they '
        'are read then, here and after a restart', () async {
      final first = message(1);
      final read = message(2, status: MessageDeliveryStatus.read);
      final ours = message(3, from: own);
      final last = message(4);
      await store(first);
      await encryption.store.oweBoxDelivered(own, bob, first.wireId!);
      showChat([first, read, ours, last]);

      rows
        ..markRead(chat)
        ..markRead(chat);
      await settle();

      expect(reported(), [
        [first.wireId, last.wireId],
      ]);
      expect(shown(first)?.deliveryStatus, MessageDeliveryStatus.read);
      expect(shown(last)?.deliveryStatus, MessageDeliveryStatus.read);
      expect((await recordOf(first))?[kBoxTickKey], 'read');
      expect(await encryption.store.boxOwedDelivered(own), isEmpty);
    });

    test('reports more than a hundred messages in several receipts, and one no '
        'device took does not keep the next from going', () async {
      final all = [for (var n = 1; n <= 101; n++) message(n)];
      showChat(all);
      box.refuse.add(4);
      final firstAnswer = box.hold = Completer<void>();
      rows.markRead(chat);
      await settle();
      final secondAnswer = box.hold = Completer<void>();
      firstAnswer.complete();
      await settle();
      box.refuse.clear();
      secondAnswer.complete();
      await settle();

      expect(reported().map((wires) => wires.length), [100, 1]);
      expect(
        shown(all.first)?.deliveryStatus,
        MessageDeliveryStatus.delivered,
      );
      expect(shown(all.last)?.deliveryStatus, MessageDeliveryStatus.read);
    });

    test('whose read receipt no device took names the message again the next '
        'time', () async {
      final row = message(1);
      showChat([row]);
      box.refuse.add(4);
      rows.markRead(chat);
      await settle();
      expect(shown(row)?.deliveryStatus, MessageDeliveryStatus.delivered);
      box.refuse.clear();

      rows.markRead(chat);
      await settle();

      expect(reported(), hasLength(2));
      expect(shown(row)?.deliveryStatus, MessageDeliveryStatus.read);
    });

    test(
      'with the switch off marks its messages read and tells nobody',
      () async {
        final row = message(1);
        showChat([row]);
        receipts(on: false);

        rows.markRead(chat);
        await settle();

        expect(shown(row)?.deliveryStatus, MessageDeliveryStatus.read);
        expect(box.delivered, isEmpty);
      },
    );

    test('starts the countdown of a received message once, on the row, its '
        'cache and its record', () async {
      final row = message(1, ttl: 60);
      final ours = message(2, from: own, ttl: 60);
      final capped = message(
        3,
        ttl: 60,
        sentAt: base.subtract(const Duration(days: 2)),
      );
      final running = message(
        4,
        ttl: 60,
        expiresAt: base.add(const Duration(hours: 1)),
      );
      await store(row);
      timeline.holdUnsaved(row);
      showChat([row, ours, running]);
      timeline.addRow(capped);
      begin();

      rows.startCountdowns(chat);
      final deadline = shown(row)?.expiresAt;
      await settle();

      expect(deadline, isNotNull);
      expect(cached(row)?.expiresAt, deadline);
      expect(timeline.unsaved(row.id)?.expiresAt, deadline);
      expect((await recordOf(row))?['ttlFrom'], isA<int>());
      expect(shown(ours)?.expiresAt, isNull);
      expect(shown(capped)?.expiresAt, isNull);
      expect(shown(running)?.expiresAt, running.expiresAt);
      expect(log, ['store 1']);
      expect(raises, 1);

      rows.startCountdowns(chat);
      expect(shown(row)?.expiresAt, deadline);
      expect(raises, 1);
    });

    test('moves its seen mark to the newest message of the friend, and writes '
        'it only when it moves', () {
      final first = message(1);
      final second = message(2);
      final ours = message(3, from: own);
      showChat([first, second, ours]);

      rows
        ..markRead(chat)
        ..markRead(chat);
      expect(encryption.seen, [(chat, second.createdAt)]);

      timeline.addRow(message(4));
      rows.markRead(chat);
      expect(encryption.seen, hasLength(2));
    });
  });

  group('the stored messages of a chat', () {
    test('join the rows it holds, each once, without one deleted here or '
        'expired', () async {
      final held = message(1, status: MessageDeliveryStatus.read);
      final stored = message(2, status: MessageDeliveryStatus.read);
      final deleted = message(3);
      final expired = message(4, ttl: 60, expiresAt: base);
      for (final m in [held, stored, deleted, expired]) {
        await store(m);
      }
      showChat([held]);
      encryption.purgeHold = Completer();
      rows.deleteHere(deleted.id, chat);
      begin();

      await rows.mergeStored(chat);

      expect(timeline.rows.map((m) => m.id), [held.id, stored.id]);
      expect(cached(stored), isNotNull);
      expect(raises, 1);
    });

    test('make the open chat one that was read, told once; before the '
        'encryption is ready nothing was read (#456)', () async {
      showChat([]);
      encryption.ready = false;
      begin();
      await rows.mergeStored(chat);
      expect(rows.storedRead(chat), isFalse);
      expect(raises, 0);

      encryption.ready = true;
      await rows.mergeStored(chat);
      await rows.mergeStored(chat);

      expect(rows.storedRead(chat), isTrue);
      expect(rows.storedRead(carolChat), isFalse);
      expect(raises, 1);

      // A later read that finds more (a history import) is told again.
      await store(message(1));
      await rows.mergeStored(chat);
      expect(timeline.rows, hasLength(1));
      expect(raises, 2);
    });

    test('are known until the chat is left, not for the next opening, and a '
        'resume keeps them known (#456)', () async {
      Future<void> open() async {
        timeline.openChat(chat, const [], base);
        expect(rows.storedRead(chat), isFalse);
        await rows.mergeStored(chat);
        expect(rows.storedRead(chat), isTrue);
      }

      await open();
      timeline.openChat(chat, const [], base);
      expect(rows.storedRead(chat), isTrue);

      timeline.openChat(carolChat, const [], base);
      expect(rows.storedRead(carolChat), isFalse);
      await open();
      for (final reset in [
        TimelineReset.chatClosed,
        TimelineReset.freshConnect,
        TimelineReset.signOut,
      ]) {
        timeline.reset(reset);
        await open();
      }
    });

    test('of a chat left meanwhile, or of the account signed in before, say '
        'nothing of the open one (#456)', () async {
      Future<void> during(void Function() then) async {
        final hold = Completer<void>();
        encryption.readHolds.add(hold);
        timeline.openChat(chat, const [], base);
        final read = rows.mergeStored(chat);
        then();
        hold.complete();
        await read;
      }

      await during(() => timeline.openChat(carolChat, const [], base));
      expect(rows.storedRead(carolChat), isFalse);
      await during(() => account.userId = carol);
      expect(rows.storedRead(chat), isFalse);
    });

    test('do not join another chat opened while they were read', () async {
      await store(message(1));

      final merging = rows.mergeStored(chat);
      view(carolChat);
      showChat([], at: carolChat);
      await merging;

      expect(timeline.rows, isEmpty);
      expect(encryption.seen, isEmpty);
    });

    test('do not join once the shell is gone', () async {
      await store(message(1));

      final merging = rows.mergeStored(chat);
      dispose();
      raises = 0;
      await merging;

      expect(raises, 0);
    });

    test('have the attachment that never arrived asked for again, dated by '
        'its message; a new one is asked for at once', () async {
      final id = Uint8List(kBoxMediaIdBytes)..[0] = 7;
      final photo = message(
        1,
        text: '',
        type: MessageType.image,
        mediaUrl: boxMediaUrl(boxB64(id)),
      );
      await store(photo);

      await rows.mergeStored(chat);
      expect(media.asked, [('if missing', boxB64(id), photo.createdAt)]);

      final receivedAt = base.add(const Duration(minutes: 1));
      rows
        ..prefetch(photo, receivedAt)
        ..prefetch(message(2), receivedAt);
      expect(media.asked.skip(1), [('now', boxB64(id), receivedAt)]);
    });
  });

  for (final kind in RowsReset.values) {
    test('a ${kind.name} reset has the seen mark of a chat written again', () {
      showChat([message(1)]);

      rows
        ..markRead(chat)
        ..reset(kind)
        ..markRead(chat);

      expect(encryption.seen, hasLength(2));
    });
  }
}

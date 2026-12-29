import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/services/api_service.dart';
import 'package:fireplace/services/backup/history_backup_service.dart';
import 'package:fireplace/services/box/box_catch_up.dart';
import 'package:fireplace/services/box/box_media_fetcher.dart';
import 'package:fireplace/services/box/box_media_frame.dart';
import 'package:fireplace/services/box/box_media_url.dart';
import 'package:fireplace/services/box/box_sibling_alive.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_store.dart';
import 'package:fireplace/services/encryption/content_kv.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/media_crypto_service.dart';
import 'package:fireplace/services/messaging/account_scope.dart';
import 'package:fireplace/services/messaging/box_link_holder.dart';
import 'package:fireplace/services/messaging/box_link_slot.dart';
import 'package:fireplace/services/messaging/calm_holds.dart';
import 'package:fireplace/services/messaging/chat_directory.dart';
import 'package:fireplace/services/messaging/chat_rows.dart';
import 'package:fireplace/services/messaging/device_lists.dart';
import 'package:fireplace/services/messaging/device_seals.dart';
import 'package:fireplace/services/messaging/frame_sender.dart';
import 'package:fireplace/services/messaging/message_outbox.dart';
import 'package:fireplace/services/messaging/open_chat_timeline.dart';
import 'package:fireplace/services/messaging/owed_frames.dart';
import 'package:fireplace/services/messaging/read_chains.dart';
import 'package:fireplace/services/messaging/sibling_alive.dart';
import 'package:fireplace/services/messaging/sibling_catch_up.dart';
import 'package:fireplace/services/messaging/signal_port.dart';
import 'package:fireplace/services/messaging/signal_sender.dart';
import 'package:fireplace/services/messaging/stored_records.dart';
import 'package:fireplace/services/messaging/timeline.dart';
import 'package:fireplace/services/plaintext_record_codec.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/box_send_fakes.dart';
import '../../support/chat_seed.dart';
import '../../support/device_module_fakes.dart';
import '../../support/unsent_files_fakes.dart';

/// Something to run once, at the moment a fake names.
typedef _Once = Future<void> Function();

/// [DeviceEncryption] over the real record store, with a moment to act in
/// right after each read the catch-up looks at the account or the session
/// behind.
class _CatchUpEncryption extends DeviceEncryption {
  _CatchUpEncryption(super.store);

  /// While true, the store cannot say what it holds.
  bool heldUnknown = false;

  /// While true, the store cannot show a record it was given.
  bool unproven = false;

  _Once? onTombstonesRead;
  _Once? onQuoteLooked;
  _Once? onParkedRead;

  @override
  Future<bool Function(WireKey wire)> boxTombstoneSnapshot() async {
    final snapshot = await super.boxTombstoneSnapshot();
    final then = onTombstonesRead;
    onTombstonesRead = null;
    await then?.call();
    return snapshot;
  }

  @override
  Future<bool?> wireHeldByOther(WireKey wire, int messageId) async =>
      heldUnknown ? null : await super.wireHeldByOther(wire, messageId);

  @override
  Future<bool?> recordExists(int messageId) async =>
      unproven ? null : await super.recordExists(messageId);

  @override
  Future<int?> wireHolder(WireKey wire) async {
    final id = await super.wireHolder(wire);
    final then = onQuoteLooked;
    onQuoteLooked = null;
    await then?.call();
    return id;
  }

  @override
  Future<List<Map<String, dynamic>>> parkedBoxActions(
    int conversationId,
    WireKey wire,
  ) async {
    final parked = await super.parkedBoxActions(conversationId, wire);
    final then = onParkedRead;
    onParkedRead = null;
    await then?.call();
    return parked;
  }
}

/// [DeviceBox] whose media route can answer a download with something else
/// than the blob.
class _CatchUpBox extends DeviceBox {
  BoxResult<Uint8List>? downloadAnswer;

  @override
  Future<BoxResult<Uint8List>> downloadMedia(Uint8List id) async =>
      downloadAnswer ?? await super.downloadMedia(id);
}

/// A content store whose rows are its own, as a phone's are: SharedPreferences
/// holds none of them. It takes no write while [refusing].
class _OwnRows extends Fake implements ContentKv {
  final Map<String, String> rows = {};
  bool refusing = false;

  @override
  String? getString(String key) => rows[key];

  @override
  Future<bool> setString(String key, String value) async {
    if (refusing) return false;
    rows[key] = value;
    return true;
  }
}

/// [BoxCatchUp] with a moment to act in once a stamp was read.
class _State extends BoxCatchUp {
  _State() : super(crypto: _FreshKeys());

  _Once? onLoaded;

  @override
  Future<BoxCatchUpMark> load(
    Future<ContentKv> Function() open,
    int userId,
  ) async {
    final mark = await super.load(open, userId);
    final then = onLoaded;
    onLoaded = null;
    await then?.call();
    return mark;
  }
}

/// A stand-in for AES-256-GCM: a new key and IV for every blob, the body
/// XORed with the key, and a tag only that key and that IV open.
class _FreshKeys extends MediaCryptoService {
  int _sealed = 0;

  @override
  Future<EncryptedMedia> encryptFilled(Uint8List filled) async {
    final n = ++_sealed;
    final key = List.filled(32, n);
    final iv = List.filled(12, 100 + n);
    return EncryptedMedia(
      ciphertext: Uint8List.fromList([
        for (final b in filled) b ^ n,
        ...iv,
        ...key.take(4),
      ]),
      keyBase64: base64Encode(key),
      ivBase64: base64Encode(iv),
    );
  }

  @override
  Future<Uint8List> decrypt(
    Uint8List ciphertext,
    String keyB64,
    String ivB64,
  ) async {
    final key = base64Decode(keyB64);
    final body = ciphertext.length - 16;
    final tag = [...base64Decode(ivB64), ...key.take(4)];
    for (final (i, b) in tag.indexed) {
      if (ciphertext[body + i] != b) throw const FormatException('bad tag');
    }
    return Uint8List.fromList([
      for (final b in ciphertext.take(body)) b ^ key.first,
    ]);
  }
}

/// The chat list, with every web card asked of it.
class _Chats extends ConversationsProvider {
  final List<int> cards = [];

  @override
  void postHiddenArrivalCard(int conversationId) => cards.add(conversationId);
}

/// The attachments whose download was started on arrival.
class _Media extends Fake implements BoxMediaFetcher {
  final List<String> fetched = [];

  @override
  void prefetch(
    int userId,
    Uint8List id, {
    required DateTime receivedAt,
    int? maxBytes,
    void Function(Uint8List ciphertext)? onKept,
  }) => fetched.add(boxB64(id));
}

/// The rules of catch-up sync between this account's own devices (PR 2.5-1 of
/// the messaging refactor; owner decision 102): when a device that was away
/// asks and whom, what the asked one hands over, and what becomes of it here.
/// Each test is red under a recorded mutant (`scripts/messaging-mutants.mjs`,
/// ids CU and SM). What the shell does with the module (who starts a tick, what
/// resets it) is in `messaging_shell_receive_ground_test.dart` and
/// `messaging_shell_reset_calls_test.dart`.
///
/// This device is device 1 of account 5, whose other live devices are 3 and 6.
/// Bob (2) has chat 10.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const own = 5;
  const other = 7;
  const bob = 2;
  const laptop = 3;
  const tablet = 6;
  const chat = 10;

  late SiblingCatchUp catchUp;
  late _State state;
  late _CatchUpEncryption encryption;
  late _CatchUpBox box;
  late DeviceFriendLink friends;
  late _Media media;
  late _Chats conversations;
  late ContactStore store;

  /// Runs once, after the contact store's next locked write and before its
  /// caller goes on.
  _Once? onStoreWritten;

  /// Opens the content store the stamp is kept in: the encryption layer's
  /// own, until a test puts another in its place.
  late Future<ContentKv> Function() stamps;

  /// This moment, in whole ms.
  late DateTime now;

  /// A new shell for account 5 on the same box and stores: [catchUp] is its
  /// module from then on. The encryption layer or the chat list is not handed
  /// over yet where said.
  late void Function({bool encryption, bool chats}) start;

  /// What [start] left out is handed over.
  late void Function() wireEncryption;
  late void Function() wireChats;

  /// Whoever is signed in signs out, and [signIn] signs account [user] in
  /// after that.
  late void Function() signOut;
  late void Function(int user) signIn;

  /// The box takes frames and holds media ([on]), or is not there.
  late void Function({required bool on}) outbox;

  /// A connect looks the device lists up.
  late void Function() refresh;

  /// Runs [read] as the box reader runs a frame of our own devices.
  late Future<bool> Function(Future<bool> Function() read) onReader;

  /// [chat]'s rows are the open chat's, whatever the chat list names; and the
  /// rows that are open.
  late void Function(int chat) openRows;
  late List<MessageModel> Function() shown;

  /// The shell is gone.
  late void Function() dispose;

  Future<void> settle() async {
    for (var i = 0; i < 60; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    now = DateTime.fromMillisecondsSinceEpoch(
      DateTime.now().millisecondsSinceEpoch,
      isUtc: true,
    );
    final service = EncryptionService();
    await service.initialize(
      own,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    stamps = () => service.contentKv;
    encryption = _CatchUpEncryption(service)
      ..lists[own] = deviceList(3, [1, laptop, tablet])
      ..lists[other] = deviceList(3, [1, laptop, tablet])
      ..lists[bob] = enrolledList([4])
      ..sessions.addAll({
        for (final user in [own, other])
          for (final device in [laptop, tablet]) (user, device),
        (bob, 4),
      });
    onStoreWritten = null;
    final kv = await PrefsContentKv.open();
    store = ContactStore(
      open: () async => kv,
      lock: <T>(_, write) async {
        final written = await write();
        final then = onStoreWritten;
        onStoreWritten = null;
        await then?.call();
        return written;
      },
      accepts: (_) => true,
    );
    await store.open(own);
    // A friend's address: only then a connect looks lists up.
    box = _CatchUpBox()
      ..addresses[bob] = {4: boxAddress(4)}
      ..siblings.addAll({
        laptop: boxAddress(laptop),
        tablet: boxAddress(tablet),
      });
    friends = DeviceFriendLink();
    media = _Media();
    conversations = _Chats()
      ..contactStore = store
      ..setCurrentUserId(own);
    seedConversations(conversations, [
      {
        ...boxSendConversation(),
        'userOne': {'id': own, 'username': 'alice', 'tag': '0005'},
      },
    ]);

    late AccountScope account;
    late EncryptionSignalPort signal;
    late ConversationsChatDirectory directory;
    late BoxLinkHolder links;
    late BoxDeviceLists lists;
    late ReadChains chains;
    late Timeline timeline;
    late void Function() endModules;
    dispose = () {
      if (account.disposed) return;
      account.dispose();
      endModules();
    };
    outbox = ({required on}) => links.attach(
      BoxLinks(outbox: on ? box : null, friends: friends, media: media),
      alive: BoxSiblingAlive(store: store),
    );
    wireEncryption = () => signal.provider = encryption;
    wireChats = () => directory.provider = conversations;
    signOut = () {
      chains.reset(ReadReset.signOut);
      lists.reset(ListReset.signOut);
      catchUp.reset();
      account.userId = null;
    };
    signIn = (user) {
      signOut();
      account.userId = user;
    };
    refresh = () => lists.refresh();
    onReader = (read) => chains.run(own, read);
    openRows = (chat) => timeline.openChat(chat, const [], DateTime.now());
    shown = () => timeline.rows;
    start = ({encryption = true, chats = true}) {
      account = AccountScope()..userId = own;
      signal = EncryptionSignalPort();
      directory = ConversationsChatDirectory();
      links = BoxLinkHolder();
      chains = ZonedReadChains();
      timeline = OpenChatTimeline();
      if (chats) wireChats();
      if (encryption) wireEncryption();
      outbox(on: true);
      lists = BoxDeviceLists(
        account: account,
        signal: signal,
        source: signal,
        box: links,
        chats: directory,
      );
      final frames = FrameSender(
        account: account,
        signal: signal,
        chats: directory,
        holds: CalmHolds(),
        box: links,
        lists: lists,
      );
      final seals = SignalDeviceSeals(
        account: account,
        signal: signal,
        source: signal,
        box: links,
        frames: frames,
        lists: lists,
      );
      final records = BoxStoredRecords(
        account: account,
        signal: signal,
        rows: signal,
        chats: directory,
      );
      final signals = SignalSender(
        account: account,
        frames: frames,
        box: links,
        owed: signal,
      );
      final owed = OwedFrameLadder(
        account: account,
        box: links,
        frames: frames,
      );
      final chatRows = BoxChatRows(
        account: account,
        rows: signal,
        owed: signal,
        box: links,
        chats: directory,
        timeline: timeline,
        records: records,
        signals: signals,
        chains: chains,
        outbox: BoxMessageOutbox(
          account: account,
          signal: signal,
          rows: signal,
          box: links,
          chats: directory,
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
      );
      catchUp = BoxSiblingCatchUp(
        account: account,
        signal: signal,
        rows: signal,
        box: links,
        lists: lists,
        alive: QuietSiblingAlive(
          account: account,
          signal: signal,
          box: links,
          lists: lists,
          frames: frames,
          seals: seals,
        ),
        frames: frames,
        seals: seals,
        chains: chains,
        records: records,
        chatRows: chatRows,
        chats: directory,
        timeline: timeline,
        stamps: () => stamps(),
      )..state = state = _State();
      endModules = () {
        signals.reset(SignalReset.dispose);
        lists.reset(ListReset.dispose);
        owed.reset(SendReset.dispose);
        frames.reset(SendReset.dispose);
        catchUp.reset();
      };
    };
    start();
  });

  tearDown(() async {
    await settle();
    dispose();
  });

  DateTime ago(Duration since) => now.subtract(since);

  // ---------- What went out ----------

  /// The envelopes of type [type] handed to the box so far, as (device, JSON).
  List<(int, String)> sent(String type) => [
    for (final (to, frame) in box.delivered)
      if (utf8.decode(frame.signal) case final json
          when E2eEnvelope.parse(json).type == type)
        (to.peerDeviceId, json),
  ];

  /// The devices asked to help this one catch up, in order.
  List<int> asked() => [
    for (final (device, _) in sent(E2eEnvelope.typeSyncRequest)) device,
  ];

  /// The answers handed to the box, in order.
  List<String> answers() => [
    for (final (_, json) in sent(E2eEnvelope.typeSyncResponse)) json,
  ];

  /// The messages in the blob [pointer] names, oldest first; null when the
  /// sibling that gets [pointer] cannot open one with it.
  Future<List<Object?>?> opened(String pointer) async {
    final named = BoxCatchUpEnvelope.parseResponse(pointer)!;
    final framed = box.media[named.media];
    if (framed == null) return null;
    final Uint8List payload;
    try {
      payload = await state.crypto.decrypt(
        Uint8List.fromList(unframeMedia(framed)!),
        named.key,
        named.iv,
      );
    } on FormatException {
      return null;
    }
    return [
      for (final r in decodeCatchUpPayload(own, payload)!) r.record['content'],
    ];
  }

  // ---------- What is held here ----------

  /// [text] from [from], stored here as the box message [wire] sent [since]
  /// ago; its local id.
  Future<int> hold(
    String text, {
    required String wire,
    Duration since = const Duration(hours: 1),
    int from = bob,
  }) async {
    final id = (await store.allocateLocalIds(1))!;
    await encryption.saveDecryptedContent(
      id,
      {'content': text, 'senderId': from},
      conversationId: chat,
      createdAt: ago(since),
      wire: (senderId: from, wireId: wire),
    );
    return id;
  }

  /// The records held here, by wire id: each one's local id and fields.
  Future<Map<String, (int, Map<String, dynamic>)>> held() async => {
    for (final MapEntry(key: id, value: record)
        in (await encryption.allLocalMessageRecords()).entries)
      record[PlaintextRecordCodec.wireIdKey] as String: (id, record),
  };

  /// Their words, by wire id.
  Future<Map<String, Object?>> words() async => {
    for (final MapEntry(key: wire, value: (_, record))
        in (await held()).entries)
      wire: record['content'],
  };

  // ---------- What a sibling sends ----------

  /// Number [n] of the sibling's own local ids: none of them is known here.
  int theirs(int n) => kFirstLocalMessageId + 5000 + n;

  /// A message as the sibling's store keeps it.
  Map<String, dynamic> record(
    String text, {
    required String wire,
    Duration since = const Duration(hours: 1),
    int from = bob,
    int at = chat,
    Map<String, dynamic> more = const {},
  }) => {
    'content': text,
    'senderId': from,
    PlaintextRecordCodec.conversationIdKey: at,
    PlaintextRecordCodec.createdAtKey: ago(since).millisecondsSinceEpoch,
    PlaintextRecordCodec.wireIdKey: wire,
    PlaintextRecordCodec.wireSenderKey: from,
    ...more,
  };

  /// The sibling's quote of its message [id].
  Map<String, dynamic> quoting(int id, {String? wire}) => {
    'replyTo': {
      'id': id,
      'content': 'the quoted words',
      'senderUsername': 'bob',
      'messageType': 'TEXT',
      'wireId': ?wire,
      if (wire != null) 'senderId': bob,
    },
  };

  /// The sibling's answer holding [records] (its local id → the message), as
  /// account [of] wrote it, its blob on the box; [key] names a wrong key.
  Future<String> answer(
    Map<int, Map<String, dynamic>> records, {
    int of = own,
    String? key,
  }) async {
    final prefix = HistoryBackupService.recordPrefix(of);
    final sealed = await state.seal(
      encodeCatchUpPayload(of, {
        for (final MapEntry(key: id, :value) in records.entries)
          '$prefix$id': jsonEncode(value),
      }),
    );
    final id = boxB64(
      Uint8List(kBoxMediaIdBytes)..[0] = 200 + box.media.length,
    );
    box.media[id] = frameMediaToRung(sealed.ciphertext);
    return jsonEncode(
      BoxCatchUpEnvelope.response(
        media: id,
        key: key ?? sealed.keyBase64,
        iv: sealed.ivBase64,
        since: ago(const Duration(hours: 3)),
        count: records.length,
      ),
    );
  }

  /// An answer holding one message this device missed.
  Future<String> missedOne() =>
      answer({theirs(1): record('missed', wire: 'wire-missed')});

  /// The sibling's request for what was sent since [since] ago.
  String request([Duration since = const Duration(hours: 2)]) =>
      jsonEncode(BoxCatchUpEnvelope.request(ago(since)));

  group('a device that was away', () {
    Future<BoxCatchUpMark> mark() => state.load(stamps, own);

    /// This device was last on the box [since] ago; the tablet was heard
    /// after the laptop.
    Future<void> away([Duration since = const Duration(hours: 2)]) async {
      await state.save(stamps, own, (at: ago(since), owed: null));
      await store.markSiblingHeard(laptop, ago(const Duration(days: 2)));
      await store.markSiblingHeard(tablet, ago(const Duration(hours: 1)));
    }

    test('asks at the next tick when one failed', () async {
      await away();
      state.onLoaded = () async => throw StateError('no disk');

      await catchUp.tick();
      expect(asked(), isEmpty);

      await catchUp.tick();
      expect(asked(), hasLength(1));
    });

    test('asks the one of our devices that was heard last', () async {
      await away();

      await catchUp.tick();

      expect(asked(), [tablet]);
    });

    test('asks the next device in the same tick when a queue is '
        'full', () async {
      await away();
      box.full.add(tablet);

      await catchUp.tick();

      expect(asked(), [tablet, laptop]);
      expect((await mark()).owed, isNull);
    });

    test('passes over a device it holds no session with, and builds '
        'none', () async {
      await away();
      encryption.sessions.remove((own, tablet));

      await catchUp.tick();

      expect(asked(), [laptop]);
      expect(encryption.bundleFetches, isEmpty);
    });

    test('passes over a device that handed over no queue', () async {
      await away();
      box.siblings.remove(tablet);

      await catchUp.tick();

      expect(asked(), [laptop]);
    });

    test('waits for this connect to look our own list up: a device revoked '
        'meanwhile is not asked', () async {
      await away();
      encryption.served[own] = deviceList(4, [1, laptop], revoked: [tablet]);
      final looked = encryption.holdFor[own] = Completer<void>();
      refresh();
      final ticking = catchUp.tick();
      await settle();
      expect(asked(), isEmpty);

      looked.complete();
      await ticking;
      await settle();

      expect(asked(), [laptop]);
    });

    test('asks once when two ticks start together', () async {
      await away();

      await Future.wait([catchUp.tick(), catchUp.tick()]);

      expect(asked(), [tablet]);
    });

    test('asks from the earlier of two absences', () async {
      final first = ago(const Duration(days: 2));
      await state.save(stamps, own, (
        at: ago(const Duration(hours: 3)),
        owed: first,
      ));

      await catchUp.tick();

      final (_, json) = sent(E2eEnvelope.typeSyncRequest).single;
      expect(BoxCatchUpEnvelope.parseRequest(json), first);
    });

    group('still owes its catch-up', () {
      /// The tick asks nobody and the debt stays; [then] mends it, and the
      /// next tick asks and owes nothing more.
      Future<void> stays({required void Function() then}) async {
        await catchUp.tick();
        expect(asked(), isEmpty);
        expect((await mark()).owed, isNotNull);

        then();
        await catchUp.tick();
        expect(asked(), hasLength(1));
        expect((await mark()).owed, isNull);
      }

      test('while the box is not there', () async {
        await away();
        outbox(on: false);

        await stays(then: () => outbox(on: true));
      });

      test('while it cannot encrypt yet', () async {
        await away();
        encryption.ready = false;

        await stays(then: () => encryption.ready = true);
      });

      test('while its own list is not there', () async {
        await away();
        encryption.idConfirmed = false;

        await stays(then: () => encryption.idConfirmed = true);
      });

      test('after a request that could not be sealed', () async {
        await away();
        encryption.encryptError = StateError('no seal');

        await stays(then: () => encryption.encryptError = null);
      });

      test('after a request the box did not take', () async {
        await away();
        box.refuse.addAll([laptop, tablet]);

        await catchUp.tick();

        expect(asked(), isNotEmpty);
        expect((await mark()).owed, isNotNull);
      });
    });

    test('owes nothing once no other device of ours is left', () async {
      await away();
      encryption.lists[own] = deviceList(4, [1]);

      await catchUp.tick();

      expect((await mark()).owed, isNull);
    });

    test('stamps and asks nothing when another account signed in while its '
        'stamp was read', () async {
      await away();
      final before = (await mark()).at;
      state.onLoaded = () async => signIn(other);

      await catchUp.tick();

      expect(asked(), isEmpty);
      expect((await mark()).at, before);
    });

    test('keeps the debt of the account that left while the box had not '
        'answered', () async {
      await away();
      final answered = box.hold = Completer<void>();
      final ticking = catchUp.tick();
      await settle();
      expect(asked(), [tablet]);

      signIn(other);
      answered.complete();
      await ticking;

      expect((await mark()).owed, isNotNull);
    });

    test('stamps nothing once the shell is gone', () async {
      await away();
      final before = (await mark()).at;
      dispose();

      await catchUp.tick();

      expect((await mark()).at, before);
    });

    test('asks from the stamp a build before the mark left in '
        'SharedPreferences, where the store keeps its rows', () async {
      final last = ago(const Duration(hours: 2));
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        BoxCatchUp.markKey(own),
        jsonEncode({'at': last.millisecondsSinceEpoch}),
      );

      await catchUp.tick();

      final (_, json) = sent(E2eEnvelope.typeSyncRequest).single;
      expect(
        BoxCatchUpEnvelope.parseRequest(json),
        last.subtract(kCatchUpMargin),
      );
    });

    test('asks nothing from a stamp without the mark that only the store '
        'holds, and stamps over it', () async {
      final rows = _OwnRows()
        ..rows[BoxCatchUp.markKey(own)] = jsonEncode({
          'at': ago(const Duration(days: 4)).millisecondsSinceEpoch,
          'owed': ago(const Duration(days: 5)).millisecondsSinceEpoch,
        });
      stamps = () async => rows;

      await catchUp.tick();

      expect(asked(), isEmpty);
      final kept = await mark();
      expect(kept.at!.isBefore(now), isFalse);
      expect(kept.owed, isNull);
    });

    test('asks at the next tick when the store did not open', () async {
      await away();
      final open = stamps;
      stamps = () async =>
          throw const ContentStoreUnavailable('keys', locked: true);

      await catchUp.tick();
      expect(asked(), isEmpty);

      stamps = open;
      await catchUp.tick();
      expect(asked(), hasLength(1));
    });

    test('asks nobody while the store does not take its stamp, and once it '
        'does', () async {
      final rows = _OwnRows();
      stamps = () async => rows;
      await away();
      rows.refusing = true;

      await catchUp.tick();
      await catchUp.tick();
      expect(asked(), isEmpty);

      rows.refusing = false;
      await catchUp.tick();
      expect(asked(), hasLength(1));
    });
  });

  group("a sibling's request", () {
    test('that cannot be read is finished for good', () {
      expect(catchUp.takeRequest(laptop, '{"t":"sync_req"}'), isTrue);
    });

    test('is answered with a pointer that opens the blob it '
        'uploaded', () async {
      await hold('from Bob', wire: 'wire-bob');
      await hold(
        'from me',
        wire: 'wire-me',
        from: own,
        since: const Duration(minutes: 5),
      );

      expect(catchUp.takeRequest(laptop, request()), isTrue);
      await settle();

      expect(await opened(answers().single), ['from Bob', 'from me']);
    });

    test("is answered beside the reader: our devices' next frame does not "
        'wait for the upload', () async {
      await hold('from Bob', wire: 'wire-bob');
      final uploading = box.uploadHold = Completer<void>();
      await onReader(() async => catchUp.takeRequest(laptop, request()));
      await settle();
      expect(box.uploads, hasLength(1));
      expect(answers(), isEmpty);

      var read = false;
      final next = onReader(() async => read = true);
      await settle();
      expect(read, isTrue);

      uploading.complete();
      await next;
    });

    test('hands over 30 days at most, however far back it asks', () async {
      await hold('old', wire: 'wire-old', since: const Duration(days: 40));
      await hold('new', wire: 'wire-new');

      catchUp.takeRequest(laptop, request(const Duration(days: 60)));
      await settle();

      expect(await opened(answers().single), ['new']);
    });

    test('hands over nothing that was deleted for everyone', () async {
      await hold('kept', wire: 'wire-kept');
      await hold('deleted', wire: 'wire-deleted');
      await encryption.addBoxTombstone((
        senderId: bob,
        wireId: 'wire-deleted',
      ));

      catchUp.takeRequest(laptop, request());
      await settle();

      expect(await opened(answers().single), ['kept']);
    });

    test('is not answered when there is nothing to hand over', () async {
      await hold('old', wire: 'wire-old', since: const Duration(hours: 5));

      catchUp.takeRequest(laptop, request());
      await settle();

      expect(box.uploads, isEmpty);
      expect(answers(), isEmpty);
    });

    test('without a session uploads nothing, and is answered when it comes '
        'again with one', () async {
      await hold('from Bob', wire: 'wire-bob');
      encryption.sessions.remove((own, laptop));
      catchUp.takeRequest(laptop, request());
      await settle();
      expect(box.uploads, isEmpty);

      encryption.sessions.add((own, laptop));
      catchUp.takeRequest(laptop, request());
      await settle();

      expect(answers(), hasLength(1));
    });

    test('is answered when it comes again after an upload the box did not '
        'answer', () async {
      await hold('from Bob', wire: 'wire-bob');
      box.uploadAnswer = const BoxUnknown(BoxUnknownReason.timeout);
      catchUp.takeRequest(laptop, request());
      await settle();
      expect(answers(), isEmpty);

      box.uploadAnswer = null;
      catchUp.takeRequest(laptop, request());
      await settle();

      expect(answers(), hasLength(1));
    });

    test('hands over nothing when another account signed in while the records '
        'were read', () async {
      await hold('from Bob', wire: 'wire-bob');
      encryption.onTombstonesRead = () async => signIn(other);

      catchUp.takeRequest(laptop, request());
      await settle();

      expect(box.uploads, isEmpty);
      expect(answers(), isEmpty);
    });

    test('finds no route while the encryption layer is not wired, and is '
        'answered when it comes again', () async {
      await hold('from Bob', wire: 'wire-bob');
      dispose();
      start(encryption: false);

      expect(catchUp.takeRequest(laptop, request()), isTrue);
      await settle();
      expect(box.uploads, isEmpty);

      wireEncryption();
      catchUp.takeRequest(laptop, request());
      await settle();
      expect(answers(), hasLength(1));
    });
  });

  group("a sibling's answer", () {
    group('waits for its next offer', () {
      /// [pointer] is kept and nothing is stored; [then] mends it, and the
      /// next offer brings the message.
      Future<void> waits(
        String pointer, {
        required void Function() then,
      }) async {
        expect(await catchUp.takeResponse(laptop, pointer), isFalse);
        expect(await words(), isEmpty);

        then();
        expect(await catchUp.takeResponse(laptop, pointer), isTrue);
        expect(await words(), {'wire-missed': 'missed'});
      }

      test('while nobody is signed in', () async {
        final pointer = await missedOne();
        signOut();

        await waits(pointer, then: () => signIn(own));
      });

      test('after a download the box did not answer', () async {
        box.downloadAnswer = const BoxUnknown(BoxUnknownReason.timeout);

        await waits(
          await missedOne(),
          then: () => box.downloadAnswer = null,
        );
      });

      test('after a download the box put off', () async {
        box.downloadAnswer = const BoxRefused(BoxCode.rateLimited);

        await waits(
          await missedOne(),
          then: () => box.downloadAnswer = null,
        );
      });

      test('while the store cannot say what it holds', () async {
        encryption.heldUnknown = true;

        await waits(
          await missedOne(),
          then: () => encryption.heldUnknown = false,
        );
      });

      test('while no local ids are to be had', () async {
        conversations.contactStore = null;

        await waits(
          await missedOne(),
          then: () => conversations.contactStore = store,
        );
      });

      test('while the encryption layer is not wired', () async {
        dispose();
        start(encryption: false);

        await waits(await missedOne(), then: () => wireEncryption());
      });

      test('while the chat list is not wired', () async {
        dispose();
        start(chats: false);

        await waits(await missedOne(), then: () => wireChats());
      });
    });

    group('is finished for good', () {
      test('when its blob is gone from the box', () async {
        final pointer = await missedOne();
        box.media.clear();

        expect(await catchUp.takeResponse(laptop, pointer), isTrue);
      });

      test('when its key does not open the blob', () async {
        final pointer = await answer({
          theirs(1): record('missed', wire: 'wire-missed'),
        }, key: base64Encode(List.filled(32, 9)));

        expect(await catchUp.takeResponse(laptop, pointer), isTrue);
      });

      test("when the blob is another account's", () async {
        final pointer = await answer({
          theirs(1): record('missed', wire: 'wire-missed'),
        }, of: other);

        expect(await catchUp.takeResponse(laptop, pointer), isTrue);
        expect(await words(), isEmpty);
      });

      test('when it names no blob', () async {
        expect(
          await catchUp.takeResponse(laptop, '{"t":"sync_resp"}'),
          isTrue,
        );
      });
    });
  });

  group('what a sibling hands over', () {
    /// The sibling's [records] are taken.
    Future<void> take(Map<int, Map<String, dynamic>> records) async {
      expect(
        await catchUp.takeResponse(laptop, await answer(records)),
        isTrue,
      );
      await settle();
    }

    test("is stored under a local id of this device's own: the sibling's "
        'names another message here', () async {
      final id = await hold('held here', wire: 'wire-held');

      await take({id: record('missed', wire: 'wire-missed')});

      expect(await words(), {
        'wire-held': 'held here',
        'wire-missed': 'missed',
      });
    });

    test('is stored once when the sibling holds it twice', () async {
      await take({
        theirs(1): record('missed', wire: 'wire-missed'),
        theirs(2): record('missed', wire: 'wire-missed'),
      });

      expect(await encryption.allLocalMessageRecords(), hasLength(1));
    });

    test('is not shown when the store cannot show it afterwards', () async {
      encryption.unproven = true;

      await take({theirs(1): record('missed', wire: 'wire-missed')});

      expect(conversations.lastMessages, isEmpty);
    });

    test('is stored though what was parked for the one before it '
        'fails', () async {
      encryption.onParkedRead = () async => throw StateError('no disk');

      await take({
        theirs(1): record('first', wire: 'wire-first'),
        theirs(2): record('second', wire: 'wire-second'),
      });

      expect(await words(), {'wire-first': 'first', 'wire-second': 'second'});
    });

    test('gets the edit that was read before it', () async {
      await encryption.parkBoxAction(
        chat,
        (senderId: bob, wireId: 'wire-missed'),
        {
          'a': bob,
          't': E2eEnvelope.typeEdit,
          'ts': ago(const Duration(minutes: 59)).millisecondsSinceEpoch,
          'c': 'missed, and edited',
        },
        receivedAt: now,
      );

      await take({theirs(1): record('missed', wire: 'wire-missed')});

      expect(await words(), {'wire-missed': 'missed, and edited'});
    });

    test('has its attachment fetched', () async {
      final id = boxB64(Uint8List(kBoxMediaIdBytes)..[0] = 9);

      await take({
        theirs(1): record(
          '',
          wire: 'wire-photo',
          more: {
            'messageType': 'IMAGE',
            'mediaUrl': boxMediaUrl(id),
            'mediaKey': 'key',
            'mediaIv': 'iv',
          },
        ),
      });

      expect(media.fetched, [id]);
    });

    test('is history: it posts no card and owes its sender no '
        'receipt', () async {
      await take({theirs(1): record('missed', wire: 'wire-missed')});

      expect(await words(), hasLength(1));
      expect(conversations.cards, isEmpty);
      expect(await encryption.boxOwedDelivered(own), isEmpty);
    });

    group('quotes', () {
      /// What the message [wire] quotes here, by local id and words.
      Future<(Object?, Object?)> quoteOf(String wire) async {
        final (_, record) = (await held())[wire]!;
        final quote = record['replyTo'] as Map<String, dynamic>;
        return (quote['id'], quote['content']);
      }

      test('the message handed over with it, though a sender whose clock is '
          'ahead sorts that one later', () async {
        await take({
          theirs(1): record(
            'the quoted words',
            wire: 'wire-quoted',
            since: const Duration(minutes: 50),
          ),
          theirs(2): record(
            'a reply',
            wire: 'wire-reply',
            from: own,
            more: quoting(theirs(1), wire: 'wire-quoted'),
          ),
        });

        final (quoted, _) = (await held())['wire-quoted']!;
        expect(await quoteOf('wire-reply'), (quoted, 'the quoted words'));
      });

      test('the message held here under the same wire id', () async {
        final quoted = await hold('the quoted words', wire: 'wire-quoted');

        await take({
          theirs(2): record(
            'a reply',
            wire: 'wire-reply',
            more: quoting(theirs(1), wire: 'wire-quoted'),
          ),
        });

        expect(await quoteOf('wire-reply'), (quoted, 'the quoted words'));
      });

      test('no message when this device never had it: the id the sibling '
          'gives is another one here', () async {
        final another = await hold('another', wire: 'wire-another');

        await take({
          theirs(2): record(
            'a reply',
            wire: 'wire-reply',
            more: quoting(another, wire: 'wire-quoted'),
          ),
        });

        expect(await quoteOf('wire-reply'), (0, 'the quoted words'));
      });

      test('a message from before the box by the id every device has for '
          'it', () async {
        await take({
          theirs(2): record('a reply', wire: 'wire-reply', more: quoting(77)),
        });

        expect(await quoteOf('wire-reply'), (77, 'the quoted words'));
      });
    });

    test('counts as unread only when it is newer than what was seen '
        'here', () async {
      await encryption.markBoxChatSeen(chat, ago(const Duration(minutes: 30)));

      await take({
        theirs(1): record('before', wire: 'wire-before'),
        theirs(2): record(
          'after',
          wire: 'wire-after',
          since: const Duration(minutes: 10),
        ),
      });

      expect(conversations.getUnreadCount(chat), 1);
    });

    test('shows nothing of a chat this device does not list', () async {
      const unlisted = 99;

      await take({
        theirs(1): record('missed', wire: 'wire-missed', at: unlisted),
      });

      expect(await words(), {'wire-missed': 'missed'});
      expect(conversations.lastMessages, isEmpty);
    });

    test('joins the rows that are open while the chat list names no chat '
        'yet', () async {
      openRows(chat);
      await settle();

      await take({theirs(1): record('missed', wire: 'wire-missed')});

      expect([for (final row in shown()) row.content], ['missed']);
    });

    test('is not stored when another account signed in while its ids were '
        'handed out', () async {
      final pointer = await missedOne();
      onStoreWritten = () async => signIn(other);

      expect(await catchUp.takeResponse(laptop, pointer), isFalse);
      expect(await words(), isEmpty);
    });

    group('in a session that ended meanwhile, though the same account signed '
        'in again,', () {
      test('is not stored: the last look comes after its quote was looked '
          'up', () async {
        final pointer = await answer({
          theirs(2): record(
            'a reply',
            wire: 'wire-reply',
            more: quoting(theirs(1), wire: 'wire-quoted'),
          ),
        });
        encryption.onQuoteLooked = () async => signIn(own);

        final finished = await onReader(
          () => catchUp.takeResponse(laptop, pointer),
        );

        expect(finished, isFalse);
        expect(await words(), isEmpty);
      });

      test('is not shown: the last look comes after its parked actions were '
          'read', () async {
        final pointer = await missedOne();
        encryption.onParkedRead = () async => signIn(own);

        final finished = await onReader(
          () => catchUp.takeResponse(laptop, pointer),
        );

        expect(finished, isFalse);
        expect(await words(), {'wire-missed': 'missed'});
        expect(conversations.lastMessages, isEmpty);
      });
    });
  });
}

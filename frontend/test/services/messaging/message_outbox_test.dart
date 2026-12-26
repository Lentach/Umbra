import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:fake_async/fake_async.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/providers/conversations_provider.dart';
import 'package:fireplace/services/api_service.dart';
import 'package:fireplace/services/box/box_device_list_refresh.dart';
import 'package:fireplace/services/box/box_device_pause.dart';
import 'package:fireplace/services/box/box_friends.dart';
import 'package:fireplace/services/box/box_media_fetcher.dart';
import 'package:fireplace/services/box/box_media_url.dart';
import 'package:fireplace/services/box/box_outbox.dart';
import 'package:fireplace/services/box/box_wire.dart';
import 'package:fireplace/services/contacts/contact_record.dart';
import 'package:fireplace/services/encryption/session_cross_context_lock.dart';
import 'package:fireplace/services/encryption_service.dart';
import 'package:fireplace/services/media_crypto_service.dart';
import 'package:fireplace/services/messaging/account_scope.dart';
import 'package:fireplace/services/messaging/box_link_holder.dart';
import 'package:fireplace/services/messaging/box_link_slot.dart';
import 'package:fireplace/services/messaging/calm_holds.dart';
import 'package:fireplace/services/messaging/chat_directory.dart';
import 'package:fireplace/services/messaging/frame_sender.dart';
import 'package:fireplace/services/messaging/message_outbox.dart';
import 'package:fireplace/services/messaging/open_chat_timeline.dart';
import 'package:fireplace/services/messaging/owed_frames.dart';
import 'package:fireplace/services/messaging/signal_port.dart';
import 'package:fireplace/services/messaging/signal_sender.dart';
import 'package:fireplace/services/messaging/stored_records.dart';
import 'package:fireplace/services/messaging/timeline.dart';
import 'package:fireplace/services/plaintext_record_codec.dart';
import 'package:fireplace/utils/e2e_diag_log.dart';
import 'package:fireplace/utils/e2e_envelope.dart';
import 'package:fireplace/utils/e2e_persistent_diag.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/box_send_fakes.dart';
import '../../support/chat_seed.dart';

/// The record store as the outbox writes it, with every write it makes for a
/// send in [log], and two holds: a read of the waiting list, and the write
/// that ends a send's wait in line.
class _OutboxEncryption extends ScriptedSendEncryption {
  _OutboxEncryption(super.store, this.log);

  final List<String> log;

  /// While set, every read of the waiting list takes what the store holds at
  /// that moment and answers it only once this completes.
  Completer<void>? waitingReadHold;

  /// Every read of the waiting list.
  int waitingReads = 0;

  /// While set, every write that ends a send's wait in line waits for it
  /// before it writes.
  Completer<void>? waitEndHold;

  /// Writes that ended a wait in line held by [waitEndHold].
  int waitEndsHeld = 0;

  /// The storage takes no write that ends a wait in line, and says nothing.
  bool waitEndRefused = false;

  @override
  Future<void> saveBoxUnsent(
    int userId,
    String tempId,
    Map<String, Object?> entry,
  ) {
    log.add('keep');
    if (tempId == 'probe') probed = true;
    if (refuseKept || (refuseMessages && tempId != 'probe')) {
      return probeHold?.future ?? Future.value();
    }
    return super.saveBoxUnsent(userId, tempId, entry);
  }

  /// The storage was asked whether it works, and while set it answers that
  /// once this completes (with [refuseKept]).
  bool probed = false;
  Completer<void>? probeHold;

  /// A full storage: a kept copy is never written.
  bool refuseKept = false;

  /// A nearly full one: it takes a short entry, not a message.
  bool refuseMessages = false;

  /// The padlock is closed: no kept copy can be read, and none written so that
  /// it could be.
  bool sealed = false;

  /// This many reads of a chat's kept copies fail: they answer with none.
  int failingReads = 0;

  /// While set, a read of a chat's stored messages answers once this completes.
  Completer<void>? recordsReadHold;

  @override
  Future<Map<int, Map<String, dynamic>>> localMessageRecords(
    int conversationId,
  ) async {
    final records = await super.localMessageRecords(conversationId);
    await recordsReadHold?.future;
    return records;
  }

  @override
  Future<Map<String, Map<String, dynamic>>> boxUnsent(
    int userId,
    int conversationId,
  ) async => sealed || failingReads-- > 0
      ? const {}
      : await super.boxUnsent(userId, conversationId);

  /// The friend's pinned identity.
  String? anchor;

  @override
  String? accountAnchorSync(int peerId) => anchor;

  @override
  void cacheDecryption(int messageId, MessageModel msg) {
    log.add('cacheShown');
    super.cacheDecryption(messageId, msg);
  }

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
    log.add('storeSent');
    return super.saveDecryptedContent(
      messageId,
      data,
      conversationId: conversationId,
      createdAt: createdAt,
      expiresAt: expiresAt,
      disappearAfterSeconds: disappearAfterSeconds,
      wire: wire,
    );
  }

  @override
  Future<bool?> recordExists(int messageId) {
    log.add('recordExists');
    return super.recordExists(messageId);
  }

  @override
  Future<void> dropBoxUnsent(int userId, String tempId) {
    log.add('drop');
    return super.dropBoxUnsent(userId, tempId);
  }

  @override
  Future<Map<String, Map<String, dynamic>>> boxUnsentWaiting(
    int userId,
  ) async {
    waitingReads++;
    final hold = waitingReadHold;
    final records = await super.boxUnsentWaiting(userId);
    await hold?.future;
    return records;
  }

  @override
  Future<void> setBoxUnsentWaiting(
    int userId,
    String tempId, {
    required bool waiting,
    int? queuedAt,
  }) async {
    if (!waiting && waitEndRefused) return;
    final hold = waitEndHold;
    if (!waiting && hold != null) {
      waitEndsHeld++;
      await hold.future;
    }
    return super.setBoxUnsentWaiting(
      userId,
      tempId,
      waiting: waiting,
      queuedAt: queuedAt,
    );
  }
}

/// The seal of an attachment, with a hold.
class _HeldCrypto extends ReversingMediaCrypto {
  /// While set, an attachment is encrypted and answers once it completes.
  Completer<void>? hold;

  @override
  Future<EncryptedMedia> encrypt(Uint8List bytes) async {
    final sealed = await super.encrypt(bytes);
    await hold?.future;
    return sealed;
  }
}

/// A recording whose deletion begins once [_hold] completes.
class _HeldRecording implements File {
  _HeldRecording(this._file, this._hold);

  final File _file;
  final Future<void> _hold;

  /// Its deletion was asked for.
  bool asked = false;

  @override
  Future<bool> exists() async {
    asked = true;
    await _hold;
    return _file.existsSync();
  }

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      _file.delete(recursive: recursive);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// This device's own copies of what it uploaded, by account.
class _Copies implements BoxMediaFetcher {
  final List<int> keptFor = [];

  @override
  Future<void> keep(int userId, Uint8List id, Uint8List ciphertext) async =>
      keptFor.add(userId);

  @override
  Future<void> keepDeleteSecret(
    int userId,
    Uint8List id,
    Uint8List secret,
  ) async => keptFor.add(userId);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The box, with each local id it hands out in the same [log].
class _LogBox extends ShellBox {
  _LogBox(this.log);

  final List<String> log;

  @override
  Future<int?> nextLocalId() {
    log.add('nextLocalId');
    return super.nextLocalId();
  }
}

/// The browser's Web Locks, for two tabs in one test.
class _Locks {
  final Map<String, Future<void>> _tails = {};

  /// The names held now.
  final Set<String> held = {};

  Future<T> run<T>(String name, Future<T> Function() action) {
    final done = (_tails[name] ?? Future<void>.value()).then((_) async {
      held.add(name);
      try {
        return await action();
      } finally {
        held.remove(name);
      }
    });
    _tails[name] = done.then((_) {}, onError: (Object _) {});
    return done;
  }
}

/// The contact store's word on a friend; null while it is closed.
class _Contacts implements BoxFriendLink {
  ContactRecord? record;

  @override
  ContactRecord? contactOf(int userId) => record;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// An outbox over its fakes: the app, or one tab of it. The storage behind
/// [encryption] is shared by the tabs; the box, the rows and the lists are each
/// tab's own.
class _Tab {
  _Tab(
    this.encryption,
    this.box, {
    required int own,
    required this.crypto,
    required void Function(ConversationsProvider chats, int user) seed,
    this.lock = _noOtherTab,
  }) {
    seed(conversations, own);
    account
      ..userId = own
      ..token = 'tok';
  }

  static Future<T> _noOtherTab<T>(String _, Future<T> Function() action) =>
      action();

  final _OutboxEncryption encryption;
  final _LogBox box;
  final MediaCryptoService crypto;
  final SessionCrossContextLockRunner lock;
  final conversations = ConversationsProvider();
  final account = AccountScope();
  final timeline = OpenChatTimeline();

  /// Says that a friend's device refused the last chat timer sent.
  late void Function() refuseTimer;

  late final signal = EncryptionSignalPort()..provider = encryption;
  late final links = BoxLinkHolder()
    ..attach(BoxLinks(outbox: box), alive: null);
  late final chats = ConversationsChatDirectory()..provider = conversations;
  late final lists = BoxDeviceListRefresh(
    users: () => [?account.userId, ...box.coveredPeers()],
    fetch: (user) => encryption.getVerifiedDeviceList(user, forceRefresh: true),
  );
  late final frames = FrameSender(
    account: account,
    signal: signal,
    chats: chats,
    holds: CalmHolds(),
    box: links,
    lists: lists,
  );
  late final signals = SignalSender(
    account: account,
    frames: frames,
    box: links,
    owed: signal,
  );
  late final owed = OwedFrameLadder(
    account: account,
    box: links,
    frames: frames,
  );
  late final records = BoxStoredRecords(
    account: account,
    signal: signal,
    rows: signal,
    chats: chats,
  );
  late final MessageOutbox outbox = BoxMessageOutbox(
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
    sendTimer: (peer, seconds, at, {required refused}) async =>
        refuseTimer = refused,
    mediaCrypto: crypto,
    lock: lock,
  );

  /// Chat [at] opened with [shown] as its rows, its cache warm with them.
  void showChat(List<MessageModel> shown, {required int at}) {
    final now = DateTime.now();
    timeline
      ..openChat(at, shown, now)
      ..cacheChat(at, now);
  }

  void dispose() {
    if (account.disposed) return;
    account.dispose();
    outbox.reset(OutboxReset.dispose);
    signals.reset(SignalReset.dispose);
    lists.reset();
    owed.reset(SendReset.dispose);
    frames.reset(SendReset.dispose);
  }
}

/// The outbox's rules (PR 2.3-2 of the messaging refactor, release-3 design
/// §3-§5 and `pr-2.3-2/brief.md`): what each reset forgets, one pump pass at
/// a time, a withdrawn row never sealed, the order of a send's writes, the
/// notifications, the kept copy of a send still running, a receipt for a
/// kept send. Each test is red under a recorded mutant
/// (`scripts/messaging-mutants.mjs`, ids LR01-LR33, K, D, R01-R03 and O05).
///
/// This device is device 1 of account 5, with no sibling. Bob (2) has
/// device 4, in chat 10.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Not 1: the account id must differ from this device's id (1), or a read
  // of one where the other belongs passes every test.
  const own = 5;
  const bob = 2;
  const chat = 10;

  late MessageOutbox outbox;
  late _OutboxEncryption encryption;
  late _LogBox box;
  late _HeldCrypto crypto;
  late List<String> log;

  /// This account signs out, and [user] signs in on this device (null: nobody
  /// yet) with a box of its own ([nextBox]) that reaches Bob too.
  late void Function(int? user) signInAs;
  late _LogBox nextBox;
  late _Copies nextCopies;

  /// Every device list is looked up again, as at a connect.
  late void Function() refreshLists;

  /// How many times the outbox said its rows changed.
  var raises = 0;

  /// The tab under test.
  late _Tab tab;

  /// Called at each of those, once counted.
  void Function()? onRaise;

  /// The rows of the chat on screen.
  late List<MessageModel> Function() rows;

  /// Chat [at] (10 unless named) opened with [shown] as its rows (its cache
  /// warm with them).
  late void Function(List<MessageModel> shown, {int at}) showChat;

  /// Message [id] as chat 10's warm cache holds it.
  late MessageModel? Function(int id) cached;

  /// Chat 10's warm cache: what its opening shows first.
  late List<MessageModel> Function() cache;

  /// The chat's last message in the chat list.
  late MessageModel? Function() last;

  /// The chat on screen is left.
  late void Function() showNothing;

  /// Chat 10's warm cache is gone.
  late void Function() cool;

  /// Stores [sent], as another tab of the app does.
  late Future<void> Function(MessageModel sent) storeSent;

  /// The person views [chat] (null: none).
  late void Function(int? chat) view;

  /// The shell is gone.
  late void Function() dispose;

  Future<void> settle([int turns = 40]) async {
    for (var i = 0; i < turns; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  /// Chat 10 is the chat with Bob in every account: its id is made from his.
  void chatWithBob(ConversationsProvider conversations, int user) {
    conversations.setCurrentUserId(user);
    seedConversations(conversations, [
      {
        ...boxSendConversation(),
        'userOne': {'id': user, 'username': 'alice', 'tag': '0005'},
      },
    ]);
  }

  /// The outbox over its fakes, as every test starts; [lock]: the browser's,
  /// for a test with a second tab.
  Future<void> build({SessionCrossContextLockRunner? lock}) async {
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    E2eDiagLog.clear();
    final service = EncryptionService();
    await service.initialize(
      own,
      checkServerIdentity: () async => const ServerIdentityGuard(exists: false),
    );
    await service.markBoxListsReady(DateTime.now().millisecondsSinceEpoch);
    log = [];
    encryption = _OutboxEncryption(service, log);
    encryption.lists[bob] = enrolledList([4]);
    encryption.sessions.add((bob, 4));
    box = _LogBox(log);
    box.addresses[bob] = {4: boxAddress(4)};
    crypto = _HeldCrypto();
    tab = _Tab(
      encryption,
      box,
      own: own,
      crypto: crypto,
      seed: chatWithBob,
      lock: lock ?? _Tab._noOtherTab,
    );
    final _Tab(:account, :links, :chats, :timeline, :lists) = tab;
    storeSent = tab.records.persist;
    outbox = tab.outbox;
    outbox.changed.listen(() {
      raises++;
      onRaise?.call();
    });
    rows = () => timeline.rows;
    showChat = (shown, {at = chat}) => tab.showChat(shown, at: at);
    cached = (id) => timeline.cached(chat).where((m) => m.id == id).firstOrNull;
    cache = () => timeline.cached(chat);
    last = () => chats.lastMessage(chat);
    showNothing = () => timeline.reset(TimelineReset.chatClosed);
    cool = () => timeline.dropCache(chat);
    view = (c) => chats.activeConversationIdOverride = c;
    signInAs = (user) {
      outbox.reset(OutboxReset.signOut);
      account.userId = null;
      links.reset();
      timeline.reset(TimelineReset.signOut);
      nextBox = _LogBox(log)..addresses[bob] = {4: boxAddress(4)};
      nextCopies = _Copies();
      if (user == null) return;
      account.userId = user;
      chatWithBob(tab.conversations, user);
      outbox.reset(OutboxReset.freshConnect);
      links.attach(BoxLinks(outbox: nextBox, media: nextCopies), alive: null);
      lists.refresh();
    };
    refreshLists = () => lists
      ..reset()
      ..refresh();
    dispose = tab.dispose;
    lists.refresh();
    await settle();
    box.delivered.clear();
    log.clear();
    encryption
      ..encryptCalls.clear()
      ..waitingReads = 0;
    raises = 0;
    onRaise = null;
  }

  setUp(build);
  tearDown(() => dispose());

  /// [body] on an outbox built again in fake time: a future made in the real
  /// zone never completes inside `fakeAsync`.
  void inFakeTime(
    void Function(FakeAsync clock) body, {
    SessionCrossContextLockRunner? lock,
  }) {
    dispose();
    fakeAsync((clock) {
      unawaited(build(lock: lock));
      clock.elapse(const Duration(seconds: 1));
      body(clock);
    });
  }

  /// The row the composer shows for [tempId] before its send (ids from -101:
  /// never one `nextRowId` hands a restored row).
  MessageModel pending(String tempId, {String text = 'hi', int id = -101}) =>
      MessageModel(
        id: id,
        content: text,
        senderId: own,
        senderUsername: '',
        conversationId: chat,
        createdAt: DateTime.now(),
        deliveryStatus: MessageDeliveryStatus.sending,
        tempId: tempId,
      );

  Future<bool?> send(String tempId, {String text = 'hi'}) =>
      outbox.send(recipientId: bob, content: text, tempId: tempId);

  /// Attachment 'm1', whose row is shown, as the shell sends one: started,
  /// handed over, ended.
  Future<bool?> sendImage([
    String tempId = 'm1',
    String type = 'IMAGE',
    String? recording,
  ]) async {
    outbox.sendStarted(tempId, chat);
    try {
      return await outbox.sendMedia(
        recipientId: bob,
        tempId: tempId,
        messageType: type,
        bytes: Uint8List.fromList([1, 2, 3]),
        recording: recording,
      );
    } finally {
      outbox.sendEnded(tempId);
    }
  }

  MessageModel rowOf(String tempId) =>
      rows().singleWhere((m) => m.tempId == tempId);

  /// The chat with Bob is left and opened again: its warm cache shows first.
  void openAnew() {
    final now = DateTime.now();
    tab.timeline
      ..cacheChat(chat, now)
      ..reset(TimelineReset.chatClosed)
      ..showCached(chat, now)
      ..openChat(chat, tab.timeline.rows, now);
  }

  /// A send kept on the device (decision 104) that waits in line for Bob.
  Future<void> keepWaiting(
    String tempId, {
    String text = 'waits',
    int? ttl,
  }) async {
    await encryption.store.saveBoxUnsent(own, tempId, {
      'c': chat,
      'at': DateTime.now().millisecondsSinceEpoch,
      'ttl': ?ttl,
      'w': 'wire-$tempId',
      'type': 'TEXT',
      'content': text,
    });
    await encryption.store.setBoxUnsentWaiting(own, tempId, waiting: true);
  }

  /// Two messages of ours wait for Bob, the first written first.
  const first = 'temp_1_1_5';
  const second = 'temp_1_2_5';
  Future<void> keepTwo() async {
    await keepWaiting(first, text: 'A');
    await keepWaiting(second, text: 'B');
  }

  /// [keepTwo], and they stand in his chat.
  Future<void> twoWait() async {
    await keepTwo();
    showChat(await outbox.unsentRows(chat));
  }

  /// The words of what went into [box], in order.
  List<String> wordsIn(ShellBox box) => [
    for (final (_, frame) in box.delivered)
      E2eEnvelope.parse(utf8.decode(frame.signal)).content,
  ];

  /// What [rows] say of themselves.
  List<(String, String)> told(Iterable<MessageModel> rows) => [
    for (final m in rows)
      (m.content, m.waitingToSend ? 'waits' : m.deliveryStatus.name),
  ];

  /// The id this device stored Bob's chat's one sent record under.
  Future<int> storedId() async =>
      (await encryption.store.localMessageRecords(chat)).keys.single;

  test('a message a reply names keeps its wire id over a reconnect (#479)', () {
    final named = outbox.wireIdFor('t1');
    outbox.reset(OutboxReset.reconnect);
    expect(outbox.wireIdFor('t1'), named);
  });

  test('a reconnect while a text is on its way: a second try, even from a red '
      'row, does not seal it again (#479)', () async {
    MessageModel row(MessageDeliveryStatus status) => MessageModel(
      id: -101,
      content: 'hi',
      senderId: own,
      senderUsername: '',
      conversationId: chat,
      createdAt: DateTime.now(),
      deliveryStatus: status,
      tempId: 't1',
    );
    showChat([row(MessageDeliveryStatus.sending)]);
    final read = encryption.waitingReadHold = Completer<void>();
    final sending = send('t1');
    await settle();
    expect(encryption.waitingReads, 1);

    outbox.reset(OutboxReset.reconnect);
    showChat([row(MessageDeliveryStatus.failed)]);
    final again = outbox.retry('t1');
    await settle();
    encryption.waitingReadHold = null;
    read.complete();
    await (sending, again).wait;
    await settle();

    expect(encryption.encryptCalls, hasLength(1));
    expect(box.delivered, hasLength(1));
    expect(await encryption.store.boxUnsent(own, chat), isEmpty);
  });

  group('a reset forgets what its kind names, and nothing else', () {
    /// Every piece of the outbox's state, as `fillForTest` leaves it.
    final filled = <String, Object?>{
      'emitted': {'t1', 't1-unboxed'},
      'refused': {'t1'},
      'pumping': {(own, bob)},
      'pumpAgain': {(own, bob)},
      'joined': {(own, bob)},
      'leftHere': {'t1'},
      'pumpOwned': {'t1'},
      'places': {'t1'},
      'neverGoes': {'t1'},
      'timerOwed': {(own, bob)},
      'userDeleted': {'t1'},
      'resendDue': {bob},
      'sendSeq': 7,
      'sentSeq': {'wire-t1'},
      'wireIds': {'t1', 't1-unboxed'},
      'boxTempIds': {'t1'},
      'inFlight': {'t1'},
      'running': {'t1'},
      'kept': {'t1'},
      'mediaBodies': {'t1'},
      'goneQuotes': {(senderId: bob, wireId: 'wire-t1')},
      'confirmedMeanwhile': {'t1'},
      'confirmed': {(own, bob)},
      'rowsHeld': {'t1'},
      'promoting': {'t1'},
      'tooEarly': {(own, bob)},
      'previews': {'t1'},
    };

    /// [filled] once [cleared] are forgotten; the latches are [emitted] and the
    /// wire ids [wireIds] when given.
    Map<String, Object?> left(
      Set<String> cleared, {
      Set<String>? emitted,
      Set<String>? wireIds,
    }) => {
      for (final MapEntry(:key, :value) in filled.entries)
        key: cleared.contains(key) ? <Object>{} : value,
      'emitted': ?emitted,
      'wireIds': ?wireIds,
    };

    final cases = <OutboxReset, (Map<String, Object?>, bool)>{
      OutboxReset.freshConnect: (
        left({
          'emitted',
          'refused',
          'places',
          'neverGoes',
          'wireIds',
          'boxTempIds',
          'kept',
          'mediaBodies',
          'confirmedMeanwhile',
          'rowsHeld',
          'leftHere',
          'previews',
        }),
        true,
      ),
      OutboxReset.reconnect: (
        // The latch of a running send stays.
        left({'refused'}, emitted: {'t1'}, wireIds: {'t1'}),
        true,
      ),
      OutboxReset.dispose: (left({}), true),
      OutboxReset.signOut: (
        left({
          for (final key in filled.keys)
            if (!const {
              'sendSeq',
              'inFlight',
              'running',
              'promoting',
            }.contains(key))
              key,
        }),
        false,
      ),
    };

    for (final MapEntry(key: kind, value: (expected, copiesKept))
        in cases.entries) {
      test('${kind.name}: exactly its cells; the kept copies on the device '
          '${copiesKept ? 'stay' : 'go'}', () async {
        await encryption.store.saveBoxUnsent(own, 'k1', {
          'c': chat,
          'at': DateTime.now().millisecondsSinceEpoch,
          'w': 'wire-k1',
          'type': 'TEXT',
          'content': 'kept',
        });
        outbox.fillForTest(own: own, friend: bob, tempId: 't1');
        expect(outbox.stateForTest(), filled);

        outbox.reset(kind);
        await settle();

        expect(outbox.stateForTest(), expected);
        expect(
          (await encryption.store.boxUnsent(own, chat)).keys,
          copiesKept ? ['k1'] : isEmpty,
        );
        expect(outbox.mediaCrypto, same(crypto));
      });
    }
  });

  group('the kept sends of a purged chat', () {
    test('go with it, and so does what the outbox holds for them; another '
        "chat's stay", () async {
      await keepWaiting('t1');
      await encryption.store.saveBoxUnsent(own, 'o1', {
        'c': 11,
        'at': DateTime.now().millisecondsSinceEpoch,
        'w': 'wire-o1',
        'type': 'TEXT',
        'content': 'other chat',
      });
      // Restored with its chat: the outbox now holds t1's state.
      expect(await outbox.unsentRows(chat), hasLength(1));
      expect(outbox.stateForTest()['kept'], {'t1'});

      await outbox.dropKeptOfChats({chat});

      expect((await encryption.store.boxUnsent(own, chat)).keys, isEmpty);
      expect((await encryption.store.boxUnsent(own, 11)).keys, ['o1']);
      final state = outbox.stateForTest();
      expect(state['kept'], isEmpty);
      expect(state['boxTempIds'], isEmpty);
      expect(state['wireIds'], isEmpty);
      expect(
        state['userDeleted'],
        {'t1'},
        reason: 'a pump that read the record before is refused',
      );
    });

    test('a waiting attachment that lives only in RAM goes too', () async {
      box.gateClosed = true;
      showChat([
        pending('m1', text: '').copyWith(messageType: MessageType.image),
      ]);
      expect(await sendImage(), isNull);
      expect(outbox.stateForTest()['places'], {'m1'});
      expect(outbox.busy, isTrue, reason: 'a restart would lose it');

      await outbox.dropKeptOfChats({chat});

      expect(outbox.stateForTest()['places'], isEmpty);
      expect(outbox.busy, isFalse);
      expect(outbox.stateForTest()['mediaBodies'], isEmpty);
    });

    test('a failed attachment of the chat that was never kept lets go of '
        'its held bytes and keys', () async {
      showChat([
        MessageModel(
          id: -101,
          content: '',
          senderId: own,
          senderUsername: '',
          conversationId: chat,
          createdAt: DateTime.now(),
          deliveryStatus: MessageDeliveryStatus.sending,
          tempId: 'm1',
          messageType: MessageType.image,
        ),
      ]);
      box.uploadAnswer = const BoxRefused(BoxCode.quotaExceeded);
      expect(await sendImage(), isFalse);
      expect(outbox.stateForTest()['mediaBodies'], {'m1'});

      await outbox.dropKeptOfChats({chat});

      expect(outbox.stateForTest()['mediaBodies'], isEmpty);
    });

    test('a failed attachment whose row is only in the warm cache (another '
        'chat is open) lets go of its held bytes too', () async {
      showChat([
        MessageModel(
          id: -101,
          content: '',
          senderId: own,
          senderUsername: '',
          conversationId: chat,
          createdAt: DateTime.now(),
          deliveryStatus: MessageDeliveryStatus.sending,
          tempId: 'm1',
          messageType: MessageType.image,
        ),
      ]);
      box.uploadAnswer = const BoxRefused(BoxCode.quotaExceeded);
      expect(await sendImage(), isFalse);
      showChat([], at: 11);
      expect(rows(), isEmpty);
      expect(outbox.stateForTest()['mediaBodies'], {'m1'});

      await outbox.dropKeptOfChats({chat});

      expect(outbox.stateForTest()['mediaBodies'], isEmpty);
    });
  });

  group('the pump', () {
    test('a kick during a pass makes it look once more; it never starts a '
        'second pump', () async {
      final read = encryption.waitingReadHold = Completer<void>();
      outbox.kick(bob);
      await settle();
      expect(encryption.waitingReads, 1);

      outbox.kick(bob);
      await settle();
      expect(encryption.waitingReads, 1, reason: 'one pass at a time');
      expect(outbox.stateForTest()['pumpAgain'], {(own, bob)});

      encryption.waitingReadHold = null;
      read.complete();
      await settle();
      expect(encryption.waitingReads, 2, reason: 'it looked once more');
      expect(outbox.stateForTest()['pumping'], isEmpty);
    });

    test('an owed chat timer is paid at the first pass the gate is open, '
        'once', () async {
      box.gateClosed = true;
      outbox
        ..oweTimer(own, bob)
        ..kick(bob);
      await settle();
      expect(outbox.stateForTest()['timerOwed'], {(own, bob)});

      box.gateClosed = false;
      outbox.kick(bob);
      await settle();
      expect(outbox.stateForTest()['timerOwed'], isEmpty);
    });

    test('an owed chat timer is not used up by a wake-up without a connection, '
        'nor by one before the inbox of it is read; it is paid then', () async {
      for (final line in [BoxLine.down, BoxLine.reading]) {
        box.line = line;
        outbox
          ..oweTimer(own, bob)
          ..kick(bob);
        await settle();
        expect(outbox.stateForTest()['timerOwed'], {(own, bob)}, reason: '$line');
      }
      box.line = BoxLine.open;
      outbox.caughtUp();
      await settle();
      expect(outbox.stateForTest()['timerOwed'], isEmpty);
    });

    test('a timer that a second device of the friend refuses after a sign-out '
        'is owed by nobody: the account that left owes no more', () async {
      await outbox.sendTimer(bob, 3600, DateTime.now());
      tab.refuseTimer();
      expect(outbox.stateForTest()['timerOwed'], {(own, bob)});

      signInAs(null);
      tab.refuseTimer();

      expect(outbox.stateForTest()['timerOwed'], isEmpty);
    });

    test(
      'a row withdrawn after the pump read its record is never sealed',
      () async {
        await keepWaiting('w1');
        showChat(await outbox.unsentRows(chat));
        final row = rowOf('w1');
        expect(row.waitingToSend, isTrue);
        final read = encryption.waitingReadHold = Completer<void>();
        outbox.kick(bob);
        await settle();
        expect(encryption.waitingReads, 1);

        expect(outbox.withdraw(row.id), isTrue);
        encryption.waitingReadHold = null;
        read.complete();
        await settle();

        expect(encryption.encryptCalls, isEmpty);
        expect(box.delivered, isEmpty);
        expect(rows(), isEmpty);
        expect(await encryption.store.boxUnsent(own, chat), isEmpty);
      },
    );

    test('an ended friendship forgets its re-send mark', () async {
      box.gateClosed = true;
      outbox.kick(bob, addressChangedDevice: 4);
      await settle();
      expect(outbox.stateForTest()['resendDue'], {bob});

      await outbox.endFriend(bob, const [chat]);

      expect(outbox.stateForTest()['resendDue'], isEmpty);
    });

    test('an ended friendship ends the wait of a kept send whose row is not '
        'shown, and says nothing changed on screen', () async {
      await keepWaiting('w1');

      await outbox.endFriend(bob, const [chat]);
      await settle();

      expect(raises, 0);
      expect(await encryption.store.boxUnsentWaiting(own), isEmpty);
    });
  });

  group('notifications', () {
    test('a failed send notifies once, its row shown or not', () {
      showChat([pending('t1')]);
      raises = 0;

      outbox.fail('t1', 'Could not send. Try again.');
      expect(raises, 1);
      expect(rowOf('t1').deliveryStatus, MessageDeliveryStatus.failed);

      outbox.fail('gone', 'Could not send. Try again.');
      expect(raises, 2);
    });

    test('an upload done notifies once, before the message is sent', () async {
      showChat([
        MessageModel(
          id: -101,
          content: '',
          senderId: own,
          senderUsername: '',
          conversationId: chat,
          createdAt: DateTime.now(),
          deliveryStatus: MessageDeliveryStatus.sending,
          tempId: 'm1',
          messageType: MessageType.image,
        ),
      ]);
      raises = 0;
      final answer = box.hold = Completer<void>();

      final sending = sendImage();
      await settle();

      expect(box.delivered, hasLength(1), reason: 'the box has not answered');
      expect(rowOf('m1').mediaUrl, isNotNull);
      expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.sending);
      expect(raises, 1);
      answer.complete();
      expect(await sending, isTrue);
    });
  });

  group('a send', () {
    test('a second send of one row while the first runs seals nothing, '
        'answers false and says why', () async {
      showChat([pending('t1')]);
      final answer = box.hold = Completer<void>();
      final first = send('t1');
      await settle();
      expect(encryption.encryptCalls, hasLength(1));

      expect(await send('t1'), isFalse);
      expect(encryption.encryptCalls, hasLength(1));
      expect(
        E2eDiagLog.entries.where((e) => e.contains('SEND_DUPLICATE_BLOCKED')),
        hasLength(1),
      );

      answer.complete();
      expect(await first, isTrue);
    });

    test('writes in order: kept, numbered, marked as tried, cached, stored, '
        'proven, the kept copy dropped, then shown', () async {
      showChat([pending('t1')]);
      view(chat);
      onRaise = () {
        if (!log.contains('showSent') &&
            rows().any((m) => m.tempId == 't1' && m.id > 0)) {
          log.add('showSent');
        }
      };

      expect(await send('t1'), isTrue);

      expect(log, [
        'keep',
        'nextLocalId',
        'keep',
        'cacheShown',
        'storeSent',
        'recordExists',
        'drop',
        'showSent',
      ]);
    });

    test('an unproven sent record keeps the kept copy', () async {
      showChat([pending('t1')]);
      encryption.recordsUnproven = true;

      expect(await send('t1'), isTrue);

      expect(log, isNot(contains('drop')));
      expect((await encryption.store.boxUnsent(own, chat)).keys, ['t1']);
    });

    test('a sent row refreshes the warm cache of the chat on screen, and of '
        'no other', () async {
      final old = MessageModel(
        id: 7,
        content: 'old',
        senderId: bob,
        senderUsername: '',
        conversationId: chat,
        createdAt: DateTime.now(),
        deliveryStatus: MessageDeliveryStatus.delivered,
      );
      showChat([old, pending('t1')]);
      showChat(const [], at: 11);
      expect(await send('t1'), isTrue);
      final first = await storedId();
      expect(cached(7), isNotNull, reason: "chat 10's warm cache stays");

      showChat([old, pending('t2', id: -102, text: 'two')]);
      expect(await send('t2', text: 'two'), isTrue);
      final records = await encryption.store.localMessageRecords(chat);
      final second = records.keys.singleWhere((id) => id != first);
      expect(cached(second)?.tempId, 't2');
    });

    test('an upload refused once: Retry uploads the same ciphertext, '
        'encrypted once', () async {
      showChat([
        MessageModel(
          id: -101,
          content: '',
          senderId: own,
          senderUsername: '',
          conversationId: chat,
          createdAt: DateTime.now(),
          deliveryStatus: MessageDeliveryStatus.sending,
          tempId: 'm1',
          messageType: MessageType.image,
        ),
      ]);
      box.uploadAnswer = const BoxRefused(BoxCode.quotaExceeded);
      expect(await sendImage(), isFalse);
      expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.failed);

      box.uploadAnswer = null;
      await outbox.retry('m1');
      await settle();

      expect(crypto.encrypted, hasLength(1));
      expect(box.uploads, hasLength(2));
      expect(box.uploads[1].$2, box.uploads[0].$2);
      expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.sent);
    });
  });

  group('the kept copy of a send still running (decision 104)', () {
    test('a chat opened while it runs shows it sending, not waiting', () async {
      showChat([pending('t1')]);
      final answer = box.hold = Completer<void>();
      final running = send('t1');
      await settle();

      final shown = await outbox.unsentRows(chat);

      expect(shown.single.deliveryStatus, MessageDeliveryStatus.sending);
      expect(shown.single.waitingToSend, isFalse);
      answer.complete();
      expect(await running, isTrue);
    });

    test(
      'is never dropped at chat open, its sent wire id stored or not',
      () async {
        showChat([pending('t1')]);
        final answer = box.hold = Completer<void>();
        final running = send('t1');
        await settle();
        final wire = (await encryption.store.boxUnsent(own, chat))['t1']!['w'];
        final restored = await outbox.unsentRows(chat);

        final left = outbox.settleUnsent(
          restored,
          sentWires: {wire! as String},
          heldTempIds: const {},
        );
        await settle();

        expect(left.single.tempId, 't1');
        expect((await encryption.store.boxUnsent(own, chat)).keys, ['t1']);
        answer.complete();
        expect(await running, isTrue);
      },
    );

    test('while the pump ends the wait of a send whose stored record is '
        'unproven, the chat opened shows it with the clock, not waiting '
        '(program §10 row 12)', () async {
      encryption.recordsUnproven = true;
      await keepWaiting('w1', text: 'unproven');
      final write = encryption.waitEndHold = Completer<void>();
      outbox.kick(bob);
      await settle();
      expect(box.delivered, isNotEmpty, reason: 'a peer device took it');
      expect(encryption.waitEndsHeld, 1);

      final shown = await outbox.unsentRows(chat);

      expect(shown.single.deliveryStatus, MessageDeliveryStatus.sending);
      expect(shown.single.waitingToSend, isFalse);
      encryption.waitEndHold = null;
      write.complete();
      await settle();
      expect((await outbox.unsentRows(chat)).single.waitingToSend, isFalse);
    });
  });

  group('a try whose answer is lost (#479)', () {
    /// Bob's chat with a message he wrote at [bobAt].
    MessageModel fromBob(DateTime bobAt, {int id = 7}) => MessageModel(
      id: id,
      content: 'from Bob',
      senderId: bob,
      senderUsername: '',
      conversationId: chat,
      createdAt: bobAt,
      deliveryStatus: MessageDeliveryStatus.delivered,
    );

    /// Message t1, written an hour ago, goes out now and gets no answer.
    Future<Map<String, dynamic>> lost() async {
      final now = DateTime.now();
      showChat([
        fromBob(now.subtract(const Duration(minutes: 30))),
        pending('t1').copyWith(
          createdAt: now.subtract(const Duration(hours: 1)),
        ),
      ]);
      box.unanswered.addAll([4, 5]);
      expect(await send('t1'), isNull);
      box.unanswered.clear();
      box.delivered.clear();
      return (await encryption.store.boxUnsent(own, chat))['t1']!;
    }

    /// The tries to come have no answer either: [tempId] is red.
    Future<void> triedOut(String tempId) async {
      box.unanswered.addAll([4, 5]);
      for (var tries = 1; tries < kTriesWithoutAnswer; tries++) {
        outbox.kick(bob);
        await settle();
      }
      box
        ..unanswered.clear()
        ..delivered.clear();
      expect(rowOf(tempId).waitingToSend, isFalse);
    }

    Future<void> confirm(
      String tempId, {
      MessageDeliveryStatus as = MessageDeliveryStatus.delivered,
      int? by,
    }) async {
      final kept = await encryption.store.boxUnsent(own, chat);
      await outbox.promoteConfirmed(
        chat,
        own,
        kept[tempId]!['w'] as String,
        as,
        kept: kept,
        by: {?by},
      );
      await settle();
    }

    test('says that the friend may have it, also after a restart; a refused '
        'one says nothing', () async {
      await lost();
      expect(rowOf('t1').triedAt, isNotNull);
      showChat(const []);
      expect((await outbox.unsentRows(chat)).single.triedAt, isNotNull);

      showChat([pending('t2', id: -102)]);
      box.refuse.add(4);
      expect(await send('t2'), isFalse);
      await settle();
      expect(rowOf('t2').triedAt, isNull);
      expect(
        (await encryption.store.boxUnsent(own, chat))['t2'],
        isNot(contains('ta')),
      );
    });

    test('says so already while the answer is awaited: deleted now, he may '
        'have it all the same', () async {
      showChat([pending('t1')]);
      box.refuse.add(4);
      final answer = box.hold = Completer<void>();
      final running = send('t1');
      await settle();
      expect(rowOf('t1').deliveryStatus, MessageDeliveryStatus.sending);
      expect(rowOf('t1').triedAt, isNotNull);
      answer.complete();
      await running;
      expect(rowOf('t1').triedAt, isNull, reason: 'refused: he has not');
    });

    test('keeps the time of the first one: a second one that is refused does '
        'not take it back', () async {
      final first = (await lost())['ta'];
      box.refuse.add(4);
      // Two tries in one millisecond could not be told apart.
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await outbox.retry('t1');
      await settle();
      expect((await encryption.store.boxUnsent(own, chat))['t1']!['ta'], first);
      expect(rowOf('t1').triedAt, isNotNull);
    });

    test('confirmed by the friend: it stands at the time of the try, below '
        'what he wrote before it, and is stored so', () async {
      final tried = (await lost())['ta'] as int;

      await confirm('t1');

      expect([for (final m in rows()) m.content], ['from Bob', 'hi']);
      expect(rows().last.createdAt.millisecondsSinceEpoch, tried);
      final record =
          (await encryption.store.localMessageRecords(chat)).values.single;
      expect(record[PlaintextRecordCodec.createdAtKey], tried);
    });

    test('confirmed by one device: his other one alone gets it, under the same '
        'wire id, with the time of the try; also when there was no route at '
        'first', () {
      inFakeTime((clock) {
        encryption.lists[bob] = enrolledList([4, 5]);
        encryption.sessions.add((bob, 5));
        box.addresses[bob] = {4: boxAddress(4), 5: boxAddress(5)};
        late final String wire;
        late final int tried;
        unawaited(() async {
          final kept = await lost();
          wire = kept['w'] as String;
          tried = kept['ta'] as int;
          encryption.unverifiable.add(bob);
          refreshLists();
          await confirm('t1', by: 4);
        }());
        clock.elapse(const Duration(seconds: 40));
        expect(box.delivered, isEmpty, reason: 'his list can not be verified');
        expect(outbox.stateForTest()['confirmed'], {(own, bob)});

        encryption.unverifiable.clear();
        refreshLists();
        clock.elapse(const Duration(seconds: 1));
        outbox.kickAll();
        clock.elapse(const Duration(seconds: 31));

        expect(outbox.stateForTest()['confirmed'], isEmpty);
        final frames = [
          for (final (to, frame) in box.delivered)
            (to.peerDeviceId, jsonDecode(utf8.decode(frame.signal)) as Map),
        ];
        expect([for (final (device, _) in frames) device], [5]);
        expect({for (final (_, e) in frames) e['msgId']}, {wire});
        expect({for (final (_, e) in frames) e['ts']}, {tried});
      });
    });

    for (final (name, end) in [
      ('the friendship ended', () => outbox.endFriend(bob, const [])),
      ('he has a new key', () async => encryption.anchor = 'new'),
    ]) {
      test('confirmed, and before the others could be told $name: they get '
          'nothing', () {
        inFakeTime((clock) {
          encryption.lists[bob] = enrolledList([4, 5]);
          encryption.sessions.add((bob, 5));
          box.addresses[bob] = {4: boxAddress(4), 5: boxAddress(5)};
          unawaited(() async {
            await lost();
            encryption.unverifiable.add(bob);
            refreshLists();
            await confirm('t1', by: 4);
            expect(outbox.stateForTest()['confirmed'], {(own, bob)});
            await end();
            encryption.unverifiable.clear();
            refreshLists();
            await settle();
            outbox.kickAll();
          }());
          clock.elapse(const Duration(minutes: 1));
          expect(box.delivered, isEmpty);
        });
      });
    }

    test('of another tab before this one: its mark stays when this one is '
        'refused', () async {
      showChat([pending('t1')]);
      final lookup = encryption.fetchHold = Completer<void>();
      refreshLists();
      box.refuse.add(4);
      final running = send('t1');
      await settle();
      final kept = await encryption.store.boxUnsent(own, chat);
      final earlier = DateTime.now().millisecondsSinceEpoch - 5000;
      await encryption.store.saveBoxUnsent(own, 't1', {
        ...kept['t1']!,
        'ta': earlier,
      });
      lookup.complete();
      await running;
      await settle();
      expect(
        (await encryption.store.boxUnsent(own, chat))['t1']!['ta'],
        earlier,
      );
      expect(rowOf('t1').triedAt?.millisecondsSinceEpoch, earlier);
    });

    test('confirmed: it is the last message of the chat only when none is '
        'newer', () async {
      await lost();
      await confirm('t1');
      expect(last()?.content, 'hi');

      showChat([pending('t2', id: -102, text: 'older')]);
      box.unanswered.add(4);
      await send('t2', text: 'older');
      await triedOut('t2');
      await Future<void>.delayed(const Duration(milliseconds: 5));
      showChat([rowOf('t2'), pending('t3', id: -103, text: 'newer')]);
      expect(await send('t3', text: 'newer'), isTrue);
      await confirm('t2');
      expect(last()?.content, 'newer');
    });

    test('deleted while a confirmation is being stored: nothing comes back', () async {
      await lost();
      final proof = encryption.recordHold = Completer<void>();
      final confirming = confirm('t1');
      await settle();
      expect(outbox.withdraw(-101), isTrue);
      proof.complete();
      await confirming;
      expect([for (final m in rows()) m.content], ['from Bob']);
      expect(await encryption.store.localMessageRecords(chat), isEmpty);
      expect(await encryption.store.boxUnsent(own, chat), isEmpty);
    });

    test('a Retry tapped while a confirmation fails to be stored: the row is '
        'red again, not left with the clock', () async {
      await lost();
      await triedOut('t1');
      encryption.recordsUnproven = true;
      final proof = encryption.recordHold = Completer<void>();
      final confirming = confirm('t1');
      await settle();
      await outbox.retry('t1');
      proof.complete();
      await confirming;
      expect(rowOf('t1').deliveryStatus, MessageDeliveryStatus.failed);
    });

    test('confirmed while it waits in line again: it is a sent one, and the '
        'next in line goes without another wake-up', () async {
      final kept = await lost();
      await encryption.store.saveBoxUnsent(own, 't1', {...kept, 'q': 1});
      await keepWaiting('t2', text: 'next');

      await confirm('t1');

      expect(rowOf('t1').deliveryStatus, MessageDeliveryStatus.delivered);
      expect(await encryption.store.boxUnsent(own, chat), isEmpty);
      expect(box.delivered, hasLength(1), reason: 'the next one, once');
    });

    test('a confirmation that comes during a try is offered again when that '
        'try ends, the furthest one', () async {
      final offered = <MessageDeliveryStatus>[];
      outbox.confirmedAgain = (_, _, _, status, _) => offered.add(status);
      showChat([pending('t1')]);
      final answer = box.hold = Completer<void>();
      final running = send('t1');
      await settle();

      await confirm('t1');
      await confirm('t1', as: MessageDeliveryStatus.read);
      await confirm('t1');
      expect(offered, isEmpty);
      expect(log, isNot(contains('storeSent')));

      answer.complete();
      await running;
      expect(offered, [MessageDeliveryStatus.read]);
    });
  });

  group('a delete wins (#479)', () {
    const link = 'https://example.com/a';

    /// [body] while message t1 waits for the preview of its link.
    Future<bool?> duringPreview(FutureOr<void> Function() body) async {
      showChat([pending('t1', text: link)]);
      final page = Completer<http.Response>();
      return http.runWithClient(() async {
        final running = send('t1', text: link);
        await settle();
        await body();
        page.complete(http.Response('', 404));
        return running;
      }, () => MockClient((_) => page.future));
    }

    Future<void> nothingIsLeft() async {
      await settle();
      expect(rows(), isEmpty);
      expect(await encryption.store.boxUnsent(own, chat), isEmpty);
      expect(await encryption.store.localMessageRecords(chat), isEmpty);
    }

    test('of a message with the clock, before its first frame: none goes', () async {
      final sent = await duringPreview(
        () => expect(outbox.withdraw(-101), isTrue),
      );
      expect(sent, isFalse);
      expect(box.delivered, isEmpty);
      await nothingIsLeft();
    });

    test('in another tab of the app, before its first frame: none goes', () async {
      showChat([pending('t1')]);
      // The list is asked after the copy is kept, and before the seal.
      final lookup = encryption.fetchHold = Completer<void>();
      refreshLists();
      final running = send('t1');
      await settle();
      expect(await encryption.store.boxUnsent(own, chat), hasLength(1));
      await encryption.store.dropBoxUnsent(own, 't1');
      final gone = <String>[];
      outbox.withdrawn = (one) => gone.add(one.tempId);
      lookup.complete();
      expect(await running, isFalse);
      expect(box.delivered, isEmpty);
      expect(gone, ['t1'], reason: 'the replies and the chat list are told');
      await nothingIsLeft();
    });

    test('of a cleared chat, while the answer is on its way: nothing comes '
        'back', () async {
      showChat([pending('t1')]);
      final answer = box.hold = Completer<void>();
      final running = send('t1');
      await settle();
      final going = outbox.dropKeptOfChats({chat});
      showChat(const []);
      await going;
      answer.complete();
      await running;
      await nothingIsLeft();
      expect(log, isNot(contains('storeSent')), reason: 'not for a moment');
    });

    test('while the record is being stored: it does not stay', () async {
      showChat([pending('t1')]);
      final proof = encryption.recordHold = Completer<void>();
      final running = send('t1');
      await settle();
      expect(outbox.withdraw(-101), isTrue);
      proof.complete();
      await running;
      await nothingIsLeft();
    });

    test('of all local messages: neither a waiting text nor a photo goes when '
        'the line opens', () async {
      box.gateClosed = true;
      showChat([
        pending('t1'),
        pending('m1', id: -102, text: '').copyWith(
          messageType: MessageType.image,
        ),
      ]);
      await send('t1');
      await sendImage();
      expect(outbox.busy, isTrue);

      await outbox.dropAllKept();
      showChat(const []);
      box.gateClosed = false;
      outbox.kickAll();

      await nothingIsLeft();
      expect(box.delivered, isEmpty);
      expect(box.uploads, isEmpty);
      expect(outbox.busy, isFalse);
    });

    test('sent by another tab meanwhile: it goes no second time, and stands '
        'here as sent', () async {
      showChat([pending('t1')]);
      final lookup = encryption.fetchHold = Completer<void>();
      refreshLists();
      final running = send('t1');
      await settle();
      final wire = (await encryption.store.boxUnsent(own, chat))['t1']!['w'];
      final record = MessageModel(
        id: kFirstLocalMessageId + 9,
        content: 'hi',
        senderId: own,
        senderUsername: '',
        conversationId: chat,
        createdAt: DateTime.now(),
        wireId: wire! as String,
      );
      await storeSent(record);
      await encryption.store.dropBoxUnsent(own, 't1');
      lookup.complete();
      expect(await running, isTrue, reason: 'the friend has it');
      expect(box.delivered, isEmpty);
      expect([for (final m in rows()) m.wireId], [wire]);
    });

    test('a copy that can not be read just now is no delete: the message '
        'goes', () async {
      showChat([pending('t1')]);
      final lookup = encryption.fetchHold = Completer<void>();
      refreshLists();
      final running = send('t1');
      await settle();
      encryption.sealed = true;
      lookup.complete();
      expect(await running, isTrue);
      expect(rowOf('t1').deliveryStatus, MessageDeliveryStatus.sent);
    });

    test('a copy that could not be read once is asked for again', () async {
      showChat([pending('t1')]);
      final lookup = encryption.fetchHold = Completer<void>();
      refreshLists();
      final running = send('t1');
      await settle();
      encryption.failingReads = 1;
      lookup.complete();
      expect(await running, isTrue);
    });

    test('while the storage is asked whether it works: none goes', () async {
      showChat([pending('t1')]);
      final lookup = encryption.fetchHold = Completer<void>();
      refreshLists();
      final running = send('t1');
      await settle();
      final probe = encryption.probeHold = Completer<void>();
      encryption
        ..refuseKept = true
        ..sealed = true;
      lookup.complete();
      await settle();
      expect(encryption.probed, isTrue);
      expect(outbox.withdraw(-101), isTrue);
      probe.complete();
      expect(await running, isFalse);
      expect(box.delivered, isEmpty);
    });

    for (final (name, fill) in [
      ('full', () => encryption.refuseKept = true),
      ('nearly full', () => encryption.refuseMessages = true),
    ]) {
      test('a copy a $name storage did not take is no delete: the message '
          'goes', () async {
        fill();
        showChat([pending('t1')]);
        expect(await send('t1'), isTrue);
        expect(rowOf('t1').deliveryStatus, MessageDeliveryStatus.sent);
      });
    }

    test('a copy whose own timer ran out on the way is no delete either', () async {
      showChat([
        pending('t1').copyWith(
          createdAt: DateTime.now().subtract(
            const Duration(milliseconds: 4700),
          ),
          disappearAfterSeconds: 5,
        ),
      ]);
      final lookup = encryption.fetchHold = Completer<void>();
      refreshLists();
      final running = send('t1');
      await settle();
      expect(await encryption.store.boxUnsent(own, chat), hasLength(1));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(await encryption.store.boxUnsent(own, chat), isEmpty);
      lookup.complete();
      expect(await running, isTrue);
    });
  });

  const quoted = (senderId: bob, wireId: 'wire-quoted-1');

  /// Reply [text], as t1, to a message of Bob's.
  MessageModel replyWith(String text) => pending('t1', text: text).copyWith(
    replyToMessageId: 7,
    replyTo: const ReplyToPreview(
      id: 7,
      content: 'the code is 4711',
      senderUsername: 'bob',
      messageType: MessageType.text,
      wireId: 'wire-quoted-1',
      senderId: bob,
    ),
  );

  group('a chat that was left meanwhile (#479)', () {
    /// The person goes back to the chat list.
    void leave() {
      view(null);
      showNothing();
    }

    test('shows each message once and as sent when it is opened again', () async {
      showChat([pending('t1', text: 'A'), pending('t2', id: -102, text: 'B')]);
      expect(await send('t1', text: 'A'), isTrue);
      final answer = box.hold = Completer<void>();
      final second = send('t2', text: 'B');
      await settle();
      leave();
      answer.complete();
      await second;

      expect(
        [for (final m in cache()) (m.content, m.deliveryStatus)],
        [
          ('A', MessageDeliveryStatus.sent),
          ('B', MessageDeliveryStatus.sent),
        ],
      );
    });

    test('loses an unsent row whose message is stored, when its records are '
        'read', () async {
      showChat([pending('t1')]);
      box.refuse.add(4);
      await send('t1');
      await settle();
      final wire = (await encryption.store.boxUnsent(own, chat))['t1']!['w'];
      expect(cache(), hasLength(1));

      outbox.settleUnsent(
        const [],
        sentWires: {wire! as String},
        heldTempIds: {'t1'},
      );
      expect(rows(), isEmpty);
      expect(cache(), isEmpty);
    });

    test('shows the one that turned red as red', () async {
      showChat([pending('t1')]);
      box.refuse.add(4);
      final answer = box.hold = Completer<void>();
      final running = send('t1');
      await settle();
      leave();
      answer.complete();
      await running;
      expect(cache().single.deliveryStatus, MessageDeliveryStatus.failed);
    });

    test('keeps the photo whose upload was refused: red, and Retry sends it', () async {
      showChat([
        pending('m1', text: '').copyWith(messageType: MessageType.image),
      ]);
      box.uploadAnswer = const BoxRefused(BoxCode.quotaExceeded);
      final upload = box.uploadHold = Completer<void>();
      final running = sendImage();
      await settle();
      leave();
      outbox.changeRow('m1', (m) => m.copyWith(mediaWidth: 40));
      upload.complete();
      expect(await running, isFalse);

      final shown = await outbox.unsentRows(chat);
      expect(shown.single.deliveryStatus, MessageDeliveryStatus.failed);
      expect(shown.single.mediaWidth, 40, reason: 'read after it was left');
      showChat(shown);
      box.uploadAnswer = null;
      await outbox.retry('m1');
      expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.sent);
      expect(await outbox.unsentRows(chat), isEmpty);
    });

    test('a red photo is gone with its chat, and so is a waiting one of a '
        'friend that was removed', () async {
      MessageModel photo(String id, int row) =>
          pending(id, id: row, text: '').copyWith(
            messageType: MessageType.image,
          );
      showChat([photo('m1', -101)]);
      box.uploadAnswer = const BoxRefused(BoxCode.quotaExceeded);
      await sendImage();
      leave();
      cool();
      expect(await outbox.unsentRows(chat), hasLength(1));
      await outbox.dropKeptOfChats({chat});
      expect(await outbox.unsentRows(chat), isEmpty);

      await build();
      box.gateClosed = true;
      showChat([photo('m1', -101)]);
      await sendImage();
      leave();
      cool();
      await outbox.endFriend(bob, const []);
      await outbox.dropKeptOfChats({chat});
      expect(await outbox.unsentRows(chat), isEmpty);
      expect(outbox.stateForTest()['mediaBodies'], isEmpty);
    });

    test('a waiting photo whose file went up but whose message got no answer '
        'goes on waiting, like a text, and goes by itself', () async {
      box.gateClosed = true;
      showChat([
        pending('m1', text: '').copyWith(messageType: MessageType.image),
      ]);
      await sendImage();
      leave();
      box
        ..gateClosed = false
        ..unanswered.add(4);
      outbox.kickAll();
      await settle();
      expect(outbox.waitsInMemory('m1'), isFalse, reason: 'it is kept now');
      expect(
        (await encryption.store.boxUnsentWaiting(own))['m1']!['mediaUrl'],
        startsWith('box:'),
      );

      box.unanswered.clear();
      outbox.kickAll();
      await settle();
      expect(box.uploads, hasLength(1));
      expect(box.delivered, hasLength(2));
      expect(await outbox.unsentRows(chat), isEmpty);
      expect(await encryption.store.localMessageRecords(chat), hasLength(1));
    });

    test('a photo held for it forgets the words of the message it answers '
        'once that is deleted', () async {
      box.gateClosed = true;
      showChat([replyWith('').copyWith(messageType: MessageType.image)]);
      outbox.sendStarted('t1', chat);
      await outbox.sendMedia(
        recipientId: bob,
        tempId: 't1',
        messageType: 'IMAGE',
        bytes: Uint8List.fromList([1]),
        effectiveReplyToId: 7,
      );
      outbox.sendEnded('t1');
      leave();
      outbox.quoteGone(chat, quoted);
      final shown = (await outbox.unsentRows(chat)).single;
      expect(shown.replyTo?.wireId, 'wire-quoted-1');
      expect(shown.replyTo?.content, isEmpty);
    });

    test('only a text the storage did not take says that it is gone with the '
        'app', () async {
      box.line = BoxLine.down;
      final said = <bool>[];
      onRaise = () {
        for (final m in rows()) {
          if (m.waitingToSend) said.add(outbox.waitsInMemory(m.tempId));
        }
      };
      showChat([pending('t1')]);
      expect(await send('t1'), isNull);
      await settle();
      expect(said, isNotEmpty);
      expect(said, everyElement(isFalse));

      encryption.refuseKept = true;
      showChat([pending('t2')]);
      expect(await send('t2'), isNull);
      await settle();
      expect(said.last, isTrue);
    });

    test('a text the storage did not take is still there, red', () async {
      encryption.refuseKept = true;
      box.refuse.add(4);
      showChat([pending('t1')]);
      await send('t1');
      leave();
      final shown = await outbox.unsentRows(chat);
      expect(shown.single.deliveryStatus, MessageDeliveryStatus.failed);
    });

    test('a text on its way shows the clock, not red, when its chat is opened '
        'again', () async {
      showChat([pending('t1')]);
      final lookup = encryption.fetchHold = Completer<void>();
      refreshLists();
      final running = send('t1');
      await settle();
      leave();
      final shown = await outbox.unsentRows(chat);
      expect(shown.single.deliveryStatus, MessageDeliveryStatus.sending);
      lookup.complete();
      expect(await running, isTrue);
    });

    test('a waiting photo goes once when the line opens, and stands in the '
        'chat opened again before it', () async {
      box.gateClosed = true;
      showChat([
        pending('m1', text: '').copyWith(messageType: MessageType.image),
      ]);
      expect(await sendImage(), isNull);
      expect(outbox.waitsInMemory('m1'), isTrue);
      leave();
      final shown = await outbox.unsentRows(chat);
      expect(shown.single.waitingToSend, isTrue);

      box.gateClosed = false;
      outbox.kickAll();
      await settle();

      expect(box.uploads, hasLength(1));
      expect(box.delivered, hasLength(1));
      expect(await outbox.unsentRows(chat), isEmpty);
      final record =
          (await encryption.store.localMessageRecords(chat)).values.single;
      expect(record['messageType'], 'IMAGE');
    });
  });

  test('a reply being sent right now goes without the words of a message '
      'deleted for everyone meanwhile (#479)', () async {
    const link = 'https://example.com/a';
    showChat([replyWith(link)]);
    final page = Completer<http.Response>();
    await http.runWithClient(() async {
      final running = outbox.send(
        recipientId: bob,
        content: link,
        tempId: 't1',
        effectiveReplyToId: 7,
      );
      await settle();
      outbox.quoteGone(chat, quoted);
      page.complete(http.Response('', 404));
      expect(await running, isTrue);
    }, () => MockClient((_) => page.future));
    expect(
      utf8.decode(box.delivered.single.$2.signal),
      allOf(contains('wire-quoted-1'), isNot(contains('4711'))),
    );
  });

  test('a reply whose quoted message is deleted for everyone while its answer '
      'is awaited is stored without its words (#479)', () async {
    showChat([replyWith('yes')]);
    final answer = box.hold = Completer<void>();
    final running = outbox.send(
      recipientId: bob,
      content: 'yes',
      tempId: 't1',
      effectiveReplyToId: 7,
    );
    await settle();
    outbox.quoteGone(chat, quoted);
    answer.complete();
    expect(await running, isTrue);
    expect(rows().single.replyTo?.content, isEmpty);
    expect(
      '${await encryption.store.localMessageRecords(chat)}',
      allOf(contains('wire-quoted-1'), isNot(contains('4711'))),
    );
  });

  test('a waiting reply to a message deleted for everyone goes without its '
      'words, here and there (#479)', () async {
    box.gateClosed = true;
    showChat([replyWith('yes')]);
    await outbox.send(
      recipientId: bob,
      content: 'yes',
      tempId: 't1',
      effectiveReplyToId: 7,
    );

    outbox.quoteGone(chat, quoted);
    await settle();
    expect(
      '${await encryption.store.boxUnsent(own, chat)}',
      isNot(contains('4711')),
    );
    box.gateClosed = false;
    outbox.kickAll();
    await settle();

    final sent = utf8.decode(box.delivered.single.$2.signal);
    expect(sent, allOf(contains('wire-quoted-1'), isNot(contains('4711'))));
    expect(
      '${await encryption.store.localMessageRecords(chat)}',
      allOf(contains('wire-quoted-1'), isNot(contains('4711'))),
    );
  });

  test('the place of a row that turned red, and the one a Retry gives it, are '
      'the same after a restart; the line goes in the order shown (#479)', () async {
    final at = DateTime.now().subtract(const Duration(hours: 1));
    showChat([
      pending('temp_1_1_5', text: 'X').copyWith(createdAt: at),
      pending('temp_1_2_5', id: -102, text: 'W').copyWith(
        createdAt: at.add(const Duration(minutes: 5)),
      ),
    ]);
    Future<List<String>> reopened() async => ([
      ...await outbox.unsentRows(chat),
    ]..sort((a, b) => a.place.compareTo(b.place))).map((m) => m.content).toList();

    box.refuse.add(4);
    await send('temp_1_1_5', text: 'X');
    await settle();
    final red = rowOf('temp_1_1_5');
    expect(red.place.isAfter(at.add(const Duration(minutes: 59))), isTrue);
    expect(red.createdAt, at, reason: 'its bubble still says when it was written');
    expect(
      (await outbox.unsentRows(chat))
          .singleWhere((m) => m.tempId == 'temp_1_1_5')
          .place
          .millisecondsSinceEpoch,
      red.place.millisecondsSinceEpoch,
    );

    box
      ..refuse.clear()
      ..gateClosed = true;
    await send('temp_1_2_5', text: 'W');
    await outbox.retry('temp_1_1_5');
    await settle();
    expect([for (final m in rows()) m.content], ['W', 'X']);
    expect(await reopened(), ['W', 'X']);

    box.gateClosed = false;
    outbox.kickAll();
    await settle();
    expect([for (final (_, f) in box.delivered.skip(1)) utf8.decode(f.signal)], [
      contains('"W"'),
      contains('"X"'),
    ]);
  });

  test('a row that waits is never red on its way there (#479)', () async {
    final seen = <(MessageDeliveryStatus, bool)>{};
    showChat([pending('t1')]);
    onRaise = () => seen.addAll([
      for (final m in rows()) (m.deliveryStatus, m.waitingToSend),
    ]);
    box.gateClosed = true;
    await send('t1');
    // The pump tries it and the connection is gone: it waits on.
    box
      ..gateClosed = false
      ..offline.add(4);
    outbox.kickAll();
    await settle();
    expect(seen, {
      (MessageDeliveryStatus.failed, true),
      (MessageDeliveryStatus.sending, false),
    });
  });

  group('a receipt for a kept send (F1)', () {
    test(
      'promotes a red one to a sent record, never one waiting in line',
      () async {
        await encryption.store.saveBoxUnsent(own, 'r1', {
          'c': chat,
          'at': DateTime.now().millisecondsSinceEpoch,
          'w': 'wire-r1',
          'type': 'TEXT',
          'content': 'red',
        });
        await keepWaiting('w1');
        final kept = await encryption.store.boxUnsent(own, chat);

        await outbox.promoteConfirmed(
          chat,
          own,
          'wire-w1',
          MessageDeliveryStatus.delivered,
          kept: kept,
        );
        expect(log, isNot(contains('storeSent')), reason: 'it waits in line');

        await outbox.promoteConfirmed(
          chat,
          own,
          'wire-r1',
          MessageDeliveryStatus.delivered,
          kept: kept,
        );
        expect(log, contains('storeSent'));
        expect((await encryption.store.boxUnsent(own, chat)).keys, ['w1']);
      },
    );
  });

  group('a send whose account signed out before it went out stops, and leaves '
      'the next one nothing:', () {
    const next = 6;

    MessageModel media(
      String tempId,
      MessageType type, {
      String? url,
      MessageDeliveryStatus status = MessageDeliveryStatus.sending,
    }) => MessageModel(
      id: -101,
      content: '',
      senderId: own,
      senderUsername: '',
      conversationId: chat,
      createdAt: DateTime.now(),
      deliveryStatus: status,
      messageType: type,
      mediaUrl: url,
      tempId: tempId,
    );

    /// The shell's own steps around an attachment: its row, its start (the
    /// bytes are being read), then [sendMedia].
    void photoStarted() {
      showChat([media('m1', MessageType.image)]);
      outbox.sendStarted('m1', chat);
    }

    Future<bool?> sendPhoto() => outbox.sendMedia(
      recipientId: bob,
      tempId: 'm1',
      messageType: 'IMAGE',
      bytes: Uint8List.fromList([1, 2, 3]),
    );

    Future<File> recorded() async {
      final dir = await Directory.systemTemp.createTemp('outbox_voice');
      addTearDown(() => dir.delete(recursive: true));
      return File('${dir.path}/voice_1.m4a')..writeAsBytesSync([1, 2, 3]);
    }

    /// The first send of voice note 'm1', as the shell makes it.
    Future<bool?> sendVoice(File recording) {
      showChat([media('m1', MessageType.voice, url: recording.path)]);
      outbox.sendStarted('m1', chat);
      return outbox.sendMedia(
        recipientId: bob,
        tempId: 'm1',
        messageType: 'VOICE',
        bytes: Uint8List.fromList([1, 2, 3]),
        recording: recording.path,
      );
    }

    /// Nothing was done in the name of the account signed in now, and nothing
    /// of the message is held for anybody.
    Future<void> nothingLeft() async {
      outbox.sendEnded('m1');
      await settle();
      expect(encryption.encryptCalls, isEmpty, reason: 'sealed');
      expect(nextBox.uploads, isEmpty, reason: 'uploaded');
      expect(nextBox.delivered, isEmpty, reason: 'sent');
      expect(nextCopies.keptFor, isEmpty, reason: 'its copy of the file');
      final state = outbox.stateForTest();
      for (final held in ['places', 'mediaBodies', 'kept', 'running']) {
        expect(state[held], isEmpty, reason: held);
      }
      for (final user in [own, next]) {
        expect(
          await encryption.store.boxUnsent(user, chat),
          isEmpty,
          reason: 'kept on the device for $user',
        );
      }
    }

    test('an attachment whose bytes were still being read', () async {
      photoStarted();
      signInAs(next);

      expect(await sendPhoto(), isFalse);
      expect(crypto.encrypted, isEmpty);
      await nothingLeft();
    });

    test('an attachment that was being encrypted', () async {
      final encrypted = crypto.hold = Completer<void>();
      photoStarted();
      final sending = sendPhoto();
      await settle();
      expect(crypto.encrypted, hasLength(1));

      signInAs(next);
      encrypted.complete();
      expect(await sending, isFalse);
      expect(box.uploads, isEmpty);
      await nothingLeft();
    });

    test('an attachment that was being uploaded', () async {
      final uploaded = box.uploadHold = Completer<void>();
      photoStarted();
      final sending = sendPhoto();
      await settle();
      expect(box.uploads, hasLength(1));

      signInAs(next);
      uploaded.complete();
      expect(await sending, isFalse);
      await nothingLeft();
    });

    for (final others in [false, true]) {
      test('a text and an attachment that were looking whether others wait '
          'before them (${others ? 'one does' : 'none does'})', () async {
        if (others) await keepWaiting('w1');
        final read = encryption.waitingReadHold = Completer<void>();
        photoStarted();
        final sending = [send('t1'), sendPhoto()];
        await settle();
        expect(encryption.waitingReads, 1);

        signInAs(next);
        // With his gate open the pump would throw a stray entry out again.
        nextBox.gateClosed = true;
        encryption.waitingReadHold = null;
        read.complete();
        expect(await Future.wait(sending), [false, false]);
        await nothingLeft();
      });
    }

    test('a voice note tried again whose recording was still being read; the '
        'recording goes too', () async {
      final recording = await recorded();
      showChat([
        media(
          'v1',
          MessageType.voice,
          url: recording.path,
          status: MessageDeliveryStatus.failed,
        ),
      ]);
      final retrying = outbox.retry('v1');
      signInAs(next);
      await retrying;

      expect(crypto.encrypted, isEmpty);
      await nothingLeft();
      expect(recording.existsSync(), isFalse);
    });

    test('a voice note tried again that Bob confirmed meanwhile: that is '
        'offered again at its end', () async {
      final recording = await recorded();
      showChat([
        media(
          'v1',
          MessageType.voice,
          url: recording.path,
          status: MessageDeliveryStatus.failed,
        ),
      ]);
      final offered = <MessageDeliveryStatus>[];
      outbox.confirmedAgain = (_, _, _, status, _) => offered.add(status);
      box.refuse.add(1);
      final answer = box.hold = Completer<void>();
      final retrying = outbox.retry('v1');
      await settle(120);
      final kept = await encryption.store.boxUnsent(own, chat);
      final wire = kept['v1']!['w'] as String;
      expect(
        outbox.confirmedWhileRunning(
          chat,
          own,
          wire,
          MessageDeliveryStatus.delivered,
        ),
        isTrue,
      );
      answer.complete();
      await retrying;
      await settle();

      expect(offered, [MessageDeliveryStatus.delivered]);
    });

    test('a voice note that was being encrypted: its recording goes '
        'too', () async {
      final recording = await recorded();
      final encrypted = crypto.hold = Completer<void>();
      final sending = sendVoice(recording);
      await settle();

      signInAs(next);
      encrypted.complete();
      expect(await sending, isFalse);
      await nothingLeft();
      expect(box.uploads, isEmpty);
      expect(recording.existsSync(), isFalse);
    });

    test('a voice note that was uploaded and whose recording was being '
        'deleted', () async {
      final recording = await recorded();
      final deleting = Completer<void>();
      final held = _HeldRecording(recording, deleting.future);
      final sending = IOOverrides.runZoned(
        () => sendVoice(recording),
        createFile: (_) => held,
      );
      await settle();
      expect(box.uploads, hasLength(1));
      expect(held.asked, isTrue, reason: 'it waits');

      signInAs(next);
      deleting.complete();
      expect(await sending, isFalse);
      await nothingLeft();
      expect(recording.existsSync(), isFalse);
    });

    test('a voice note tried again from its encrypted copy: its recording '
        'goes too', () async {
      final recording = await recorded();
      box.uploadAnswer = const BoxRefused(BoxCode.quotaExceeded);
      expect(await sendVoice(recording), isFalse);
      outbox.sendEnded('m1');
      final read = encryption.waitingReadHold = Completer<void>();
      encryption.waitingReads = 0;
      final retrying = outbox.retry('m1');
      await settle();
      expect(encryption.waitingReads, 1, reason: 'it waits');

      signInAs(next);
      encryption.waitingReadHold = null;
      read.complete();
      await retrying;
      await nothingLeft();
      expect(recording.existsSync(), isFalse);
    });

    test('one whose second upload is under way: its recording goes too', () async {
      final recording = await recorded();
      box.uploadAnswer = const BoxRefused(BoxCode.quotaExceeded);
      expect(await sendVoice(recording), isFalse);
      outbox.sendEnded('m1');
      final up = box.uploadHold = Completer<void>();
      final retrying = outbox.retry('m1');
      await settle();
      expect(box.uploads, hasLength(2));

      signInAs(next);
      up.complete();
      await retrying;
      await nothingLeft();
      expect(recording.existsSync(), isFalse);
    });

    // A device whose queue is full gets one try an hour later, then waits
    // twice as long. That try is the next account's own.
    Future<bool?> after(Duration wait, Future<bool?> Function() send) =>
        withClock(Clock.fixed(DateTime.utc(2026).add(wait)), send);

    test('a text whose page was asked for does not use up the next account\'s '
        'one try at a full device', () async {
      const words = 'https://example.com/a';
      final page = Completer<http.Response>();
      await http.runWithClient(() async {
        showChat([pending('t1', text: words)]);
        final sending = after(
          kBoxPauseFirstProbeWait,
          () => send('t1', text: words),
        );
        await settle();

        signInAs(next);
        nextBox.full.add(4);
        showChat([pending('t2')]);
        expect(await after(Duration.zero, () => send('t2')), isFalse);
        await settle();
        nextBox.full.clear();

        page.complete(http.Response('', 404));
        expect(await sending, isFalse);
        showChat([pending('t3')]);
        expect(
          await after(kBoxPauseFirstProbeWait, () => send('t3')),
          isTrue,
        );
      }, () => MockClient((_) => page.future));
    });

    for (final what in ['a text', 'an attachment']) {
      test('$what that was looking whether others wait does not use up the '
          "next account's one try at a full device", () async {
        final read = encryption.waitingReadHold = Completer<void>();
        photoStarted();
        final sending = after(
          kBoxPauseFirstProbeWait,
          () => what == 'a text' ? send('t1') : sendPhoto(),
        );
        await settle();
        expect(encryption.waitingReads, 1);

        signInAs(next);
        encryption.waitingReadHold = null;
        nextBox.full.add(4);
        showChat([pending('t2')]);
        expect(await after(Duration.zero, () => send('t2')), isFalse);
        expect(nextBox.delivered, hasLength(1), reason: 'it was full');
        await settle();
        nextBox.full.clear();

        read.complete();
        expect(await sending, isFalse);
        showChat([pending('t3')]);
        expect(
          await after(kBoxPauseFirstProbeWait, () => send('t3')),
          isTrue,
        );
      });
    }

    test('a text whose friend was being looked up and is found', () async {
      final looked = encryption.holdFor[bob] = Completer<void>();
      refreshLists();
      showChat([pending('t1')]);
      final sending = send('t1');
      await settle();
      expect(encryption.encryptCalls, isEmpty, reason: 'it waits');

      signInAs(next);
      looked.complete();
      expect(await sending, isFalse);
      await nothingLeft();
    });

    test('a text whose friend was being looked up, and the log does not name '
        'him', () async {
      final looked = encryption.holdFor[bob] = Completer<void>();
      refreshLists();
      showChat([pending('t1')]);
      final sending = send('t1');
      await settle();
      expect(encryption.encryptCalls, isEmpty, reason: 'it waits');

      await E2ePersistentDiag.clear();
      signInAs(null);
      // A sign-out fails the lookups that wait.
      encryption.unverifiable.add(bob);
      looked.complete();
      expect(await sending, isFalse);
      await nothingLeft();
      expect(E2ePersistentDiag.entries, isEmpty);
    });

    test('a text whose friend is looked up anew for the send itself, and the log '
        'does not name him', () async {
      const words = 'https://example.com/a';
      showChat([pending('t1', text: words)]);
      final page = Completer<http.Response>();
      await http.runWithClient(() async {
        final sending = send('t1', text: words);
        await settle();
        final looked = encryption.holdFor[bob] = Completer<void>();
        refreshLists();
        page.complete(http.Response('', 404));
        await settle();

        await E2ePersistentDiag.clear();
        signInAs(null);
        // A sign-out fails the lookups that wait.
        encryption.unverifiable.add(bob);
        looked.complete();
        expect(await sending, isFalse);
        await nothingLeft();
        expect(E2ePersistentDiag.entries, isEmpty);
      }, () => MockClient((_) => page.future));
    });

    test('a kind of message that does not say when it starts is refused while '
        'it is written: nobody could tell whose it is', () {
      showChat([media('m1', MessageType.image)]);
      expect(sendPhoto, throwsAssertionError);
    });

    test('but the same account signed in again finishes it, over its new '
        'session', () async {
      photoStarted();
      signInAs(own);

      expect(await sendPhoto(), isTrue);
      expect(encryption.encryptCalls, [(bob, 4)]);
      expect(nextBox.uploads, hasLength(1));
      expect(nextBox.delivered, hasLength(1));
      expect(box.uploads, isEmpty);
      expect(box.delivered, isEmpty);
    });
  });

  group('the line waits for the inbox (#479)', () {
    test('a wake-up before it is read sends nothing, and is made good then', () async {
      await keepTwo();
      box.line = BoxLine.reading;
      outbox
        ..kick(bob)
        ..kickAll();
      await settle();
      expect(encryption.encryptCalls, isEmpty);
      expect(box.delivered, isEmpty);

      box.line = BoxLine.open;
      outbox.caughtUp();
      await settle(80);
      expect(wordsIn(box), ['A', 'B']);
    });

    test('a line that nobody woke does not go by itself then', () async {
      await keepTwo();
      box.line = BoxLine.reading;
      await settle();
      box.line = BoxLine.open;
      outbox.caughtUp();
      await settle();
      expect(box.delivered, isEmpty);
    });

    test('a message sent while nothing waits goes at once', () async {
      box.line = BoxLine.reading;
      showChat([pending('t1')]);
      expect(await send('t1'), isTrue);
    });

    // The storage destroys a copy whose own timer ran out at its next look.
    for (final (name, held, later, goes) in [
      ('nothing but the inbox held up goes', () {}, Duration.zero, true),
      (
        'the inbox held up goes no more after the longest wait for one',
        () {},
        kBoxCatchUpLimit + const Duration(seconds: 5),
        false,
      ),
      ('a shut gate held up as well ends', () => box.gateClosed = true, Duration.zero, false),
      ('had no connection ends', () => box.line = BoxLine.down, Duration.zero, false),
    ]) {
      test('a message whose own timer ran out meanwhile, which $name', () async {
        await keepWaiting(first, text: 'A', ttl: 1);
        await keepWaiting(second, text: 'B');
        showChat(await outbox.unsentRows(chat));
        box.line = BoxLine.reading;
        held();
        outbox.kick(bob);
        await settle();
        await Future<void>.delayed(const Duration(milliseconds: 1100));
        expect(box.delivered, isEmpty);

        box
          ..gateClosed = false
          ..line = BoxLine.open;
        await withClock(Clock.fixed(DateTime.now().add(later)), () async {
          outbox
            ..caughtUp()
            ..kick(bob);
          await settle(80);
        });
        expect(wordsIn(box), [if (goes) 'A', 'B']);
        outbox.kick(bob);
        await settle(80);
        expect(box.delivered, hasLength(goes ? 2 : 1), reason: 'once');
      });
    }

    test('what only the inbox held up is not kept longer than one may take, '
        'also when nobody looks again', () {
      inFakeTime((clock) {
        box.line = BoxLine.down;
        showChat([
          pending(first, text: 'A').copyWith(disappearAfterSeconds: 60),
        ]);
        unawaited(send(first, text: 'A'));
        clock.elapse(const Duration(seconds: 1));
        box.line = BoxLine.reading;
        outbox.kick(bob);
        clock.elapse(const Duration(seconds: 30));
        box.line = BoxLine.down;
        clock.elapse(kBoxCatchUpLimit);
        expect(rowOf(first).ranOut, isFalse);
        clock.elapse(const Duration(minutes: 1));
        expect(rowOf(first).ranOut, isTrue);
        expect(outbox.busy, isFalse);
      });
    });

    test('a new message does not pass one whose timer ran out behind the '
        'inbox', () async {
      await keepWaiting(first, text: 'A', ttl: 1);
      showChat([
        ...await outbox.unsentRows(chat),
        pending(second, id: -102, text: 'B'),
      ]);
      box.line = BoxLine.reading;
      outbox.kick(bob);
      await settle();
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      expect(await send(second, text: 'B'), isNull);
      box.line = BoxLine.open;
      outbox.caughtUp();
      await settle(80);
      expect(wordsIn(box), ['A', 'B']);
    });

    test('one deleted while the inbox is read is gone, its timer over or not', () async {
      await keepWaiting(first, text: 'A', ttl: 1);
      showChat(await outbox.unsentRows(chat));
      box.line = BoxLine.reading;
      outbox.kick(bob);
      await settle();
      expect(outbox.withdraw(rowOf(first).id), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      box.line = BoxLine.open;
      outbox.caughtUp();
      await settle(80);
      expect(box.delivered, isEmpty);
    });

    for (final (name, now, goes) in [
      ('there is a new one, whose inbox is still being read', BoxLine.reading, 1),
      ('there is none', BoxLine.down, 0),
    ]) {
      test('the connection breaks while a page is asked for, and then $name: '
          'nothing is sealed, the message waits', () async {
        await keepWaiting('w1', text: 'https://example.com/a');
        final page = Completer<http.Response>();
        await http.runWithClient(() async {
          outbox.kick(bob);
          await settle();
          box.line = now;
          page.complete(http.Response('', 404));
          await settle(80);
          expect(encryption.encryptCalls, isEmpty);
          expect((await encryption.store.boxUnsentWaiting(own)).keys, ['w1']);

          box.line = BoxLine.open;
          outbox.caughtUp();
          await settle(80);
        }, () => MockClient((_) => page.future));
        expect(box.delivered, hasLength(goes));
      });
    }

    test('the connection breaks while the lists are looked up for the send '
        'itself, and there is a new one: nothing is sealed before its inbox is '
        'read', () async {
      await keepWaiting('w1', text: 'https://example.com/a');
      final page = Completer<http.Response>();
      await http.runWithClient(() async {
        outbox.kick(bob);
        await settle();
        final lookup = encryption.fetchHold = Completer<void>();
        refreshLists();
        page.complete(http.Response('', 404));
        await settle(80);
        box.line = BoxLine.reading;
        lookup.complete();
        await settle(80);
        expect(encryption.encryptCalls, isEmpty);

        box.line = BoxLine.open;
        outbox.caughtUp();
        await settle(80);
      }, () => MockClient((_) => page.future));
      expect(box.delivered, hasLength(1));
    });

    test('a wake-up that comes while a try is under way is made good when that '
        'breaks off', () async {
      await keepWaiting('w1');
      final answer = box.hold = Completer<void>();
      box.answers.add(BoxSendOutcome.notSent);
      outbox.kick(bob);
      await settle(80);
      expect(box.delivered, hasLength(1));

      outbox.kick(bob);
      box.hold = null;
      answer.complete();
      await settle(80);
      expect(box.delivered, hasLength(2));
      expect(await encryption.store.boxUnsentWaiting(own), isEmpty);
    });

    test('deleted while the line looks whether it went already, its page is not '
        'asked for', () async {
      await keepWaiting('w1', text: 'https://example.com/a');
      showChat(await outbox.unsentRows(chat));
      final look = encryption.recordsReadHold = Completer<void>();
      var asked = 0;
      await http.runWithClient(
        () async {
          outbox.kick(bob);
          await settle();
          expect(outbox.withdraw(rowOf('w1').id), isTrue);
          encryption.recordsReadHold = null;
          look.complete();
          await settle(80);
        },
        () => MockClient((_) async {
          asked++;
          return http.Response('', 404);
        }),
      );
      expect(asked, 0);
      expect(box.delivered, isEmpty);
    });

    for (final (name, shut) in [
      ('a gate that is shut', () => box.gateClosed = true),
      ('an old address of his', () => box.staleAddresses.add('sid-4')),
    ]) {
      test('that it is read, or given up on, opens nothing else: $name still '
          'holds the message', () async {
        await twoWait();
        shut();
        box.line = BoxLine.reading;
        outbox.kick(bob);
        await settle();
        box.line = BoxLine.open;
        outbox.caughtUp();
        await settle(80);
        expect(told(rows()), [('A', 'waits'), ('B', 'waits')]);
        expect(encryption.encryptCalls, isEmpty);
      });
    }
  });

  group('a try of a message that waits (#479)', () {
    test('finds no connection: all go on waiting, nobody has them, and they go '
        'in order at the next wake-up', () async {
      await twoWait();
      box.offline.add(4);
      outbox.kick(bob);
      await settle();
      expect(told(rows()), [('A', 'waits'), ('B', 'waits')]);
      expect(rowOf(first).triedAt, isNull);

      box.offline.clear();
      box.delivered.clear();
      outbox.kick(bob);
      await settle(80);
      expect(wordsIn(box), ['A', 'B']);
    });

    test('is refused by the box: it is red, and the next one goes', () async {
      await twoWait();
      box.answers.add(BoxSendOutcome.failed);
      outbox.kick(bob);
      await settle(80);
      expect(told(rows()), unorderedEquals([('A', 'failed'), ('B', 'sent')]));
      expect(await encryption.store.boxUnsentWaiting(own), isEmpty);
    });

    test('finds every queue of the friend full: it is red, and so is the next, '
        'which is not sealed (E93b)', () async {
      await twoWait();
      box.full.add(4);
      outbox.kick(bob);
      await settle(80);
      expect(told(rows()), [('A', 'failed'), ('B', 'failed')]);
      expect(encryption.encryptCalls, hasLength(1));
    });

    for (final (name, refused, goes) in [
      ('is refused', true, ['A', 'B']),
      ('goes, its record not proven', false, ['A', 'B']),
    ]) {
      test('$name, and the storage does not take the end of its waiting: it is '
          'not tried again and again', () async {
        await keepTwo();
        encryption
          ..waitEndRefused = true
          ..recordsUnproven = !refused;
        if (refused) box.answers.add(BoxSendOutcome.failed);
        outbox.kick(bob);
        await settle(200);
        expect(wordsIn(box), goes);
        expect(encryption.encryptCalls, hasLength(2));
      });
    }

    test('is refused for one device while the other was not reached: it waits', () async {
      encryption.lists[bob] = enrolledList([4, 5]);
      encryption.sessions.add((bob, 5));
      box.addresses[bob] = {4: boxAddress(4), 5: boxAddress(5)};
      await twoWait();
      box.answers.addAll([BoxSendOutcome.failed, BoxSendOutcome.notSent]);
      outbox.kick(bob);
      await settle(80);
      expect(told(rows()), [('A', 'waits'), ('B', 'waits')]);
    });
  });

  group('only the line sends (#479)', () {
    const third = 'temp_1_3_5';
    const names = [(first, 'A'), (second, 'B'), (third, 'C')];

    /// Three rows, written one after another.
    void writeThree() {
      final at = DateTime.now().subtract(const Duration(seconds: 3));
      showChat([
        for (final (i, (tempId, text)) in names.indexed)
          pending(tempId, id: -101 - i, text: text).copyWith(
            createdAt: at.add(Duration(seconds: i)),
          ),
      ]);
    }

    /// All three are tapped, none waited for; what each answered.
    List<Future<bool?>> sendThree() => [
      for (final (tempId, text) in names) send(tempId, text: text),
    ];

    test('three in a row leave one at a time: the next is sealed once the box '
        'took the one before it, and shows the clock till then', () async {
      writeThree();
      final answer = box.hold = Completer<void>();
      final sends = sendThree();
      await settle(80);
      expect(wordsIn(box), ['A'], reason: 'B and C wait for A');
      expect(encryption.encryptCalls, hasLength(1));
      expect(
        [for (final m in rows()) (m.deliveryStatus, m.waitingToSend)],
        everyElement((MessageDeliveryStatus.sending, false)),
        reason: 'waiting for its turn is not a failure',
      );
      answer.complete();
      expect(await Future.wait(sends), [true, true, true]);
      expect(wordsIn(box), ['A', 'B', 'C']);
    });

    test('they are not overtaken while the first still asks for its page', () async {
      const link = 'https://example.com/a';
      showChat([
        pending(first, text: link),
        pending(second, id: -102, text: 'B'),
      ]);
      final page = Completer<http.Response>();
      await http.runWithClient(() async {
        final sends = [send(first, text: link), send(second, text: 'B')];
        await settle(80);
        expect(box.delivered, isEmpty, reason: 'B waits behind the link');
        page.complete(http.Response('', 404));
        expect(await Future.wait(sends), [true, true]);
      }, () => MockClient((_) => page.future));
      expect(wordsIn(box), [link, 'B']);
    });

    for (final (name, broken) in [
      ('has no connection', () => box.offline),
      ('never answers', () => box.unanswered),
    ]) {
      test('a line that $name: they wait, not red, and go by themselves in '
          'order at the next wake-up, each under its one wire id', () async {
        writeThree();
        broken().add(4);
        expect(await Future.wait(sendThree()), [null, null, null]);
        expect(told(rows()), [('A', 'waits'), ('B', 'waits'), ('C', 'waits')]);
        expect(encryption.encryptCalls, hasLength(1), reason: 'B and C stay behind');
        final waiting = await encryption.store.boxUnsentWaiting(own);
        final wires = [for (final (tempId, _) in names) waiting[tempId]?['w']];

        broken().clear();
        box.delivered.clear();
        outbox.kickAll();
        await settle(200);
        expect(told(rows()), [('A', 'sent'), ('B', 'sent'), ('C', 'sent')]);
        expect(wordsIn(box), ['A', 'B', 'C'], reason: 'each once');
        expect([for (final m in rows()) m.wireId], wires);
      });
    }

    test('one that was going out when the app was closed goes by itself at the '
        'next start: it is kept as waiting from the tap', () async {
      showChat([pending(first, text: 'A')]);
      box.hold = Completer<void>();
      unawaited(send(first, text: 'A'));
      await settle(80);
      expect((await encryption.store.boxUnsentWaiting(own)).keys, [first]);
    });

    test('one that can never go is red and does not hold up the next', () async {
      final long = 'x' * 60000;
      showChat([pending(first, text: long), pending(second, id: -102, text: 'B')]);
      final sends = [send(first, text: long), send(second, text: 'B')];
      expect(await Future.wait(sends), [false, true]);
      expect(rowOf(first).waitingToSend, isFalse);
      expect(rowOf(first).deliveryStatus, MessageDeliveryStatus.failed);
    });

    test('the third try without an answer is the last: red, and the next one '
        'goes', () async {
      await twoWait();
      box.unanswered.add(4);
      for (var tries = 1; tries < kTriesWithoutAnswer; tries++) {
        outbox.kickAll();
        await settle(80);
        expect(rowOf(first).waitingToSend, isTrue, reason: 'try $tries');
      }
      box.unanswered.clear();
      box.answers.add(BoxSendOutcome.unknown);
      outbox.kickAll();
      await settle(200);
      expect(told(rows()), [('A', 'failed'), ('B', 'sent')]);
      expect(rowOf(first).triedAt, isNotNull, reason: 'the friend may have it');
    });

    test('one that waits for its next try and is deleted lets the next one '
        'go', () {
      inFakeTime((clock) {
        showChat([
          pending(first, text: 'A'),
          pending(second, id: -102, text: 'B'),
        ]);
        box.answers.add(BoxSendOutcome.unknown);
        unawaited(send(first, text: 'A'));
        unawaited(send(second, text: 'B'));
        clock.elapse(const Duration(seconds: 1));
        expect(told(rows()), [('A', 'waits'), ('B', 'waits')]);

        outbox.withdraw(rowOf(first).id);
        clock.elapse(const Duration(seconds: 1));
        expect(rowOf(second).deliveryStatus, MessageDeliveryStatus.sent);
      });
    });

    test('a box that takes none now is asked again by itself, in the same '
        'order; nothing holds the line for good', () {
      inFakeTime((clock) {
        writeThree();
        box.offline.add(4);
        final sends = sendThree();
        clock.elapse(const Duration(seconds: 1));
        expect(told(rows()), [('A', 'waits'), ('B', 'waits'), ('C', 'waits')]);
        clock.elapse(kBoxBusyWait);
        expect(wordsIn(box), ['A', 'A']);
        clock.elapse(const Duration(minutes: 25));
        expect(rowOf(first).waitingToSend, isFalse, reason: 'red at last');
        expect(rowOf(second).waitingToSend, isTrue);
        box.offline.clear();
        clock.elapse(const Duration(minutes: 5));
        expect(rowOf(third).deliveryStatus, MessageDeliveryStatus.sent);
        unawaited(Future.wait(sends));
      });
    });

    test('one that could not be sealed is red at once and stays it; the next '
        'one goes', () async {
      showChat([pending(first, text: 'A'), pending(second, id: -102, text: 'B')]);
      encryption.encryptError = StateError('no session');
      expect(await send(first, text: 'A'), isFalse);
      encryption.encryptError = null;
      expect(await send(second, text: 'B'), isTrue);
      outbox.kickAll();
      await settle(80);
      expect(told(rows()), [('A', 'failed'), ('B', 'sent')]);
    });

    test('a storage that refuses to write: they go from memory, in order', () async {
      encryption.refuseMessages = true;
      writeThree();
      box.offline.add(4);
      await Future.wait(sendThree());
      expect(told(rows()), [('A', 'waits'), ('B', 'waits'), ('C', 'waits')]);
      box.offline.clear();
      box.delivered.clear();
      outbox.kick(bob);
      await settle(200);
      expect(wordsIn(box), ['A', 'B', 'C']);
      expect(told(rows()), [('A', 'sent'), ('B', 'sent'), ('C', 'sent')]);
    });

    test('one the friend may have still says so when it is sent again without a '
        'connection, after a restart too', () async {
      final tried = DateTime.now().millisecondsSinceEpoch - 60000;
      await encryption.store.saveBoxUnsent(own, first, {
        'c': chat,
        'at': tried,
        'w': 'wire-$first',
        'type': 'TEXT',
        'content': 'A',
        'ta': tried,
      });
      showChat(await outbox.unsentRows(chat));
      box.line = BoxLine.down;
      await outbox.retry(first);
      await settle();
      final kept = (await encryption.store.boxUnsentWaiting(own))[first]!;
      expect(kept['ta'], tried);
    });

    test('a tap on "Retry" puts the message at the end of the line', () async {
      writeThree();
      box.answers.add(BoxSendOutcome.failed);
      expect(await send(first, text: 'A'), isFalse);
      expect(told(rows()).first, ('A', 'failed'));
      final answer = box.hold = Completer<void>();
      box.delivered.clear();
      final sends = [send(second, text: 'B'), send(third, text: 'C')];
      await settle();
      final again = outbox.retry(first);
      await settle();
      expect([for (final m in rows()) m.content], ['B', 'C', 'A']);
      answer.complete();
      await Future.wait([...sends, again]);
      await settle(80);
      expect(wordsIn(box), ['B', 'C', 'A']);
    });

    test('red ones from before never go by themselves', () async {
      await encryption.store.saveBoxUnsent(own, first, {
        'c': chat,
        'at': DateTime.now().millisecondsSinceEpoch,
        'w': 'wire-a',
        'type': 'TEXT',
        'content': 'A',
      });
      showChat([...await outbox.unsentRows(chat), pending(second, id: -102, text: 'B')]);
      outbox.kickAll();
      expect(await send(second, text: 'B'), isTrue);
      outbox.kickAll();
      await settle(80);
      expect(wordsIn(box), ['B']);
      expect(rowOf(first).deliveryStatus, MessageDeliveryStatus.failed);
    });

    test('while the inbox is read, a message tapped on this connection goes at '
        'once, and one behind an older one waits with it', () async {
      box.line = BoxLine.reading;
      showChat([pending(first, text: 'A')]);
      expect(await send(first, text: 'A'), isTrue);

      await keepWaiting(second, text: 'B');
      showChat([...await outbox.unsentRows(chat), pending(third, id: -103, text: 'C')]);
      expect(await send(third, text: 'C'), isNull);
      expect(wordsIn(box), ['A']);

      box.line = BoxLine.open;
      outbox.caughtUp();
      await settle(200);
      expect(wordsIn(box), ['A', 'B', 'C']);
    });

    test('one tapped before the connection broke waits for the inbox of the '
        'next one', () async {
      box.offline.add(4);
      showChat([pending(first, text: 'A')]);
      expect(await send(first, text: 'A'), isNull);
      box
        ..line = BoxLine.reading
        ..offline.clear()
        ..delivered.clear();
      outbox.kick(bob);
      await settle(80);
      expect(box.delivered, isEmpty);
      box.line = BoxLine.open;
      outbox.caughtUp();
      await settle(80);
      expect(wordsIn(box), ['A']);
    });
  });

  group('a picture in the line (#479)', () {
    const words = 'temp_1_2_5';
    const third = 'temp_1_3_5';

    MessageModel photo() =>
        pending('m1', text: '').copyWith(messageType: MessageType.image);

    /// The words written under it, handed over in the step of the tap.
    Future<bool?> sendWords() => outbox.send(
      recipientId: bob,
      content: 'words',
      tempId: words,
      behind: 'm1',
    );

    /// A text written 4 seconds ago under a timer of 5.
    MessageModel endsInASecond() =>
        pending(third, id: -103, text: 'C').copyWith(
          createdAt: DateTime.now().subtract(const Duration(seconds: 4)),
          disappearAfterSeconds: 5,
        );

    void photoWithWords() {
      showChat([
        photo(),
        pending(words, id: -102, text: 'words'),
        pending(third, id: -103, text: 'C'),
      ]);
    }

    test('tapped without a connection waits, and goes once when that is back, '
        'its chat left meanwhile', () async {
      box.line = BoxLine.down;
      showChat([photo()]);
      expect(await sendImage(), isNull);
      expect(rowOf('m1').waitingToSend, isTrue);
      expect(crypto.encrypted, isEmpty);
      expect(outbox.busy, isTrue, reason: 'only this process has it');

      showChat([]);
      box.line = BoxLine.open;
      outbox
        ..kickAll()
        ..kick(bob);
      await settle(120);
      expect(box.uploads, hasLength(1));
      expect(box.delivered, hasLength(1));
      expect(await outbox.unsentRows(chat), isEmpty);
    });

    test('keeps the text behind it back while it is still being read', () async {
      showChat([photo(), pending(third, id: -103, text: 'C')]);
      outbox.sendStarted('m1', chat);
      final text = send(third, text: 'C');
      await settle(80);
      expect(box.delivered, isEmpty);

      final picture = outbox.sendMedia(
        recipientId: bob,
        tempId: 'm1',
        messageType: 'IMAGE',
        bytes: Uint8List.fromList([1, 2, 3]),
      );
      outbox.sendEnded('m1');
      expect(await Future.wait([picture, text]), [true, true]);
      expect(wordsIn(box), ['', 'C']);
    });

    test('that waits when the connection is back keeps the text written then '
        'behind it, however long the inbox is read', () {
      inFakeTime((clock) {
        box.line = BoxLine.down;
        showChat([photo(), pending(third, id: -103, text: 'C')]);
        unawaited(sendImage());
        clock.elapse(const Duration(seconds: 1));
        box.line = BoxLine.reading;
        unawaited(send(third, text: 'C'));
        clock.elapse(const Duration(seconds: 10));
        expect(box.delivered, isEmpty);

        final up = box.uploadHold = Completer<void>();
        box.line = BoxLine.open;
        outbox.caughtUp();
        clock.elapse(const Duration(seconds: 1));
        up.complete();
        clock.elapse(const Duration(seconds: 1));
        expect(wordsIn(box), ['', 'C']);
      });
    });

    test('that can not be read is red, and the text behind it goes', () async {
      photoWithWords();
      outbox.sendStarted('m1', chat);
      final under = sendWords();
      final text = send(third, text: 'C');
      outbox
        ..fail('m1', 'too large')
        ..sendEnded('m1');
      expect(await Future.wait([under, text]), [false, true]);
      expect(told(rows()), [
        ('', 'failed'),
        ('words', 'failed'),
        ('C', 'sent'),
      ]);
    });

    // The network takes both away, and chance says which is told first.
    for (final (name, falls) in [
      ('waits, for the connection breaks with it', true),
      ('is red, for the connection stands', false),
    ]) {
      test('whose upload breaks off $name; so does the text behind it', () {
        inFakeTime((clock) {
          box.uploadAnswer = const BoxUnknown(BoxUnknownReason.offline);
          final up = box.uploadHold = Completer<void>();
          showChat([photo(), pending(third, id: -103, text: 'C')]);
          final said = <bool?>[];
          sendImage().then(said.add).ignore();
          unawaited(send(third, text: 'C'));
          clock.elapse(const Duration(seconds: 1));
          up.complete();
          clock.elapse(const Duration(seconds: 1));
          expect(box.uploads, hasLength(1));
          if (falls) box.line = BoxLine.down;
          clock.elapse(const Duration(seconds: 5));
          expect(said, [if (falls) null else false]);
          expect(told(rows()), [
            ('', falls ? 'waits' : 'failed'),
            ('C', falls ? 'waits' : 'sent'),
          ]);

          box
            ..uploadAnswer = null
            ..line = BoxLine.open;
          outbox
            ..caughtUp()
            ..kickAll();
          clock.elapse(const Duration(seconds: 5));
          expect(wordsIn(box), [if (falls) '', 'C']);
        });
      });
    }

    // The upload has a connection of its own: a phone that leaves the house
    // hears late that the old one is gone.
    for (final reason in [BoxUnknownReason.offline, BoxUnknownReason.timeout]) {
      test('whose upload is told of the break (${reason.name}) after the next '
          'connection has read its inbox goes again by itself', () {
        inFakeTime((clock) {
          final up = box.uploadHold = Completer<void>();
          photoWithWords();
          unawaited(sendImage());
          unawaited(sendWords());
          unawaited(send(third, text: 'C'));
          clock.elapse(const Duration(seconds: 1));
          box.line = BoxLine.reading;
          outbox.kickAll();
          clock.elapse(const Duration(seconds: 2));
          box.line = BoxLine.open;
          outbox.caughtUp();
          clock.elapse(const Duration(seconds: 1));

          box
            ..uploadHold = null
            ..uploadAnswers.add(BoxUnknown(reason));
          up.complete();
          clock.elapse(const Duration(seconds: 5));
          expect(box.uploads, hasLength(2));
          expect(wordsIn(box), ['', 'words', 'C']);
        });
      });
    }

    for (final (name, answer) in [
      ('is refused', const BoxRefused<BoxMediaRef>(BoxCode.quotaExceeded)),
      (
        'gets no answer over a connection that stands',
        const BoxUnknown<BoxMediaRef>(BoxUnknownReason.timeout),
      ),
    ]) {
      test('whose upload $name is red, its words with it, and the next one '
          'goes; none of them goes by itself', () async {
        box.uploadAnswer = answer;
        photoWithWords();
        final sends = [sendImage(), sendWords(), send(third, text: 'C')];
        expect(await Future.wait(sends), [false, false, true]);
        box.uploadAnswer = null;
        outbox.kickAll();
        await settle(80);
        expect(told(rows()), [
          ('', 'failed'),
          ('words', 'failed'),
          ('C', 'sent'),
        ]);
        expect(wordsIn(box), ['C']);
        expect(box.uploads, hasLength(1));
      });
    }

    test('that takes long lets the next one pass after 8 seconds, but not the '
        'words under it', () {
      inFakeTime((clock) {
        final up = box.uploadHold = Completer<void>();
        photoWithWords();
        unawaited(sendImage());
        unawaited(sendWords());
        unawaited(send(third, text: 'C'));
        clock.elapse(const Duration(seconds: 7));
        expect(wordsIn(box), isEmpty);
        clock.elapse(const Duration(seconds: 2));
        expect(wordsIn(box), ['C']);
        up.complete();
        clock.elapse(const Duration(seconds: 1));
        expect(wordsIn(box), ['C', '', 'words']);
      });
    });

    test('is not kept before its file is up, and its words do not wait without '
        'it: a restart finds them red', () async {
      final up = box.uploadHold = Completer<void>();
      photoWithWords();
      final sends = [sendImage(), sendWords()];
      await settle(80);
      expect(box.uploads, hasLength(1));
      final kept = await encryption.store.boxUnsent(own, chat);
      expect(kept.keys, [words]);
      expect(await encryption.store.boxUnsentWaiting(own), isEmpty);

      final frames = box.hold = Completer<void>();
      up.complete();
      await settle(80);
      final waiting = await encryption.store.boxUnsentWaiting(own);
      expect(waiting.keys, unorderedEquals(['m1', words]));
      expect(waiting['m1']!['mediaUrl'], startsWith('box:'));
      frames.complete();
      expect(await Future.wait(sends), [true, true]);
    });

    test('after a restart its words still go after it, and are red with it', () async {
      final at = DateTime.now().millisecondsSinceEpoch;
      await encryption.store.saveBoxUnsent(own, 'm1', {
        'c': chat,
        'at': at + 1,
        'w': 'wire-m1',
        'type': 'IMAGE',
        'content': '',
        'mediaUrl': boxMediaUrl(boxB64(Uint8List(kBoxMediaIdBytes))),
        'mediaKey': 'key',
        'mediaIv': 'iv',
        'q': 1,
      });
      // Written down before it: their order alone would not do.
      await encryption.store.saveBoxUnsent(own, words, {
        'c': chat,
        'at': at,
        'w': 'wire-words',
        'type': 'TEXT',
        'content': 'words',
        'u': 'm1',
        'q': 1,
      });
      showChat(await outbox.unsentRows(chat));
      box.refuse.add(4);
      outbox.kickAll();
      await settle(120);
      expect(wordsIn(box), ['']);
      expect(told(rows()), unorderedEquals([('', 'failed'), ('words', 'failed')]));
      expect(await encryption.store.boxUnsentWaiting(own), isEmpty);
    });

    test('that is deleted while it waits leaves its words red', () async {
      box.line = BoxLine.down;
      photoWithWords();
      final sends = [sendImage(), sendWords()];
      expect(await Future.wait(sends), [null, null]);
      expect(outbox.withdraw(rowOf('m1').id), isTrue);
      expect(rowOf(words).waitingToSend, isFalse);
      box.line = BoxLine.open;
      outbox.kickAll();
      await settle(80);
      expect(box.delivered, isEmpty);
      expect(rowOf(words).deliveryStatus, MessageDeliveryStatus.failed);
    });

    test('pictures go up one after another, in the order they were picked', () async {
      showChat([
        photo(),
        pending(words, id: -102, text: '').copyWith(
          messageType: MessageType.image,
        ),
      ]);
      final up = box.uploadHold = Completer<void>();
      final one = sendImage();
      outbox.sendStarted(words, chat);
      final two = outbox.sendMedia(
        recipientId: bob,
        tempId: words,
        messageType: 'IMAGE',
        bytes: Uint8List.fromList([4, 5]),
      );
      outbox.sendEnded(words);
      await settle(80);
      expect(box.uploads, hasLength(1));
      up.complete();
      expect(await Future.wait([one, two]), [true, true]);
      expect(box.uploads, hasLength(2));
      expect(
        [for (final m in rows()) m.deliveryStatus],
        everyElement(MessageDeliveryStatus.sent),
      );
    });

    test('a message whose own timer runs out behind it goes all the same: the '
        'connection works', () async {
      final up = box.uploadHold = Completer<void>();
      showChat([
        photo().copyWith(
          createdAt: DateTime.now().subtract(const Duration(seconds: 5)),
        ),
        endsInASecond(),
      ]);
      final sends = [sendImage(), send(third, text: 'C')];
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      expect(await encryption.store.boxUnsent(own, chat), isEmpty);
      expect(box.delivered, isEmpty);
      final again = await outbox.unsentRows(chat);
      expect([for (final m in again) m.content], ['', 'C'], reason: 'reopened');
      up.complete();
      expect(await Future.wait(sends), [true, true]);
      expect(wordsIn(box), ['', 'C']);
    });

    MessageModel underTimer(MessageModel row) =>
        row.copyWith(disappearAfterSeconds: 60);

    test('that waits for a connection ends with its own timer, its words with it: '
        'its bytes are gone, and it never goes', () {
      inFakeTime((clock) {
        box.line = BoxLine.down;
        showChat([
          underTimer(photo()),
          underTimer(pending(words, id: -102, text: 'words')),
        ]);
        unawaited(sendImage());
        unawaited(sendWords());
        clock.elapse(const Duration(seconds: 50));
        expect(told(rows()), [('', 'waits'), ('words', 'waits')]);
        expect(rowOf('m1').ranOut, isFalse);
        clock.elapse(const Duration(seconds: 11));
        expect(rowOf('m1').ranOut, isTrue);
        expect(rowOf(words).ranOut, isTrue);
        expect(outbox.busy, isFalse);

        box.line = BoxLine.open;
        outbox
          ..caughtUp()
          ..kickAll();
        clock.elapse(const Duration(seconds: 10));
        expect(box.uploads, isEmpty);
        expect(box.delivered, isEmpty);
        List<MessageModel>? again;
        outbox.unsentRows(chat).then((rows) => again = rows).ignore();
        clock.elapse(const Duration(seconds: 1));
        expect(again, isEmpty);
      });
    });

    test('that goes up over a working line is not ended by its own timer, nor '
        'are the words and the text behind it', () {
      inFakeTime((clock) {
        box.line = BoxLine.down;
        showChat([
          underTimer(photo()),
          underTimer(pending(words, id: -102, text: 'words')),
          underTimer(pending(third, id: -103, text: 'C')),
        ]);
        unawaited(sendImage());
        unawaited(sendWords());
        unawaited(send(third, text: 'C'));
        clock.elapse(const Duration(seconds: 55));
        final up = box.uploadHold = Completer<void>();
        box.line = BoxLine.open;
        outbox
          ..caughtUp()
          ..kickAll();
        clock.elapse(const Duration(seconds: 1));
        expect(told(rows()), [
          ('', 'sending'),
          ('words', 'sending'),
          ('C', 'sending'),
        ]);
        clock.elapse(const Duration(seconds: 6));
        up.complete();
        clock.elapse(const Duration(seconds: 1));
        expect(wordsIn(box), ['', 'words', 'C']);
      });
    });

    test('whose own timer runs out while the box answers takes its words '
        'along', () {
      inFakeTime((clock) {
        box.offline.add(4);
        showChat([
          underTimer(photo()),
          underTimer(pending(words, id: -102, text: 'words')),
        ]);
        unawaited(sendImage());
        unawaited(sendWords());
        clock.elapse(const Duration(seconds: 1));
        expect(told(rows()), [('', 'waits'), ('words', 'waits')]);

        box.offline.clear();
        final answer = box.hold = Completer<void>();
        clock.elapse(const Duration(seconds: 65));
        answer.complete();
        clock.elapse(const Duration(seconds: 1));
        expect(told(rows()), [('', 'sent'), ('words', 'sent')]);
      });
    });

    test('that only the inbox holds up goes although its own timer ran out, but '
        'not after the longest wait for one', () {
      for (final (late, goes) in [
        (const Duration(minutes: 1), true),
        (kBoxCatchUpLimit + const Duration(minutes: 2), false),
      ]) {
        inFakeTime((clock) {
          box.line = BoxLine.down;
          showChat([underTimer(photo())]);
          unawaited(sendImage());
          clock.elapse(const Duration(seconds: 1));
          box.line = BoxLine.reading;
          outbox.kickAll();
          clock.elapse(const Duration(seconds: 50) + late);
          box.line = BoxLine.open;
          outbox.caughtUp();
          clock.elapse(const Duration(seconds: 1));
          expect(box.delivered, hasLength(goes ? 1 : 0));
          expect(rowOf('m1').ranOut, !goes);
        });
      }
    });

    // A voice note later than the 8 seconds a text waits, a text within them.
    for (final (type, after) in [
      (MessageType.voice, 9),
      (MessageType.text, 2),
    ]) {
      test('that is deleted while it goes up lets the ${type.name} behind it '
          'go', () {
        inFakeTime((clock) {
          final up = box.uploadHold = Completer<void>();
          showChat([
            photo(),
            pending(third, id: -103, text: 'C').copyWith(messageType: type),
          ]);
          unawaited(sendImage());
          unawaited(
            type == MessageType.text
                ? send(third, text: 'C')
                : sendImage(third, 'VOICE'),
          );
          clock.elapse(Duration(seconds: after));
          expect(box.uploads, hasLength(1));
          expect(rowOf(third).deliveryStatus, MessageDeliveryStatus.sending);

          box.uploadHold = null;
          expect(outbox.withdraw(rowOf('m1').id), isTrue);
          clock.elapse(const Duration(seconds: 1));
          expect(rowOf(third).deliveryStatus, MessageDeliveryStatus.sent);
          up.complete();
          clock.elapse(const Duration(seconds: 1));
          expect(box.delivered, hasLength(1));
        });
      });
    }

    test('whose words are sent again after it do not pass it', () {
      inFakeTime((clock) {
        box.uploadAnswers.add(const BoxRefused(BoxCode.quotaExceeded));
        photoWithWords();
        unawaited(sendImage());
        unawaited(sendWords());
        clock.elapse(const Duration(seconds: 1));
        expect(told(rows()).take(2), [('', 'failed'), ('words', 'failed')]);

        final up = box.uploadHold = Completer<void>();
        unawaited(outbox.retry('m1'));
        unawaited(outbox.retry(words));
        clock.elapse(const Duration(seconds: 20));
        expect(box.delivered, isEmpty);
        up.complete();
        clock.elapse(const Duration(seconds: 1));
        expect(wordsIn(box), ['', 'words']);
      });
    });

    test('one that waits for a connection ends with its timer, and is gone when '
        'its chat is opened again', () async {
      box.line = BoxLine.down;
      showChat([endsInASecond()]);
      expect(await send(third, text: 'C'), isNull);
      expect(rowOf(third).ranOut, isFalse);
      raises = 0;
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      expect(rowOf(third).ranOut, isTrue, reason: 'its row says so');
      expect(raises, 1, reason: 'in that moment');
      openAnew();
      expect(rows(), isEmpty);
      expect(await outbox.unsentRows(chat), isEmpty);
      box.line = BoxLine.open;
      outbox
        ..kickAll()
        ..kick(bob);
      await settle(80);
      expect(box.delivered, isEmpty);
    });
  });

  group('no way to the friend (#479, decision 25)', () {
    late _Contacts contacts;

    setUp(() {
      contacts = _Contacts()
        ..record = const ContactRecord(
          userId: bob,
          username: 'bob',
          tag: '0002',
          state: ContactState.friend,
        );
      tab.links.attach(BoxLinks(outbox: box, friends: contacts), alive: null);
    });

    for (final (name, lose) in [
      ('no address of his is held', () => box.addresses[bob] = {}),
      (
        'one of his devices has no address, and the other does not relay',
        () => encryption.lists[bob] = enrolledList([4, 5]),
      ),
    ]) {
      test('$name: what waits is red once the inbox is read, not before', () async {
        await twoWait();
        lose();
        // As the connect does it: only who has an address is looked up.
        refreshLists();
        await settle();
        box.line = BoxLine.reading;
        outbox.kick(bob);
        await settle();
        expect(told(rows()), [('A', 'waits'), ('B', 'waits')]);

        box.line = BoxLine.open;
        outbox.caughtUp();
        await settle(80);
        expect(told(rows()), [('A', 'failed'), ('B', 'failed')]);
        expect(await encryption.store.boxUnsentWaiting(own), isEmpty);
        expect(encryption.encryptCalls, isEmpty);
      });
    }

    MessageModel endsInASecond(MessageModel row) => row.copyWith(
      createdAt: DateTime.now().subtract(const Duration(seconds: 4)),
      disappearAfterSeconds: 5,
    );

    test('a red picture keeps its file as long as it is on screen: "Retry" sends '
        'it once there is a way', () async {
      final photo = pending('m1', text: '');
      showChat([endsInASecond(photo.copyWith(messageType: MessageType.image))]);
      final his = box.addresses[bob]!;
      box.addresses[bob] = {};
      expect(await sendImage(), isFalse);
      expect(box.uploads, isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      expect(await outbox.unsentRows(chat), hasLength(1), reason: 'read again');

      box.addresses[bob] = his;
      await outbox.retry('m1');
      await settle(80);
      expect(box.uploads, hasLength(1));
      expect(box.delivered, hasLength(1));
    });

    for (final type in [MessageType.image, MessageType.voice, MessageType.text]) {
      test('a red ${type.name} tapped on "Retry" after its time without a '
          'connection is red again, and goes at the next tap', () async {
        final text = type == MessageType.text;
        final dir = Directory.systemTemp.createTempSync('outbox_retry');
        addTearDown(() => dir.deleteSync(recursive: true));
        final note = type == MessageType.voice
            ? (File('${dir.path}/voice_1.m4a')..writeAsBytesSync([1, 2, 3]))
            : null;
        showChat([
          endsInASecond(
            pending('m1', text: text ? 'A' : '').copyWith(messageType: type),
          ),
        ]);
        final his = box.addresses[bob]!;
        box.addresses[bob] = {};
        expect(
          await (text
              ? send('m1', text: 'A')
              : sendImage('m1', type.name.toUpperCase(), note?.path)),
          isFalse,
        );
        await Future<void>.delayed(const Duration(milliseconds: 1100));

        box
          ..addresses[bob] = his
          ..line = BoxLine.down;
        await outbox.retry('m1');
        await settle(80);
        expect(told(rows()), [(text ? 'A' : '', 'failed')]);
        expect(rowOf('m1').ranOut, isFalse);
        expect(note?.existsSync() ?? true, isTrue);

        box.line = BoxLine.open;
        outbox.kickAll();
        await settle(80);
        expect(box.delivered, isEmpty, reason: 'a red one never goes by itself');
        await outbox.retry('m1');
        await settle(80);
        expect(box.uploads, hasLength(text ? 0 : 1));
        expect(box.delivered, hasLength(1));
      });
    }

    test('a red one is gone at the next opening once its own time is over', () async {
      showChat([
        endsInASecond(
          pending('m1', text: '').copyWith(messageType: MessageType.image),
        ),
        endsInASecond(pending(first, id: -102, text: 'A')),
      ]);
      box.addresses[bob] = {};
      final sends = [sendImage(), send(first, text: 'A')];
      expect(await Future.wait(sends), [false, false]);
      openAnew();
      expect(rows(), hasLength(2));
      expect(await outbox.unsentRows(chat), hasLength(2));
      await Future<void>.delayed(const Duration(milliseconds: 1100));
      openAnew();
      expect(rows(), isEmpty);
      expect(await outbox.unsentRows(chat), isEmpty);
    });

    test('one that turns red while its chat is closed stands at the time it '
        'turned red when that is opened', () async {
      await keepWaiting(first, text: 'A');
      box.addresses[bob] = {};
      final before = DateTime.now().millisecondsSinceEpoch;
      outbox.kick(bob);
      await settle(80);
      final row = (await outbox.unsentRows(chat)).single;
      expect(told([row]), [('A', 'failed')]);
      expect(
        row.standsAt?.millisecondsSinceEpoch,
        greaterThanOrEqualTo(before),
      );
    });

    test('one of our own devices has no address: what waits is red, as a '
        'message sent at once is already today, and not more often', () async {
      encryption.lists[own] = enrolledList([1, 3]);
      await keepWaiting(first, text: 'A');
      showChat([
        ...await outbox.unsentRows(chat),
        pending('t1', id: -102, text: 'at once'),
      ]);
      outbox.kick(bob);
      await settle(80);
      expect(await send('t1', text: 'at once'), isFalse);
      expect(told(rows()), [('A', 'failed'), ('at once', 'failed')]);

      box.siblings[3] = boxAddress(3);
      encryption.sessions.add((own, 3));
      outbox
        ..kick(bob)
        ..kickAll();
      await settle(80);
      expect(box.delivered, isEmpty, reason: 'both ask for the tap');
    });

    for (final (name, lose, find) in [
      (
        'the contact store is closed',
        () {
          contacts.record = null;
          box.addresses[bob] = {};
        },
        () => box.addresses[bob] = {4: boxAddress(4)},
      ),
      ('his list is not looked up', () => tab.lists.reset(), () => refreshLists()),
      (
        'he has a new key and a new device, whose address is on its way',
        () {
          box.staleAddresses.add('sid-4');
          encryption
            ..lists[bob] = enrolledList([5])
            ..sessions.add((bob, 5));
          refreshLists();
        },
        () => box.addresses[bob] = {5: boxAddress(5)},
      ),
      (
        'there is no session with him',
        () => encryption.sessions.clear(),
        () => encryption.sessions.add((bob, 4)),
      ),
    ]) {
      test('$name: that is no evidence, it waits, and goes once it is there; no '
          'key is asked for', () async {
        await twoWait();
        lose();
        await settle();
        outbox.kick(bob);
        await settle();
        expect(told(rows()), [('A', 'waits'), ('B', 'waits')]);

        find();
        await settle();
        outbox.kick(bob);
        await settle(80);
        expect(wordsIn(box), ['A', 'B']);
        expect(encryption.bundleFetches, isEmpty);
      });
    }
  });

  group('the preview of a link that waits (#479)', () {
    /// [body] while the page of the link is served by [page]; how often it was
    /// asked for.
    Future<int> asked(
      Future<void> Function() body,
      FutureOr<http.Response> Function() page,
    ) async {
      var times = 0;
      await http.runWithClient(
        body,
        () => MockClient((_) async {
          times++;
          return await page();
        }),
      );
      return times;
    }

    for (final (name, status) in [('a page', 200), ('one that has none', 404)]) {
      test('$name is asked for it once, however often the message is tried', () async {
        await keepWaiting('w1', text: 'https://example.com/a');
        final times = await asked(
          () async {
            box.offline.add(4);
            for (var tries = 0; tries < 2; tries++) {
              outbox.kick(bob);
              await settle(80);
            }
            box.offline.clear();
            box.delivered.clear();
            outbox.kick(bob);
            await settle(80);
          },
          () => http.Response(
            '<html><head><title>A page</title></head></html>',
            status,
            headers: {'content-type': 'text/html'},
          ),
        );
        expect(times, 1);
        final frame = utf8.decode(box.delivered.single.$2.signal);
        expect(frame.contains('A page'), status == 200);
      });
    }

    test('is asked for once as well when the message was sent at the tap and '
        'then had to wait', () async {
      showChat([pending('t1', text: 'https://example.com/a')]);
      final times = await asked(() async {
        box.gateClosed = true;
        await send('t1', text: 'https://example.com/a');
        expect(rowOf('t1').waitingToSend, isTrue);
        box.gateClosed = false;
        outbox.kick(bob);
        await settle(80);
      }, () => http.Response('', 404));
      expect(times, 1);
      expect(rowOf('t1').deliveryStatus, MessageDeliveryStatus.sent);
    });

    test('of a message written without a connection is asked for once there is '
        'one', () async {
      showChat([pending('t1', text: 'https://example.com/a')]);
      final times = await asked(
        () async {
          box.line = BoxLine.down;
          expect(await send('t1', text: 'https://example.com/a'), isNull);
          expect(told(rows()), [('https://example.com/a', 'waits')]);
          box.line = BoxLine.open;
          outbox.kickAll();
          await settle(80);
        },
        () => http.Response(
          '<html><head><title>A page</title></head></html>',
          200,
          headers: {'content-type': 'text/html'},
        ),
      );
      expect(times, 1);
      expect(
        utf8.decode(box.delivered.single.$2.signal),
        contains('A page'),
      );
    });

    test('is not asked for without a connection, and nothing is sealed', () async {
      await keepWaiting('w1', text: 'https://example.com/a');
      box.line = BoxLine.down;
      final times = await asked(() async {
        outbox
          ..kick(bob)
          ..kickAll();
        await settle(80);
      }, () => http.Response('', 404));
      expect(times, 0);
      expect(encryption.encryptCalls, isEmpty);
    });
  });

  group('two tabs of the app over one storage (#479)', () {
    const turn = 'fireplace-send-line-$own-$bob';
    late _Locks locks;

    /// The other tab, with its own box and its own rows.
    late _Tab other;

    setUp(() async {
      dispose();
      locks = _Locks();
      await build(lock: locks.run);
      other = _Tab(
        encryption,
        _LogBox(log)..addresses[bob] = {4: boxAddress(4)},
        own: own,
        crypto: crypto,
        seed: chatWithBob,
        lock: locks.run,
      );
      other.lists.refresh();
      await settle();
    });

    tearDown(() => other.dispose());

    /// The two messages wait, and both tabs show them.
    Future<void> twoWaitInBoth() async {
      await twoWait();
      other.showChat(await other.outbox.unsentRows(chat), at: chat);
    }

    test('both wake at once: each message is sealed once', () async {
      await keepTwo();
      outbox.kick(bob);
      other.outbox.kick(bob);
      await settle(200);
      expect(encryption.encryptCalls, hasLength(2));
      expect(
        [...wordsIn(box), ...wordsIn(other.box)],
        unorderedEquals(['A', 'B']),
      );
    });

    for (final (name, leave) in [
      ('', () {}),
      (
        ', its chat left there',
        () => other.timeline.reset(TimelineReset.chatClosed),
      ),
    ]) {
      test('one sends what both show$name: the other shows it once and as sent '
          'at its next look, without a reload', () async {
        await twoWaitInBoth();
        leave();
        outbox.kick(bob);
        await settle(80);
        expect(encryption.encryptCalls, hasLength(2));

        other.outbox.kick(bob);
        await settle(80);
        final shown = name.isEmpty
            ? other.timeline.rows
            : other.timeline.cached(chat);
        expect(told(shown), [('A', 'sent'), ('B', 'sent')]);
        expect(
          [for (final m in shown) m.wireId],
          ['wire-$first', 'wire-$second'],
        );
        expect(encryption.encryptCalls, hasLength(2));
        expect(other.outbox.isGone(first), isFalse);
      });
    }

    test('given up on in one while the other waits for its turn: it is not '
        'sent again there', () async {
      await keepWaiting(first, text: 'A');
      showChat(await outbox.unsentRows(chat));
      other.showChat(await other.outbox.unsentRows(chat), at: chat);
      final answer = box.hold = Completer<void>();
      box.refuse.add(4);
      outbox.kick(bob);
      await settle(80);
      other.outbox.kick(bob);
      await settle(80);
      answer.complete();
      await settle(200);
      expect(box.delivered, hasLength(1));
      expect(other.box.delivered, isEmpty);
      expect(told(rows()), [('A', 'failed')]);
      expect(told(other.timeline.rows), [('A', 'failed')]);
    });

    test('deleted in one, a message leaves the other as well; refused in one, it '
        'is red in the other', () async {
      await twoWaitInBoth();
      expect(outbox.withdraw(rowOf(first).id), isTrue);
      box.answers.add(BoxSendOutcome.failed);
      outbox.kick(bob);
      await settle(80);
      expect(told(rows()), [('B', 'failed')]);

      other.outbox.kick(bob);
      await settle(80);
      expect(told(other.timeline.rows), [('B', 'failed')]);
      expect(other.box.delivered, isEmpty);
    });

    test('given up there while this one waits for a page: it is red here, and '
        'goes at a tap', () async {
      const link = 'https://example.com/a';
      await keepWaiting(first, text: link);
      showChat(await outbox.unsentRows(chat));
      other.showChat(await other.outbox.unsentRows(chat), at: chat);
      final page = Completer<http.Response>();
      var asked = 0;
      await http.runWithClient(() async {
        other.outbox.kick(bob);
        await settle();
        box.answers.add(BoxSendOutcome.failed);
        outbox.kick(bob);
        await settle(80);
        expect(told(rows()), [(link, 'failed')]);

        page.complete(http.Response('', 404));
        await settle(80);
        expect(told(other.timeline.rows), [(link, 'failed')]);
        expect(other.box.delivered, isEmpty);

        await other.outbox.retry(first);
        await settle(80);
      }, () => MockClient((_) async {
        asked++;
        return asked == 1 ? await page.future : http.Response('', 404);
      }));
      expect(other.box.delivered, hasLength(1));
      expect(told(other.timeline.rows), [(link, 'sent')]);
    });

    test('one written here while the other sends goes after it, without another '
        'wake-up', () async {
      await keepWaiting(first, text: 'A');
      final answer = other.box.hold = Completer<void>();
      other.outbox.kick(bob);
      await settle();
      expect(wordsIn(other.box), ['A']);
      // It sends nothing after this one.
      other.box.line = BoxLine.down;

      showChat([pending('temp_2_1_5', text: 'B')]);
      unawaited(send('temp_2_1_5', text: 'B'));
      await settle();
      expect(box.delivered, isEmpty);

      answer.complete();
      await settle(200);
      expect(wordsIn(box), ['B']);
      expect(told(rows()), [('B', 'sent')]);
      expect(encryption.encryptCalls, hasLength(2));
    });

    test('deleted there after this one has read the line: it is not sealed, and '
        'leaves here', () async {
      await twoWaitInBoth();
      final read = encryption.waitingReadHold = Completer<void>();
      outbox.kick(bob);
      await settle();
      final row = other.timeline.rows.firstWhere((m) => m.tempId == first);
      expect(other.outbox.withdraw(row.id), isTrue);
      await settle();
      encryption.waitingReadHold = null;
      read.complete();
      await settle(120);
      expect(wordsIn(box), ['B']);
      expect(encryption.encryptCalls, hasLength(1));
      expect(told(rows()), [('B', 'sent')]);
    });

    test('a tab that never lets go of the turn stops nobody for good, and when it '
        'does at last nothing goes a second time', () {
      final hanging = _Locks();
      inFakeTime((clock) {
        final stuck = Completer<void>();
        unawaited(hanging.run(turn, () => stuck.future));
        unawaited(keepWaiting('w1'));
        clock.elapse(const Duration(milliseconds: 10));
        outbox.kick(bob);
        clock.elapse(const Duration(minutes: 2));
        expect(box.delivered, isEmpty, reason: 'it may be sending');

        clock.elapse(kSendTurnWait - const Duration(minutes: 1));
        expect(box.delivered, hasLength(1));

        stuck.complete();
        clock.elapse(const Duration(seconds: 1));
        expect(encryption.encryptCalls, hasLength(1));
        expect(hanging.held, isEmpty);
      }, lock: hanging.run);
    });

    test('the turn is taken for the sending alone, not while a page or a file '
        'is waited for', () async {
      await keepWaiting(first, text: 'https://example.com/a');
      final page = Completer<http.Response>();
      final answer = box.hold = Completer<void>();
      await http.runWithClient(() async {
        outbox.kick(bob);
        await settle(80);
        expect(locks.held, isNot(contains(turn)), reason: 'the page');
        page.complete(http.Response('', 404));
        await settle(80);
      }, () => MockClient((_) => page.future));
      expect(box.delivered, hasLength(1));
      expect(locks.held, contains(turn));
      answer.complete();
      await settle(80);
      expect(locks.held, isEmpty);

      box
        ..gateClosed = true
        ..hold = null;
      showChat([
        pending('m1', text: '').copyWith(messageType: MessageType.image),
      ]);
      await sendImage();
      box.gateClosed = false;
      final file = box.uploadHold = Completer<void>();
      final frames = box.hold = Completer<void>();
      outbox.kick(bob);
      await settle(80);
      expect(box.uploads, hasLength(1));
      expect(locks.held, isNot(contains(turn)), reason: 'the file');
      file.complete();
      await settle(80);
      expect(box.delivered, hasLength(2));
      expect(locks.held, contains(turn));
      frames.complete();
      await settle(80);
    });
  });
}

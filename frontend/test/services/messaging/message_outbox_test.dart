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
import 'package:fireplace/services/box/box_media_fetcher.dart';
import 'package:fireplace/services/box/box_media_url.dart';
import 'package:fireplace/services/box/box_wire.dart';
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
import 'package:fireplace/utils/e2e_persistent_diag.dart';
import 'package:fireplace/utils/message_ids.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/box_send_fakes.dart';
import '../../support/chat_seed.dart';
import '../../support/unsent_files_fakes.dart';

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
    saved.add((tempId, entry));
    return super
        .saveBoxUnsent(userId, tempId, entry)
        .then((_) => onSaved?.call(entry));
  }

  /// Every kept copy as it was written, and what is called once it lies there.
  final List<(String, Map<String, Object?>)> saved = [];
  void Function(Map<String, Object?> entry)? onSaved;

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

  /// The ids (`boxB64`) with a copy here, those whose delete secret is, and
  /// those that were forgotten.
  final Map<String, Uint8List> held = {};
  final Set<String> secrets = {};
  final List<String> forgotten = [];

  /// A phone with no room for a second copy, or for the secret.
  bool keepFails = false;
  bool secretFails = false;

  /// While set, a copy is kept once it completes.
  Completer<void>? keepHold;

  /// Called once a copy, or its secret, is kept.
  void Function()? onKeep;
  void Function()? onSecret;

  @override
  Future<void> keep(int userId, Uint8List id, Uint8List ciphertext) async {
    keptFor.add(userId);
    await keepHold?.future;
    if (keepFails) throw const FileSystemException('no space left');
    held[boxB64(id)] = ciphertext;
    onKeep?.call();
  }

  @override
  Future<void> keepDeleteSecret(
    int userId,
    Uint8List id,
    Uint8List secret,
  ) async {
    keptFor.add(userId);
    if (secretFails) throw const FileSystemException('no space left');
    secrets.add(boxB64(id));
    onSecret?.call();
  }

  @override
  Future<void> forget(int userId, Uint8List id) async {
    forgotten.add(boxB64(id));
    held.remove(boxB64(id));
    secrets.remove(boxB64(id));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The device's place for unsent attachments, with a slow disk and one that
/// cannot be read now.
class _HeldFiles extends MemoryUnsentFiles {
  /// While set, a file is written once it completes.
  Completer<void>? putHold;

  /// This many reads fail.
  int failingReads = 0;

  /// Every file that was begun to be written.
  final List<String> begun = [];

  @override
  Future<bool> put(
    int own,
    String tempId,
    Uint8List ciphertext, {
    required DateTime ends,
  }) async {
    begun.add(tempId);
    await putHold?.future;
    return super.put(own, tempId, ciphertext, ends: ends);
  }

  @override
  Future<Uint8List?> get(int own, String tempId) async => failingReads-- > 0
      ? throw const FileSystemException('cannot be read')
      : await super.get(own, tempId);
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
  late _HeldFiles files;

  /// This device's own copies of what [box] took.
  late _Copies copies;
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

  /// Says that a friend's device refused the last chat timer sent.
  late void Function() refuseTimer;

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

  /// The outbox over its fakes, as every test starts; with [kept], over what
  /// the device held before ([restart]).
  Future<void> build({_HeldFiles? kept}) async {
    if (kept == null) {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      copies = _Copies();
    }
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
    files = kept ?? _HeldFiles();
    final conversations = ConversationsProvider();
    // Chat 10 is the chat with Bob in every account: its id is made from his.
    void chatWithBob(int user) {
      conversations.setCurrentUserId(user);
      seedConversations(conversations, [
        {
          ...boxSendConversation(),
          'userOne': {'id': user, 'username': 'alice', 'tag': '0005'},
        },
      ]);
    }

    chatWithBob(own);

    final account = AccountScope()
      ..userId = own
      ..token = 'tok';
    final signal = EncryptionSignalPort()..provider = encryption;
    final links = BoxLinkHolder()
      ..attach(BoxLinks(outbox: box, media: copies), alive: null);
    final chats = ConversationsChatDirectory()..provider = conversations;
    final timeline = OpenChatTimeline();
    final lists = BoxDeviceListRefresh(
      users: () => [?account.userId, ...box.coveredPeers()],
      fetch: (user) =>
          encryption.getVerifiedDeviceList(user, forceRefresh: true),
    );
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
    final records = BoxStoredRecords(
      account: account,
      signal: signal,
      rows: signal,
      chats: chats,
    );
    storeSent = records.persist;
    outbox = BoxMessageOutbox(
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
      files: files,
    );
    outbox.changed.listen(() {
      raises++;
      onRaise?.call();
    });
    rows = () => timeline.rows;
    showChat = (shown, {at = chat}) {
      final now = DateTime.now();
      timeline
        ..openChat(at, shown, now)
        ..cacheChat(at, now);
    };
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
      chatWithBob(user);
      outbox.reset(OutboxReset.freshConnect);
      links.attach(BoxLinks(outbox: nextBox, media: nextCopies), alive: null);
      lists.refresh();
    };
    refreshLists = () => lists
      ..reset()
      ..refresh();
    dispose = () {
      if (account.disposed) return;
      account.dispose();
      outbox.reset(OutboxReset.disconnect);
      signals.reset(SignalReset.dispose);
      lists.reset();
      owed.reset(SendReset.dispose);
      frames.reset(SendReset.dispose);
    };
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

  /// The app is closed and opened again: what lies on the device is there,
  /// what only its memory held is not. No chat is open.
  Future<void> restart() async {
    dispose();
    await build(kept: files);
  }

  /// [body] on an outbox built again in fake time: a future made in the real
  /// zone never completes inside `fakeAsync`.
  void inFakeTime(void Function(FakeAsync clock) body) {
    dispose();
    fakeAsync((clock) {
      unawaited(build());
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

  Future<bool> send(String tempId, {String text = 'hi'}) =>
      outbox.send(recipientId: bob, content: text, tempId: tempId);

  /// Attachment 'm1', whose row is shown, as the shell sends one: started,
  /// handed over, ended.
  Future<bool> sendImage([String tempId = 'm1']) async {
    outbox.sendStarted(tempId, chat);
    try {
      return await outbox.sendMedia(
        recipientId: bob,
        tempId: tempId,
        messageType: 'IMAGE',
        bytes: Uint8List.fromList([1, 2, 3]),
      );
    } finally {
      outbox.sendEnded(tempId);
    }
  }

  /// [send] in fake time; its answer once [clock] has run its work.
  bool? sendNow(FakeAsync clock, String tempId) {
    bool? answer;
    unawaited(send(tempId).then((a) => answer = a));
    clock.elapse(const Duration(milliseconds: 10));
    return answer;
  }

  MessageModel rowOf(String tempId) =>
      rows().singleWhere((m) => m.tempId == tempId);

  /// A send kept on the device (decision 104) that waits in line for Bob.
  Future<void> keepWaiting(String tempId, {String text = 'waits'}) async {
    await encryption.store.saveBoxUnsent(own, tempId, {
      'c': chat,
      'at': DateTime.now().millisecondsSinceEpoch,
      'w': 'wire-$tempId',
      'type': 'TEXT',
      'content': text,
    });
    await encryption.store.setBoxUnsentWaiting(own, tempId, waiting: true);
  }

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
      'pumpOwned': {'t1'},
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
      'retrySlot': 't1',
    };

    /// [filled] once [cleared] are forgotten and the retry slot is free;
    /// the latches are [emitted] and the wire ids [wireIds] when given.
    Map<String, Object?> left(
      Set<String> cleared, {
      Set<String>? emitted,
      Set<String>? wireIds,
    }) => {
      for (final MapEntry(:key, :value) in filled.entries)
        key: cleared.contains(key) ? <Object>{} : value,
      'emitted': ?emitted,
      'wireIds': ?wireIds,
      'retrySlot': null,
    };

    final cases = <OutboxReset, (Map<String, Object?>, bool)>{
      OutboxReset.freshConnect: (
        left({
          'emitted',
          'refused',
          'neverGoes',
          'wireIds',
          'boxTempIds',
          'kept',
          'mediaBodies',
          'confirmedMeanwhile',
          'rowsHeld',
        }),
        true,
      ),
      OutboxReset.reconnect: (
        // The latch of a running send stays.
        left({'refused'}, emitted: {'t1'}, wireIds: {'t1'}),
        true,
      ),
      OutboxReset.disconnect: (left({}), true),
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

    test('an attachment that this process alone holds goes too', () async {
      outbox
        ..fillForTest(own: own, friend: bob, tempId: 't1')
        ..sendEnded('t1');
      expect(outbox.stateForTest()['mediaBodies'], {'t1'});

      // fillForTest files it under chat 0.
      await outbox.dropKeptOfChats({0});

      expect(outbox.stateForTest()['mediaBodies'], isEmpty);
      expect(outbox.stateForTest()['retrySlot'], isNull);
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
      files.full = true;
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
      files.full = true;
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

    test('a timer that a second device of the friend refuses after a sign-out '
        'is owed by nobody: the account that left owes no more', () async {
      await outbox.sendTimer(bob, 3600, DateTime.now());
      refuseTimer();
      expect(outbox.stateForTest()['timerOwed'], {(own, bob)});

      signInAs(null);
      refuseTimer();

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
      final upload = box.uploadHold = Completer<void>();
      final answer = box.hold = Completer<void>();

      final sending = sendImage();
      await settle();
      expect(rowOf('m1').mediaUrl, unsentMediaUrl('m1'));
      expect(raises, 1, reason: 'its picture is there to be shown');

      raises = 0;
      upload.complete();
      await settle();
      expect(box.delivered, hasLength(1), reason: 'the box has not answered');
      expect(isBoxMediaUrl(rowOf('m1').mediaUrl), isTrue);
      expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.sending);
      expect(raises, 1);
      answer.complete();
      expect(await sending, isTrue);
    });
  });

  group('the retry 4 seconds after a timeout', () {
    test('notifies once when it fires, its row gone from the chat by then', () {
      inFakeTime((clock) {
        showChat([pending('t1')]);
        encryption.encryptError = TimeoutException('seal timed out');
        expect(sendNow(clock, 't1'), isFalse);
        expect(outbox.stateForTest()['retrySlot'], 't1');
        encryption.encryptError = null;
        showChat([]);
        raises = 0;

        clock.elapse(const Duration(seconds: 4));

        expect(raises, 1);
        expect(encryption.encryptCalls, hasLength(1));
      });
    });

    test('a second timeout takes the one slot: only the newest goes again, '
        'at its own 4 s', () {
      inFakeTime((clock) {
        showChat([pending('t1'), pending('t2', id: -102, text: 'two')]);
        encryption.encryptError = TimeoutException('seal timed out');
        expect(sendNow(clock, 't1'), isFalse);
        clock.elapse(const Duration(seconds: 2));
        expect(sendNow(clock, 't2'), isFalse);
        expect(outbox.stateForTest()['retrySlot'], 't2');
        encryption
          ..encryptError = null
          ..encryptCalls.clear();

        clock.elapse(const Duration(milliseconds: 2500));
        expect(encryption.encryptCalls, isEmpty, reason: "t1's 4 s passed");

        clock.elapse(const Duration(seconds: 2));
        expect(encryption.encryptCalls, hasLength(1));
        expect(rowOf('t2').deliveryStatus, MessageDeliveryStatus.sent);
        expect(rowOf('t1').deliveryStatus, MessageDeliveryStatus.failed);
      });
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

  group('an attachment kept on the device before it is on the box (#455)', () {
    /// Photo m1 as the storage holds it, and its file.
    Future<void> keepPhoto({bool waiting = false}) async {
      await encryption.store.saveBoxUnsent(own, 'm1', {
        'c': chat,
        'at': DateTime.now().millisecondsSinceEpoch,
        'ttl': 60,
        'file': {
          'w': 'wire-m1',
          'type': 'IMAGE',
          'content': '',
          'mediaUrl': unsentMediaUrl('m1'),
          'mediaKey': 'key',
          'mediaIv': 'iv',
          'mediaDuration': 3,
          'mediaWidth': 40,
          'mediaHeight': 30,
          'mediaThumbHash': 'hash',
        },
      });
      if (waiting) {
        await encryption.store.setBoxUnsentWaiting(own, 'm1', waiting: true);
      }
      files.held[(own, 'm1')] = Uint8List.fromList([9, 8]);
    }

    Future<void> nothingIsKept() async {
      await settle();
      expect(await encryption.store.boxUnsent(own, chat), isEmpty);
      expect(files.held, isEmpty);
    }

    test('is red with all it had, and its bytes can be read', () async {
      await keepPhoto();
      final row = (await outbox.unsentRows(chat)).single;
      expect(row.deliveryStatus, MessageDeliveryStatus.failed);
      expect(row.waitingToSend, isFalse);
      expect(row.messageType, MessageType.image);
      expect(row.disappearAfterSeconds, 60);
      expect(row.mediaUrl, unsentMediaUrl('m1'));
      expect((row.mediaKey, row.mediaIv), ('key', 'iv'));
      expect((row.mediaWidth, row.mediaHeight), (40, 30));
      expect((row.mediaDuration, row.mediaThumbHash), (3, 'hash'));
      expect(await outbox.unsentFile('m1'), [9, 8]);
      expect(await outbox.unsentFile('m2'), isNull);

      signInAs(null);
      expect(await outbox.unsentFile('m1'), isNull);
    });

    test('is waiting when it waited', () async {
      await keepPhoto(waiting: true);
      final row = (await outbox.unsentRows(chat)).single;
      expect(row.waitingToSend, isTrue);
      expect(row.mediaUrl, unsentMediaUrl('m1'));
    });

    test('goes with its file when it was sent all the same', () async {
      await keepPhoto();
      final left = outbox.settleUnsent(
        await outbox.unsentRows(chat),
        sentWires: {'wire-m1'},
        heldTempIds: const {},
      );
      expect(left, isEmpty);
      await nothingIsKept();
    });

    test('goes with its file when another device deleted it for everyone', () async {
      await keepPhoto();
      await outbox.withdrawWire(chat, (senderId: own, wireId: 'wire-m1'));
      await nothingIsKept();
      expect(await outbox.unsentRows(chat), isEmpty);
    });
  });

  group('an attachment outlives the app (#455)', () {
    MessageModel attachment(
      String tempId, {
      MessageType type = MessageType.image,
      int id = -101,
      String? url,
    }) => pending(
      tempId,
      id: id,
      text: '',
    ).copyWith(messageType: type, mediaUrl: url);

    /// Entry [tempId] as the storage holds it.
    Future<Map<String, dynamic>?> entryOf(String tempId) async =>
        (await encryption.store.boxUnsent(own, chat))[tempId];

    /// What that entry holds of an attachment that is not on the box yet.
    Future<Map<String, dynamic>> fileOf(String tempId) async =>
        (await entryOf(tempId))!['file'] as Map<String, dynamic>;

    /// What Bob's device was handed, in order.
    List<Map<String, dynamic>> got() => [
      for (final (_, frame) in box.delivered)
        jsonDecode(utf8.decode(frame.signal)) as Map<String, dynamic>,
    ];

    Future<void> nothingIsKept() async {
      await settle();
      expect(await encryption.store.boxUnsent(own, chat), isEmpty);
      expect(await encryption.store.boxUnsentWaiting(own), isEmpty);
      expect(files.held, isEmpty, reason: 'its file');
      expect(outbox.stateForTest()['mediaBodies'], isEmpty);
    }

    /// The chat opened after a restart, as its first page shows it.
    Future<MessageModel> reopened(String tempId) async {
      showChat(await outbox.unsentRows(chat));
      return rowOf(tempId);
    }

    void noWay() => box.addresses.remove(bob);
    void aWay() => box.addresses[bob] = {4: boxAddress(4)};

    test('red: after a restart it is there with its picture, and Retry sends '
        'it once, encrypted once', () async {
      noWay();
      showChat([attachment('m1')]);
      expect(await sendImage(), isFalse);
      expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.failed);
      expect(outbox.waitsInMemory('m1'), isFalse);
      final wire = (await fileOf('m1'))['w'];

      await restart();
      final red = await reopened('m1');
      expect(red.deliveryStatus, MessageDeliveryStatus.failed);
      expect(red.waitingToSend, isFalse);
      expect(
        await outbox.unsentFile('m1'),
        [3, 2, 1, ...List.filled(16, 1)],
      );

      await outbox.retry('m1');
      expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.sent);
      expect(crypto.encrypted, isEmpty, reason: 'it was, before the restart');
      expect(box.uploads, hasLength(1));
      expect(got().single['msgId'], wire);
      await nothingIsKept();
    });

    test('a voice note: its recording goes once its copy lies there, and the '
        'copy outlives the app', () async {
      final dir = await Directory.systemTemp.createTemp('outbox_voice');
      addTearDown(() => dir.delete(recursive: true));
      final recording = File('${dir.path}/voice_1.m4a')
        ..writeAsBytesSync([1, 2, 3]);
      final held = _HeldRecording(recording, Future<void>.value());
      var asked = false;
      encryption.onSaved = (_) => asked = held.asked;
      noWay();
      showChat([
        attachment(
          'm1',
          type: MessageType.voice,
          url: recording.path,
        ).copyWith(mediaDuration: 4),
      ]);
      outbox.sendStarted('m1', chat);
      await IOOverrides.runZoned(
        () => outbox.sendMedia(
          recipientId: bob,
          tempId: 'm1',
          messageType: 'VOICE',
          bytes: Uint8List.fromList([1, 2, 3]),
          recording: recording.path,
          mediaDuration: 4,
        ),
        createFile: (_) => held,
      );
      outbox.sendEnded('m1');
      expect(asked, isFalse, reason: 'not before its copy lies there');
      expect(recording.existsSync(), isFalse);

      await restart();
      final red = await reopened('m1');
      expect((red.messageType, red.mediaDuration), (MessageType.voice, 4));
      await outbox.retry('m1');
      expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.sent);
      expect(got().single['mediaDuration'], 4);
      await nothingIsKept();
    });

    test('its file stays until he took the message, also once its entry says '
        'where it is on the box', () async {
      final upload = box.uploadHold = Completer<void>();
      final answer = box.hold = Completer<void>();
      showChat([attachment('m1')]);
      final running = sendImage();
      await settle();
      expect(rowOf('m1').mediaUrl, unsentMediaUrl('m1'), reason: 'it is shown');
      expect((await fileOf('m1'))['mediaUrl'], unsentMediaUrl('m1'));
      expect(files.held, hasLength(1));

      upload.complete();
      await settle();
      expect((await entryOf('m1'))!['mediaUrl'], startsWith('box:'));
      expect(files.held, hasLength(1), reason: 'the entry may be forgotten');
      expect(copies.held.keys, box.media.keys, reason: 'the own copy');
      expect(copies.secrets, box.media.keys);

      answer.complete();
      expect(await running, isTrue);
      await nothingIsKept();
    });

    test('closed after the upload, before its entry could say so: it goes up '
        'again, and he gets one message', () async {
      final upload = box.uploadHold = Completer<void>();
      showChat([attachment('m1')]);
      unawaited(sendImage());
      await settle();
      final wire = (await fileOf('m1'))['w'];
      encryption.refuseKept = true;
      box.hold = Completer<void>();
      upload.complete();
      await settle();
      expect(got().single['msgId'], wire, reason: 'the message goes');
      expect(files.held, hasLength(1), reason: 'its entry still names it');

      await restart();
      expect((await reopened('m1')).mediaUrl, unsentMediaUrl('m1'));
      // He says that he has it: a sent message made of this entry would name
      // no file.
      await outbox.promoteConfirmed(
        chat,
        own,
        '$wire',
        MessageDeliveryStatus.delivered,
        kept: await encryption.store.boxUnsent(own, chat),
      );
      expect(await encryption.store.localMessageRecords(chat), isEmpty);
      expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.failed);

      await outbox.retry('m1');
      expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.sent);
      expect(box.uploads, hasLength(1));
      expect(got().single['msgId'], wire, reason: 'he drops the repeat');
      await nothingIsKept();
    });

    test('the phone loses its power after the upload and forgets the last '
        'entry: the file is still there, and he gets one message', () async {
      Map<String, Object?>? first;
      encryption.onSaved = (entry) => first ??= entry;
      box.refuse.add(4);
      showChat([attachment('m1')]);
      expect(await sendImage(), isFalse);
      expect((await entryOf('m1'))!['mediaUrl'], startsWith('box:'));
      final wire = got().single['msgId'];
      await settle();

      await encryption.store.saveBoxUnsent(own, 'm1', first!);
      await restart();
      expect((await reopened('m1')).mediaUrl, unsentMediaUrl('m1'));
      await outbox.retry('m1');
      expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.sent);
      expect(got().single['msgId'], wire);
      await nothingIsKept();
    });

    test('its entry pushed out by newer ones: Retry sends it all the '
        'same', () async {
      noWay();
      showChat([attachment('m1')]);
      await sendImage();
      await encryption.store.dropBoxUnsent(own, 'm1');

      aWay();
      await outbox.retry('m1');
      expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.sent);
      expect(got(), hasLength(1));
      await nothingIsKept();
    });

    test('its file ends with its timer, or after 60 days', () async {
      for (final (timer, life) in [
        (null, const Duration(days: 60)),
        (90, const Duration(seconds: 90)),
      ]) {
        await build();
        noWay();
        final row = attachment('m1').copyWith(disappearAfterSeconds: timer);
        showChat([row]);
        await sendImage();
        expect(files.ends[(own, 'm1')], row.createdAt.add(life));
      }
    });

    for (final (moment, hold) in <(String, Completer<void> Function())>[
      ('while it is encrypted', () => crypto.hold = Completer<void>()),
      ('while its file is written', () => files.putHold = Completer<void>()),
      ('while it goes up', () => box.uploadHold = Completer<void>()),
    ]) {
      for (final (how, gone) in <(String, Future<void> Function())>[
        ('deleted', () async => expect(outbox.withdraw(-101), isTrue)),
        ('its chat cleared', () => outbox.dropKeptOfChats({chat})),
        ('all local messages destroyed', () => outbox.dropAllKept()),
        (
          'its friend removed',
          () async {
            await outbox.endFriend(bob, const [chat]);
            await outbox.dropKeptOfChats({chat});
          },
        ),
        ('signed out', () async => signInAs(null)),
      ]) {
        test('$how $moment: nothing of it is left, and nothing goes', () async {
          final held = hold();
          showChat([attachment('m1')]);
          final running = sendImage();
          await settle();
          await gone();
          held.complete();
          expect(await running, isFalse);
          await nothingIsKept();
          expect(box.delivered, isEmpty);
          expect(copies.keptFor, isEmpty, reason: 'its own copy');
          if (box.uploads.isEmpty && files.putHold == null) {
            expect(files.begun, isEmpty, reason: 'not for a moment');
          }
        });
      }
    }

    test('deleted once its entry says where it is, and once its own copy is '
        'kept: nothing of it is left, and nothing goes', () async {
      void delete() => outbox.withdraw(-101);
      for (final moment in [
        () => encryption.onSaved = (entry) {
          if ('${entry['mediaUrl']}'.startsWith('box:')) delete();
        },
        () => copies.onKeep = delete,
        () => copies.onSecret = delete,
      ]) {
        await build();
        moment();
        showChat([attachment('m1')]);
        expect(await sendImage(), isFalse);
        await nothingIsKept();
        expect(box.delivered, isEmpty);
        expect(copies.held, isEmpty);
        expect(copies.secrets, isEmpty);
        expect(copies.forgotten.toSet(), box.media.keys);
      }
    });

    test('on the box and not sent, then deleted or its chat cleared, that one '
        'open or not: its own copy goes too', () async {
      Future<void> elsewhere() => outbox.withdrawWire(chat, (
        senderId: own,
        wireId: outbox.wireIdFor('m1'),
      ));
      Future<void> cleared() => outbox.dropKeptOfChats({chat});
      Future<void> left(Future<void> Function() delete) {
        view(null);
        showNothing();
        cool();
        return delete();
      }

      // The app died once it had stored that, before it took the entry.
      Future<void> elsewhereAndDied() async {
        await encryption.store.addBoxTombstone((
          senderId: own,
          wireId: outbox.wireIdFor('m1'),
        ));
        await restart();
      }

      for (final delete in [
        () async => expect(outbox.withdraw(-101), isTrue),
        elsewhere,
        () async {
          await elsewhereAndDied();
          expect(await outbox.unsentRows(chat), isEmpty);
        },
        () async {
          await encryption.store.setBoxUnsentWaiting(own, 'm1', waiting: true);
          await elsewhereAndDied();
          outbox.kickAll();
        },
        () => left(elsewhere),
        cleared,
        () => left(cleared),
        () async {
          await restart();
          final row = await reopened('m1');
          expect(outbox.withdraw(row.id), isTrue);
        },
      ]) {
        await build();
        box.refuse.add(4);
        showChat([attachment('m1')]);
        expect(await sendImage(), isFalse);
        expect(copies.held.keys, box.media.keys);

        await delete();
        await nothingIsKept();
        expect(copies.held, isEmpty);
        expect(copies.secrets, isEmpty);
      }
    });

    test('its chat cleared, or deleted: the own copy goes of one the storage '
        'took no entry of, and stays of a sent one, which its record '
        'names', () async {
      for (final delete in [
        () => outbox.dropKeptOfChats({chat}),
        () async => expect(outbox.withdraw(-101), isTrue),
      ]) {
        await build();
        showChat([attachment('m0', id: -100)]);
        expect(await sendImage('m0'), isTrue);
        await settle();
        final sent = box.media.keys.single;

        encryption.refuseKept = true;
        box.refuse.add(4);
        showChat([rowOf('m0'), attachment('m1')]);
        expect(await sendImage(), isFalse);
        expect(copies.held, hasLength(2));

        await delete();
        await settle();
        expect(copies.held.keys, [sent]);
        expect(copies.secrets, [sent]);
      }
    });

    test('all local messages destroyed: no file of the account stays, also one '
        'whose entry is gone', () async {
      noWay();
      showChat([attachment('m1')]);
      await sendImage();
      files.held[(own, 'stray')] = Uint8List(1);
      files.held[(bob, 'his')] = Uint8List(1);

      await outbox.dropAllKept();
      await settle();
      expect(files.held.keys, [(bob, 'his')]);
    });

    group('the phone has no room for its file:', () {
      setUp(() => files.full = true);

      test('it goes all the same, its own copy kept', () async {
        showChat([attachment('m1')]);
        expect(await sendImage(), isTrue);
        expect(box.uploads, hasLength(1));
        expect(got(), hasLength(1));
        expect(copies.held.keys, box.media.keys);
        await nothingIsKept();
      });

      test('red, it is shown while the app is open and Retry sends it; after '
          'a restart it is gone', () async {
        noWay();
        showChat([attachment('m1')]);
        expect(await sendImage(), isFalse);
        expect(outbox.waitsInMemory('m1'), isTrue);
        expect(await entryOf('m1'), isNull, reason: 'it would name no file');
        expect(await outbox.unsentFile('m1'), hasLength(19));

        aWay();
        await outbox.retry('m1');
        expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.sent);
        expect(crypto.encrypted, hasLength(1));
        await nothingIsKept();

        noWay();
        showChat([attachment('m1')]);
        await sendImage();
        await restart();
        expect(await outbox.unsentRows(chat), isEmpty);
      });

      test('with his line closed it is red, not waiting: nothing would ever '
          'send it by itself', () async {
        box.gateClosed = true;
        showChat([attachment('m1')]);
        expect(await sendImage(), isFalse);
        expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.failed);
        expect(rowOf('m1').waitingToSend, isFalse);

        box.gateClosed = false;
        await outbox.retry('m1');
        expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.sent);
      });

      test('it stands in no line, so it waits behind none: at once, and at a '
          'Retry', () async {
        await keepWaiting('w1');
        // Two of one millisecond would go by their tempIds.
        await Future<void>.delayed(const Duration(milliseconds: 5));
        showChat([...await outbox.unsentRows(chat), attachment('m1')]);
        expect(rowOf('w1').waitingToSend, isTrue);
        box.uploadAnswer = const BoxRefused(BoxCode.quotaExceeded);
        expect(await sendImage(), isFalse);
        expect(box.uploads, hasLength(1), reason: 'tried');

        box.uploadAnswer = null;
        await outbox.retry('m1');
        expect(box.uploads, hasLength(2), reason: 'and tried again');
        // On the box it has an entry like any other, and its place in the line.
        await settle();
        expect([for (final e in got()) e['content']], ['waits', '']);
        expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.sent);
      });
    });

    test('the phone has room for its file and not for its entry: the file '
        'goes, the photo is held in memory, also once it is on the box', () async {
      encryption.refuseMessages = true;
      noWay();
      showChat([attachment('m1')]);
      expect(await sendImage(), isFalse);
      expect(files.held, isEmpty);
      expect(outbox.waitsInMemory('m1'), isTrue);

      aWay();
      box.refuse.add(4);
      await outbox.retry('m1');
      expect(rowOf('m1').mediaUrl, startsWith('box:'));
      expect(outbox.waitsInMemory('m1'), isTrue, reason: 'still no entry');

      box.refuse.clear();
      await outbox.retry('m1');
      expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.sent);
      expect(box.uploads, hasLength(1));
    });

    test('waits for him over a restart, and goes in its place', () async {
      box.gateClosed = true;
      DateTime at(int s) => DateTime.now().add(Duration(seconds: s - 60));
      showChat([
        pending('t1', text: 'before').copyWith(createdAt: at(1)),
        attachment('m1', id: -102).copyWith(createdAt: at(2)),
        pending('t2', id: -103, text: 'after').copyWith(createdAt: at(3)),
      ]);
      await send('t1', text: 'before');
      expect(await sendImage(), isFalse);
      await send('t2', text: 'after');

      await restart();
      box.gateClosed = true;
      outbox.kickAll();
      await settle();
      final waiting = await outbox.unsentRows(chat);
      expect(waiting, hasLength(3));
      expect(waiting.map((m) => m.waitingToSend), everyElement(isTrue));
      expect(box.uploads, isEmpty);

      box.gateClosed = false;
      outbox.kickAll();
      await settle();
      expect(box.uploads, hasLength(1));
      expect(
        [for (final e in got()) (e['messageType'], e['content'])],
        [(null, 'before'), ('IMAGE', ''), (null, 'after')],
      );
      await nothingIsKept();
    });

    test('waits, and its upload is refused or gets no answer in time: it is '
        'red, and what waits behind it goes', () async {
      for (final answer in const <BoxResult<BoxMediaRef>>[
        BoxRefused(BoxCode.quotaExceeded),
        BoxUnknown(BoxUnknownReason.timeout),
        BoxUnknown(BoxUnknownReason.malformed),
      ]) {
        await build();
        box.gateClosed = true;
        showChat([attachment('m1'), pending('t1', id: -102)]);
        await sendImage();
        await send('t1');
        box
          ..gateClosed = false
          ..uploadAnswer = answer;
        outbox.kickAll();
        await settle();
        expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.failed);
        expect(rowOf('m1').waitingToSend, isFalse, reason: '$answer');
        expect(rowOf('t1').deliveryStatus, MessageDeliveryStatus.sent);
        outbox.kickAll();
        await settle();
        expect(box.uploads, hasLength(1), reason: 'not again by itself');

        await restart();
        expect((await reopened('m1')).waitingToSend, isFalse);
        await outbox.retry('m1');
        expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.sent);
        await nothingIsKept();
      }
    });

    test('waits, and there is no line while it goes up: it waits on, and so '
        'does what is behind it', () async {
      box.gateClosed = true;
      showChat([attachment('m1'), pending('t1', id: -102)]);
      await sendImage();
      await send('t1');
      box
        ..gateClosed = false
        ..uploadAnswer = const BoxUnknown(BoxUnknownReason.offline);
      outbox.kickAll();
      await settle();
      expect(rowOf('m1').waitingToSend, isTrue);
      expect(rowOf('t1').waitingToSend, isTrue);

      box.uploadAnswer = null;
      outbox.kickAll();
      await settle();
      expect([for (final e in got()) e['content']], ['', 'hi']);
      await nothingIsKept();
    });

    test('on the box and not taken by him, it waits on, and next time only '
        'the message goes', () async {
      box.gateClosed = true;
      showChat([attachment('m1')]);
      await sendImage();
      encryption.saved.clear();
      box
        ..gateClosed = false
        ..refuse.add(4);
      outbox.kickAll();
      await settle();
      expect(encryption.saved, isNotEmpty);
      expect(
        [for (final (_, entry) in encryption.saved) entry['q']],
        everyElement(1),
        reason: 'it never left the line',
      );
      expect(rowOf('m1').waitingToSend, isTrue);

      box.refuse.clear();
      outbox.kickAll();
      await settle();
      expect(box.uploads, hasLength(1));
      expect(got(), hasLength(2));
      expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.sent);
      await nothingIsKept();
    });

    test('goes from its entry alone, its chat never opened: with its time, '
        'its place, its quote and its timer', () async {
      noWay();
      showChat([
        replyWith('').copyWith(
          messageType: MessageType.image,
          disappearAfterSeconds: 3600,
        ),
      ]);
      outbox.sendStarted('t1', chat);
      await outbox.sendMedia(
        recipientId: bob,
        tempId: 't1',
        messageType: 'IMAGE',
        bytes: Uint8List.fromList([1]),
        effectiveReplyToId: 7,
        effectiveExpiresIn: 3600,
      );
      outbox.sendEnded('t1');
      aWay();
      box.gateClosed = true;
      await outbox.retry('t1');
      await settle();
      final before = (await entryOf('t1'))!;
      final wire = (await fileOf('t1'))['w'];
      expect(before, containsPair('q', 1));
      expect(before['qa'], isA<int>());

      await restart();
      box.refuse.add(4);
      outbox.kickAll();
      await settle();
      final after = (await entryOf('t1'))!;
      expect(after['mediaUrl'], startsWith('box:'));
      for (final key in ['c', 'at', 'ttl', 'q', 'qa', 'replyId']) {
        expect(before[key], isNotNull, reason: key);
        expect(after[key], before[key], reason: key);
      }
      expect('${before['reply']}', contains('wire-quoted-1'));
      expect('${after['reply']}', '${before['reply']}');
      expect(after['w'], wire);

      box.refuse.clear();
      outbox.kickAll();
      await settle();
      final sent = got().last;
      expect(sent['ttl'], 3600);
      expect('${sent['re']}', contains('wire-quoted-1'));
      final record =
          (await encryption.store.localMessageRecords(chat)).values.single;
      expect('${record['replyTo']}', contains('wire-quoted-1'));
      await nothingIsKept();
    });

    test('a large one being written holds up no text', () async {
      files.putHold = Completer<void>();
      showChat([attachment('m1'), pending('t1', id: -102)]);
      unawaited(sendImage());
      await settle();
      expect(await send('t1').timeout(const Duration(seconds: 2)), isTrue);
    });

    test('its own copy, or what deletes it from the box, cannot be kept: he '
        'gets it, once, and it is sent', () async {
      for (final room in [true, false]) {
        for (final fails in [
          () => copies.keepFails = true,
          () => copies.secretFails = true,
        ]) {
          await build();
          files.full = !room;
          fails();
          showChat([attachment('m1')]);
          expect(await sendImage(), isTrue);
          expect(got(), hasLength(1));
          expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.sent);
          await nothingIsKept();
        }
      }
    });

    test('whose file cannot be read just now waits on, or is red, and goes the '
        'next time', () async {
      box.gateClosed = true;
      showChat([attachment('m1')]);
      await sendImage();
      box.gateClosed = false;
      files.failingReads = 1;
      outbox.kickAll();
      await settle();
      expect(rowOf('m1').waitingToSend, isTrue);
      expect(box.uploads, isEmpty);
      outbox.kickAll();
      await settle();
      expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.sent);

      await build();
      noWay();
      showChat([attachment('m1')]);
      await sendImage();
      aWay();
      files.failingReads = 1;
      await outbox.retry('m1');
      expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.failed);
      await outbox.retry('m1');
      expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.sent);
    });

    test('whose file is gone turns red, and holds up nobody', () async {
      box.gateClosed = true;
      showChat([attachment('m1'), pending('t1', id: -102)]);
      await sendImage();
      await send('t1');
      files.held.clear();
      box.gateClosed = false;
      outbox.kickAll();
      await settle();
      expect(rowOf('m1').deliveryStatus, MessageDeliveryStatus.failed);
      expect(rowOf('m1').waitingToSend, isFalse);
      expect(rowOf('t1').deliveryStatus, MessageDeliveryStatus.sent);
      expect(box.uploads, isEmpty);
    });

    test('an address of his that came while it was encrypted is used', () async {
      noWay();
      final encrypted = crypto.hold = Completer<void>();
      showChat([attachment('m1')]);
      final running = sendImage();
      await settle();
      aWay();
      encrypted.complete();
      expect(await running, isTrue);
    });

    test('a text the storage did not take stands in no line, so it waits behind '
        'none', () async {
      await keepWaiting('w1');
      encryption.refuseKept = true;
      showChat([pending('t1')]);
      expect(await send('t1'), isTrue);
    });

    test('a text the storage did not take is red with his line closed, not '
        'waiting', () async {
      encryption.refuseKept = true;
      box.gateClosed = true;
      showChat([pending('t1')]);
      expect(await send('t1'), isFalse);
      expect(rowOf('t1').deliveryStatus, MessageDeliveryStatus.failed);
      expect(rowOf('t1').waitingToSend, isFalse);

      box.gateClosed = false;
      await outbox.retry('t1');
      expect(rowOf('t1').deliveryStatus, MessageDeliveryStatus.sent);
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
      expect(await send('t1'), isFalse);
      box.unanswered.clear();
      box.delivered.clear();
      return (await encryption.store.boxUnsent(own, chat))['t1']!;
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
      box.unanswered.clear();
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
    Future<bool> duringPreview(FutureOr<void> Function() body) async {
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
      expect(outbox.busy, isFalse, reason: 'a restart would lose nothing');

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
      expect(await running, isFalse);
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

    test('keeps a photo on the device whose chat was left while its file was '
        'still being read (#455)', () async {
      box.addresses.remove(bob);
      showChat([
        pending('m1', text: '').copyWith(messageType: MessageType.image),
      ]);
      outbox.sendStarted('m1', chat);
      leave();
      expect(await sendImage(), isFalse);
      expect(files.held, hasLength(1));
      expect(
        (await outbox.unsentRows(chat)).single.mediaUrl,
        unsentMediaUrl('m1'),
      );
    });

    test('keeps the photo whose upload was refused: red, and Retry sends it', () async {
      showChat([
        pending('m1', text: '').copyWith(messageType: MessageType.image),
      ]);
      box.uploadAnswer = const BoxRefused(BoxCode.quotaExceeded);
      outbox.sendStarted('m1', chat);
      leave();
      outbox.changeRow('m1', (m) => m.copyWith(mediaWidth: 40));
      expect(await sendImage(), isFalse);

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
      await settle();
      final shown = (await outbox.unsentRows(chat)).single;
      expect(shown.replyTo?.wireId, 'wire-quoted-1');
      expect(shown.replyTo?.content, isEmpty);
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
      expect(await sendImage(), isFalse);
      expect(outbox.waitsInMemory('m1'), isFalse);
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
    // The pump tries it and the box does not take it: it waits on.
    box
      ..gateClosed = false
      ..refuse.add(4);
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

    Future<bool> sendPhoto() => outbox.sendMedia(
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
    Future<bool> sendVoice(File recording) {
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
      for (final held in ['emitted', 'mediaBodies', 'kept', 'running']) {
        expect(state[held], isEmpty, reason: held);
      }
      expect(files.held, isEmpty, reason: 'its file on the device');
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

    test('an attachment whose friend was being looked up and is found', () async {
      final looked = encryption.holdFor[bob] = Completer<void>();
      refreshLists();
      photoStarted();
      final sending = sendPhoto();
      await settle();
      expect(files.held, hasLength(1), reason: 'it waits');
      expect(box.uploads, isEmpty);

      signInAs(next);
      looked.complete();
      expect(await sending, isFalse);
      expect(box.uploads, isEmpty);
      await nothingLeft();
    });

    test('an attachment that is on the box and whose own copy was being '
        'kept', () async {
      photoStarted();
      final keeping = copies.keepHold = Completer<void>();
      final sending = sendPhoto();
      await settle();
      expect(box.uploads, hasLength(1));
      expect(copies.keptFor, hasLength(1), reason: 'it waits');

      signInAs(next);
      keeping.complete();
      expect(await sending, isFalse);
      expect(box.delivered, isEmpty);
      expect(copies.held, isEmpty);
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
        expect(encryption.waitingReads, 2);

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
      // The recording is read, and deleted, on the real disk first.
      while (box.delivered.isEmpty) {
        await settle();
      }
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
      expect(recording.existsSync(), isFalse);
    });

    test('a voice note that was put on the device and whose recording was '
        'being deleted', () async {
      final recording = await recorded();
      final deleting = Completer<void>();
      final held = _HeldRecording(recording, deleting.future);
      final sending = IOOverrides.runZoned(
        () => sendVoice(recording),
        createFile: (_) => held,
      );
      await settle();
      expect(files.held, hasLength(1));
      expect(held.asked, isTrue, reason: 'it waits');

      signInAs(next);
      deleting.complete();
      expect(await sending, isFalse);
      expect(box.uploads, isEmpty);
      await nothingLeft();
      expect(recording.existsSync(), isFalse);
    });

    test('a voice note tried again from its encrypted copy; its recording '
        'went when that was held', () async {
      final recording = await recorded();
      box.uploadAnswer = const BoxRefused(BoxCode.quotaExceeded);
      expect(await sendVoice(recording), isFalse);
      outbox.sendEnded('m1');
      expect(recording.existsSync(), isFalse);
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
    });

    // A device whose queue is full gets one try an hour later, then waits
    // twice as long. That try is the next account's own.
    for (final what in ['a text', 'an attachment']) {
      test('$what that was looking whether others wait does not use up the '
          "next account's one try at a full device", () async {
        Future<bool> after(Duration wait, Future<bool> Function() send) =>
            withClock(Clock.fixed(DateTime.utc(2026).add(wait)), send);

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
}

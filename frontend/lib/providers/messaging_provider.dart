import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:webcrypto/webcrypto.dart';
import '../utils/file_utils_stub.dart'
    if (dart.library.io) '../utils/file_utils_io.dart'
    as file_utils;

import '../config/app_config.dart';
import '../models/message_labels.dart';
import '../models/message_model.dart';
import '../services/api_service.dart';
import '../services/box/box_catch_up.dart';
import '../services/box/box_first_contact.dart';
import '../services/box/box_frame.dart';
import '../services/box/box_friend_gate.dart';
import '../services/box/box_media_url.dart';
import '../services/box/box_wire.dart';
import '../services/box_hidden_notifier.dart';
import '../services/contacts/contact_record.dart';
import '../services/contacts/contact_store.dart';
import '../services/incoming_message_sound_service.dart';
import '../services/media_crypto_service.dart';
import '../services/messaging/account_scope.dart';
import '../services/messaging/action_sender.dart';
import '../services/messaging/arrival_alerts.dart';
import '../services/messaging/arrived_messages.dart';
import '../services/messaging/box_action_failure.dart';
import '../services/messaging/box_link_holder.dart';
import '../services/messaging/box_link_slot.dart';
import '../services/messaging/calm_holds.dart';
import '../services/messaging/chat_directory.dart';
import '../services/messaging/chat_rows.dart';
import '../services/messaging/device_lists.dart';
import '../services/messaging/device_seals.dart';
import '../services/messaging/failed_reads.dart';
import '../services/messaging/flow_log.dart';
import '../services/messaging/foreign_holds.dart';
import '../services/messaging/frame_sender.dart';
import '../services/messaging/friend_requests.dart';
import '../services/messaging/friendship_end.dart';
import '../services/messaging/friendship_news.dart';
import '../services/messaging/friendship_start.dart';
import '../services/messaging/inbound_reader.dart';
import '../services/messaging/kept_actions.dart';
import '../services/messaging/late_goodbye.dart';
import '../services/messaging/message_outbox.dart';
import '../services/messaging/open_chat_timeline.dart';
import '../services/messaging/owed_frames.dart';
import '../services/messaging/profile_sync.dart';
import '../services/messaging/read_chains.dart';
import '../services/messaging/send_wait_reason.dart';
import '../services/messaging/sibling_alive.dart';
import '../services/messaging/sibling_catch_up.dart';
import '../services/messaging/sibling_reader.dart';
import '../services/messaging/sibling_relay.dart';
import '../services/messaging/signal_port.dart';
import '../services/messaging/signal_sender.dart';
import '../services/messaging/stored_records.dart';
import '../services/messaging/timeline.dart';
import '../services/messaging/unsent_files.dart';
import '../services/encryption_service.dart';
import '../services/profile/profile_photos.dart';
import '../utils/e2e_envelope.dart';
import '../utils/media_metadata.dart';
import '../utils/media_preview_metadata.dart';
import '../utils/message_edit_eligibility.dart';
import '../utils/message_expiry.dart';
import '../utils/message_ids.dart';
import '../utils/reply_preview_helper.dart';
import 'conversation_helpers.dart' as conv_helpers;
import 'conversations_provider.dart';
import 'encryption_provider.dart';

part 'messaging/messaging_provider.box.dart';
part 'messaging/messaging_provider.box_actions.dart';
part 'messaging/messaging_provider.box_friend_read.dart';
part 'messaging/messaging_provider.box_local_rows.dart';
part 'messaging/messaging_provider.box_receipts.dart';
part 'messaging/messaging_provider.box_sibling_read.dart';
part 'messaging/messaging_provider.history.dart';
part 'messaging/messaging_provider.events.dart';
part 'messaging/messaging_provider.send.dart';
part 'messaging/messaging_provider.actions.dart';
part 'messaging/messaging_provider.profile.dart';

/// MessagingProvider — owns all message state, send/receive handlers,
/// encryption orchestration, typing/recording indicators, and reactions.
/// Wired by [ConnectionProvider] and ConversationsScreen (setEncryptionProvider, setConversationsProvider).
class MessagingProvider extends ChangeNotifier {
  // ---------- Dependencies ----------

  late final ApiService _api = ApiService(baseUrl: AppConfig.baseUrl);

  @visibleForTesting
  void setMediaCryptoForTest(MediaCryptoService crypto) {
    _outbox.mediaCrypto = crypto;
  }

  /// Callback to emit socket events. Set by the wiring layer.
  void Function(String event, dynamic data)? _emit;

  /// Cross-provider references, set by the wiring layer and held by the
  /// ports the modules read ([_signal], [_chats]).
  EncryptionProvider? get _encryptionProvider => _signal.provider;
  ConversationsProvider? get _conversationsProvider => _chats.provider;

  /// The signed-in account and its auth token: set by [setCurrentUserId] and
  /// [setToken], nulled by [clearAll].
  final AccountScope _account = AccountScope();

  /// Active conversation ID — uses test override if set, otherwise reads from ConversationsProvider.
  int? get _effectiveActiveConversationId => _chats.activeConversationId;

  /// What a box frame that was read becomes: its row, its record, what is
  /// shown.
  late final ArrivedMessages _arrived = ArrivedMessages(
    account: _account,
    rows: _signal,
    records: _records,
    chats: _chats,
    timeline: _timeline,
    chains: _chains,
    lists: _lists,
    signals: _signalSender,
    chatRows: _chatRows,
    alerts: _alerts,
  )..changed.listen(notifyListeners);

  /// What a box frame that could not be decrypted means, and who is asked to
  /// re-key. The socket's emit is read when a request goes, not when this is
  /// built: the first failure may come before the socket is handed over.
  late final FailedReads _failed = FailedReads(
    signal: _signal,
    lists: _lists,
    box: _boxLinks,
    arrived: _arrived,
    emit: (event, data) => _emit?.call(event, data),
  );

  /// The reader of what another device of this account sends, and of what it
  /// relays from a friend.
  late final SiblingReader _siblingReader = SiblingReader(
    signal: _signal,
    reads: _signal,
    rows: _signal,
    box: _boxLinks,
    timeline: _timeline,
    arrived: _arrived,
    failed: _failed,
    lists: _lists,
    chains: _chains,
    alive: _alive,
    chatRows: _chatRows,
    friendshipEnd: _friendshipEnd,
    friendshipNews: _friendshipNews,
    friendshipStart: _friendshipStart,
    catchUp: _catchUp,
    profile: _profile,
  );

  /// The reader of every journaled box delivery: a friend's frame, what the
  /// request queue brings, and the end of each read.
  late final InboundReader _inbound = InboundReader(
    account: _account,
    signal: _signal,
    reads: _signal,
    rows: _signal,
    box: _boxLinks,
    timeline: _timeline,
    frames: _frames,
    chains: _chains,
    holds: _holds,
    lists: _lists,
    relay: _relay,
    arrived: _arrived,
    failed: _failed,
    siblings: _siblingReader,
    chatRows: _chatRows,
    signals: _signalSender,
    outbox: _outbox,
    friendshipEnd: _friendshipEnd,
    friendshipNews: _friendshipNews,
    friendshipStart: _friendshipStart,
    late: _lateGoodbye,
    profile: _profile,
  )..changed.listen(notifyListeners);

  /// True when [tempId]'s last send attempt was refused by the account-anchor
  /// gate. Read by the failed bubble to decide whether it may name the cause.
  bool sendRefusedForIdentity(String? tempId) =>
      _outbox.refusedForIdentity(tempId);

  /// Test-only: record the same per-row verdict the send path writes when
  /// `ensureSession` throws `AccountIdentityMismatch` (the outbox send's
  /// catch). This drives the RENDER decision from a SCREEN test, which cannot
  /// reach that throw without a full E2E stack.
  ///
  /// It does NOT stand in for the classification: that is driven through the
  /// real send path in `messaging_provider_race_test.dart` ("an anchor refusal
  /// marks THAT row, a timeout does not"), which goes red if the
  /// `AccountIdentityMismatch` branch is removed.
  @visibleForTesting
  void markSendRefusedForIdentityForTest(String tempId) =>
      // A test seam forwarding to the module's test seam.
      // ignore: invalid_use_of_visible_for_testing_member
      _outbox.markRefusedForIdentityForTest(tempId);

  /// Whether a calm hold is pending for friend [peerId]: the friend write
  /// gate closes on it (the red key-change bar never does).
  bool hasCalmHold(int peerId) => _holds.stateOf(peerId) != null;

  /// Every device list the box code reads or moves, and this connect's
  /// lookups of them. The shell runs what waited for a list.
  late final DeviceLists _lists =
      BoxDeviceLists(
          account: _account,
          signal: _signal,
          source: _signal,
          box: _boxLinks,
          chats: _chats,
        )
        ..ready.listen(_onListsReady)
        ..refreshed.listen(_onListsRefreshed);

  /// The frames whose seal may build a session: handoffs, sibling copies,
  /// first contact.
  late final DeviceSeals _seals = SignalDeviceSeals(
    account: _account,
    signal: _signal,
    source: _signal,
    box: _boxLinks,
    frames: _frames,
    lists: _lists,
  );

  /// A user's lookup and pre-build went through. A chat shown before this
  /// connect's lookups landed had no route for its read receipt (slice (g),
  /// E61d). The own photo's weekly upload and the frames it owes (decision
  /// 138) wait for the same sessions.
  void _onListsReady() {
    _chatRows.reportShown();
    unawaited(syncOwnPhoto());
    // A confirmation the box or the gate refused earlier may go now.
    _signalSender.retryOwed();
    // The lists a send reads are verified: what waited for them may go.
    kickSendPumps();
  }

  /// A pass over the lists was started: every box frame a device still owes
  /// is sent again now (E19l, [resendOwedFrames]).
  void _onListsRefreshed() {
    resendOwedFrames();
    // Decision 103: the daily `alive` to each live sibling.
    unawaited(_alive.pass());
    // Decision 102: an absence that just ended asks a sibling to catch up.
    unawaited(_catchUp.tick());
  }

  /// [DeviceLists.refresh], for the wiring layer.
  void refreshBoxDeviceLists() => _lists.refresh();

  /// The box connection turned ready (its first connect or a reconnect of
  /// its own): every box frame a device still owes — actions and messages —
  /// is sent again now (E19n, program §10 row 9).
  void resendOwedFrames() => _owed.retryNow();

  /// The E2E layer dropped [userId]'s verified list (a rebuild request, an
  /// identity change, the own account's `deviceListChanged`): a box send
  /// that reads it waits for a fresh lookup.
  void onDeviceListInvalidated(int userId) {
    _lists.invalidate(userId);
    // The own list moved (a link, a revoke): the unlink line is re-judged.
    if (userId == _account.userId) unawaited(_alive.pass());
  }

  /// The box reads in their order per sender, and the session each belongs to.
  final ReadChains _chains = ZonedReadChains();

  /// What tells the person that something arrived: sound, card, ping effect.
  final ArrivalAlerts _alerts = DeviceArrivalAlerts(
    sound: IncomingMessageSoundService(),
    hiddenNotifier: BoxHiddenNotifier(),
  );

  /// Friend frames under a key the person has not confirmed, held unread.
  late final ForeignHolds _holds = BoxForeignHolds(
    account: _account,
    keys: _signal,
    chats: _chats,
    timeline: _timeline,
    calm: _calmHolds,
    chains: _chains,
    alerts: _alerts,
    outbox: _outbox,
  )..changed.listen(notifyListeners);

  /// A friend's message read here, forwarded to the siblings he could not
  /// address.
  late final SiblingRelay _relay = BoxSiblingRelay(
    account: _account,
    signal: _signal,
    box: _boxLinks,
    frames: _frames,
    seals: _seals,
    chains: _chains,
  );

  /// The daily `alive` between this account's own devices, and whom of them
  /// the primary asks to unlink.
  late final SiblingAlive _alive = QuietSiblingAlive(
    account: _account,
    signal: _signal,
    box: _boxLinks,
    lists: _lists,
    frames: _frames,
    seals: _seals,
  )..changed.listen(notifyListeners);

  /// [SiblingAlive.lastHeard]. Only tests ask: no screen shows it.
  DateTime? siblingLastHeardAt(int deviceId) => _alive.lastHeard(deviceId);

  /// [SiblingAlive.toUnlink], for the chat list's line.
  SiblingToUnlink? get siblingToUnlink => _alive.toUnlink;

  /// [SiblingAlive.keep], for the chat list's line.
  Future<void> keepSibling(int deviceId) => _alive.keep(deviceId);

  /// Catch-up sync between this account's own devices (decision 102).
  late final SiblingCatchUp _catchUp = BoxSiblingCatchUp(
    account: _account,
    signal: _signal,
    rows: _signal,
    box: _boxLinks,
    lists: _lists,
    alive: _alive,
    frames: _frames,
    seals: _seals,
    chains: _chains,
    records: _records,
    chatRows: _chatRows,
    chats: _chats,
    timeline: _timeline,
    stamps: () => _encryptionProvider!.encryptionService.contentKv,
  );

  /// [SiblingCatchUp.tick]. Only tests ask: the app asks the module.
  @visibleForTesting
  Future<void> catchUpTick() => _catchUp.tick();

  // Per-process counter in every tempId: `temp_<millis>_<userId>` alone was
  // shared by two sends started in the same millisecond, and the second was
  // dropped as SEND_DUPLICATE_BLOCKED.
  static int _tempIdMint = 0;

  /// A new optimistic-send id. Opaque everywhere: the server only echoes it
  /// and the wire id takes it as a prefix (≤ 64 chars, [MessageOutbox]).
  String _newTempId() =>
      'temp_${clock.now().millisecondsSinceEpoch}_${++_tempIdMint}_'
      '${_account.userId}';

  // ---------- Message State ----------

  /// The rows of the open chat, the warm caches, the ids deleted here and the
  /// unsaved rows, each written by one rule ([Timeline]).
  final OpenChatTimeline _timeline = OpenChatTimeline();

  /// Message being replied to (set when user taps Reply in bubble bottom sheet).
  MessageModel? _replyingToMessage;

  /// Friends whose new-key PreKey frame waits CALMLY for a tap (decision 152,
  /// option C), by peer id. RAM only: the journal re-offer recreates it.
  /// Written by [_holds] alone; [_frames] reads it.
  final CalmHolds _calmHolds = CalmHolds();

  /// The account's box as every reader here sees it; `ConnectionProvider`
  /// attaches the session's links and resets them ([BoxLinkSlot]).
  final BoxLinkHolder _boxLinks = BoxLinkHolder();

  /// The slot `ConnectionProvider` wires the account's box into.
  BoxLinkSlot get boxLinks => _boxLinks;

  /// The encryption layer as the modules read it, and its one holder
  /// ([setEncryptionProvider]).
  final EncryptionSignalPort _signal = EncryptionSignalPort();

  /// The chat list as the modules read it, and its one holder
  /// ([setConversationsProvider]).
  final ConversationsChatDirectory _chats = ConversationsChatDirectory();

  /// The records of the box messages this device stores: a message written
  /// as its record, a record read back as its row.
  late final BoxStoredRecords _records = BoxStoredRecords(
    account: _account,
    signal: _signal,
    rows: _signal,
    chats: _chats,
  );

  /// Routes, seals and hands over the frames of every box send, and keeps
  /// the pause of the devices whose queue is full (E93a). It waits on this
  /// connect's device-list lookups ([_lists]).
  late final FrameSender _frames = FrameSender(
    account: _account,
    signal: _signal,
    chats: _chats,
    holds: _calmHolds,
    box: _boxLinks,
    lists: _lists,
  );

  /// Receipts and typing of the box chats: the arrival confirmations owed,
  /// the read-report dedupe, our typing and voice frames, and the peer's
  /// indicators, whose changes the shell notifies.
  late final SignalSender _signalSender = SignalSender(
    account: _account,
    frames: _frames,
    box: _boxLinks,
    owed: _signal,
  )..indicatorsChanged.listen(notifyListeners);

  /// The frames some device took and some did not, resent until taken or
  /// 30 d (E19l), and the one send counter of actions and messages. Our own
  /// pins, edits and reactions wait on the device as well (decision 170).
  late final OwedFrameLadder _owed = OwedFrameLadder(
    account: _account,
    box: _boxLinks,
    frames: _frames,
    kept: KeptActions(
      rows: _signal,
      open: () => _encryptionProvider!.encryptionService.contentKv,
    ),
    onRead: _showKept,
  );

  /// Box message actions on their way out, and the failures the chat screen
  /// reports.
  late final ActionSender _actions = ActionSender(
    account: _account,
    box: _boxLinks,
    chats: _chats,
    frames: _frames,
    owed: _owed,
  );

  /// The profile photo over the box (decision 138): the own photo's change,
  /// the weekly upload, the `profile` frames still owed, and the frames read.
  late final BoxProfileSync _profile =
      BoxProfileSync(
          account: _account,
          signal: _signal,
          box: _boxLinks,
          frames: _frames,
          sealOwn: _seals.own,
          ownDevices: _lists.ownLive,
          sealFriend: _seals.friendAt,
        )
        ..friendPhotoChanged.listen(_afterProfileChange)
        ..ownPhotoChanged.listen(notifyListeners);

  /// Every message this device sends, from its first attempt to the box
  /// answer: the send, the upload, the failed row and its retries, the line
  /// of waiting messages and its pump, the kept copies of what did not go
  /// out (decision 104), whose row changes the shell notifies.
  late final MessageOutbox _outbox = BoxMessageOutbox(
    account: _account,
    signal: _signal,
    rows: _signal,
    box: _boxLinks,
    chats: _chats,
    timeline: _timeline,
    frames: _frames,
    owed: _owed,
    signals: _signalSender,
    api: _api,
    records: _records,
    sendTimer: _friendshipNews.sendTimer,
    mediaCrypto: MediaCryptoService(),
    files: UnsentFiles.device(),
  )..changed.listen(notifyListeners);

  /// The box messages a chat holds, as they are shown and changed: received
  /// actions, deletes, the stored rows of the chat on screen, and what being
  /// shown starts (countdown, read receipt, seen mark).
  late final ChatRows _chatRows = BoxChatRows(
    account: _account,
    rows: _signal,
    owed: _signal,
    box: _boxLinks,
    chats: _chats,
    timeline: _timeline,
    records: _records,
    signals: _signalSender,
    chains: _chains,
    outbox: _outbox,
    onDeleted: (chat, wire) => _actions.forget(chat, wire).ignore(),
  )..changed.listen(notifyListeners);

  /// The quiet frames that keep a friendship in step: our own other devices
  /// told, the chat's timer sent and read.
  late final FriendshipNews _friendshipNews = FriendshipNews(
    signal: _signal,
    box: _boxLinks,
    lists: _lists,
    seals: _seals,
    frames: _frames,
    chains: _chains,
    chats: _chats,
  );

  /// The goodbye to a friend on a new phone whom we removed before we knew it.
  late final LateGoodbye _lateGoodbye = LateGoodbye(
    keys: _signal,
    signal: _signal,
    account: _account,
    box: _boxLinks,
    lists: _lists,
  );

  /// The end of a friendship the box carries: our own, a `goodbye` read, and
  /// every friend's when the account is deleted.
  late final FriendshipEnd _friendshipEnd =
      FriendshipEnd(
          box: _boxLinks,
          account: _account,
          seals: _seals,
          frames: _frames,
          chains: _chains,
          news: _friendshipNews,
          dropAnswered: _friendshipStart.dropAnswered,
          late: _lateGoodbye,
          rows: _chatRows,
          holds: _holds,
        )
        ..changed.listen(() {
          onBoxContactsChanged?.call();
          notifyListeners();
        });

  /// [FriendshipEnd.end], for the wiring layer.
  Future<void> endBoxFriendship(
    int userId, {
    required bool block,
    ContactName? name,
  }) => _friendshipEnd.end(userId, block: block, name: name);

  /// [FriendshipEnd.sealAccountGoodbyes], for the settings screen.
  Future<Future<void> Function()> Function({
    Duration budget,
    Duration sendBudget,
  })
  get sealAccountGoodbyes => _friendshipEnd.sealAccountGoodbyes;

  /// [MessageOutbox.sendTimer], for the wiring layer.
  Future<void> sendBoxChatTimer(int peerUserId, int? seconds, DateTime at) =>
      _outbox.sendTimer(peerUserId, seconds, at);

  /// A friendship over the box begins here: a stranger's request, our accept or
  /// decline, the word of our own devices, the handoff that accepts our request.
  late final FriendshipStart _friendshipStart =
      FriendshipStart(
          keys: _signal,
          signal: _signal,
          account: _account,
          box: _boxLinks,
          lists: _lists,
          chains: _chains,
          profile: _profile,
          news: _friendshipNews,
          outbox: _outbox,
          chats: _chats,
        )
        ..contactsChanged.listen(() => onBoxContactsChanged?.call())
        ..changed.listen(notifyListeners);

  /// Our own request to somebody we found by handle.
  late final FriendRequests _friendRequests = FriendRequests(
    keys: _signal,
    signal: _signal,
    account: _account,
    box: _boxLinks,
    lists: _lists,
    profile: _profile,
    news: _friendshipNews,
    start: _friendshipStart,
  )..contactsChanged.listen(() => onBoxContactsChanged?.call());

  /// [FriendRequests.send], for the wiring layer.
  Future<FirstContactSend> sendBoxFriendRequest(Map<String, dynamic> entry) =>
      _friendRequests.send(entry);

  /// [FriendshipStart.accept], for the wiring layer.
  Future<FirstContactAccept> acceptBoxFriendRequest(int userId) =>
      _friendshipStart.accept(userId);

  /// [FriendshipStart.decline], for the wiring layer.
  Future<void> declineBoxFriendRequest(int userId) =>
      _friendshipStart.decline(userId);

  /// [DeviceLists.lookupHandle], for the wiring layer.
  Future<List<Object?>?> Function(String handle)? get lookupHandle =>
      _lists.lookupHandle;
  set lookupHandle(Future<List<Object?>?> Function(String handle)? lookup) =>
      _lists.lookupHandle = lookup;

  /// [DeviceLists.listByHandle], for the encryption layer's own list fetch.
  Future<Map<String, dynamic>?> lookupBoxPeerList(int userId) =>
      _lists.listByHandle(userId);

  /// [DeviceLists.relookupFriend], for the box's friend handoff.
  Future<bool> lookupFriendAddresses(int userId) =>
      _lists.relookupFriend(userId);

  /// A record made over the box changed (a request kept, sent, declined or
  /// accepted): the friends lists re-read the store.
  void Function()? onBoxContactsChanged;

  /// [FriendshipStart.onMade], for the wiring layer.
  void Function(int userId, {required bool outgoing})?
  get onBoxFriendshipMade => _friendshipStart.onMade;
  set onBoxFriendshipMade(
    void Function(int userId, {required bool outgoing})? callback,
  ) => _friendshipStart.onMade = callback;

  /// [FriendshipEnd.onEnded], for the wiring layer.
  void Function(int userId)? get onBoxFriendshipEnded => _friendshipEnd.onEnded;
  set onBoxFriendshipEnded(void Function(int userId)? callback) =>
      _friendshipEnd.onEnded = callback;

  /// Makes a picked image the ≤256 px JPEG that is sent
  /// ([ProfileSync.scale]). A seam for tests only: the platform image codec
  /// is the production one.
  @visibleForTesting
  ProfilePhotoScale get profilePhotoScaler => _profile.scale;
  set profilePhotoScaler(ProfilePhotoScale scale) => _profile.scale = scale;

  /// Each pin, edit or delete-for-everyone of a box message that NO device
  /// took; its optimistic state is already undone.
  Stream<BoxActionFailure> get boxActionFailures => _actions.failures;

  // ---------- Box receipts and typing (slice (g), decisions 61–62) ----------

  /// The device-local switch (E61c), read live: `ConversationsScreen` wires
  /// `SettingsProvider.receiptsAndTyping`. OFF: no `rcpt r` and no `typ` is
  /// sent and every one received is ignored. `rcpt d` (arrived) does not
  /// depend on it. Held by the signal sender.
  bool Function() get receiptsAndTyping => _signalSender.receiptsAndTyping;
  set receiptsAndTyping(bool Function() on) =>
      _signalSender.receiptsAndTyping = on;

  /// Picks the wait before a drain's arrival confirmations go out
  /// (2 to 45 s); replaced in tests. Held by the signal sender.
  @visibleForTesting
  Random get boxOwedRandom => _signalSender.random;
  set boxOwedRandom(Random random) => _signalSender.random = random;

  /// H1 (decision R81): the native app's hidden-arrival card; replaced in
  /// tests. Held by the alerts.
  @visibleForTesting
  BoxHiddenNotifier get boxHiddenNotifier => _alerts.hiddenNotifier;
  set boxHiddenNotifier(BoxHiddenNotifier notifier) =>
      _alerts.hiddenNotifier = notifier;

  /// Decision 102: this device's catch-up state (presence stamp, heartbeat,
  /// the blob's crypto); replaced in tests. Held by the catch-up module.
  @visibleForTesting
  BoxCatchUp get boxCatchUp => _catchUp.state;
  set boxCatchUp(BoxCatchUp state) => _catchUp.state = state;

  // ---------- Typing / Recording Indicators ----------

  /// Ticks every second for countdown display. Bubbles use ValueListenableBuilder
  /// so only they rebuild, not the whole screen. Prevents recording timer freeze.
  final ValueNotifier<int> countdownTickNotifier = ValueNotifier(0);

  /// True while user holds mic to record. Countdown timer skips ticks to avoid
  /// starving the recording timer callback (progressive freeze).
  bool isRecordingVoice = false;

  // ---------- Public Getters ----------

  /// The rows of the open chat, oldest first.
  List<MessageModel> get messages => _timeline.rows;


  /// The message being replied to, unless it is gone: no quote outlives its
  /// message.
  MessageModel? get replyingToMessage {
    final target = _replyingToMessage;
    if (target == null) return null;
    final gone =
        _timeline.isDeleted(target.id) ||
        (target.id < 0 && _outbox.isGone(target.tempId)) ||
        isMessageExpired(target);
    return gone ? null : target;
  }

  bool get showPingEffect => _alerts.pingShowing;
  int? get currentUserId => _account.userId;

  /// Test-only: seed the cache directly without going through [getMessages].
  @visibleForTesting
  void seedCacheForTest(int conversationId, List<MessageModel> messages) {
    _timeline.seedCache(conversationId, messages);
  }

  /// Test-only: a calm hold of [peerId] in [state] (the screen tests need one
  /// without a real PreKey frame).
  @visibleForTesting
  void seedCalmHoldForTest(int peerId, CalmHoldState state) =>
      // A test seam forwarding to the module's test seam.
      // ignore: invalid_use_of_visible_for_testing_member
      _holds.seedForTest(peerId, state);

  /// Test-only: the calm hold of [peerId] ends (the person tapped the line),
  /// without the kick the real confirmation fires.
  @visibleForTesting
  void clearCalmHoldForTest(int peerId) =>
      // A test seam forwarding to the module's test seam.
      // ignore: invalid_use_of_visible_for_testing_member
      _holds.clearForTest(peerId);

  /// Test-only: the loaded rows INCLUDING the ones [messages] hides, so a test
  /// can prove a hidden row still exists (I8: a marker never destroys).
  @visibleForTesting
  List<MessageModel> get loadedMessagesForTest =>
      List.unmodifiable(_timeline.rows);

  @visibleForTesting
  MessageModel? cacheMessageForTest(int conversationId, int messageId) {
    for (final m in _timeline.cached(conversationId)) {
      if (m.id == messageId) return m;
    }
    return null;
  }

  /// Loaded row for the open chat (oldest-first), if present.
  MessageModel? messageById(int messageId) => _timeline.rowById(messageId);

  /// The reply target, only when it was picked in [conversationId]. A message
  /// of another chat is never quoted: the envelope would carry its snippet,
  /// sender and wire id to someone who was not in that conversation.
  MessageModel? _replyTargetIn(int conversationId) {
    final rt = replyingToMessage;
    return rt != null && rt.conversationId == conversationId ? rt : null;
  }

  ReplyToPreview? _buildReplyPreviewFromReplyingTo(int conversationId) {
    final rt = _replyTargetIn(conversationId);
    if (rt == null) return null;
    const labels = kReplyPreviewLabels;
    return ReplyToPreview(
      id: rt.id,
      content: replyPreviewForMessageModel(
        rt,
        encryption: _encryptionProvider,
        encryptedMessageLabel: labels.encryptedMessageLabel,
        voiceMessageLabel: labels.voiceMessageLabel,
        imageLabel: labels.imageLabel,
        gifLabel: labels.gifLabel,
        documentLabel: labels.documentLabel,
        pingLabel: labels.pingLabel,
        videoLabel: labels.videoLabel,
      ),
      senderUsername: rt.senderUsername,
      messageType: rt.messageType,
      // What a box reply names the quoted message by (E18a): one of ours that
      // has not gone out by the id it will go under.
      wireId:
          rt.wireId ??
          (rt.id < 0 && rt.tempId != null
              ? _outbox.wireIdFor(rt.tempId!)
              : null),
      senderId: rt.senderId,
      quotedDisappears:
          rt.disappearAfterSeconds != null || rt.expiresAt != null,
    );
  }

  void _clearReplyingToAfterSendStart() {
    if (_replyingToMessage != null) {
      _replyingToMessage = null;
      notifyListeners();
    }
  }

  /// Builds the optimistic (SENDING) message shown immediately for a media
  /// send, before encrypt/upload. Centralizes the fields every media path
  /// shares; per-type extras (voice `mediaUrl`/`mediaDuration`) are passed in.
  MessageModel _buildOptimisticMediaMessage({
    required String tempId,
    required int conversationId,
    required MessageType messageType,
    required String content,
    required int? effectiveExpiresIn,
    required int? effectiveReplyToId,
    String? mediaUrl,
    int? mediaDuration,
    int? mediaWidth,
    int? mediaHeight,
    String? mediaThumbHash,
  }) {
    return MessageModel(
      id: _timeline.nextRowId(),
      content: content,
      senderId: _account.userId!,
      senderUsername: '',
      conversationId: conversationId,
      createdAt: DateTime.now(),
      deliveryStatus: MessageDeliveryStatus.sending,
      messageType: messageType,
      mediaUrl: mediaUrl,
      mediaDuration: mediaDuration,
      mediaWidth: mediaWidth,
      mediaHeight: mediaHeight,
      mediaThumbHash: mediaThumbHash,
      disappearAfterSeconds: effectiveExpiresIn,
      expiresAt: null,
      tempId: tempId,
      replyToMessageId: effectiveReplyToId,
      replyTo: _buildReplyPreviewFromReplyingTo(conversationId),
    );
  }

  /// Test-only: set the active conversation ID (replaces ConversationsProvider wiring).
  @visibleForTesting
  void setActiveConversationIdForTest(int? id) {
    // A test seam writing the chat list's test seam.
    // ignore: invalid_use_of_visible_for_testing_member
    _chats.activeConversationIdOverride = id;
  }

  @visibleForTesting
  void setIncomingMessageSoundEnabledForTest(bool enabled) {
    // A test seam forwarding to the module's test seam.
    // ignore: invalid_use_of_visible_for_testing_member
    _alerts.enableSoundForTest(on: enabled);
  }

  @visibleForTesting
  // A test seam forwarding to the module's test seam.
  // ignore: invalid_use_of_visible_for_testing_member
  int get incomingSoundRequestsForTest => _alerts.soundRequestsForTest;

  bool isPartnerTyping(int conversationId) =>
      _signalSender.isPeerTyping(conversationId);

  bool isPartnerRecordingVoice(int conversationId) =>
      _signalSender.isPeerRecordingVoice(conversationId);

  /// Update recording state and notify listeners. Called from ChatInputBar widget.
  void setIsRecordingVoice(bool value) {
    isRecordingVoice = value;
    notifyListeners();
  }

  // ---------- Dependency Wiring ----------

  /// Wire the EncryptionProvider for E2E operations.
  void setEncryptionProvider(EncryptionProvider ep) {
    _signal.provider = ep;
    // A destroyed box record takes this device's copy of its attachment.
    ep.onBoxMediaDestroyed = _forgetBoxMedia;
  }

  void _forgetBoxMedia(List<String> urls) {
    final media = _boxLinks.media;
    final user = _account.userId;
    if (media == null || user == null) return;
    for (final url in urls) {
      final id = boxMediaIdOf(url);
      if (id != null) media.forget(user, id).ignore();
    }
  }

  /// The unframed ciphertext of box attachment [url] for the widgets that
  /// show it (`loadDecryptedMediaBytes`' `BoxCiphertextSource`): this
  /// device's copy, else a download. Null when there is none. One of ours that
  /// is not on the box yet has its own file.
  Future<Uint8List?> boxMediaCiphertext(String url) async {
    if (unsentMediaIdOf(url) case final tempId?) {
      return _outbox.unsentFile(tempId);
    }
    final media = _boxLinks.media;
    final user = _account.userId;
    final id = boxMediaIdOf(url);
    if (media == null || user == null || id == null) return null;
    return media.ciphertextFor(user, id);
  }

  /// The `box:` url of each attachment this device has just downloaded, in
  /// the background or for a viewer: a photo whose own try failed before is
  /// loaded again then.
  Stream<String> get boxMediaKept =>
      _boxLinks.media?.kept.map(boxMediaUrl) ?? const Stream.empty();

  /// Wire the ConversationsProvider for lastMessage/unread updates.
  void setConversationsProvider(ConversationsProvider cp) {
    _chats.provider = cp;
    cp
      ..onClientVisible = _chatRows.shownAgain
      ..onAllRead = _alerts.closeNativeCard;
  }

  /// Wire the socket emit callback so MessagingProvider can send events
  /// without depending on SocketService directly.
  void setEmitCallback(void Function(String event, dynamic data) emit) {
    _emit = emit;
  }

  /// Set the current user ID and auth token. Called on connect.
  void setCurrentUserId(int userId) {
    _account.userId = userId;
  }

  /// Set auth token for REST calls (media upload, link preview proxy).
  void setToken(String? token) {
    _account.token = token;
  }

  // ---------- Reply-To ----------

  /// How each composer that is mounted takes the focus. There can be several:
  /// a chat lies over another one, or over the pane beside the chat list.
  final List<VoidCallback> _composers = [];

  /// Registered by [ChatInputBar] so reply gestures can focus the composer in the
  /// same user-gesture turn (required for iOS Safari PWA keyboard). Every one is
  /// asked; the one on the uppermost screen takes it.
  void addComposer(VoidCallback focus) => _composers.add(focus);

  void removeComposer(VoidCallback focus) => _composers.remove(focus);

  void _focusComposer() {
    for (final focus in _composers) {
      focus();
    }
  }

  void setReplyingTo(MessageModel? msg) {
    _replyingToMessage = msg;
    if (msg != null) {
      _focusComposer();
    }
    notifyListeners();
  }

  void clearReplyingTo() {
    if (_replyingToMessage != null) {
      _replyingToMessage = null;
      notifyListeners();
    }
  }

  /// [msg] is edited in the composer of its chat, whose send goes to
  /// [editMessage] then. Focuses the composer like reply.
  void beginEditMessage(MessageModel msg) {
    _replyingToMessage = null;
    _conversationsProvider?.beginEdit(msg);
    _focusComposer();
    notifyListeners();
  }

  // ---------- Ping Effect ----------

  void clearPingEffect() {
    // May arrive via PingEffectOverlay's dispose-scheduled microtask AFTER
    // this provider was disposed (full app teardown mid-animation) —
    // notifyListeners on a disposed ChangeNotifier is a debug assert.
    if (_account.disposed) return;
    _alerts.clearPing();
    notifyListeners();
  }

  // ---------- Lifecycle ----------

  /// Called on socket connect. Clears message state for fresh connect,
  /// preserves for reconnect (same user).
  void onConnect(bool isReconnect) {
    if (!isReconnect) {
      // Fresh connect or switch user: clear ALL message state
      _timeline.reset(TimelineReset.freshConnect);
      _signalSender.reset(SignalReset.freshConnect);
      _replyingToMessage = null;
      _frames.reset(SendReset.freshConnect);
      _owed.reset(SendReset.freshConnect);
      _lists.reset(ListReset.freshConnect);
      _chatRows.reset(RowsReset.freshConnect);
      _failed.reset();
      // Fresh connect / user switch: forget which pings already fired.
      // (Reconnect deliberately KEEPS it so resync redelivery stays silent.)
      _alerts.reset(AlertReset.freshConnect);
      // Local ids restart at the same base for every account: an unsaved
      // row of the previous session must never be stored into this one
      // (the timeline's fresh-connect reset above forgot them).
      _chains.reset(ReadReset.freshConnect);
      _holds.reset(HoldReset.freshConnect);
      _profile.reset(ProfileReset.freshConnect);
      _outbox.reset(OutboxReset.freshConnect);
    } else {
      // Reconnect (same user): the open chat stays as it is, with the reply
      // that is being written in it. Clear typing/recording indicators (stale
      // after reconnect).
      // NOTE: who was asked to re-key ([FailedReads]) is deliberately KEPT on
      // reconnect — reconnect storms were exactly what re-fired the
      // rebuild-request loop.
      _signalSender.reset(SignalReset.reconnect);
      _lists.reset(ListReset.reconnect);
      _outbox.reset(OutboxReset.reconnect);
    }

    notifyListeners();
  }

  /// Called on socket disconnect. Cancels timers.
  void onDisconnect() {
    _outbox.reset(OutboxReset.disconnect);
    _signalSender.reset(SignalReset.disconnect);
  }

  /// Full reset: logout, account deletion and a new device life. The open chat
  /// stays; the logout closes it by itself ([clearMessages]).
  void clearAll() {
    _timeline.reset(TimelineReset.signOut);
    _signalSender.reset(SignalReset.signOut);
    _replyingToMessage = null;
    _failed.reset();
    _alerts.reset(AlertReset.signOut);
    _chains.reset(ReadReset.signOut);
    _holds.reset(HoldReset.signOut);
    _profile.reset(ProfileReset.signOut);
    _lists.reset(ListReset.signOut);
    _chatRows.reset(RowsReset.signOut);
    // Before the user id is nulled: the signed-out account's kept copies are
    // named by it (decision 104).
    _outbox.reset(OutboxReset.signOut);
    _owed.reset(SendReset.signOut);
    _frames.reset(SendReset.signOut);
    _catchUp.reset();
    _account.userId = null;
    _account.token = null;
    recordsEarly(EarlyRecords.shut);
    notifyListeners();
  }

  /// Clear messages for the active conversation (used when clearing active chat).
  void clearMessages() {
    _timeline.reset(TimelineReset.chatClosed);
    notifyListeners();
  }

  /// The stored plaintext of every chat was just destroyed ("delete all local
  /// messages"): the rows the open chat holds, the per-chat cache and the
  /// chat-list previews are copies of it and go too. The open chat stays
  /// open and empty; the session itself is untouched.
  void onLocalHistoryWiped() {
    // Before the rows go: what waits to be sent is a message of a chat as well.
    _outbox.dropAllKept().ignore();
    _timeline.reset(TimelineReset.historyWiped);
    _chatRows.reset(RowsReset.historyWiped);
    _replyingToMessage = null;
    _conversationsProvider?.onLocalHistoryWiped();
    notifyListeners();
  }

  /// True once [dispose] ran. Deferred (post-frame) callers that outlive the
  /// provider — e.g. ChatDetailScreen's teardown-deferred [clearMessages] —
  /// must check this instead of notifying a disposed ChangeNotifier.
  bool get isDisposed => _account.disposed;

  /// Whether something the person has started still runs, so that a restart of
  /// the app would cut it ([MessageOutbox.busy]).
  bool get hasUnfinishedWork => _outbox.busy;

  @override
  void dispose() {
    _account.dispose();
    // Mirror onDisconnect: none of onDisconnect / onConnect / clearAll is
    // guaranteed to run before teardown, so a pending typing / delayed-retry /
    // live-decrypt-retry timer would fire past super.dispose() and notify a
    // disposed ChangeNotifier.
    onDisconnect();
    _signalSender.reset(SignalReset.dispose);
    _lists.reset(ListReset.dispose);
    _owed.reset(SendReset.dispose);
    _frames.reset(SendReset.dispose);
    _catchUp.reset();
    _alerts.dispose();
    countdownTickNotifier.dispose();
    _actions.dispose();
    super.dispose();
  }
}

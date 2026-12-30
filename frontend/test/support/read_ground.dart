import 'package:fireplace/models/conversation_model.dart';
import 'package:fireplace/models/message_model.dart';
import 'package:fireplace/services/box/box_friends.dart';
import 'package:fireplace/services/encryption_service.dart'
    show BoxTombstone, WireKey;
import 'package:fireplace/services/messaging/account_scope.dart';
import 'package:fireplace/services/messaging/arrival_alerts.dart';
import 'package:fireplace/services/messaging/arrived_messages.dart';
import 'package:fireplace/services/messaging/box_link_slot.dart';
import 'package:fireplace/services/messaging/calm_holds.dart';
import 'package:fireplace/services/messaging/chat_directory.dart';
import 'package:fireplace/services/messaging/chat_rows.dart';
import 'package:fireplace/services/messaging/device_lists.dart';
import 'package:fireplace/services/messaging/frame_sender.dart';
import 'package:fireplace/services/messaging/read_chains.dart';
import 'package:fireplace/services/messaging/signal_port.dart';
import 'package:fireplace/services/messaging/signal_sender.dart';
import 'package:fireplace/services/messaging/stored_records.dart';
import 'package:fireplace/services/messaging/timeline.dart';
import 'package:flutter_test/flutter_test.dart';

/// What the modules of a read frame (`ArrivedMessages`, `FailedReads`) ask of
/// the others, each answer set by the test and each call written into
/// [steps] in the order it came. Built without the shell.
///
/// This device belongs to account [own]; nobody is viewed until [viewing] is
/// set.
class ReadGround {
  ReadGround({this.own = 5}) {
    account = AccountScope()
      ..userId = own
      ..token = 'tok';
    final frames = FrameSender(
      account: account,
      signal: signal,
      chats: chats,
      holds: CalmHolds(),
      box: box,
      lists: lists,
    );
    signals = SignalSender(
      account: account,
      frames: frames,
      box: box,
      owed: owed,
    );
    arrived = ArrivedMessages(
      account: account,
      rows: rows,
      records: records,
      chats: chats,
      timeline: timeline,
      chains: chains,
      lists: lists,
      signals: signals,
      chatRows: chatRows,
      alerts: alerts,
    )..changed.listen(() => steps.add('screen'));
  }

  final int own;
  final List<String> steps = [];
  late final AccountScope account;
  late final SignalSender signals;
  late final ArrivedMessages arrived;

  late final rows = GroundRows(steps);
  late final records = GroundRecords(steps);
  late final chats = GroundChats(steps);
  late final timeline = GroundTimeline(steps);
  late final chains = GroundChains();
  late final lists = GroundLists(steps);
  late final chatRows = GroundChatRows(steps);
  late final alerts = GroundAlerts(steps);
  late final owed = GroundOwed(steps);
  late final signal = GroundSignal();
  late final box = GroundBox(steps);

  /// The chat the person views (null: none).
  int? get viewing => chats.activeConversationId;
  set viewing(int? chat) => chats.activeConversationId = chat;
}

class GroundRows extends Fake implements MessageRows {
  GroundRows(this.steps);

  final List<String> steps;

  /// How a wire id was destroyed here.
  final Map<String, BoxTombstone> tombstones = {};

  /// Whether another record holds the wire id; null: the store cannot say.
  bool? heldByOther = false;

  /// Whether the record is on disk once it was written.
  bool stored = true;

  @override
  bool get isWired => true;

  @override
  bool get recordsOpening => false;

  @override
  bool get timersWait => false;

  @override
  Future<BoxTombstone?>? boxTombstoneOf(WireKey wire) async =>
      tombstones[wire.wireId];

  @override
  Future<bool?>? wireHeldByOther(WireKey wire, int messageId) async =>
      heldByOther;

  @override
  void cacheDecryption(int messageId, MessageModel msg) =>
      steps.add('cached $messageId');

  @override
  Future<bool?>? recordExists(int messageId) async => stored;

  @override
  Future<int?>? wireHolder(WireKey wire) async => null;

  @override
  String replyPreviewOf(MessageModel held) => 'as held: ${held.content}';
}

class GroundRecords extends Fake implements StoredRecords {
  GroundRecords(this.steps);

  final List<String> steps;

  @override
  WireKey? wireKeyOf(int senderId, String? wireId) =>
      wireId == null ? null : (senderId: senderId, wireId: wireId);

  @override
  Future<void> persist(
    MessageModel decrypted, {
    bool writtenHere = false,
    String? sealedFor,
  }) async => steps.add('record written ${decrypted.id}');
}

class GroundChats extends Fake implements ChatDirectory {
  GroundChats(this.steps);

  final List<String> steps;
  final Set<int> muted = {};

  @override
  int? activeConversationId;

  @override
  List<ConversationModel> get all => const [];

  @override
  void revealChat(int conversationId) => steps.add('chat $conversationId back');

  @override
  void updateLastMessage(int conversationId, MessageModel? message) =>
      steps.add('last message of $conversationId');

  @override
  void countUnread(MessageModel message) =>
      steps.add('badge of ${message.conversationId}');

  @override
  void postHiddenArrivalCard(int conversationId) =>
      steps.add('page card for $conversationId');

  @override
  bool isMuted(int conversationId) => muted.contains(conversationId);
}

class GroundTimeline extends Fake implements Timeline {
  GroundTimeline(this.steps);

  final List<String> steps;

  @override
  final List<MessageModel> rows = [];

  @override
  int openConversationId = 0;

  @override
  void holdUnsaved(MessageModel row) => steps.add('held unsaved ${row.id}');

  @override
  void releaseUnsaved(int id) => steps.add('unsaved $id let go');

  @override
  void putRow(
    MessageModel msg, {
    required int? viewing,
    required int? ownUserId,
  }) {
    rows.add(msg);
    steps.add('row ${msg.id}: ${msg.content}');
  }

  @override
  void refreshCacheIfWarm(int conversationId, DateTime now) =>
      steps.add('cache of $conversationId');
}

class GroundChains extends Fake implements ReadChains {
  /// Whether the read outlived its account.
  @override
  bool stale = false;
}

class GroundLists extends Fake implements DeviceLists {
  GroundLists(this.steps);

  final List<String> steps;

  /// Friends the server does not know (made over the box).
  final Set<int> boxOnly = {};

  @override
  void heardClaim(int sender, Object? rawClaim, {required int boxDevice}) =>
      steps.add('claim of $sender:$boxDevice heard');

  @override
  bool isBoxOnly(int peer) => boxOnly.contains(peer);
}

class GroundChatRows extends Fake implements ChatRows {
  GroundChatRows(this.steps);

  final List<String> steps;

  /// What applying the parked actions throws, if anything.
  Error? parkedFails;

  @override
  void startCountdowns(int conversationId) =>
      steps.add('countdowns of $conversationId');

  @override
  void prefetch(MessageModel msg, DateTime receivedAt) =>
      steps.add('attachment of ${msg.id}');

  @override
  Future<void> applyParked(MessageModel msg) async {
    steps.add('parked actions of ${msg.id}');
    final fails = parkedFails;
    if (fails != null) throw fails;
  }

  @override
  void markRead(int conversationId) => steps.add('read $conversationId');
}

class GroundAlerts extends Fake implements ArrivalAlerts {
  GroundAlerts(this.steps);

  final List<String> steps;

  @override
  void sound() => steps.add('sound');

  @override
  void nativeCard() => steps.add('native card');

  @override
  void pingArrived(int id) => steps.add('ping $id');
}

class GroundOwed extends Fake implements OwedReceiptStore {
  GroundOwed(this.steps);

  final List<String> steps;

  @override
  bool get isWired => true;

  @override
  Future<void>? oweDelivered(int own, int peer, String wire) async =>
      steps.add('arrival owed to $peer for $wire');
}

class GroundSignal extends Fake implements SignalPort {
  @override
  bool hadIdentityReset = false;

  @override
  bool get isWired => true;

  @override
  bool get isE2EReady => true;
}

class GroundFriends extends Fake implements BoxFriendLink {
  GroundFriends(this.steps);

  final List<String> steps;

  @override
  Future<void> rekeyFriend(int userId, int deviceId) async =>
      steps.add('we re-key $userId:$deviceId');
}

class GroundBox extends Fake implements BoxLinkSource {
  GroundBox(this.steps);

  final List<String> steps;

  /// False: the box has no friends link yet.
  bool linked = true;

  @override
  BoxFriendLink? get friends => linked ? GroundFriends(steps) : null;
}

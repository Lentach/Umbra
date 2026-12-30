import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/conversation_model.dart';
import '../models/message_model.dart';
import '../services/contacts/contact_record.dart';
import '../services/contacts/contact_store.dart';
import '../utils/message_expiry.dart';
import '../utils/message_ids.dart';
import 'conversation_helpers.dart' as conv_helpers;
import 'conversations/composer_texts.dart';
import '../models/user_model.dart';
import '../services/notification_cleaner_stub.dart'
    if (dart.library.html) '../services/notification_cleaner_web.dart';
import '../services/push_sw_channel_stub.dart'
    if (dart.library.html) '../services/push_sw_channel_web.dart';
import '../services/wake_up_mute.dart';

/// Why an unread message counts: [held], its frame waits unread for a key the
/// person has not confirmed (decision 161); else its row is stored, until
/// [until] when it disappears.
typedef _Unread = ({bool held, DateTime? until});

/// ConversationsProvider — owns conversation list state, active conversation,
/// unread counts, and pending-open navigation pattern.
/// [ConnectionProvider] coordinates; this provider holds conversation list and active chat.
class ConversationsProvider extends ChangeNotifier {
  // ---------- State ----------
  List<ConversationModel> _conversations = [];
  int? _activeConversationId;

  /// The unread messages of each chat by local id (decision 14); its badge is
  /// how many there are, on this device alone. An id is here while its frame
  /// waits as an announced hold or its stored row is unread: counted live
  /// ([countUnread], [countHeldUnread]) or once per session from the store
  /// and the journal ([seedUnread], [seedHeldUnread], decision 73). Opening
  /// the chat clears them.
  final Map<int, Map<int, _Unread>> _unread = {};

  /// The session's stored-row pass (`MessagingBoxLocalRows.applyStoredBoxLastMessages`)
  /// has started: it rebuilds state only a fresh connect or [clearAll] drops,
  /// and a reconnect keeps (live messages maintain it).
  bool _storedBoxPassClaimed = false;

  /// That pass has counted ([unreadIsCounted]): until then an empty [_unread]
  /// does not mean that everything is read.
  bool _storedUnreadCounted = false;
  final Map<int, MessageModel> _lastMessages = {};

  /// The open question per chat whose last message is being looked up in the
  /// store ([seekLastMessage]), or may not be shown yet ([lastMessagesWait]). A
  /// message, a cleared chat, a wipe or a sign-out meanwhile ends it: its
  /// answer comes too late then.
  final Map<int, _LastSought> _lastSought = {};

  /// When the newest HELD frame of a chat arrived (decision 161): a friend's
  /// frame under a new identity has no message row, yet its chat shows that
  /// time and sorts by it ([rowTimeOf]). RAM only: every offer of a held
  /// frame sets it again ([noteHeldArrival]), a restart's first drain too.
  final Map<int, DateTime> _heldArrivals = {};
  int? _pendingOpenConversationId;

  /// Open this conversation from a notification tap (consumed by [MainShell], not socket flows).
  int? _pendingNotificationConversationId;

  /// App/window foreground: gates the hidden-arrival card and tells the push
  /// SW whether a chat is open.
  bool _clientVisible = true;

  /// The contact store was read (or found closed) this session. The chat-list
  /// skeleton, the notification-tap navigation and the unread badge flush wait
  /// on it ([hasLoadedConversations]); before it the local unread map is empty
  /// and writing that "0" would wipe a legitimate badge set by the push SW
  /// while the app was closed.
  bool _hydrated = false;

  int? _currentUserId;

  /// The client-owned contact list, when this session could open it. The
  /// conversation row's settings (timer, mute, pin) and its legacy server id
  /// live on the peer's record; see [hydrateFromStore].
  ContactStore? get contactStore => _contactStore;
  ContactStore? _contactStore;
  set contactStore(ContactStore? store) {
    _contactStore = store;
    store?.onInboxConsumed = _frameFinished;
  }

  ContactStore? get _store {
    final store = contactStore;
    if (store == null || !store.isOpen || store.userId != _currentUserId) {
      return null;
    }
    return store;
  }

  /// Reads the chat list from the contact store: one row per friend record
  /// that has a chat id — a pre-box friend keeps the legacy conversation id
  /// its history is filed under, a friend made over the box has the local id
  /// — unless the chat was deleted on this device
  /// ([ContactSettings.chatHidden]). Idempotent. A closed or absent store
  /// leaves the list as it is; the session still counts as loaded
  /// ([hasLoadedConversations]).
  void hydrateFromStore() {
    final firstRead = !_hydrated;
    _hydrated = true;
    if (_rebuildChats() || firstRead) notifyListeners();
  }

  static ConversationModel _chatOf(ContactRecord r, UserModel self) =>
      ConversationModel(
        id: r.chatId!,
        userOne: self,
        userTwo: r.toUser(),
        createdAt:
            r.legacy.conversationCreatedAt ??
            r.boxOrigin?.at ??
            DateTime.fromMillisecondsSinceEpoch(0),
        disappearingTimer: r.settings.disappearingTimer,
        pinnedMessageId: r.settings.pinnedMessageId,
        muted: r.settings.muted,
        mutedUntil: r.settings.mutedUntil,
      );

  /// The chat [conversationId] shows again after a delete on this device: its
  /// next message arrived, or the user opened it.
  void revealChat(int conversationId) {
    final store = _store;
    if (store == null) return;
    final peer = store.all.where((r) => r.chatId == conversationId).firstOrNull;
    if (peer == null || !peer.settings.chatHidden) return;
    unawaited(
      store
          .update(
            peer.userId,
            (record) => record?.settings.chatHidden ?? false
                ? record!.copyWith(
                    settings: record.settings.copyWith(chatHidden: false),
                  )
                : null,
          )
          .then((_) => refreshChats()),
    );
  }

  /// A friendship began or ended, or a chat was revealed: the chat list takes
  /// the store's chats again.
  void refreshChats() {
    if (_rebuildChats()) notifyListeners();
  }

  /// Replaces [_conversations] with the store's chats when the set of chats
  /// differs; a chat already shown keeps its row (pin preview, a setting
  /// whose store write is still queued) — except that its peer takes the
  /// photo the contact record holds now (decision 138: a friend's photo
  /// moves without the chat set changing). False when nothing changed or the
  /// store is closed.
  bool _rebuildChats() {
    final store = _store;
    final self = store?.self;
    if (store == null || self == null) return false;
    final records = [
      for (final r in store.all)
        if (r.state == ContactState.friend &&
            r.chatId != null &&
            !r.settings.chatHidden &&
            !_hiding.contains(r.chatId))
          r,
    ];
    final held = {for (final c in _conversations) c.id: c};
    final ids = {for (final r in records) r.chatId!};
    var changed = !(held.length == ids.length && ids.every(held.containsKey));
    final next = <ConversationModel>[];
    for (final r in records) {
      final shown = held[r.chatId!];
      if (shown == null) {
        next.add(_withBoxPinShown(_chatOf(r, self)));
      } else if (shown.userTwo.id == r.userId &&
          shown.userTwo.avatar != r.avatar) {
        changed = true;
        next.add(
          ConversationModel(
            id: shown.id,
            userOne: shown.userOne,
            userTwo: shown.userTwo.copyWith(
              avatar: r.avatar,
              clearAvatar: r.avatar == null,
            ),
            createdAt: shown.createdAt,
            disappearingTimer: shown.disappearingTimer,
            pinnedMessageId: shown.pinnedMessageId,
            pinnedMessagePreview: shown.pinnedMessagePreview,
            muted: shown.muted,
            mutedUntil: shown.mutedUntil,
          ),
        );
      } else {
        next.add(shown);
      }
    }
    if (!changed) return false;
    _conversations = next;
    return true;
  }

  /// Installs [conversations] with the ids of their unread messages and their
  /// last ones as a store hydration would. Tests only.
  @visibleForTesting
  void debugSeed(
    List<ConversationModel> conversations, {
    Map<int, Set<int>> unread = const {},
    Map<int, MessageModel> lastMessages = const {},
  }) {
    _hydrated = true;
    _conversations = [for (final c in conversations) _withBoxPinShown(c)];
    _unread
      ..clear()
      ..addAll({
        for (final MapEntry(key: chat, value: ids) in unread.entries)
          chat: {for (final id in ids) id: (held: false, until: null)},
      });
    _lastMessages
      ..clear()
      ..addAll(lastMessages);
    notifyListeners();
  }

  /// Store write for one settled conversation event: finds the peer by chat
  /// id in the store (a chat deleted on this device is not in the shown
  /// list, and its record still takes the write) and rewrites the settings
  /// half of the record. Membership is never changed here — that is the
  /// friends path. [onSettled] runs once the write ended (at once when there
  /// is nothing to write), then [onRefused] when the store did not keep it.
  void _storeSettings(
    int conversationId,
    ContactSettings Function(ContactSettings current) mutate, {
    void Function()? onRefused,
    void Function()? onSettled,
  }) {
    final store = _store;
    final peer = store?.all
        .where((r) => r.chatId == conversationId)
        .firstOrNull;
    if (store == null || peer == null) {
      onSettled?.call();
      return;
    }
    unawaited(
      store
          .update(
            peer.userId,
            (record) => record?.copyWith(settings: mutate(record.settings)),
          )
          .then((kept) {
            onSettled?.call();
            if (!kept) onRefused?.call();
          }),
    );
  }

  final _notificationCleaner = createNotificationCleaner();

  /// Push-SW channel (web only; no-op elsewhere) for the focused-conversation
  /// notification guard.
  final PushSwChannel _pushSwChannel;

  /// [pushSwChannel] is injectable for tests; production uses the real push-SW
  /// channel (web) or a no-op (other platforms). [wakeUpMute] is where the
  /// Android app leaves "every chat is muted" for its FCM wake-up handler
  /// (decision 149); absent on the other platforms.
  ConversationsProvider({
    PushSwChannel? pushSwChannel,
    WakeUpMuteWriter? wakeUpMute,
  }) : _pushSwChannel = pushSwChannel ?? createPushSwChannel(),
       _wakeUpMute = wakeUpMute;

  final WakeUpMuteWriter? _wakeUpMute;

  /// What [_wakeUpMute] was last told, once it was told anything.
  String? _wakeUpMuteWritten;
  bool _wakeUpMuteKnown = false;

  /// Every change of the chats or their mutes ends in a notify, so this is
  /// the one place the wake-up handler's answer is kept current.
  @override
  void notifyListeners() {
    _syncWakeUpMute();
    _takeCardIfAllRead();
    super.notifyListeners();
  }

  @override
  void dispose() {
    _cardTimer?.cancel();
    super.dispose();
  }

  /// Tells [_wakeUpMute] until when every chat is muted, when that changed.
  /// Counted is every contact whose queues can wake this phone (the ones
  /// that get a push notifier: not blocked, not former): a chat by its mute
  /// (a chat deleted here by the mute its record keeps), and a request
  /// still pending as NOT muted, because the friend's first messages after
  /// an accept arrive on its queue. With the store closed (locked, not yet
  /// open) nothing is known, so what the last open session wrote stands.
  void _syncWakeUpMute() {
    final store = _store;
    if (_wakeUpMute == null || store == null) return;
    final shown = {for (final c in _conversations) c.id: c};
    final value = allChatsMutedUntil([
      for (final r in store.all)
        if (r.state == ContactState.friend && r.chatId != null)
          if (shown[r.chatId] case final row?)
            (muted: row.muted, until: row.mutedUntil)
          else
            (muted: r.settings.muted, until: r.settings.mutedUntil)
        else if (r.state != ContactState.blocked &&
            r.state != ContactState.former &&
            r.queues.isNotEmpty)
          (muted: false, until: null),
    ], DateTime.now());
    _writeWakeUpMute(value);
  }

  void _writeWakeUpMute(String? value) {
    final write = _wakeUpMute;
    if (write == null) return;
    if (_wakeUpMuteKnown && value == _wakeUpMuteWritten) return;
    _wakeUpMuteKnown = true;
    _wakeUpMuteWritten = value;
    unawaited(
      write(value).catchError((Object _) {
        // Not stored: the next change, or the next trip to the background,
        // writes again instead of trusting what never landed.
        _wakeUpMuteKnown = false;
      }),
    );
  }

  /// Foreground truth for gating client-side effects (e.g. read receipts).
  /// False while the passcode lock is up ([lockUp]), whatever the lifecycle
  /// last said: a connect or a cold start resets [_clientVisible] to true
  /// long before anyone has entered the code.
  bool get isClientVisible => _clientVisible && !_lockIsUp;

  bool get _lockIsUp => _lockUp?.call() ?? false;

  bool Function()? _lockUp;

  bool Function()? get lockUp => _lockUp;

  /// A show that was asked for while the lock was up and not yet reported to
  /// [onClientVisible]; the next [setClientVisible]`(true)` (the unlock)
  /// reports it.
  bool _shownUnderLock = false;

  /// Whether the passcode lock covers the app now (locked, or not answered
  /// yet). Set by `MainShell`; null on a device with no shell.
  set lockUp(bool Function()? value) {
    _lockUp = value;
    _shownUnderLock = _clientVisible && _lockIsUp;
  }

  void _resetVisibleOnSessionStart() {
    _clientVisible = true;
    _shownUnderLock = _lockIsUp;
  }

  /// Called from [MainShell] lifecycle / tab visibility. Gates on-device read
  /// receipts, countdowns and the hidden-page card; the server is not told.
  void setClientVisible(bool visible) {
    // Also when it changes nothing here: an app that was left before its first
    // connect reads as visible (see [isClientVisible]) and got a card since.
    if (visible) _cardMayStand = true;
    if (_clientVisible == visible && !(visible && _shownUnderLock)) return;
    _clientVisible = visible;
    final underLock = _lockIsUp;
    _shownUnderLock = visible && underLock;
    if (visible && !underLock) _hiddenArrivals.clear();
    _postActiveConversationToSw();
    if (visible) {
      if (!underLock) onClientVisible?.call();
      _takeCardIfAllRead();
    } else {
      // The wake-up handler only matters once the app is out of sight, and a
      // request sent since the last notify changed the answer without one.
      _syncWakeUpMute();
    }
  }

  /// Box messages that reached this page per chat since it was last
  /// visible: the count a hidden app's card shows when the chat's own unread
  /// is not counting (the open chat's never is).
  final Map<int, int> _hiddenArrivals = {};

  /// Whether notifications for [conversationId] are muted now. A shown chat
  /// answers from its row (a setting whose store write is still queued); a
  /// chat deleted on this device has no row, yet its record keeps the mute
  /// and its next message is told before the chat shows again (issue #274).
  bool isChatMuted(int conversationId) {
    final shown = getConversationById(conversationId);
    if (shown != null) return shown.isNotificationMuted;
    final settings = _store?.all
        .where((r) => r.chatId == conversationId)
        .firstOrNull
        ?.settings;
    if (settings == null || !settings.muted) return false;
    final until = settings.mutedUntil;
    return until == null || until.isAfter(DateTime.now());
  }

  /// What stands typed and not sent in the message box of each chat.
  final ComposerTexts _typed = ComposerTexts();

  /// What the message box of [conversationId] shows: the words of the edit that
  /// runs there ([editedIn]), else the chat's own text.
  String typedText(int conversationId) => _typed.of(conversationId);

  /// The message that is edited in the message box of [conversationId].
  MessageModel? editedIn(int conversationId) => _typed.editedIn(conversationId);

  /// The message box of [conversationId] holds [text] now. Told to nobody:
  /// only that box shows it.
  void keepTypedText(int conversationId, String text) =>
      _typed.keep(conversationId, text);

  /// [text] was taken out of the box of [conversationId] for a send that did
  /// not happen: it stands there again, before what was typed since.
  void giveBackTypedText(int conversationId, String text) {
    _typed.giveBack(conversationId, text);
    notifyListeners();
  }

  /// The chat [conversationId] is cleared, what stood typed in it too.
  void dropTypedText(int conversationId) {
    if (_typed.drop(conversationId)) notifyListeners();
  }

  /// [message] is edited in the message box of its chat until it is sent or
  /// given up ([endEdit]), or gone ([messageGone], [messagesRanOut]).
  void beginEdit(MessageModel message) {
    if (_typed.beginEdit(message)) notifyListeners();
  }

  void endEdit(int conversationId) {
    if (_typed.endEdit(conversationId)) notifyListeners();
  }

  /// The edit in the chat of [row] is on its way, until [editSettled].
  void editSent(MessageModel row) {
    _typed.editSent(row);
    notifyListeners();
  }

  /// The edit of [row] is over. One nobody took, to [tryAgain], stands in its
  /// message box again, unless something new stands there.
  void editSettled(MessageModel row, {required bool tryAgain}) {
    if (_typed.editSettled(row, tryAgain: tryAgain)) notifyListeners();
  }

  /// A box message for [conversationId] reached this page while it is
  /// HIDDEN (owner decision 76): the socket is still alive, so the box sent
  /// no push, and nothing else would tell the user. Asks the push SW — the
  /// single tray writer — for a card titled "Umbra" (decision 78) tagged
  /// like the old path's, so a read or a sweep clears it. A muted chat gets
  /// none. No effect off web (the native app is woken by FCM) and none while
  /// visible (decision 80: badge only).
  void postHiddenArrivalCard(int conversationId) {
    if (isClientVisible) return;
    if (isChatMuted(conversationId)) return;
    final arrived = (_hiddenArrivals[conversationId] ?? 0) + 1;
    _hiddenArrivals[conversationId] = arrived;
    final unread = getUnreadCount(conversationId);
    unawaited(
      _pushSwChannel.postMessage({
        'type': 'local-card',
        'conversationId': conversationId,
        'count': arrived > unread ? arrived : unread,
      }),
    );
  }

  /// Told when the app becomes visible again (`MessagingProvider`: the chat
  /// on screen is read then).
  void Function()? onClientVisible;

  /// The phone's one message card names no chat, so it goes when NOTHING is
  /// unread any more, as this list counts it, and not before the box has
  /// brought all it held: until then the message it told of may still be on
  /// its way (`BoxSession.caughtUp`, null while there is no line). Not set
  /// where no card is ever posted.
  bool? Function()? boxCaughtUp;

  /// Takes that card away (`MessagingProvider`). Told once after each start
  /// and each return to the app: while it is looked at, no card is posted.
  void Function()? onAllRead;

  /// Since the last start or return [onAllRead] was not told.
  bool _cardMayStand = true;

  /// Asks the box again, second by second: it does not say when it has
  /// brought everything. Also once the app is left: who reads and goes at once
  /// has read all the same. It ends without a line and after [_kCardAsks];
  /// the next change of the list, return or connection begins anew.
  Timer? _cardTimer;
  static const int _kCardAsks = 30;

  /// This session's stored unread messages are counted.
  void unreadIsCounted() {
    _storedUnreadCounted = true;
    _takeCardIfAllRead();
  }

  /// The box is connected (again): what it held comes now.
  void boxConnected() => _takeCardIfAllRead();

  void _takeCardIfAllRead([int asks = _kCardAsks]) {
    _cardTimer?.cancel();
    _cardTimer = null;
    if (!_cardMayStand ||
        !_storedUnreadCounted ||
        // What came for the chat on screen while nobody looked is not counted
        // in [_unread].
        _hiddenArrivals.isNotEmpty ||
        _unread.values.any((ids) => ids.isNotEmpty)) {
      return;
    }
    final caughtUp = boxCaughtUp?.call();
    if (caughtUp == null) return;
    if (caughtUp) {
      _cardMayStand = false;
      onAllRead?.call();
    } else if (asks > 1) {
      _cardTimer = Timer(
        const Duration(seconds: 1),
        () => _takeCardIfAllRead(asks - 1),
      );
    }
  }

  /// Re-posts the open chat to the push SW without changing state: a worker
  /// the browser restarted holds none, so a resume or a reconnect says it
  /// again.
  void repostActiveConversationToSw() => _postActiveConversationToSw();

  /// Defense-in-depth for the PWA: tell the push SW which chat is open so it
  /// suppresses a banner for a conversation the user is already viewing, even
  /// if the server-side skip races a socket reconnect. Backgrounded → null so
  /// notifications still show. Device-local: the SERVER is never told which
  /// chat is open (metadata privacy PR0.2) — only whether the app is visible.
  void _postActiveConversationToSw() {
    _pushSwChannel.postMessage({
      'type': 'active-conversation',
      'conversationId': isClientVisible ? _activeConversationId : null,
    }).ignore();
  }

  // ---------- Public Getters ----------

  List<ConversationModel> get conversations => _conversations;

  /// Conversations sorted by newest message first (for list display).
  List<ConversationModel> get sortedConversations {
    final list = List<ConversationModel>.from(_conversations);
    list.sort((a, b) {
      final aTime = rowTimeOf(a.id) ?? a.createdAt;
      final bTime = rowTimeOf(b.id) ?? b.createdAt;
      return bTime.compareTo(aTime);
    });
    return list;
  }

  /// When the chat's row last heard something: the later of its last message
  /// and a held frame's arrival; null when it has neither. While the newest
  /// message left is looked up, the one that went still counts: the row stays
  /// in its place and moves once, with the answer. So does one that is not
  /// shown yet ([lastMessagesWait]).
  DateTime? rowTimeOf(int conversationId) {
    final message =
        _lastMessages[conversationId]?.createdAt ??
        _lastSought[conversationId]?.at;
    final held = _heldArrivals[conversationId];
    if (message == null) return held;
    if (held == null) return message;
    return held.isAfter(message) ? held : message;
  }

  /// When the newest held frame of [conversationId] arrived, or null.
  DateTime? heldArrivalOf(int conversationId) => _heldArrivals[conversationId];

  /// A held frame of [conversationId] that arrived at [receivedAt] was
  /// offered (first or again): the row's time moves forward to it.
  void noteHeldArrival(int conversationId, DateTime receivedAt) {
    final held = _heldArrivals[conversationId];
    if (held != null && !receivedAt.isAfter(held)) return;
    _heldArrivals[conversationId] = receivedAt;
    notifyListeners();
  }

  int? get activeConversationId => _activeConversationId;
  int? get currentUserId => _currentUserId;
  Map<int, MessageModel> get lastMessages => _lastMessages;
  int? get pendingOpenConversationId => _pendingOpenConversationId;
  int? get pendingNotificationConversationId =>
      _pendingNotificationConversationId;

  /// Whether the contact store was read this session (a closed or absent
  /// store counts: there is nothing to wait for). The chat-list skeleton, the
  /// notification-tap navigation and the unread badge flush read this.
  bool get hasLoadedConversations => _hydrated;

  Map<int, int> get unreadCounts => {
    for (final MapEntry(key: chat, value: ids) in _unread.entries)
      chat: ids.length,
  };

  int getUnreadCount(int conversationId) =>
      _unread[conversationId]?.length ?? 0;

  /// Returns conversation by id, or null if not found.
  ConversationModel? getConversationById(int id) =>
      _conversations.where((c) => c.id == id).firstOrNull;

  /// Returns the disappearing timer for the active conversation, or null.
  int? get conversationDisappearingTimer {
    if (_activeConversationId == null) return null;
    final conv = _conversations
        .where((c) => c.id == _activeConversationId)
        .firstOrNull;
    return conv?.disappearingTimer;
  }

  // ---------- Consume Patterns ----------

  /// Returns and clears pending open conversation ID. Used by screens to navigate.
  int? consumePendingOpen() {
    final id = _pendingOpenConversationId;
    _pendingOpenConversationId = null;
    return id;
  }

  /// Queue navigation from Android notification tap / FCM open — [MainShell] consumes.
  void requestNavigateToConversationFromNotification(int conversationId) {
    if (_pendingNotificationConversationId == conversationId) return;
    _pendingNotificationConversationId = conversationId;
    notifyListeners();
  }

  int? consumePendingNotificationConversationId() {
    final id = _pendingNotificationConversationId;
    _pendingNotificationConversationId = null;
    return id;
  }

  // ---------- Conversation Helpers ----------

  String getOtherUserUsername(ConversationModel conv) =>
      conv_helpers.getOtherUserUsername(conv, _currentUserId);

  int getOtherUserId(ConversationModel conv) =>
      conv_helpers.getOtherUserId(conv, _currentUserId);

  UserModel? getOtherUser(ConversationModel conv) =>
      conv_helpers.getOtherUser(conv, _currentUserId);

  /// The E2E pin register of each chat this session wrote or read (item 4,
  /// E19f); the contact record holds it across launches.
  final Map<int, BoxPin> _boxPins = {};

  /// The message each E2E pin shows — THIS device's copy, found by the
  /// messaging side ([applyBoxPin]) — kept over every rebuild of the list.
  final Map<int, MessageModel> _boxPinShown = {};

  /// The pin each chat showed BEFORE an optimistic pin or unpin overwrote it,
  /// so a box action that did not go out ([revertOptimisticPin]) puts it back.
  /// `null` is a real entry, meaning "this chat was UNPINNED before" — which
  /// is why the map is consulted with `containsKey` and never with a null
  /// check.
  final Map<int, ({int? messageId, MessageModel? preview})> _prePinState = {};

  /// [conversationId]'s E2E pin register: this session's, else the one the
  /// peer's contact record kept. Null = never written.
  BoxPin? boxPinOf(int conversationId) {
    final held = _boxPins[conversationId];
    if (held != null) return held;
    final conv = getConversationById(conversationId);
    if (conv == null) return null;
    return _store?.byUserId(getOtherUserId(conv))?.settings.boxPin;
  }

  /// Sets [conversationId]'s E2E pin register to [pin] (the caller decided
  /// it wins, [BoxPin.supersedes]) and keeps it on the contact record. A pin
  /// shows [shown]; an unpin takes an E2E pin off the banner. Settles any
  /// optimistic pin of this chat.
  void applyBoxPin(int conversationId, BoxPin pin, {MessageModel? shown}) {
    _boxPins[conversationId] = pin;
    _prePinState.remove(conversationId);
    final show = pin.pinned ? shown : null;
    if (show != null) {
      _boxPinShown[conversationId] = show;
    } else {
      _boxPinShown.remove(conversationId);
    }
    final index = _conversations.indexWhere((c) => c.id == conversationId);
    if (index != -1) {
      final conv = _conversations[index];
      final shownId = conv.pinnedMessageId;
      if (show != null) {
        _conversations[index] = conv.copyWith(
          pinnedMessageId: show.id,
          pinnedMessagePreview: show,
        );
      } else if (shownId != null && isLocalMessageId(shownId)) {
        _conversations[index] = conv.copyWith(
          clearPinnedMessageId: true,
          clearPinnedMessagePreview: true,
        );
      }
    }
    _storeSettings(conversationId, (s) => s.copyWith(boxPin: pin));
    notifyListeners();
  }

  ConversationModel _withBoxPinShown(ConversationModel conv) {
    final shown = _boxPinShown[conv.id];
    if (shown == null || !(_boxPins[conv.id]?.pinned ?? false)) return conv;
    return conv.copyWith(
      pinnedMessageId: shown.id,
      pinnedMessagePreview: shown,
    );
  }

  /// Optimistic pin preview from the open chat row (keeps pinner plaintext for own E2E).
  void setPinnedPreviewOptimistic(
    int conversationId,
    int messageId,
    MessageModel localPreview,
  ) {
    final index = _conversations.indexWhere((c) => c.id == conversationId);
    if (index == -1) return;
    final oldConv = _conversations[index];
    // Snapshot BEFORE the overwrite, and only for the first unsettled pin of a
    // conversation: a second optimistic pin before the first settles must not
    // replace the snapshot with the first pin's own (optimistic) state, or the
    // revert would restore a pin that never went out either.
    _prePinState.putIfAbsent(
      conversationId,
      () => (
        messageId: oldConv.pinnedMessageId,
        preview: oldConv.pinnedMessagePreview,
      ),
    );
    _conversations[index] = oldConv.copyWith(
      pinnedMessageId: messageId,
      pinnedMessagePreview: localPreview,
    );
    notifyListeners();
  }

  /// Takes an E2E pin off the banner before its unpin was sent, keeping
  /// what it showed for [revertOptimisticPin].
  void setUnpinnedOptimistic(int conversationId) {
    final index = _conversations.indexWhere((c) => c.id == conversationId);
    if (index == -1) return;
    final conv = _conversations[index];
    _prePinState.putIfAbsent(
      conversationId,
      () => (
        messageId: conv.pinnedMessageId,
        preview: conv.pinnedMessagePreview,
      ),
    );
    _conversations[index] = conv.copyWith(
      clearPinnedMessageId: true,
      clearPinnedMessagePreview: true,
    );
    notifyListeners();
  }

  /// The pin or unpin did not go out: restore what the optimistic apply
  /// overwrote. With no snapshot there is nothing to undo — an authoritative
  /// [applyBoxPin] already settled it.
  void revertOptimisticPin(int conversationId) {
    final restored = _prePinState.remove(conversationId);
    if (restored == null) return;
    final index = _conversations.indexWhere((c) => c.id == conversationId);
    if (index != -1) {
      _conversations[index] = _conversations[index].copyWith(
        pinnedMessageId: restored.messageId,
        clearPinnedMessageId: restored.messageId == null,
        pinnedMessagePreview: restored.preview,
        clearPinnedMessagePreview: restored.preview == null,
      );
    }
    notifyListeners();
  }

  // ---------- Action Methods ----------

  /// Opens the chat with friend [recipientId]: it shows again if it was
  /// deleted on this device, and [consumePendingOpen] names it. A record that
  /// is no friend, or has no chat, opens nothing.
  void startConversation(int recipientId) {
    final record = _store?.byUserId(recipientId);
    if (record == null || record.state != ContactState.friend) return;
    final id = record.chatId;
    if (id == null) return;
    revealChat(id);
    final self = _store?.self;
    if (self != null && !_conversations.any((c) => c.id == id)) {
      _conversations = [
        ..._conversations,
        _withBoxPinShown(_chatOf(record, self)),
      ];
    }
    _pendingOpenConversationId = id;
    notifyListeners();
  }

  /// Chats [deleteConversation] removed whose hide write has not ended.
  final Set<int> _hiding = {};

  /// Removes the chat locally immediately: this device's row and history go,
  /// the friendship stays, and the row is kept out of the list
  /// ([ContactSettings.chatHidden]) until it is revealed ([revealChat]).
  ///
  /// Swipe [Dismissible] must remove the row from the list in the same frame as
  /// [onDismissed]; otherwise the tile stays in the tree while the dismiss
  /// animation completes and the widget can rebuild with a stuck red background.
  void deleteConversation(int conversationId) {
    // Until the hide is written the store still lists the chat, so a rebuild
    // in that window must not bring it back as an empty row.
    _hiding.add(conversationId);
    _storeSettings(
      conversationId,
      (s) => s.copyWith(chatHidden: true),
      onSettled: () => _hiding.remove(conversationId),
      // Not kept: the chat is not hidden after all, so it shows again.
      onRefused: refreshChats,
    );
    // The chat comes back with its next message, and counts from that one.
    markHeldSeen(conversationId);
    _removeConversationById(conversationId);
    notifyListeners();
  }

  /// A local chat's timer was set here at `at` (slice (f), E15k): the
  /// peer's devices and our siblings are told over the box. Wired by the
  /// box layer.
  void Function(int peerUserId, int? seconds, DateTime at)?
  onLocalChatTimerChanged;

  /// Sets the chat's disappearing timer: shown at once, kept on the contact
  /// record with the time it was set (E15k's `timerAt`), and — when the box
  /// carries the friend (`ContactRecord.onBoxRoute`) — told to the friend's
  /// devices and our siblings by [onLocalChatTimerChanged]. The server is never
  /// told (decision 126's step 5 cutover).
  void setDisappearingTimer(int conversationId, int? timer) {
    final index = _conversations.indexWhere((c) => c.id == conversationId);
    if (index == -1) return;
    final peer = getOtherUserId(_conversations[index]);
    _conversations[index] = _conversations[index].copyWith(
      disappearingTimer: timer,
      clearDisappearingTimer: timer == null,
    );
    notifyListeners();
    final at = DateTime.now().toUtc();
    _storeSettings(
      conversationId,
      (s) => s.copyWith(
        disappearingTimer: timer,
        clearDisappearingTimer: timer == null,
        timerAt: at,
      ),
    );
    if (_store?.byUserId(peer)?.onBoxRoute ?? false) {
      onLocalChatTimerChanged?.call(peer, timer, at);
    }
  }

  /// The timer of the chat with [peerUserId] as another device set it at
  /// [at] — the friend, or a sibling of ours (E15k): taken only when newer
  /// than the one held, decided on the stored record, so every device ends
  /// on the latest write. Any chat the box carries (decision 107), keyed by
  /// the record's chat id.
  Future<void> applyLocalChatTimer(
    int peerUserId,
    int? seconds,
    DateTime at,
  ) async {
    final store = _store;
    if (store == null) return;
    int? chat;
    await store.update(peerUserId, (record) {
      final held = record?.settings.timerAt;
      if (record == null ||
          !record.onBoxRoute ||
          (held != null && !at.isAfter(held))) {
        return null;
      }
      chat = record.chatId;
      return record.copyWith(
        settings: record.settings.copyWith(
          disappearingTimer: seconds,
          clearDisappearingTimer: seconds == null,
          timerAt: at,
        ),
      );
    });
    if (chat == null) return;
    final index = _conversations.indexWhere((c) => c.id == chat);
    if (index == -1) return;
    _conversations[index] = _conversations[index].copyWith(
      disappearingTimer: seconds,
      clearDisappearingTimer: seconds == null,
    );
    notifyListeners();
  }

  /// A chat mutes on this device only (owner decision 52, E15k), for the
  /// durations the sheet offers (`1h`, `8h`, `1w`, `off`; anything else is
  /// until further notice).
  void setConversationMute(int conversationId, String duration) {
    final span = switch (duration) {
      '1h' => const Duration(hours: 1),
      '8h' => const Duration(hours: 8),
      '1w' => const Duration(days: 7),
      _ => null,
    };
    _applyMute(
      conversationId,
      muted: duration != 'off',
      mutedUntil: span == null ? null : DateTime.now().add(span),
    );
  }

  void _applyMute(
    int conversationId, {
    required bool muted,
    required DateTime? mutedUntil,
  }) {
    final index = _conversations.indexWhere((c) => c.id == conversationId);
    if (index == -1) return;
    final old = _conversations[index];
    _conversations[index] = old.copyWith(
      muted: muted,
      mutedUntil: mutedUntil,
      clearMutedUntil: mutedUntil == null,
    );
    _storeSettings(
      conversationId,
      (s) => s.copyWith(
        muted: muted,
        mutedUntil: mutedUntil,
        clearMutedUntil: mutedUntil == null,
      ),
      // Not kept: the row goes back to what it showed, unless a later mute
      // already replaced this one.
      onRefused: () {
        final at = _conversations.indexWhere((c) => c.id == conversationId);
        if (at == -1) return;
        final row = _conversations[at];
        if (row.muted != muted || row.mutedUntil != mutedUntil) return;
        _conversations[at] = row.copyWith(
          muted: old.muted,
          mutedUntil: old.mutedUntil,
          clearMutedUntil: old.mutedUntil == null,
        );
        notifyListeners();
      },
    );
    notifyListeners();
  }

  /// Sets active conversation ID and clears unread count.
  ///
  /// [notify] defaults to true. Pass `notify: false` when called from
  /// [Widget.initState] (e.g. [ChatDetailScreen]) and call
  /// [notifyActiveConversationChanged] in a post-frame callback — synchronous
  /// [notifyListeners] during build throws and can race [messageHistory].
  void openConversation(int? conversationId, {bool notify = true}) {
    _activeConversationId = conversationId;
    _unread.remove(conversationId);
    _postActiveConversationToSw();
    if (notify) {
      notifyListeners();
    }
  }

  /// Rebuilds UI after [openConversation] with `notify: false` (active id already set).
  void notifyActiveConversationChanged() {
    notifyListeners();
  }

  /// Sets active conversation without fetching messages. Use when ChatDetailScreen
  /// will call openConversation (avoids double getMessages on desktop).
  void setActiveConversation(int conversationId) {
    _activeConversationId = conversationId;
    _unread.remove(conversationId);
    notifyListeners();
    _postActiveConversationToSw();
  }

  /// Clears the active conversation.
  ///
  /// [notify] defaults to true. Pass `notify: false` from [Widget.dispose] and call
  /// [notifyActiveConversationChanged] in a post-frame callback (same pattern as
  /// [openConversation]).
  void closeConversation({bool notify = true}) {
    _activeConversationId = null;
    _postActiveConversationToSw();
    if (notify) {
      notifyListeners();
    }
  }

  // ---------- Inter-Provider Interface ----------

  /// Set the current user ID (called during connect).
  void setCurrentUserId(int userId) {
    _currentUserId = userId;
  }

  /// Remove the chat with a user (called by FriendsProvider on unfriend/block).
  ///
  /// Returns the ids of the conversations actually removed. This provider does
  /// not own message state, and the decrypted plaintext for those messages has
  /// to be destroyed by whoever does — so the caller needs to know which
  /// conversations went away, not just that some did.
  Set<int> removeConversationsForUser(int userId) {
    final removed = {
      for (final c in _conversations)
        if (c.userOne.id == userId || c.userTwo.id == userId) c.id,
    }..forEach(_removeConversationById);
    notifyListeners();
    return removed;
  }

  /// Update the last message for a conversation (called by MessagingProvider).
  void updateLastMessage(int conversationId, MessageModel? message) {
    _lastSought.remove(conversationId);
    if (message != null) {
      _lastMessages[conversationId] = message;
    } else {
      _lastMessages.remove(conversationId);
    }
    notifyListeners();
  }

  /// The chat shows no last message, and the newest one left is being looked
  /// up in the store; the answer comes with this question by
  /// [offerLastMessage].
  Object seekLastMessage(int conversationId) {
    final went = _lastMessages.remove(conversationId);
    final question = _LastSought(went?.createdAt);
    _lastSought[conversationId] = question;
    notifyListeners();
    return question;
  }

  /// The store's answer to [question], unless it comes too late: [message] is
  /// the newest one left in chat [conversationId], null when none is. A
  /// catch-up does not end a question, so a newer message of one stays.
  void offerLastMessage(
    Object question,
    int conversationId,
    MessageModel? message,
  ) {
    if (!identical(_lastSought[conversationId], question)) return;
    _lastSought.remove(conversationId);
    if (message == null) {
      notifyListeners();
    } else {
      applyNewerLastMessages({conversationId: message});
    }
  }

  /// The last message of each chat of [sentAt] is stored here but not to be
  /// shown yet (#456): the row takes the place of its time, without words. The
  /// chats of an earlier call wait no more.
  void lastMessagesWait(Map<int, DateTime> sentAt) {
    final before = _lastSought.length;
    _lastSought.removeWhere((_, sought) => sought.waits);
    if (sentAt.isEmpty && _lastSought.length == before) return;
    for (final MapEntry(key: chat, value: at) in sentAt.entries) {
      _lastSought[chat] = _LastSought(at, waits: true);
    }
    notifyListeners();
  }

  /// This device's stored plaintext was wiped: everything here that copies it
  /// goes — the last-message previews, the pinned-message previews and the
  /// unread counts of the wiped chats.
  void onLocalHistoryWiped() {
    _lastMessages.clear();
    _lastSought.clear();
    _boxPinShown.clear();
    _prePinState.clear();
    _typed.clear();
    _takeUnread((_, _, unread) => !unread.held);
    _conversations = [
      for (final c in _conversations)
        c.pinnedMessageId == null && c.pinnedMessagePreview == null
            ? c
            : c.copyWith(
                clearPinnedMessageId: true,
                clearPinnedMessagePreview: true,
              ),
    ];
    notifyListeners();
  }

  /// Each of [rows] (chat id → a message) becomes its chat's last message
  /// unless the one held is as new or newer: the box messages a launch
  /// finds stored, which no server snapshot names (decision 14).
  void applyNewerLastMessages(Map<int, MessageModel> rows) {
    var changed = false;
    for (final MapEntry(key: id, value: row) in rows.entries) {
      final held = _lastMessages[id];
      if (held != null && !row.createdAt.isAfter(held.createdAt)) continue;
      _lastMessages[id] = row;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  /// [message] arrived in a chat that is not on screen. One that was counted
  /// while its frame was held counts on, as a stored one now.
  void countUnread(MessageModel message) {
    if (_countStored(message)) notifyListeners();
  }

  bool _countStored(MessageModel message) {
    final ids = _unread[message.conversationId] ??= {};
    final before = ids.length;
    ids[message.id] = (held: false, until: messageExpiryDeadline(message));
    return ids.length != before;
  }

  /// The frame [localId] of [conversationId] waits for a key the person has
  /// not confirmed (decision 161). What it is cannot be told before it is
  /// read; one that is no message stops counting then ([_frameFinished]).
  void countHeldUnread(int conversationId, int localId) {
    if (_countHeld(conversationId, localId)) notifyListeners();
  }

  bool _countHeld(int conversationId, int localId) {
    final ids = _unread[conversationId] ??= {};
    final before = ids.length;
    ids.putIfAbsent(localId, () => (held: true, until: null));
    return ids.length != before;
  }

  /// The app is finished with the frame [localId]: read, or refused for good.
  /// A message was counted as a stored one before this.
  void _frameFinished(int localId) =>
      _dropUnread((_, id, unread) => id == localId && unread.held);

  /// Message [localId] is gone from this device: it counts no longer, and an
  /// edit of it is over.
  void messageGone(int localId) => _messagesGone(
    unread: (_, id, _) => id == localId,
    edited: (message) => message.id == localId,
  );

  /// The same for all that ran out by [now].
  void messagesRanOut(DateTime now) => _messagesGone(
    unread: (_, _, unread) => unread.until?.isBefore(now) ?? false,
    edited: (message) => isMessageExpired(message, now),
  );

  void _messagesGone({
    required bool Function(int chat, int id, _Unread unread) unread,
    required bool Function(MessageModel message) edited,
  }) {
    final counted = _takeUnread(unread);
    if (_typed.messagesGone(edited) || counted) notifyListeners();
  }

  /// The stored messages of [conversationId] are gone from this device; what
  /// waits for a key is not.
  void dropStoredUnread(int conversationId) => _dropUnread(
    (chat, _, unread) => chat == conversationId && !unread.held,
  );

  void _dropUnread(bool Function(int chat, int id, _Unread unread) gone) {
    if (_takeUnread(gone)) notifyListeners();
  }

  /// Every way an unread message stops counting but the opening of its chat
  /// and the end of the chat itself. Whether one did.
  bool _takeUnread(bool Function(int chat, int id, _Unread unread) gone) {
    var changed = false;
    _unread.removeWhere((chat, ids) {
      final before = ids.length;
      ids.removeWhere((id, unread) => gone(chat, id, unread));
      changed |= ids.length != before;
      return ids.isEmpty;
    });
    return changed;
  }

  /// Claims this session's stored-row pass: true once until a fresh
  /// connect or [clearAll] (decision 73). A reconnect keeps the state it
  /// built, so re-reading every record then is pure cost.
  bool claimStoredBoxPass() {
    if (_storedBoxPassClaimed) return false;
    return _storedBoxPassClaimed = true;
  }

  /// Whether that pass was claimed already ([claimStoredBoxPass]).
  bool get storedBoxPassClaimed => _storedBoxPassClaimed;

  /// The stored peer messages [rows] were not shown here yet (decision 73, at
  /// the session's first E2E ready, and after a catch-up): each one not
  /// counted yet adds to its chat's badge. Never the chat on screen, nor a
  /// chat deleted here (it comes back with its next message).
  void seedUnread(Iterable<MessageModel> rows) {
    final mayCount = <int, bool>{};
    var changed = false;
    for (final row in rows) {
      final chat = row.conversationId;
      if (!(mayCount[chat] ??= _mayCount(chat))) continue;
      if (_countStored(row)) changed = true;
    }
    if (changed) notifyListeners();
  }

  /// Chat [conversationId] is on screen, or was deleted here: the frames held
  /// for it so far count no more after a restart
  /// ([ContactStoreInbox.markHeldSeen]).
  void markHeldSeen(int conversationId) {
    final store = _store;
    if (store == null) return;
    for (final record in store.all) {
      if (record.chatId == conversationId) {
        unawaited(store.markHeldSeen(record.userId));
      }
    }
  }

  /// The frames that still wait for a friend's new key and were told once
  /// (decision 161) count again after a restart, from the journal, unless
  /// their chat was on screen since or was deleted here.
  void seedHeldUnread() {
    final store = _store;
    if (store == null) return;
    var changed = false;
    for (final entry in store.pendingInbox) {
      if (!entry.heldAnnounced || entry.heldSeen) continue;
      final friend = store.byUserId(entry.peerUserId);
      final chat = friend?.chatId;
      if (friend?.state != ContactState.friend || chat == null) continue;
      if (_mayCount(chat) && _countHeld(chat, entry.localId)) changed = true;
    }
    if (changed) notifyListeners();
  }

  bool _mayCount(int conversationId) =>
      conversationId != _activeConversationId &&
      !_hiddenLocalChat(conversationId);

  bool _hiddenLocalChat(int conversationId) =>
      _store?.all.any(
        (r) => r.chatId == conversationId && r.settings.chatHidden,
      ) ??
      false;

  /// The chats whose last message has run out at [now].
  List<int> chatsWithExpiredLast(DateTime now) => [
    for (final MapEntry(:key, :value) in _lastMessages.entries)
      if (isMessageExpired(value, now)) key,
  ];

  // ---------- Lifecycle ----------

  /// Called on socket connect. Fresh: clear all; reconnect: preserve (NO FLICKER).
  void onConnect(bool isReconnect) {
    if (!isReconnect) {
      _conversations = [];
      _activeConversationId = null;
      _lastMessages.clear();
      _lastSought.clear();
      _heldArrivals.clear();
      _unread.clear();
      _hiddenArrivals.clear();
      _typed.clear();
      _storedBoxPassClaimed = false;
      _storedUnreadCounted = false;
      _cardMayStand = true;
      _boxPins.clear();
      _boxPinShown.clear();
      _prePinState.clear();
      _pendingOpenConversationId = null;
      _pendingNotificationConversationId = null;
      _resetVisibleOnSessionStart();
      _hydrated = false;
    } else {
      // Reconnect (same user): keep conversations and active chat to avoid flicker.
      _pendingOpenConversationId = null;
    }
    notifyListeners();
    _postActiveConversationToSw();
  }

  /// Full reset — called on logout or user switch.
  void clearAll() {
    _conversations = [];
    _activeConversationId = null;
    _currentUserId = null;
    _lastMessages.clear();
    _lastSought.clear();
    _heldArrivals.clear();
    _unread.clear();
    _hiddenArrivals.clear();
    _typed.clear();
    _storedBoxPassClaimed = false;
    _storedUnreadCounted = false;
    _cardMayStand = true;
    _boxPins.clear();
    _boxPinShown.clear();
    _prePinState.clear();
    _pendingOpenConversationId = null;
    _pendingNotificationConversationId = null;
    _resetVisibleOnSessionStart();
    _hydrated = false;
    // Clear all push notifications on logout.
    _notificationCleaner.sweepNotificationsKeepUnread(const {}, 0);
    // No account, no chats: the next account's wake-ups are not silenced by
    // this one's mutes.
    _writeWakeUpMute(null);
    notifyListeners();
    _postActiveConversationToSw();
  }

  // ---------- Private Helpers ----------

  /// The chat's row goes, and with it every text kept for it here: the chat
  /// has the same id when it comes back. Its pin register stays
  /// ([boxPinOf]): an older pin that comes late to a chat deleted on this
  /// device must not win.
  void _removeConversationById(int convId) {
    _conversations.removeWhere((c) => c.id == convId);
    _lastMessages.remove(convId);
    _lastSought.remove(convId);
    _heldArrivals.remove(convId);
    _unread.remove(convId);
    _typed.drop(convId);
    _boxPinShown.remove(convId);
    _prePinState.remove(convId);
    if (_activeConversationId == convId) {
      _activeConversationId = null;
    }
    _postActiveConversationToSw();
  }
}

/// The question which message is the newest one left in a chat. [at] is the
/// time of the last message that went, null when there was none; or, when it
/// [waits], of the one that is not to be shown yet.
class _LastSought {
  _LastSought(this.at, {this.waits = false});

  final DateTime? at;
  final bool waits;
}

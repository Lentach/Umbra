import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:provider/provider.dart';
import '../l10n/app_localizations.dart';
import '../providers/auth_provider.dart';
import '../providers/conversations_provider.dart';
import '../providers/messaging_provider.dart';
import '../providers/settings_provider.dart';
import '../services/messaging/box_action_failure.dart';
import '../services/messaging/calm_holds.dart';
import '../services/voice_audio_coordinator.dart';
import '../theme/rpg_theme.dart';
import '../widgets/box_friend_older_app_note.dart';
import '../widgets/calm_hold_line.dart';
import '../widgets/glass/glass_top_bar.dart';
import '../widgets/message/chat_message_bubble.dart';
import '../widgets/input/chat_input_bar.dart';
import '../widgets/input/chat_composer_viewport.dart';
import '../widgets/input/composer_diagnostics_overlay.dart'
    show toggleComposerDiagOverlay;
import '../widgets/message_date_separator.dart';
import '../models/conversation_model.dart';
import '../models/message_model.dart';
import '../models/user_model.dart';
import '../widgets/hex_avatar.dart';
import '../widgets/chat_background_pattern.dart';
import '../widgets/empty_chat_note.dart';
import '../widgets/ping_effect_overlay.dart';
import '../widgets/top_snackbar.dart';
import '../widgets/message/pinned_message_banner.dart';
import '../widgets/message/message_context_menu_overlay.dart';
import '../utils/scroll_to_message_helper.dart';
import '../utils/chat_auto_scroll.dart';
import '../utils/pinned_banner_visibility.dart';
import '../utils/reply_preview_helper.dart';
import '../utils/chat_resume_reassert.dart';
import '../utils/close_own_route.dart';
import '../utils/ping_sound.dart';
import '../utils/web_keyboard_inset.dart';
import '../providers/encryption_provider.dart';
import '../widgets/peer_identity_changed_row.dart';
import '../services/notification_cleaner_stub.dart'
    if (dart.library.html) '../services/notification_cleaner_web.dart';
import '../utils/instant_opaque_route.dart';
import 'user_card_screen.dart';

part 'chat_detail/header.dart';
part 'chat_detail/scroll.dart';

class ChatDetailScreen extends StatefulWidget {
  final int conversationId;
  final bool isEmbedded;

  /// Replaces the platform notification cleaner's close (tests only).
  @visibleForTesting
  final Future<void> Function(int conversationId, {required int newUnreadTotal})?
  closeNotification;

  const ChatDetailScreen({
    super.key,
    required this.conversationId,
    this.isEmbedded = false,
    this.closeNotification,
  });

  @override
  State<ChatDetailScreen> createState() => _ChatDetailScreenState();
}

class _ChatDetailScreenState extends State<ChatDetailScreen>
    with WidgetsBindingObserver {
  /// Cached in [initState] so [dispose] can sync push state without relying on [context].
  late final ConversationsProvider _conversations;
  late final MessagingProvider _messaging;

  /// Box message actions the box did not take (item 4, E19h): said here,
  /// since an edit starts in the composer and the others in overlays.
  StreamSubscription<BoxActionFailure>? _boxActionFailures;
  final _notificationCleaner = createNotificationCleaner();

  /// One pending [_scheduleTakeBackActiveChat] callback at a time.
  bool _takeBackScheduled = false;

  final _scrollController = ScrollController();
  final _composerKey = GlobalKey<ChatInputBarState>();
  bool _showScrollToBottomButton = false;
  int _newMessagesCount = 0;
  int _lastMessageCount = 0;
  int _lastLinkPreviewCount = 0;

  /// Messages with a timer are missing here, or were until the build that
  /// first knows all that is kept ([MessagingProvider.timersWaitIn]).
  bool _timersWaited = false;

  /// (lxxxiv): the note instant whose durable eviction this screen already
  /// requested; stops repeated builds from re-requesting it.
  String? _dismissedNoteAt;
  final Set<int> _knownMessageIds = <int>{};
  double _lastKeyboardHeight = 0;
  // Cached so dispose removes the listener from the SAME instance initState
  // added it to, even when a test overrides the shared source between mounts.
  late final KeyboardInsetSource _sharedInset;
  bool _wasNearBottom = true;

  /// After the user drags the list, do not auto-scroll to bottom until they scroll back
  /// (cleared when near bottom in [_onScroll]).
  bool _userHasScrolledChat = false;
  static const double _scrollToBottomThreshold = 80;
  int? _scrollTargetListIndex;
  GlobalKey? _scrollTargetKey;

  /// Names the scroll in flight. A newer call owns the target fields and the
  /// unavailable toast; an older one stands down at its next step instead of
  /// clearing the key the newer call is still waiting on.
  int _scrollGeneration = 0;

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;
    // With reverse:true, pixels=0 is the bottom (newest). Near-bottom = pixels <= threshold.
    final atBottom = pos.pixels <= _scrollToBottomThreshold;
    _wasNearBottom = atBottom;
    if (atBottom) {
      _userHasScrolledChat = false;
    }
    if (_showScrollToBottomButton != !atBottom && mounted) {
      setState(() => _showScrollToBottomButton = !atBottom);
    }
  }

  /// Closes the chat in the provider when this route/widget is torn down without the
  /// AppBar back handler (Android system back, block menu, auto-pop after conv removed).
  /// Skips when another conversation is already active (desktop list switch).
  void _clearActiveConversationIfThisChat() {
    if (_conversations.activeConversationId == widget.conversationId) {
      _conversations.closeConversation(notify: false);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _conversations.notifyActiveConversationChanged();
        // Deferred off the pop's teardown frame so the reverse route
        // transition stays light. Guarded: if anything re-opened a
        // conversation before this frame ended (e.g. the iOS PWA resume
        // reassert), clearing now would wipe its freshly asserted state.
        // isDisposed: the whole app tree can go down in this same frame
        // (hot restart, test teardown) — never notify a dead provider.
        if (!_messaging.isDisposed &&
            _conversations.activeConversationId == null) {
          _messaging.clearMessages();
        }
      });
    }
  }

  /// The rows of THIS screen's chat. The provider's list is the active
  /// chat's, and the active chat can change under a screen that is still
  /// showing: a chat screen never lists another chat's messages. While the
  /// list holds another chat only (the frame after the desktop pane moved
  /// here, or a covered screen), the rows come from this chat's RAM cache.
  List<MessageModel> _ownRows(MessagingProvider messaging) {
    final all = messaging.messages;
    final id = widget.conversationId;
    if (all.every((m) => m.conversationId == id)) return all;
    final own = [
      for (final m in all)
        if (m.conversationId == id) m,
    ];
    return own.isNotEmpty ? own : messaging.cachedMessagesFor(id);
  }

  /// This screen is the one the user sees (a pushed route, on top), yet the
  /// app-wide active chat is another one or none: sends, read receipts and
  /// live rows would follow that id. Take the active slot back after the
  /// frame. Only the top route does this, so a route being replaced or one
  /// covered by another chat never fights the navigation; the desktop pane
  /// (embedded) follows the active id instead and never calls this.
  void _scheduleTakeBackActiveChat() {
    if (_takeBackScheduled) return;
    _takeBackScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _takeBackScheduled = false;
      if (!mounted || widget.isEmbedded) return;
      if (!(ModalRoute.of(context)?.isCurrent ?? false)) return;
      final id = widget.conversationId;
      if (_conversations.activeConversationId == id) return;
      if (_conversations.getConversationById(id) == null) return;
      reassertOpenConversationOnResume(_conversations, _messaging, id);
      _closeNotification();
    });
  }

  /// Closes the tray card (and fixes the app badge) of the open chat.
  void _closeNotification() {
    if (!mounted) return;
    // Exclude this conversation — opening it reads it, but the local count
    // may not be zeroed yet when this runs, and the badge must not flash
    // the about-to-be-read messages back in.
    final unreadTotal = _conversations.unreadCounts.entries
        .where((e) => e.key != widget.conversationId)
        .fold<int>(0, (sum, e) => sum + e.value);
    (widget.closeNotification ??
        _notificationCleaner.closeNotificationForConversation)(
      widget.conversationId,
      newUnreadTotal: unreadTotal,
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _conversations = context.read<ConversationsProvider>();
    _messaging = context.read<MessagingProvider>();
    _scrollController.addListener(_onScroll);
    _boxActionFailures = _messaging.boxActionFailures.listen(
      _onBoxActionFailed,
    );
    // D3 fix: didChangeMetrics never fires for the iOS WebKit keyboard
    // (Flutter's viewInsets stay 0 there) — the shared visualViewport source
    // is the real keyboard signal, so the keyboard-open autoscroll listens to
    // it too. Inactive (never fires) off iOS web.
    _sharedInset = sharedKeyboardInsetSource();
    _sharedInset.inset.addListener(_onWebKeyboardInsetChanged);
    // Web/iOS: install the Web Audio gesture-unlock now so a ping that lands
    // later (outside any user gesture) can still produce sound. No-op native.
    primePingSound();
    // Active id + push-SW post immediately; listener notify deferred (initState).
    _conversations.openConversation(widget.conversationId, notify: false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _conversations.notifyActiveConversationChanged();
      _messaging.loadCachedMessages(widget.conversationId);
      _messaging.getMessages(widget.conversationId);
      final userId = context.read<AuthProvider>().currentUser?.id;
      if (userId != null) {
        context.read<SettingsProvider>().loadChatBackground(userId);
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _closeNotification());

    // Countdown tick + expiry prune run on [ConversationsScreen] (always mounted in
    // [MainShell] IndexedStack) so we avoid duplicate 1 Hz timers when chat is open.
  }

  @override
  void didUpdateWidget(ChatDetailScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.conversationId != widget.conversationId) {
      _knownMessageIds.clear();
      _lastMessageCount = 0;
      _lastLinkPreviewCount = 0;
      _newMessagesCount = 0;
      _timersWaited = false;
      _userHasScrolledChat = false;
      _dismissedNoteAt = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final convs = context.read<ConversationsProvider>();
        final messaging = context.read<MessagingProvider>();
        messaging.loadCachedMessages(widget.conversationId);
        convs.openConversation(widget.conversationId);
        messaging.getMessages(widget.conversationId);
        _closeNotification();
      });
    }
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!mounted) return;
    dismissMessageContextMenu();
    _handleKeyboardHeightChanged();
  }

  void _onWebKeyboardInsetChanged() {
    if (!mounted) return;
    _handleKeyboardHeightChanged();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // iOS PWA resume can dispose this widget and/or reconnect the socket while
    // the chat is still on screen, which clears the active/pagination conversation
    // ids (dispose → closeConversation + clearMessages) — incoming messages then
    // get dropped by the arriving row's active-id gate (confirmed via E2eDiagLog
    // ADD_TO_STATE appendedToOpenChat:false). Re-assert + reload the open chat on
    // resume so live receive recovers deterministically (no manual reopen needed).
    if (state == AppLifecycleState.resumed && mounted) {
      reassertOpenConversationOnResume(
        _conversations,
        _messaging,
        widget.conversationId,
      );
    }
  }

  @override
  void dispose() {
    VoiceAudioCoordinator.instance.pauseActive();
    dismissMessageContextMenu();
    WidgetsBinding.instance.removeObserver(this);
    _sharedInset.inset.removeListener(_onWebKeyboardInsetChanged);
    _clearActiveConversationIfThisChat();
    _boxActionFailures?.cancel().ignore();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onBoxActionFailed(BoxActionFailure failure) {
    if (!mounted) return;
    final l10n = AppLocalizations.of(context);
    showTopSnackBar(context, switch (failure) {
      BoxActionFailure.pin => l10n.snackbarBoxPinFailed,
      BoxActionFailure.edit => l10n.snackbarBoxEditFailed,
      BoxActionFailure.editTooLate => l10n.snackbarBoxEditTooLate,
      BoxActionFailure.delete => l10n.snackbarBoxDeleteFailed,
      BoxActionFailure.waits => l10n.snackbarBoxActionWaits,
      BoxActionFailure.waitsWhileThere =>
        l10n.snackbarBoxActionWaitsWhileThere,
    });
  }

  /// (lxxxiv): whether a key-change note recorded at [occurredAt] (ISO-8601)
  /// is still the newest thing in conversation [conversationId]: nothing in
  /// the ascending [messages] timeline and no [lastMessageAt] known to the
  /// list is after it. Rows of ANOTHER conversation are ignored — right after
  /// an embedded-pane switch the build still holds the previous chat's list
  /// (`didUpdateWidget` reloads post-frame), and its newer rows must not
  /// evict, let alone durably dismiss, this peer's note. A message stamped at
  /// the SAME instant does not evict. The instant always parses: the writer
  /// is `toIso8601String()` and `_loadKeyChangeNotes` drops anything else at
  /// the boundary, so the null branch is "no evidence of newer", not a
  /// second meaning.
  static bool _isNewestInTimeline(
    String occurredAt,
    List<MessageModel> messages,
    DateTime? lastMessageAt,
    int conversationId,
  ) {
    final at = DateTime.tryParse(occurredAt);
    if (at == null) return true;
    if (lastMessageAt != null && lastMessageAt.isAfter(at)) return false;
    if (messages.isEmpty || messages.last.conversationId != conversationId) {
      return true;
    }
    return !messages.last.createdAt.isAfter(at);
  }

  Widget _buildComposerFooter({required String? olderAppName}) {
    // Always a Column, so the composer keeps its place in the tree when the
    // decision-48 notice comes or goes; the notice mounts instantly (the
    // composer is a no-animation zone).
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (olderAppName != null) BoxFriendOlderAppNote(name: olderAppName),
        ChatInputBar(key: _composerKey, conversationId: widget.conversationId),
      ],
    );
  }

  /// Wraps the message [body] with the ping-effect overlay and the
  /// scroll-to-bottom button, shared by the embedded and non-embedded layouts.
  Widget _buildChatBodyStack(Widget body, MessagingProvider messaging) {
    return Stack(
      children: [
        body,

        // Ping effect overlay
        if (messaging.showPingEffect)
          Positioned.fill(
            child: PingEffectOverlay(
              onComplete: () {
                messaging.clearPingEffect();
              },
            ),
          ),
        if (_showScrollToBottomButton) _buildScrollToBottomButton(),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final messaging = context.watch<MessagingProvider>();
    final convs = context.watch<ConversationsProvider>();
    final auth = context.watch<AuthProvider>();
    final messages = _ownRows(messaging);
    final storedRead = messaging.storedRead(widget.conversationId);
    final recordsOpen =
        context.select<EncryptionProvider, bool>((e) => e.isE2EReady) ||
        messaging.recordsOpen;
    final timersWait = messaging.timersWaitIn(widget.conversationId);
    // Those that waited join in the build that knows the chat whole.
    final joined = _timersWaited && storedRead;
    _timersWaited = timersWait || (_timersWaited && !storedRead);
    final contactName = _getContactName();

    if (messages.isNotEmpty && messages.length != _lastMessageCount) {
      final added = messages.length - _lastMessageCount;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _onNewMessages(messages.length, added, opening: joined);
      });
    }

    // When a link preview arrives, the same message is updated in place (no count change)
    // but the bubble grows; scroll to bottom so the expanded message stays visible.
    final linkPreviewCount = messages
        .where((m) => m.linkPreviewUrl != null)
        .length;
    if (messages.isNotEmpty &&
        !joined &&
        linkPreviewCount > _lastLinkPreviewCount) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() => _lastLinkPreviewCount = linkPreviewCount);
        _scrollToBottom();
      });
    }

    final isDark = RpgTheme.isDark(context);
    final colorScheme = Theme.of(context).colorScheme;
    final messagesAreaBg = FireplaceColors.of(context).messagesAreaBg;
    final mutedColor = isDark
        ? RpgTheme.mutedDark
        : RpgTheme.textSecondaryLight;
    final otherUser = _getOtherUser();
    // Rebuilds when the peer's identity-change warning appears or clears
    // (Phase 0a timeline row).
    //
    // The pill renders whenever this device's account anchor still holds the
    // peer's OLD key, because that state BLOCKS SENDING: `buildSession` fails
    // closed with `AccountIdentityMismatch` until a human compares the new
    // safety number. A peer leaves `peersWithChangedIdentity` exactly when the
    // anchor advances (`EncryptionService.acknowledgePeerIdentity`), so
    // membership IS "sends to this chat will fail" — and it is knowable the
    // moment the change arrives, long before the user composes anything.
    //
    // It is therefore NO LONGER gated on the (lxxix) warnings setting. That
    // setting chooses how an ABSORBED change is announced (muted note vs
    // manual confirmation); it was never meant to hide a chat that cannot
    // send. With warnings off (the default) a peer reinstall left a calm
    // "klucze zaktualizowane" note and the user discovered the block only by
    // having a message bounce with "Ponów" (field-observed 2026-09-13).
    // `_demoteKeyChangeIfMuted` now leaves the peer in the set precisely when
    // the anchor did NOT advance, so the muted note and this pill stay
    // mutually exclusive.
    final warnOnKeyChange = context.select<SettingsProvider, bool>(
      (s) => s.keyChangeWarnings,
    );
    final peerRefused =
        otherUser != null &&
        context.select<EncryptionProvider, bool>(
          (e) => e.peersRefusedIdentity.contains(otherUser.id),
        );
    final peerIdentityChanged =
        peerRefused ||
        (otherUser != null &&
            context.select<EncryptionProvider, bool>(
              (e) => e.peersWithChangedIdentity.contains(otherUser.id),
            ));
    // B3 (decision 143): messages of this friend are held unread until the
    // new key is accepted; the pill says so.
    final peerHeld =
        otherUser != null &&
        context.select<EncryptionProvider, bool>(
          (e) => e.peersWithHeldMessages.contains(otherUser.id),
        );
    // Decision 152 (option C): a friend's message from a new device waits
    // CALMLY for one tap; the red bar, when it shows, wins.
    final calmHoldState = otherUser == null || peerIdentityChanged
        ? null
        : context.select<MessagingProvider, CalmHoldState?>(
            (m) => m.calmHoldState(otherUser.id),
          );
    // (lxxxiv): the muted note lives until the next message — it renders only
    // while nothing in the conversation is newer than the change it
    // announces. The list's `lastMessages` entry covers the window before
    // history has loaded (an empty `messages` cannot out-date anything).
    final peerKeyChangeNoteAt =
        otherUser != null && !peerIdentityChanged && !warnOnKeyChange
        ? context.select<EncryptionProvider, String?>(
            (e) => e.peerKeyChangeNotes[otherUser.id],
          )
        : null;
    final peerKeyChangeNoted =
        peerKeyChangeNoteAt != null &&
        _isNewestInTimeline(
          peerKeyChangeNoteAt,
          messages,
          convs.lastMessages[widget.conversationId]?.createdAt,
          widget.conversationId,
        );
    // Decision 152: the permanent lines for key changes accepted automatically.
    // Selected as one string so an unchanged list does not rebuild the chat.
    final keyChangeLogJoined = otherUser == null
        ? ''
        : context.select<EncryptionProvider, String>(
            (e) => e.peerKeyChangeLog(otherUser.id).join(','),
          );
    final keyChangeLogMs = keyChangeLogJoined.isEmpty
        ? const <int>[]
        : [for (final s in keyChangeLogJoined.split(',')) int.parse(s)];
    if (otherUser != null &&
        peerKeyChangeNoteAt != null &&
        !peerKeyChangeNoted &&
        peerKeyChangeNoteAt != _dismissedNoteAt) {
      // Superseded: forget it durably so a later open does not flash the line
      // while history loads. Once per note instant — a later change writes a
      // fresh instant and gets its own eviction; the service compares the
      // instant before removing, so a note written between this build and
      // the callback survives.
      _dismissedNoteAt = peerKeyChangeNoteAt;
      final enc = context.read<EncryptionProvider>();
      final peerId = otherUser.id;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        enc.dismissPeerKeyChangeNote(peerId, occurredAt: peerKeyChangeNoteAt);
      });
    }
    final activeConv = convs.getConversationById(widget.conversationId);
    if (!widget.isEmbedded &&
        activeConv != null &&
        convs.activeConversationId != widget.conversationId &&
        (ModalRoute.isCurrentOf(context) ?? false)) {
      _scheduleTakeBackActiveChat();
    }
    final statusText = _getHeaderStatusText(context, messaging);
    // Long-press the title toggles the iOS keyboard-diagnostics overlay (dev
    // tool; only renders on iOS WebKit, off by default).
    final headerTitle = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPress: toggleComposerDiagOverlay,
      child: _buildHeaderTitle(context, contactName, otherUser, statusText),
    );
    final pinnedBanner = activeConv != null
        ? _buildPinnedMessageBanner(context, activeConv, messaging, convs)
        : null;
    // Auto-pop when the conversation is gone (unfriend/block)
    // An empty list is a reason to close only once the list was loaded: the
    // only chat is removed the same way as one of many.
    if (activeConv == null &&
        (convs.conversations.isNotEmpty || convs.hasLoadedConversations)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        // This chat alone: the friend's card may lie over it, with a question
        // still open (#468).
        if (!closeOwnRoute(context)) return;
        _clearActiveConversationIfThisChat();
        if (mounted) {
          showTopSnackBar(
            context,
            AppLocalizations.of(context).cantMessageThisUser,
            backgroundColor: colorScheme.error,
          );
        }
      });
    }

    final currentUserId = auth.currentUser!.id;
    final composerFooter = _buildComposerFooter(
      // Owner decision 48: while this friend is not on the box yet.
      olderAppName:
          otherUser != null && messaging.boxFriendPending(otherUser.id)
          ? contactName
          : null,
    );

    final Widget body;
    if (widget.isEmbedded) {
      // Pinned banner is rendered by the embedded shell above this [body].
      // Embedded header/banner are in-flow — no floating chrome to clear.
      body = Column(
        children: [
          Expanded(
            child: _buildMessagesArea(
              listBottomPadding: 0,
              topInsetHandled: true,
              messages: messages,
              storedRead: storedRead,
              recordsOpen: recordsOpen,
              timersWait: timersWait,
              mutedColor: mutedColor,
              messagesAreaBg: messagesAreaBg,
              currentUserId: currentUserId,
              peer: otherUser,
              peerIdentityChanged: peerIdentityChanged,
              peerHeld: peerHeld,
              peerRefused: peerRefused || calmHoldState != null,
              peerKeyChangeNoted: peerKeyChangeNoted,
              calmHoldState: calmHoldState,
              keyChangeLogMs: keyChangeLogMs,
            ),
          ),
          composerFooter,
        ],
      );
    } else {
      // Non-embedded: pinned banner clears the floating top chrome via the
      // body's MediaQuery top padding (extendBodyBehindAppBar exposes the
      // GlassTopBar height there); the list then skips its own clearance.
      final hasInFlowTopBanner = pinnedBanner != null;
      body = Column(
        children: [
          if (pinnedBanner != null)
            SafeArea(bottom: false, child: pinnedBanner),
          Expanded(
            child: ChatComposerViewport(
              messageListBuilder: (listBottomPadding) => _buildMessagesArea(
                listBottomPadding: listBottomPadding,
                topInsetHandled: hasInFlowTopBanner,
                messages: messages,
                storedRead: storedRead,
                recordsOpen: recordsOpen,
                timersWait: timersWait,
                mutedColor: mutedColor,
                messagesAreaBg: messagesAreaBg,
                currentUserId: currentUserId,
                peer: otherUser,
                peerIdentityChanged: peerIdentityChanged,
                peerHeld: peerHeld,
                peerRefused: peerRefused || calmHoldState != null,
                peerKeyChangeNoted: peerKeyChangeNoted,
                calmHoldState: calmHoldState,
                keyChangeLogMs: keyChangeLogMs,
              ),
              composer: composerFooter,
            ),
          ),
        ],
      );
    }

    if (widget.isEmbedded) {
      final borderColor = FireplaceColors.of(context).convItemBorder;
      return Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: colorScheme.surface,
              border: Border(bottom: BorderSide(color: borderColor)),
            ),
            child: Row(
              children: [
                Semantics(
                  button: true,
                  label: AppLocalizations.of(
                    context,
                  ).avatarOpenProfileSemantics,
                  child: GestureDetector(
                    onTap: _onAvatarTap,
                    child: HexAvatar(
                      size: 36,
                      displayName: contactName,
                      avatar: otherUser?.avatar,
                      surface: FireplaceColors.of(context).convItemBg,
                      // mutedText, not convItemBorder: the blue border token is
                      // 1.92:1 on this fill and the ring paints at 0.6 alpha —
                      // the hex outline vanishes (design review 2026-08-03).
                      borderColor: FireplaceColors.of(context).mutedText,
                      initialsStyle: RpgTheme.bodyFont(
                        fontSize: 36 * 0.34,
                        fontWeight: FontWeight.w800,
                        color: colorScheme.onSurface,
                      ),
                    ),
                  ),
                ),
                Expanded(child: Center(child: headerTitle)),
              ],
            ),
          ),
          ?pinnedBanner,
          Expanded(child: _buildChatBodyStack(body, messaging)),
        ],
      );
    }

    return Scaffold(
      resizeToAvoidBottomInset: false,
      extendBodyBehindAppBar: true,
      appBar: GlassTopBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          tooltip: MaterialLocalizations.of(context).backButtonTooltip,
          onPressed: () {
            _clearActiveConversationIfThisChat();
            Navigator.of(context).pop();
          },
        ),
        title: headerTitle,
        // Hex avatar slot (owner ruling 2026-08-03: the chat header speaks the
        // same hex language as the Chats list and the Contacts board; the old
        // bare 52px circle was the round-4 Telegram reference).
        avatar: Semantics(
          button: true,
          label: AppLocalizations.of(context).avatarOpenProfileSemantics,
          child: GestureDetector(
            onTap: _onAvatarTap,
            child: HexAvatar(
              size: GlassTopBar.capsuleHeight,
              displayName: contactName,
              avatar: otherUser?.avatar,
              surface: FireplaceColors.of(context).convItemBg,
              // mutedText for the same 3:1 boundary reason as the embedded
              // header's hex above.
              borderColor: FireplaceColors.of(context).mutedText,
              initialsStyle: RpgTheme.bodyFont(
                fontSize: GlassTopBar.capsuleHeight * 0.34,
                fontWeight: FontWeight.w800,
                color: colorScheme.onSurface,
              ),
            ),
          ),
        ),
      ),
      body: _buildChatBodyStack(body, messaging),
    );
  }
}

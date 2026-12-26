import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'contacts_screen.dart';
import 'conversations_screen.dart';
import 'settings_screen.dart';
import 'devices_screen.dart';
import '../services/device_link/pending_link_code.dart';
import '../l10n/app_localizations.dart';
import '../constants/app_constants.dart';
import '../providers/auth_provider.dart';
import '../providers/connection_provider.dart';
import '../providers/conversations_provider.dart';
import '../providers/encryption_provider.dart';
import '../providers/messaging_provider.dart';
import '../providers/passcode_provider.dart';
import '../providers/friends_provider.dart';
import 'chat_detail_screen.dart';
import '../utils/pending_deep_link_stub.dart'
    if (dart.library.html) '../utils/pending_deep_link_web.dart';
import '../utils/page_lifecycle_stub.dart'
    if (dart.library.html) '../utils/page_lifecycle_web.dart';
import '../utils/e2e_diag_log.dart';
import '../utils/tab_visibility.dart';
import '../utils/instant_opaque_route.dart';
import '../utils/notification_nav_decision.dart';
import '../services/backup/history_backup_service.dart';
import '../services/box/box_tabs.dart';
import '../services/unread_badge_sync.dart';
import '../services/encryption/native_content_store.dart';
import '../widgets/top_snackbar.dart';
import '../widgets/input/composer_keyboard_signals.dart';
import '../widgets/console_glyphs.dart';
import '../widgets/glass/glass_bottom_nav.dart';
import '../widgets/own_identity_replaced_banner.dart';
import '../widgets/identity_reset_pending_banner.dart';
import '../widgets/update_available_banner.dart';
import 'user_card_screen.dart';

/// Shell after login: bottom nav with Conversations, Contacts, Settings.
class MainShell extends StatefulWidget {
  const MainShell({super.key});

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> with WidgetsBindingObserver {
  int _selectedIndex = 0;
  StreamSubscription<dynamic>? _tabVisibilitySub;
  StreamSubscription<dynamic>? _pageHideSub;
  BoxTabs? _boxTabs;
  StreamSubscription<dynamic>? _pageResumeSub;
  StreamSubscription<dynamic>? _freezeReloadSub;
  UnreadBadgeSync? _unreadBadgeSync;
  PasscodeProvider? _passcode;
  ConversationsProvider? _conversations;
  bool _wasLocked = false;

  @override
  void initState() {
    super.initState();
    // Android's lock is only a cover: the socket and the open chat keep
    // running under it, so the lock itself decides whether the app counts as
    // visible (receipts, countdowns, seen marks all read that flag).
    final passcode = _passcode = context.read<PasscodeProvider>();
    _wasLocked = _lockUp(passcode);
    final conversations = _conversations = context
        .read<ConversationsProvider>();
    conversations.lockUp = () => _lockUp(passcode);
    final messaging = context.read<MessagingProvider>();
    final encryption = context.read<EncryptionProvider>();
    passcode
      ..addListener(_onPasscodeChanged)
      ..unfinishedWork = () =>
          messaging.hasUnfinishedWork ||
          HistoryBackupService.working ||
          switch (encryption.restoreStage) {
            IdentityRestoreStage.idle ||
            IdentityRestoreStage.done ||
            IdentityRestoreStage.failed => false,
            _ => true,
          };
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final auth = context.read<AuthProvider>();
      final conn = context.read<ConnectionProvider>();
      auth.setOnAccessTokenChanged(conn.applyRefreshedAccessToken);
      // A QR scanned by the phone camera booted us at `/link#<code>`: route
      // straight to the devices screen, which consumes the code once it
      // knows this install holds the DAK. Pushed on the ROOT navigator, above
      // the shell, like the settings path does.
      if (PendingLinkCode.isArmed && mounted) {
        Navigator.of(
          context,
          rootNavigator: true,
        ).push(MaterialPageRoute(builder: (_) => const DevicesScreen()));
      }
    });
    if (kIsWeb) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _unreadBadgeSync = UnreadBadgeSync(
          context.read<ConversationsProvider>(),
        );
      });
    }
    WidgetsBinding.instance.addObserver(this);
    if (kIsWeb) {
      _tabVisibilitySub = registerTabVisibilityListener((visible) {
        if (!mounted) return;
        E2eDiagLog.add('TAB_VIS', {'visible': visible});
        final auth = context.read<AuthProvider>();
        // On web this listener is the reliable background/foreground signal
        // (Flutter's lifecycle events are thinner in the browser), so the
        // passcode clock is driven from BOTH here and the lifecycle events
        // `PasscodeGate` hears. Both paths are idempotent.
        if (!visible) {
          unawaited(context.read<PasscodeProvider>().noteBackgrounded());
          if (auth.currentUser != null && auth.token != null) {
            context.read<ConversationsProvider>().setClientVisible(false);
          }
          return;
        }
        final verdict = _lockVerdictOnForeground();
        unawaited(_recoverForeground(markVisible: true, lockVerdict: verdict));
      });
      // The queues of a page that goes away belong to the tab in front.
      final conn = context.read<ConnectionProvider>();
      final boxTabs = _boxTabs = BoxTabs(
        mayTake: () => !tabHidden() && !_lockUp(passcode),
        take: conn.takeOverBox,
      );
      _pageHideSub = registerPageHideListener(() {
        if (conn.followsBox) boxTabs.leave();
      });
      // bfcache restore: the snapshot is coherent, only the socket is dead —
      // soft recovery. `resume` after a TAB FREEZE is different: the thawed
      // Flutter engine is untrustworthy (mid-screen composer, lag, dead chat
      // — field bug on 0.1.18, users A/B), so a frozen page is REPLACED via
      // the freeze-reload guard below, mimicking the swipe-close + icon
      // relaunch users prove works. The pending deep-link survives in
      // IndexedDB; the loop guard degrades to this same soft recovery.
      _pageResumeSub = registerPageShowRecoveryListener(() {
        if (!mounted) return;
        E2eDiagLog.add('PAGE_RESUME', {'source': 'pageshow'});
        unawaited(_recoverForeground(markVisible: false));
      });
      _freezeReloadSub = installFreezeReloadGuard(
        onFallbackRecover: () {
          if (!mounted) return;
          E2eDiagLog.add('PAGE_RESUME', {'source': 'freeze-loop-guard'});
          unawaited(_recoverForeground(markVisible: false));
        },
        // The attachment camera/file dialog backgrounds the tab and freezes
        // the page; reloading on that resume would destroy the pending
        // <input type=file> and the picked bytes. Soft-recover instead while
        // the picker surface is up (emulator-proven 2026-08-21).
        suppressReload: () => composerNativePickerActive.value,
      );
      if (consumeFrozenReloadMarker()) {
        // This boot IS the replacement of a frozen page — the only surviving
        // evidence, since the RAM diag log died with the reloaded page.
        E2eDiagLog.add('BOOT_AFTER_FROZEN', {});
      }
    }
  }

  /// The lock covers the app: engaged, or not answered yet (a cold start
  /// holds `unknown` until its store read lands). A device with no passcode
  /// answers `disabled`, which is not covered.
  static bool _lockUp(PasscodeProvider passcode) =>
      passcode.state == PasscodeLockState.locked ||
      passcode.state == PasscodeLockState.unknown;

  /// "The user is looking" only while the lock is open; a locked app stays
  /// hidden (the unlock, [_onPasscodeChanged], shows it).
  ///
  /// Only call once the foreground verdict ([_lockVerdictOnForeground]) is in:
  /// until then the state still reads `unlocked`.
  void _markVisibleUnlessLocked() {
    final passcode = context.read<PasscodeProvider>();
    context.read<ConversationsProvider>().setClientVisible(!_lockUp(passcode));
  }

  /// Asks the lock for its verdict on this foreground return, at once; the
  /// returned future completes when the verdict is in (the lock engages only
  /// after a store read). Never throws: a failed read is a verdict too, and
  /// the state as it then stands decides.
  Future<void> _lockVerdictOnForeground() async {
    try {
      await context.read<PasscodeProvider>().evaluateOnForeground();
    } on Object catch (e) {
      E2eDiagLog.add('PASSCODE_FOREGROUND_FAIL', {
        'errorType': e.runtimeType.toString(),
      });
    }
  }

  void _onPasscodeChanged() {
    final passcode = _passcode;
    if (passcode == null || !mounted) return;
    final locked = _lockUp(passcode);
    if (locked == _wasLocked) return;
    _wasLocked = locked;
    final auth = context.read<AuthProvider>();
    if (auth.currentUser == null || auth.token == null) return;
    final conversations = context.read<ConversationsProvider>();
    if (locked) {
      conversations.setClientVisible(false);
      return;
    }
    _boxTabs?.takeOwed();
    // Unlocked: the open chat is shown now, as on any foreground — but not
    // when the app is in the background (an unlock can land after the user
    // left; the next resume shows it).
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    conversations.setClientVisible(true);
  }

  Future<void> _recoverForeground({
    required bool markVisible,
    Future<void>? lockVerdict,
  }) async {
    final auth = context.read<AuthProvider>();
    await auth.ensureSessionReady();
    if (!mounted) return;
    if (!auth.isLoggedIn) return;
    context.read<ConnectionProvider>().ensureReconnectIfNeeded();
    // Only a real visibility signal may claim "user is looking": a background
    // unfreeze must not re-enable on-device read receipts or countdowns.
    // And only after the lock verdict: a receipt must not leave before it.
    if (markVisible) {
      await lockVerdict;
      if (!mounted) return;
      _markVisibleUnlessLocked();
      _boxTabs?.takeOwed();
    }
    // iOS PWA: a notification tap on a suspended WebView loses the SW's
    // click postMessage — the SW also persisted the target conversation
    // to IndexedDB, so drain it now that the tab is visible again.
    final pendingConvId = await consumePendingNotificationDeepLink();
    if (pendingConvId != null && mounted) {
      context
          .read<ConversationsProvider>()
          .requestNavigateToConversationFromNotification(pendingConvId);
    }
  }

  void _openMyProfile() {
    final user = context.read<AuthProvider>().currentUser;
    if (user == null) return;
    Navigator.of(context).push(
      instantOpaqueRoute(
        builder: (_) => UserCardScreen(
          data: UserCardVisualData.fromUser(
            user,
            isSelf: true,
            hasConversation: false,
          ),
        ),
      ),
    );
  }

  void _openAcceptedConversation(int conversationId) {
    if (!mounted) return;

    if (MediaQuery.of(context).size.width >=
        AppConstants.layoutBreakpointDesktop) {
      setState(() => _selectedIndex = 0);
      // A chat route pushed on top (a phone turned sideways) would keep
      // showing its own chat over the pane: leave it first.
      Navigator.of(context).popUntil((route) => route.isFirst);
      context.read<ConversationsProvider>().openConversation(conversationId);
      return;
    }

    Navigator.of(context).push(
      instantOpaqueRoute(
        builder: (_) => ChatDetailScreen(conversationId: conversationId),
      ),
    );
  }

  @override
  void dispose() {
    final badge = _unreadBadgeSync;
    _unreadBadgeSync = null;
    if (badge != null) {
      unawaited(badge.dispose());
    }
    _tabVisibilitySub?.cancel();
    _pageResumeSub?.cancel();
    unawaited(_pageHideSub?.cancel());
    _boxTabs?.close();
    _freezeReloadSub?.cancel();
    _passcode
      ?..removeListener(_onPasscodeChanged)
      ..unfinishedWork = null;
    _conversations?.lockUp = null;
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final auth = context.read<AuthProvider>();
    E2eDiagLog.add('LIFECYCLE', {
      'state': state.name,
      'loggedIn': auth.currentUser != null,
    });
    if (auth.currentUser == null || auth.token == null) return;

    switch (state) {
      case AppLifecycleState.resumed:
        // Ordered FIRST: the lock verdict must be taken before any reconnect
        // or resync work paints anything behind it.
        final verdict = _lockVerdictOnForeground();
        unawaited(() async {
          await auth.ensureSessionReady();
          if (!mounted) return;
          context.read<ConnectionProvider>().ensureReconnectIfNeeded();
          // The lock engages only after a store read: marking visible before
          // the verdict would send the open chat's read receipt under it.
          await verdict;
          if (!mounted) return;
          _markVisibleUnlessLocked();
        }());
        break;
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
      case AppLifecycleState.hidden:
      case AppLifecycleState.inactive:
        // Treat inactive as background: iOS/Android often enter inactive
        // (app switcher, home gesture) before paused; leaving visibility true
        // there would keep on-device read receipts and countdowns running
        // while the user is no longer looking at the app. Nothing is sent to
        // the server.
        context.read<ConversationsProvider>().setClientVisible(false);
        // Owed shred rotation: fire now instead of waiting out the debounce —
        // background is the last CPU this process may ever get. No-op unless
        // a purge stamped an obligation (native only; instance null on web).
        unawaited(
          NativeContentStore.instance?.onAppBackground() ?? Future.value(),
        );
        // The passcode lock hears of it from `PasscodeGate`.
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Consumer2<FriendsProvider, ConversationsProvider>(
      builder: (context, friends, convs, _) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          final accepted = context
              .read<FriendsProvider>()
              .consumePendingFriendAccepted();
          if (accepted == null) return;

          final l10n = AppLocalizations.of(context);
          final message = l10n.friendAcceptedYourRequest(accepted.name);
          if (accepted.conversationId != null) {
            showTopSnackBar(
              context,
              message,
              onTap: () => _openAcceptedConversation(accepted.conversationId!),
              actionLabel: l10n.invitationOpenChat,
            );
          } else {
            showTopSnackBar(context, message);
          }
        });
        // Notification deep-link — Option A: route through the SAME open path
        // the conversations list uses, and only for conversations that exist
        // locally. Gated on the contact store's first read: consuming earlier would
        // either race an empty list (cold start) or mount a chat for a stale
        // id from an old notification (deleted conversation) — such a screen
        // renders empty and sendMessage finds no conversation, so typed text
        // vanished. Stale id ⇒ land on the conversations tab and stop.
        if (shouldConsumeNotificationNav(
          pendingConversationId: convs.pendingNotificationConversationId,
          hasLoadedConversations: convs.hasLoadedConversations,
        )) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            final provider = context.read<ConversationsProvider>();
            final id = provider.consumePendingNotificationConversationId();
            final decision = decideNotificationNav(
              consumedId: id,
              conversationExistsLocally:
                  id != null && provider.getConversationById(id) != null,
              isDesktop:
                  MediaQuery.of(context).size.width >=
                  AppConstants.layoutBreakpointDesktop,
              isAlreadyActive: provider.activeConversationId == id,
            );
            if (decision.switchToConversationsTab) {
              setState(() => _selectedIndex = 0);
            }
            if (decision.action == NotificationNavAction.setActiveDesktop) {
              // A chat route pushed on top (a phone turned sideways) would
              // keep showing its own chat while the active one became this
              // one: leave it first, so the pane is what the user sees.
              // Not when the target is already the active chat under a
              // pushed route: that route IS the target, and its teardown
              // would close the chat just opened.
              final navigator = Navigator.of(context);
              if (!(navigator.canPop() &&
                  provider.activeConversationId == id)) {
                navigator.popUntil((route) => route.isFirst);
                provider.setActiveConversation(id!);
              }
            } else if (decision.action ==
                NotificationNavAction.pushMobileChat) {
              Navigator.of(context).pushAndRemoveUntil(
                instantOpaqueRoute<void>(
                  builder: (_) => ChatDetailScreen(conversationId: id!),
                ),
                (route) => route.isFirst,
              );
            }
          });
        }
        return _buildScaffold(context, theme, colorScheme);
      },
    );
  }

  Widget _buildScaffold(
    BuildContext context,
    ThemeData theme,
    ColorScheme colorScheme,
  ) {
    final bottomNavigation = GlassBottomNav(
      currentIndex: _selectedIndex,
      onTap: (index) => setState(() => _selectedIndex = index),
      destinations: [
        GlassNavDestination(
          icon: const ConsoleGlyphIcon(ConsoleGlyph.chats),
          label: AppLocalizations.of(context).chat,
        ),
        GlassNavDestination(
          icon: const ConsoleGlyphIcon(ConsoleGlyph.contacts),
          label: AppLocalizations.of(context).contacts,
        ),
        GlassNavDestination(
          icon: const ConsoleGlyphIcon(ConsoleGlyph.settings),
          label: AppLocalizations.of(context).settings,
        ),
      ],
    );

    return Scaffold(
      extendBody: true,
      // ONE SafeArea for the WHOLE shell — the banner stack AND the tabs.
      // Sibling SafeAreas do not consume the inset for each other: each
      // applies the FULL top inset to its own subtree only
      // (`MediaQuery.removePadding`). The previous shape therefore paid it
      // TWICE — this wrapper sat around the banner stack alone, where it
      // occupies a status-bar height even when both banners render nothing
      // (the normal state), and then `MainTabScreenHeader` applied its own
      // SafeArea inside every tab. On native that showed as a phantom
      // status-bar band above the title capsule (owner-reported 2026-09-14);
      // on web it hid because `padding.top` is 0 there — the PWA shell handles
      // the notch in CSS (`viewport-fit=cover` + `env()`).
      //
      // Consequence for the tabs, and why their scroll padding still reads
      // right: inside this SafeArea `MediaQuery.paddingOf(context).top` is 0,
      // so `media.top + MainTabScreenHeader.clearance` collapses to the
      // clearance alone — which is correct, because the inset is already
      // spent here. Those lists scroll BEHIND the floating header, so they
      // must keep clearing the capsule.
      //
      // `bottom: false` on purpose: the bottom nav consumes `media.bottom`
      // itself under `extendBody: true`.
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Column(
              children: const [
                // The keyless/damaged and (lxiv)-mismatch states now open the
                // (lxxiii) DeviceLinkGateScreen ABOVE this (Offstage) shell —
                // their banners are gone; a banner behind an Offstage shell is
                // dead code.
                // Phase 0a takeover alarm: another sign-in replaced this
                // account's key bundle. Usually a legitimate new device/browser
                // sign-in; durable until dismissed.
                OwnIdentityReplacedBanner(),
                // Phase 0b reset ceremony: a countdown is running toward
                // replacing this account's keys. Above the fold with a one-tap
                // cancel, because the delay only protects anyone who sees it.
                IdentityResetPendingBanner(),
                // A newer sideloaded APK exists. NOT a security banner and
                // deliberately not dressed as one — neutral tone, collapsed,
                // dismissible per build. Renders nothing off Android or when
                // no channel is published.
                UpdateAvailableBanner(),
              ],
            ),
            Expanded(
              child: IndexedStack(
                index: _selectedIndex,
                children: [
                  ConversationsScreen(
                    onAvatarTap: _openMyProfile,
                    visible: _selectedIndex == 0,
                  ),
                  ContactsScreen(
                    onShowChats: () => setState(() => _selectedIndex = 0),
                  ),
                  const SettingsScreen(),
                ],
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(top: false, child: bottomNavigation),
    );
  }
}

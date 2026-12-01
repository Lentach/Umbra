import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../constants/app_constants.dart';
import '../config/app_config.dart';
import '../l10n/app_localizations.dart';
import '../providers/auth_provider.dart';
import '../providers/connection_provider.dart';
import '../providers/conversations_provider.dart';
import '../providers/encryption_provider.dart';
import '../providers/friends_provider.dart';
import '../providers/messaging_provider.dart';
import '../providers/passcode_provider.dart';
import '../providers/settings_provider.dart';
import '../services/api_service.dart';
import '../services/box/box_client.dart';
import '../services/contacts/contact_store.dart';
import '../services/profile/legacy_photo.dart';
import '../services/push_service.dart';
import '../theme/rpg_theme.dart';
import '../widgets/avatar_circle.dart';
import '../widgets/chat_honeycomb_picker.dart';
import '../widgets/hex_avatar.dart';
import '../widgets/conversation_tile.dart';
import '../widgets/conversation_list_skeleton.dart';
import '../widgets/main_tab_screen_header.dart';
import '../utils/account_lock_arming.dart';
import '../utils/account_lock_messages.dart';
import '../utils/backup_nudge.dart';
import '../utils/contact_backup_prompt.dart';
import '../utils/app_route_observer.dart';
import '../utils/instant_opaque_route.dart';
import '../utils/web_display_mode.dart';
import '../widgets/alert_line.dart';
import '../widgets/backup_nudge_line.dart';
import '../widgets/contact_backup_password_sheet.dart';
import '../widgets/dialogs/legacy_recovery_key_dialog.dart';
import '../widgets/sibling_silent_line.dart';
import '../widgets/web_push_request_feedback.dart';
import 'chat_detail_screen.dart';
import 'devices_screen.dart';
import 'passcode_lock_screen.dart';
import 'invitations_screen.dart';
import 'recovery_key_screen.dart';
import 'secure_account_screen.dart';

class ConversationsScreen extends StatefulWidget {
  final VoidCallback? onAvatarTap;

  /// False while another bottom tab is showing (the list stays mounted).
  final bool visible;

  const ConversationsScreen({
    super.key,
    this.onAvatarTap,
    this.visible = true,
  });

  @override
  State<ConversationsScreen> createState() => _ConversationsScreenState();
}

class _ConversationsScreenState extends State<ConversationsScreen>
    with RouteAware {
  Timer? _listCountdownTimer;

  /// (lxxxiii) clause 1: armed once per fresh registration; fires the offer
  /// when the server has said this account holds no recovery phrase. The provider is
  /// held so dispose() can unsubscribe without touching the context.
  (EncryptionProvider, VoidCallback)? _phraseOffer;

  /// Plan B7: the once-per-app-start "replace your recovery key" dialog. The
  /// listeners are held so dispose() can unsubscribe without the context.
  EncryptionProvider? _legacyEnc;
  PasscodeProvider? _legacyPasscode;
  bool _legacyDialogOpen = false;

  /// Lock by default, item 5: the offer was opened by itself in this run, so
  /// it is not opened again until the next launch; the sign-up door holds the
  /// offer back while it runs.
  bool _lockOfferShown = false;
  bool _lockDoorActive = false;
  SettingsProvider? _lockSettings;

  /// The contact-backup sheet was due while the legacy dialog was, so it was
  /// held back; it is offered once the dialog (and the key screen) closes.
  bool _contactBackupDeferred = false;

  /// The ask is due: the server said the key is legacy, this account was not
  /// asked in this run, and nothing hides the chat list (another bottom tab,
  /// a locked or still unreadable passcode state, the device-link gate or boot
  /// screen that `AuthGate` keeps this shell Offstage behind, another dialog
  /// or sheet, a pushed screen).
  bool get _legacyKeyDue {
    if (!mounted || _legacyDialogOpen || !widget.visible) return false;
    final userId = context.read<AuthProvider>().currentUser?.id;
    if (userId == null || LegacyRecoveryKeyAsked.contains(userId)) return false;
    final enc = _legacyEnc;
    if (enc == null || enc.recoveryKeyLegacy != true) return false;
    if (enc.needsDeviceLink ||
        enc.identityCheckUnavailable ||
        enc.keepKeysPending ||
        enc.awaitingIdentityVerdict) {
      return false;
    }
    final lock = _legacyPasscode?.state;
    if (lock == PasscodeLockState.locked ||
        lock == PasscodeLockState.unknown) {
      return false;
    }
    return true;
  }

  void _maybeAskToReplaceLegacyKey() {
    if (!_legacyKeyDue) return;
    // Never inside a notification: a listener can fire mid-frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_legacyKeyDue) return;
      // One modal at a time: anything above this screen (a sheet, a dialog,
      // a pushed screen) means "not now"; it is retried when that pops
      // ([didPopNext]), when the tab is shown again ([didUpdateWidget]) or
      // when the providers next speak.
      if (!(ModalRoute.of(context)?.isCurrent ?? false)) return;
      unawaited(_askToReplaceLegacyKey());
    });
  }

  /// Lock by default, item 5: the "Zabezpiecz konto" screen for an existing
  /// account that is not locked, once per launch, when nothing else is in the
  /// way. Postponed ("Później") it stays away for [kBackupNudgeSnooze]; the
  /// reminder line and the Settings row lead to the same screen meanwhile.
  bool get _lockOfferDue {
    if (!mounted || _lockOfferShown || _lockDoorActive || !widget.visible) {
      return false;
    }
    // The sign-up door (armed until the first status) goes first.
    if (_phraseOffer != null || _legacyDialogOpen || _legacyKeyDue) {
      return false;
    }
    final enc = _legacyEnc;
    final settings = _lockSettings;
    if (enc == null || settings == null || !lockOfferPending(enc)) return false;
    if (!settings.lockOfferLoaded) return false;
    final postponed = settings.lockOfferPostponedAt;
    if (postponed != null &&
        clock.now().difference(postponed) < kBackupNudgeSnooze) {
      return false;
    }
    final lock = _legacyPasscode?.state;
    return lock != PasscodeLockState.locked &&
        lock != PasscodeLockState.unknown;
  }

  void _maybeOfferLock() {
    if (!_lockOfferDue) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_lockOfferDue) return;
      if (!(ModalRoute.of(context)?.isCurrent ?? false)) return;
      _lockOfferShown = true;
      unawaited(_openSecureAccount());
    });
  }

  Future<void> _askToReplaceLegacyKey() async {
    final userId = context.read<AuthProvider>().currentUser!.id;
    LegacyRecoveryKeyAsked.add(userId);
    _legacyDialogOpen = true;
    final bool replace;
    try {
      replace = await showLegacyRecoveryKeyDialog(context);
    } finally {
      _legacyDialogOpen = false;
    }
    if (replace && mounted) {
      await Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => const RecoveryKeyScreen()),
      );
    }
    await _offerDeferredContactBackup();
  }

  /// The sheet held back for the dialog, if it is still due. The "Later"
  /// counting is [_openContactBackupSheet]'s, unchanged.
  Future<void> _offerDeferredContactBackup() async {
    if (!mounted || !_contactBackupDeferred) return;
    _contactBackupDeferred = false;
    final due = shouldAskForContactBackup(
      awaitsPassword: context.read<AuthProvider>().contactBackupAwaitsPassword,
      laters: context.read<SettingsProvider>().contactBackupLaters,
    );
    if (due) await _openContactBackupSheet();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null) appRouteObserver.subscribe(this, route);
  }

  @override
  void didPopNext() {
    _maybeAskToReplaceLegacyKey();
    _maybeOfferLock();
  }

  @override
  void didUpdateWidget(ConversationsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible && !oldWidget.visible) {
      _maybeAskToReplaceLegacyKey();
      _maybeOfferLock();
    }
  }

  /// Decision 101 B's line, mirrored from `MessagingProvider.siblingToUnlink`
  /// by a listener: the top lines are built inside a `LayoutBuilder`, where
  /// `context.select` is not allowed, and watching the whole provider would
  /// rebuild the list on every message. The provider is held so dispose()
  /// can unsubscribe without touching the context.
  SiblingToUnlink? _siblingToUnlink;
  late final MessagingProvider _messaging;

  void _onMessagingForSilentLine() {
    final next = _messaging.siblingToUnlink;
    if (next != _siblingToUnlink && mounted) {
      setState(() => _siblingToUnlink = next);
    }
  }

  @override
  void initState() {
    super.initState();
    PushService.webPushNeedsTap.addListener(_onPushNeedsTap);
    final messaging = _messaging = context.read<MessagingProvider>();
    _siblingToUnlink = messaging.siblingToUnlink;
    _legacyEnc = context.read<EncryptionProvider>()
      ..addListener(_maybeAskToReplaceLegacyKey)
      ..addListener(_maybeOfferLock);
    accountLockInFlight.addListener(_onLockInFlight);
    _legacyPasscode = context.read<PasscodeProvider>()
      ..addListener(_maybeAskToReplaceLegacyKey)
      ..addListener(_maybeOfferLock);
    _lockSettings = context.read<SettingsProvider>()
      ..addListener(_maybeOfferLock);
    _listCountdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (messaging.isRecordingVoice) return;
      messaging.removeExpiredMessages();
      context.read<ConversationsProvider>().pruneExpiredLastMessages();
      messaging.countdownTickNotifier.value++;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final auth = context.read<AuthProvider>();
      final conn = context.read<ConnectionProvider>();
      final enc = context.read<EncryptionProvider>();
      final friends = context.read<FriendsProvider>();
      final convs = context.read<ConversationsProvider>();
      final msg = context.read<MessagingProvider>();
      final settings = context.read<SettingsProvider>();

      // Wire all sub-providers into ConnectionProvider. The contact store
      // borrows the encryption layer's content store (one opener per
      // process; see `EncryptionService.contentKv`).
      conn.setProviders(
        encryption: enc,
        friends: friends,
        conversations: convs,
        messaging: msg,
        contactStore: ContactStore(
          open: () => enc.encryptionService.contentKv,
          selfProfile: () => auth.currentUser,
        )..onSelfAvatarChanged = auth.adoptOwnAvatar,
        // PR2.4: owned by AuthProvider (the password lives only there);
        // handed here so the connect path can restore before the socket.
        contactBackup: auth.contactBackup,
        // PR3.1: the box — its own socket on the same server, no account.
        boxClient: (baseUrl) => BoxClient(baseUrl: baseUrl),
      );

      // Wire MessagingProvider dependencies
      msg.setEncryptionProvider(enc);
      msg.setConversationsProvider(convs);
      // Decision 138's one-time migration: the account's server photo, asked
      // of `/users/me` itself (release A only).
      msg.legacyOwnPhoto = () async {
        await auth.ensureSessionReady();
        final token = auth.token;
        if (token == null) throw StateError('no session');
        return fetchLegacyOwnPhoto(ApiService(baseUrl: AppConfig.baseUrl), token);
      };

      // (lxxix): the encryption layer decides between the manual key-change
      // ceremony and the demoted auto-acknowledge off this live setting.
      enc.keyChangeWarnings = () => settings.keyChangeWarnings;
      // Decision 62 (E61c): box read receipts and typing follow this live,
      // device-local switch; the arrival tick does not.
      msg.receiptsAndTyping = () => settings.receiptsAndTyping;

      // Start connection via ConnectionProvider (owns socket lifecycle)
      await auth.ensureSessionReady();
      if (!mounted) return;
      final userId = auth.currentUser!.id;
      conn.connect(userId, auth.token!, AppConfig.baseUrl);
      settings.loadBackupNudge(userId).ignore();
      settings.loadRecoveryLegacyPrompt(userId).ignore();
      settings.loadLockOffer(userId).ignore();
      if (auth.consumeFreshRegistration()) _armPhraseOffer(enc);
      _maybeAskToReplaceLegacyKey();
      unawaited(_offerContactBackupPrompt(auth, settings, userId));
      // The legacy-key dialog goes first: see [_offerContactBackupPrompt].
    });
  }

  /// Decisions R76, 94 and 95: at every app open, until the account has a
  /// contact backup or this install counted [kContactBackupLaterLimit]
  /// "Later"s. Dismissible; the red line ([_buildTopLines]) stays meanwhile.
  Future<void> _offerContactBackupPrompt(
    AuthProvider auth,
    SettingsProvider settings,
    int userId,
  ) async {
    await Future.wait([
      auth.contactBackupReady,
      settings.loadContactBackupLaters(userId),
    ]);
    final due = shouldAskForContactBackup(
      awaitsPassword: auth.contactBackupAwaitsPassword,
      laters: settings.contactBackupLaters,
    );
    if (!mounted || !due) return;
    // The legacy-key dialog goes first; the sheet is offered after it closes.
    if (_legacyDialogOpen || _legacyKeyDue) {
      _contactBackupDeferred = true;
      return;
    }
    await _openContactBackupSheet();
  }

  /// Any exit without a saved backup counts one "Later" (decision 95).
  Future<void> _openContactBackupSheet() async {
    final auth = context.read<AuthProvider>();
    final settings = context.read<SettingsProvider>();
    final userId = auth.currentUser?.id;
    final saved = await showContactBackupPasswordSheet(context, auth: auth);
    if (saved || userId == null) return;
    settings.countContactBackupLater(userId).ignore();
  }

  void _onPushNeedsTap() {
    if (mounted) setState(() {});
  }

  /// Decision 90, E90a: the line's tap is the user gesture iOS asks for
  /// before it makes a push subscription.
  Future<void> _enableWebPush() async {
    final result = await PushService().requestWebPushFromUserGesture();
    if (!mounted) return;
    showWebPushRequestFeedback(context, result);
  }

  @override
  void dispose() {
    accountLockInFlight.removeListener(_onLockInFlight);
    appRouteObserver.unsubscribe(this);
    _legacyEnc?.removeListener(_maybeAskToReplaceLegacyKey);
    _legacyPasscode?.removeListener(_maybeAskToReplaceLegacyKey);
    _listCountdownTimer?.cancel();
    PushService.webPushNeedsTap.removeListener(_onPushNeedsTap);
    _messaging.removeListener(_onMessagingForSilentLine);
    _disarmPhraseOffer();
    _legacyEnc?.removeListener(_maybeOfferLock);
    _legacyPasscode?.removeListener(_maybeOfferLock);
    _lockSettings?.removeListener(_maybeOfferLock);
    super.dispose();
  }

  /// (lxxxiii) clause 1 + clause 4: the offer waits for an EXPLICIT
  /// `hasRecoveryPhrase: false` — never unknown, never true (an existing
  /// account reached through the lost-answer probe keeps whatever phrase it
  /// already holds, blob or not). On a lock platform the offer is the
  /// mandatory arming sequence ([_lockAtSignUp]); a plain tab keeps today's
  /// deferrable offer and arms nothing (H4).
  void _armPhraseOffer(EncryptionProvider enc) {
    void check() {
      if (enc.hasRecoveryPhrase == true) {
        // An existing account (the lost-answer probe): no registration door.
        _disarmPhraseOffer();
        return;
      }
      if (enc.hasRecoveryPhrase != false) return;
      // The mandatory words screen opens only once E2E can seal a copy, so it
      // can never be stuck on a button that cannot work.
      if (isLockPlatform() && !enc.isE2EReady) return;
      _disarmPhraseOffer();
      if (!mounted) return;
      if (isLockPlatform()) {
        unawaited(_lockAtSignUp(enc));
      } else {
        _openRecoveryKey(deferrable: true);
      }
    }

    _phraseOffer = (enc, check);
    enc.addListener(check);
    check();
  }

  void _disarmPhraseOffer() {
    final offer = _phraseOffer;
    if (offer == null) return;
    _phraseOffer = null;
    offer.$1.removeListener(offer.$2);
  }

  /// Any exit other than a saved backup is "later": snooze the Czaty line so
  /// it does not reappear under the screen the user just closed.
  Future<void> _openRecoveryKey({required bool deferrable}) async {
    final settings = context.read<SettingsProvider>();
    final userId = context.read<AuthProvider>().currentUser?.id;
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => RecoveryKeyScreen(deferrable: deferrable),
      ),
    );
    if (saved == true || !deferrable || userId == null) return;
    settings.snoozeBackupNudge(userId).ignore();
  }

  /// Lock by default (0.2.114): on a lock platform the registration door runs
  /// the shared arming sequence ([armAccountLock]) with the words screen in
  /// its mandatory form — words, one confirmed, the sealed copy stored, the
  /// first publish, then the enrolment. A failure at any step leaves the
  /// account NOT locked, says so, and offers the retry; "Później" there ends
  /// as an ordinary not-locked account that the next launch's screen picks
  /// up (slice 2). Never reached on a linked device: [armAccountLock] refuses
  /// anything but an explicitly not-locked account (H2).
  Future<void> _lockAtSignUp(EncryptionProvider enc) async {
    final connection = context.read<ConnectionProvider>();
    final auth = context.read<AuthProvider>();
    final userId = connection.currentUserId ?? auth.currentUser?.id;
    if (userId == null) return;
    _lockDoorActive = true;
    final controller = buildLinkCeremonyController(
      connection: connection,
      encryption: enc,
      auth: auth,
      userId: userId,
    );
    // The enrolment answer is routed to the registered sink. An open Devices
    // screen takes the slot back at every latch release, so each attempt
    // registers again (the latch is free there).
    void takeSink() => connection.registerProvisioningSink(controller);
    takeSink();
    try {
      Future<AccountLockResult> fullRun() => armAccountLock(
        controller: controller,
        encryption: enc,
        requireKnownNotLocked: true,
        showWords: () async {
          final saved = await Navigator.of(context).push<bool>(
            MaterialPageRoute(
              builder: (_) => const RecoveryKeyScreen(mandatory: true),
            ),
          );
          return mounted ? saved : null;
        },
      );
      var result = await fullRun();
      while (mounted &&
          !result.armed &&
          result.status != AccountLockStatus.notEligible &&
          result.status != AccountLockStatus.busy) {
        // Locked, but not with this phone's key: nothing to retry, only to say.
        final retryable = result.status != AccountLockStatus.lockedWithoutKey;
        if (await _askLockRetry(result, retryable: retryable) != true ||
            !mounted) {
          break;
        }
        // Words already stored: only the tail is re-run, never new words. The
        // tail asks the server for the lock state again before it sends.
        takeSink();
        result = result.backupStored
            ? await enrolAfterBackup(controller: controller, encryption: enc)
            : await fullRun();
      }
    } finally {
      _lockDoorActive = false;
      _lockOfferShown = true;
      connection.unregisterProvisioningSink(controller);
      controller.dispose();
    }
  }

  Future<bool?> _askLockRetry(
    AccountLockResult result, {
    required bool retryable,
  }) {
    final l10n = AppLocalizations.of(context);
    final enc = context.read<EncryptionProvider>();
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: Text(accountLockTitle(l10n, result.status)),
        content: Text(
          accountLockMessage(
                l10n,
                result.status,
                accountLocked: enc.accountLocked,
              ) ??
              l10n.accountLockFailedBody,
        ),
        actions: [
          TextButton(
            key: const Key('account-lock-later'),
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(
              retryable
                  ? l10n.recoveryKeyLaterAction
                  : MaterialLocalizations.of(dialogContext).okButtonLabel,
            ),
          ),
          if (retryable)
            FilledButton(
              key: const Key('account-lock-retry'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(l10n.accountLockRetryAction),
            ),
        ],
      ),
    );
  }

  void _onLockInFlight() {
    if (mounted) setState(() {});
  }

  void _snoozeBackupNudge() {
    final userId = context.read<AuthProvider>().currentUser?.id;
    if (userId == null) return;
    context.read<SettingsProvider>().snoozeBackupNudge(userId).ignore();
  }

  /// (lxxxiii) clause 3: the one muted line for an account the server
  /// EXPLICITLY reported as having no recovery phrase, or null.
  Widget? _buildBackupNudge() {
    final enc = context.watch<EncryptionProvider>();
    // Lock by default (item 5): an existing account that is not locked gets
    // the same muted line, and it leads to the "Zabezpiecz konto" screen (the
    // way back after "Później"), whatever its phrase state.
    // A run of the arming sequence is going: the line must not lead to a
    // second one (the door's tail owns the one provisioning-sink slot).
    final lockPending = lockOfferPending(enc);
    if (lockPending && (accountLockInFlight.value || _lockDoorActive)) {
      return null;
    }
    final show = shouldShowBackupNudge(
      hasRecoveryPhrase: lockPending ? false : enc.hasRecoveryPhrase,
      dismissedAt: context.watch<SettingsProvider>().backupNudgeDismissedAt,
      now: DateTime.now(),
    );
    if (!show) return null;
    return BackupNudgeLine(
      title: lockPending ? AppLocalizations.of(context).lockNudgeTitle : null,
      onTap: lockPending
          ? () => unawaited(_openSecureAccount())
          : () => _openRecoveryKey(deferrable: false),
      onDismiss: _snoozeBackupNudge,
    );
  }

  Future<void> _openSecureAccount() async {
    if (accountLockInFlight.value) return;
    await Navigator.of(context).push<bool>(
      MaterialPageRoute(builder: (_) => const SecureAccountScreen()),
    );
  }

  /// Decision 101 B: on the account's primary, the linked device silent for
  /// 30 days that was not kept, or null. "Remove" opens the Devices screen,
  /// which runs its revoke and shows how it went.
  Widget? _buildSiblingSilentLine() {
    final sibling = _siblingToUnlink;
    if (sibling == null) return null;
    return SiblingSilentLine(
      name: sibling.name,
      onKeep: () => context
          .read<MessagingProvider>()
          .keepSibling(sibling.deviceId)
          .ignore(),
      onRemove: () => Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => DevicesScreen(revokeDeviceId: sibling.deviceId),
        ),
      ),
    );
  }

  /// The lines above the chat list: the encrypted store would not open
  /// (hardening plan A3), notifications off (E90a), decision 94's
  /// contact-backup line and decision 101 B's silent device, all red, then
  /// the phrase nudge; null when none is due.
  Widget? _buildTopLines() {
    final l10n = AppLocalizations.of(context);
    final askBackup = shouldAskForContactBackup(
      awaitsPassword: context.watch<AuthProvider>().contactBackupAwaitsPassword,
      laters: context.watch<SettingsProvider>().contactBackupLaters,
    );
    final lines = [
      if (context.watch<ConnectionProvider>().contactStoreFailed)
        AlertLine(
          text: l10n.contentStoreFailedLine,
          icon: Icons.sd_card_alert_outlined,
          tapKey: const Key('content-store-failed-alert'),
          onTap: () =>
              context.read<ConnectionProvider>().retryContactStore().ignore(),
        ),
      if (PushService.webPushNeedsTap.value)
        AlertLine(
          text: l10n.webPushOffLine,
          icon: Icons.notifications_off_outlined,
          tapKey: const Key('web-push-off-alert'),
          onTap: _enableWebPush,
        ),
      if (askBackup)
        AlertLine(
          text: l10n.contactBackupAlertLine,
          icon: Icons.warning_amber_rounded,
          tapKey: const Key('contact-backup-alert'),
          onTap: _openContactBackupSheet,
        ),
      ?_buildSiblingSilentLine(),
      ?_buildBackupNudge(),
    ];
    if (lines.isEmpty) return null;
    if (lines.length == 1) return lines.single;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: lines,
    );
  }

  void _openChat(int conversationId) {
    final convs = context.read<ConversationsProvider>();
    final width = MediaQuery.of(context).size.width;
    if (width >= AppConstants.layoutBreakpointDesktop) {
      // Desktop: only set active so ChatDetailScreen shows; it will call openConversation (avoids double getMessages)
      convs.setActiveConversation(conversationId);
    } else {
      // Mobile: only navigate; ChatDetailScreen initState will call openConversation (avoids double getMessages)
      Navigator.of(context).push(
        instantOpaqueRoute(
          builder: (_) => ChatDetailScreen(conversationId: conversationId),
        ),
      );
    }
  }

  Future<void> _showNewChatPicker() async {
    final friends = context.read<FriendsProvider>();
    final choice = await showChatHoneycombPicker(
      context,
      friends: friends.friends,
      inviters: [for (final request in friends.friendRequests) request.sender],
    );
    if (choice == null || !mounted) return;

    switch (choice) {
      case ChatPickerReviewInvitations() || ChatPickerInviteNew():
        // Reviewing inbound invitations and inviting someone new are the
        // same destination: InvitationsScreen owns both halves of the
        // relationship layer (and the accept/decline retry machinery).
        await _openInvitations();
      case ChatPickerFriend(:final friend):
        _startChatWith(friend.id);
    }
  }

  /// The "+" badge counts inbound invitations, so the sheet behind it has to
  /// reach them. Accepting stays in `InvitationsScreen`, which owns the
  /// failure and retry machinery; this only routes there and back.
  Future<void> _openInvitations() async {
    final peerUserId = await Navigator.of(
      context,
    ).push<int>(MaterialPageRoute(builder: (_) => const InvitationsScreen()));
    if (peerUserId == null || !mounted) return;
    _startChatWith(peerUserId);
  }

  void _startChatWith(int userId) {
    final convs = context.read<ConversationsProvider>();
    final existingConversation = convs.conversations
        .where((conversation) => convs.getOtherUser(conversation)?.id == userId)
        .firstOrNull;
    if (existingConversation != null) {
      _openChat(existingConversation.id);
      return;
    }

    // No chat row yet: startConversation shows the friend's chat locally and
    // names it as the pending open, which the build path below consumes
    // through this screen's normal open-chat path.
    convs.startConversation(userId);
  }

  void _deleteConversation(int conversationId) {
    // Dialog is handled by Dismissible widget in ConversationTile
    // This method is called after user confirms in swipe-to-delete dialog
    final msg = context.read<MessagingProvider>();
    final convs = context.read<ConversationsProvider>();
    // Clear message state in sync with optimistic list removal (see deleteConversation).
    msg.onConversationsRemovedForUser([conversationId]);
    convs.deleteConversation(conversationId);
  }

  @override
  Widget build(BuildContext context) {
    final convs = context.watch<ConversationsProvider>();
    if (convs.pendingOpenConversationId != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final conversationId = context
            .read<ConversationsProvider>()
            .consumePendingOpen();
        if (conversationId != null && mounted) {
          _openChat(conversationId);
        }
      });
    }

    final layout = LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop =
            constraints.maxWidth >= AppConstants.layoutBreakpointDesktop;
        if (isDesktop) {
          return _buildDesktopLayout();
        }
        return _buildMobileLayout();
      },
    );
    // The door's last step (publish wait, enrolment, status check) can take
    // most of a minute on a slow link: say so, and take no taps meanwhile.
    if (!(_lockDoorActive && accountLockInFlight.value)) return layout;
    final l10n = AppLocalizations.of(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        layout,
        Positioned.fill(
          child: AbsorbPointer(
            child: Material(
              key: const Key('account-lock-progress'),
              color: Colors.black54,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(),
                    const SizedBox(height: 16),
                    Text(
                      l10n.accountLockInProgress,
                      style: const TextStyle(color: Colors.white),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildMobileLayout() {
    // Floating glass chrome: the list runs full-bleed behind the header
    // capsules (and behind the bottom nav via MainShell's extendBody);
    // clearance is applied as list padding, not layout slots. While a top
    // line is up it takes the header clearance itself and the list starts
    // below it — the line has to exist in the skeleton, empty and populated
    // states alike, so it cannot be a list item.
    final nudge = _buildTopLines();
    return Stack(
      children: [
        Positioned.fill(
          child: nudge == null
              ? _buildConversationList(floatingChrome: true)
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(
                      height:
                          MediaQuery.paddingOf(context).top +
                          MainTabScreenHeader.clearance,
                    ),
                    nudge,
                    Expanded(child: _buildConversationList()),
                  ],
                ),
        ),
        Positioned(top: 0, left: 0, right: 0, child: _buildCustomHeader()),
      ],
    );
  }

  Widget _buildCustomHeader() {
    final auth = context.watch<AuthProvider>();
    final colorScheme = Theme.of(context).colorScheme;
    final user = auth.currentUser;
    final l10n = AppLocalizations.of(context);
    return MainTabScreenHeader(
      title: l10n.chat,
      leading: Semantics(
        button: true,
        label: l10n.avatarOpenProfileSemantics,
        child: GestureDetector(
          onTap: widget.onAvatarTap,
          child: AvatarCircle(
            displayName: user?.username ?? '',
            radius: 22,
            profilePictureUrl: user?.profilePictureUrl,
            avatar: user?.avatar,
          ),
        ),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Zangi parity (owner ask): the padlock sits immediately left of
          // `+`, lower emphasis than it. Enabled → lock the app right now;
          // not configured → open the setup screen, so the Chats screen is a
          // door to the feature and not just a switch for it.
          Consumer<PasscodeProvider>(
            builder: (context, passcode, _) => IconButton(
              key: const Key('conversations-passcode-button'),
              icon: Icon(
                passcode.isEnabled ? Icons.lock_outline : Icons.lock_open,
                color: colorScheme.onSurface,
                size: 22,
              ),
              tooltip: passcode.isEnabled
                  ? l10n.passcodeLockNowTooltip
                  : l10n.passcodeSetUpTooltip,
              onPressed: () {
                if (passcode.isEnabled) {
                  passcode.lockNow();
                  return;
                }
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => const PasscodeLockScreen(),
                  ),
                );
              },
            ),
          ),
          Stack(
            clipBehavior: Clip.none,
            children: [
              IconButton(
                key: const Key('conversations-new-chat-button'),
                icon: Icon(
                  Icons.add_circle_outline,
                  color: colorScheme.primary,
                  size: 28,
                ),
                onPressed: _showNewChatPicker,
                tooltip: l10n.chatPickerOpenTooltip,
              ),
              Consumer<FriendsProvider>(
                builder: (context, friends, _) {
                  if (friends.pendingRequestsCount == 0) {
                    return const SizedBox.shrink();
                  }
                  return Positioned(
                    right: 2,
                    top: 2,
                    // Pointy-top hex like every other badge in the app (owner
                    // ruling 2026-08-03: no circles for counts).
                    child: HexCountBadge(
                      label: '${friends.pendingRequestsCount}',
                      size: 18,
                      background: colorScheme.error,
                      textStyle: RpgTheme.bodyFont(
                        fontSize: 10,
                        color: colorScheme.onError,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDesktopLayout() {
    final convs = context.watch<ConversationsProvider>();
    final borderColor = FireplaceColors.of(context).convItemBorder;

    return Scaffold(
      body: Row(
        children: [
          SizedBox(
            width: 320,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildCustomHeader(),
                ?_buildTopLines(),
                Expanded(child: _buildConversationList()),
              ],
            ),
          ),
          Container(width: 1, color: borderColor),
          Expanded(
            child: convs.activeConversationId != null
                ? ChatDetailScreen(
                    conversationId: convs.activeConversationId!,
                    isEmbedded: true,
                  )
                : Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.chat_bubble_outline,
                          size: 64,
                          color: FireplaceColors.of(context).mutedText,
                        ),
                        const SizedBox(height: 16),
                        Text(
                          AppLocalizations.of(context).selectAConversation,
                          style: RpgTheme.bodyFont(
                            fontSize: 16,
                            color: FireplaceColors.of(context).mutedText,
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildConversationList({bool floatingChrome = false}) {
    final convs = context.watch<ConversationsProvider>();
    final conversations = convs.sortedConversations;
    final isDark = RpgTheme.isDark(context);
    final mutedColor = FireplaceColors.of(context).mutedText;

    final media = MediaQuery.paddingOf(context);
    final listPadding = floatingChrome
        ? EdgeInsets.fromLTRB(
            8,
            media.top + MainTabScreenHeader.clearance,
            8,
            media.bottom + 8,
          )
        : EdgeInsets.fromLTRB(8, 8, 8, media.bottom + 8);

    // Show the loading skeleton only while the contact store has not been read
    // yet AND nothing local can be shown: the read happens before the socket,
    // and a cold start with no network must paint the list, not shimmer
    // through ~31 s of reconnect backoff. On a known connection error fall
    // through to the empty state so it never shimmers forever.
    if (!convs.hasLoadedConversations &&
        conversations.isEmpty &&
        context.watch<ConnectionProvider>().errorMessage == null) {
      return ConversationListSkeleton(padding: listPadding);
    }

    if (conversations.isEmpty) {
      return Padding(
        padding: listPadding,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.forum_outlined, size: 48, color: mutedColor),
                const SizedBox(height: 16),
                Text(
                  AppLocalizations.of(context).noConversationsYet,
                  style: RpgTheme.bodyFont(fontSize: 16, color: mutedColor),
                ),
                const SizedBox(height: 8),
                Text(
                  AppLocalizations.of(context).startNewChatToBegin,
                  style: RpgTheme.bodyFont(
                    fontSize: 13,
                    color: isDark
                        ? RpgTheme.timeColorDark
                        : RpgTheme.textSecondaryLight,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    // Rows carry their own spacing and rounded surface now (live rows are
    // tinted, cold rows shrink); hairline dividers fought that hierarchy.
    // (lxxxviii) A1: a last message's stored plaintext can only be read once
    // the E2E layer is up, so the rows ask again when it comes up.
    return Selector<EncryptionProvider, bool>(
      selector: (_, encryption) => encryption.isE2EReady,
      builder: (context, _, _) => ListView.builder(
        padding: listPadding,
        itemCount: conversations.length,
        itemBuilder: (context, index) {
          final conv = conversations[index];
          final otherUser = convs.getOtherUser(conv);
          final displayName = convs.getOtherUserUsername(conv);
          final lastMsg = convs.lastMessages[conv.id];
          final unreadCount = convs.getUnreadCount(conv.id);
          // Every last message is a box message or a local row: its words are
          // plaintext already.
          return Selector<MessagingProvider, bool>(
            selector: (_, messaging) => messaging.isPartnerTyping(conv.id),
            builder: (context, isTyping, _) {
              return ConversationTile(
                key: ValueKey<int>(conv.id),
                conversationId: conv.id,
                displayName: displayName,
                lastMessage: lastMsg,
                heldArrivalAt: convs.heldArrivalOf(conv.id),
                isActive: conv.id == convs.activeConversationId,
                unreadCount: unreadCount,
                isMuted: conv.isNotificationMuted,
                onTap: () => _openChat(conv.id),
                onDelete: () => _deleteConversation(conv.id),
                otherUser: otherUser,
                isTyping: isTyping,
                calmHold:
                    otherUser != null &&
                    context.select<MessagingProvider, bool>(
                      (m) => m.calmHoldState(otherUser.id) != null,
                    ),
              );
            },
          );
        },
      ),
    );
  }
}

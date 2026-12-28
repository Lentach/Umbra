import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../providers/auth_provider.dart';
import '../providers/encryption_provider.dart';
import '../theme/rpg_theme.dart';
import '../widgets/glass/glass_top_bar.dart';
import '../widgets/identity_reset_pending_banner.dart'
    show identityResetRemainingLabel;
import '../widgets/recovery_phrase_prompt.dart' show startIdentityResetFlow;
import 'link_restore_section.dart';

/// (lxxiii) clause 3: an enrolled account that lost its keys meets a GATE,
/// not a banner. Rendered by `AuthGate` ABOVE the (still mounted, `Offstage`)
/// `MainShell` while `needsDeviceLink || identityCheckUnavailable` — the
/// socket, the guard's round trip and the reset hydration all live under the
/// shell, so unmounting it would starve this screen of the very state that
/// opens it.
///
/// An account has one phone, and the 12 words bring it onto this one: the page
/// leads with them. It starts no link ceremony and takes no link code.
///
/// ONE screen, four states chosen by PROVIDER state, never by navigation:
/// (a) words — [LinkRestoreSection], open by itself; (b) reset pending — the
/// countdown + cancel, the words still below; (c) unknown — spinner + retry,
/// never a keyless shell; (d) this phone's old messages would go
/// ([EncryptionProvider.restoreMayStartFresh]) — state (a) with that said
/// first, and the words only after a tap.
class DeviceLinkGateScreen extends StatefulWidget {
  const DeviceLinkGateScreen({super.key});

  @override
  State<DeviceLinkGateScreen> createState() => _DeviceLinkGateScreenState();
}

class _DeviceLinkGateScreenState extends State<DeviceLinkGateScreen> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    // One tick a minute keeps the reset countdown honest without repainting
    // the gate every second (same cadence as IdentityResetPendingBanner).
    _ticker = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  static bool _isCheckingOnly(EncryptionProvider e) =>
      e.identityCheckUnavailable && !e.needsDeviceLink;

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final encryption = context.watch<EncryptionProvider>();

    final resetDeadline = encryption.identityResetDeadline;
    final resetPending = resetDeadline != null;
    // (c): the guard could not be asked and nothing else is known — never a
    // keyless shell, and no words asked for against an unknown verdict.
    final checkingOnly = _isCheckingOnly(encryption);

    final children = <Widget>[];
    if (resetPending) {
      children.addAll(_resetPendingSection(context, resetDeadline));
      children.add(const SizedBox(height: 32));
    }
    if (checkingOnly && !resetPending) {
      children.addAll(_checkingSection(context));
    } else {
      children.add(
        Text(
          encryption.restoreMayStartFresh
              ? l10n.linkGateStaleBody
              : l10n.linkGateScanBody,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
      );
    }

    // In the order the doors deserve: the (lxxviii) clause-3 phrase
    // restore FIRST — it brings back the same identity in seconds — then the
    // reset door on every state EXCEPT reset-pending ((lxxii)'s two-buttons
    // rule — a running ceremony already answers `existing`), then sign-out
    // on every state (keys and history untouched). The restore section used
    // to be last: on a Pixel 7 it sat below the fold, under "Rozpocznij
    // reset", so a wiped user read "new keys after 6 h, old history lost"
    // before finding the door that keeps their keys (Run C, 2026-09-22).
    children.add(const SizedBox(height: 24));
    // Stable key: the sections above come and go, which shifts this widget's
    // column index. Without a key the typed words would be lost every time
    // the countdown arrives.
    children.add(
      LinkRestoreSection(
        key: const ValueKey('link-gate-words'),
        opensItself: !checkingOnly,
      ),
    );
    children.add(const SizedBox(height: 16));
    // Where no words work the section itself says to make new ones there.
    if (!checkingOnly && encryption.hasRecoveryPhrase != false) {
      children.add(
        Text(
          encryption.restoreMayStartFresh
              ? l10n.linkGateOtherPhoneHint
              : l10n.linkGateOldPhoneHint,
          key: const Key('link-gate-old-phone-hint'),
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
      );
      children.add(const SizedBox(height: 16));
    }
    if (!resetPending) {
      children.addAll([
        const SizedBox(height: 16),
        Text(
          encryption.restoreMayStartFresh
              ? l10n.linkGateNoOtherPhoneQuestion
              : l10n.linkGateNoPrimaryQuestion,
          textAlign: TextAlign.center,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          l10n.linkGateResetHint,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 12),
        OutlinedButton(
          key: const Key('link-gate-start-reset'),
          onPressed: () => startIdentityResetFlow(context),
          child: Text(l10n.identityResetStartAction),
        ),
        const SizedBox(height: 16),
      ]);
    }
    children.add(
      TextButton(
        key: const Key('link-gate-logout'),
        onPressed: () => context.read<AuthProvider>().logout(),
        style: TextButton.styleFrom(foregroundColor: colors.onSurfaceVariant),
        child: Text(l10n.linkGateLogoutAction),
      ),
    );

    return Scaffold(
      key: const Key('device-link-gate'),
      backgroundColor: theme.scaffoldBackgroundColor,
      extendBodyBehindAppBar: true,
      // No back arrow: this is not a route, and there is nothing behind it a
      // keyless install may use.
      appBar: GlassTopBar(
        title: Text(
          l10n.linkGateTitle,
          style: RpgTheme.bodyFont(
            fontSize: 16,
            color: colors.onSurface,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      body: SingleChildScrollView(
        padding: EdgeInsets.only(
          top:
              MediaQuery.paddingOf(context).top +
              GlassTopBar.capsuleHeight +
              16,
          bottom: MediaQuery.paddingOf(context).bottom + 24,
          left: 24,
          right: 24,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
  }

  /// State (b): a §6.2 ceremony is counting down. Cancel is one tap; the
  /// start-reset door is HIDDEN (two "start" buttons for one ceremony would
  /// answer `existing`), and the words stay below: words that work end the
  /// ceremony themselves (the server does it, #519).
  List<Widget> _resetPendingSection(BuildContext context, DateTime deadline) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final phraseTooNew = context.select<EncryptionProvider, bool>(
      (e) =>
          e.identityResetRequestStatus ==
          EncryptionProvider.identityResetPhraseTooNewStatus,
    );
    return [
      Text(
        l10n.linkGateResetPendingTitle,
        textAlign: TextAlign.center,
        style: theme.textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w700,
        ),
      ),
      const SizedBox(height: 8),
      Text(
        l10n.linkGateResetPendingBody(
          identityResetRemainingLabel(l10n, deadline),
        ),
        textAlign: TextAlign.center,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: colors.onSurfaceVariant,
        ),
      ),
      if (phraseTooNew) ...[
        const SizedBox(height: 8),
        // A `phrase_too_new` answer is not a refusal: the ceremony IS
        // running, just at the full 72 h. Say why.
        Text(
          l10n.linkGateResetPhraseTooNew,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(color: colors.error),
        ),
      ],
      const SizedBox(height: 12),
      OutlinedButton(
        key: const Key('link-gate-cancel-reset'),
        onPressed: () => context.read<EncryptionProvider>().cancelIdentityReset(),
        child: Text(l10n.identityResetCancelAction),
      ),
    ];
  }

  /// State (c): the guard answered UNKNOWN — the server could not be asked
  /// whether this account already holds keys. Retry re-runs the E2E init.
  List<Widget> _checkingSection(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    return [
      const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      ),
      Text(
        l10n.linkGateCheckingTitle,
        textAlign: TextAlign.center,
        style: theme.textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w700,
        ),
      ),
      const SizedBox(height: 8),
      Text(
        l10n.linkGateCheckingBody,
        textAlign: TextAlign.center,
        style: theme.textTheme.bodyMedium?.copyWith(
          color: colors.onSurfaceVariant,
        ),
      ),
      const SizedBox(height: 12),
      OutlinedButton(
        key: const Key('link-gate-retry'),
        onPressed: () =>
            context.read<EncryptionProvider>().retryE2EInit().ignore(),
        child: Text(l10n.linkGateRetryAction),
      ),
    ];
  }
}

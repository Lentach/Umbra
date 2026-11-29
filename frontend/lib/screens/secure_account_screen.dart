import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../providers/auth_provider.dart';
import '../providers/connection_provider.dart';
import '../providers/encryption_provider.dart';
import '../providers/settings_provider.dart';
import '../services/device_link/identity_backup.dart';
import '../services/device_link/link_ceremony_controller.dart';
import '../theme/rpg_theme.dart';
import '../utils/account_lock_arming.dart';
import '../utils/account_lock_messages.dart';
import '../widgets/glass/glass_top_bar.dart';
import '../widgets/top_snackbar.dart';
import 'recovery_key_screen.dart';

/// Lock by default (0.2.114), item 5 + 6: the screen that locks an EXISTING
/// account that is not locked yet.
///
/// Opened once per launch by the chat list when [lockOfferPending] holds, and
/// again by the chat-list reminder line and the Settings row. It explains in
/// two sentences what the lock does and costs, then runs the one arming
/// sequence of `account_lock_arming.dart`:
///
///  * no words yet: the words screen with NEW words, then the sequence;
///  * words already saved ("Mam swoje 12 słów"): the person types them and
///    [keepWordsAndArm] proves them against the stored copy before anything
///    is sent; "Daj mi nowe słowa" is the new-words path with the existing
///    "the old words stop working" warning;
///  * a saved phrase with no copy that can be opened (legacy verifier): only
///    new words.
///
/// "Później" postpones it ([SettingsProvider.postponeLockOffer]); the reminder
/// line and the Settings row lead back here. Pops `true` once the account is
/// locked.
class SecureAccountScreen extends StatefulWidget {
  const SecureAccountScreen({super.key, this.codec});

  /// Test seam for the sealed-copy codec.
  final IdentityBackupCodec? codec;

  @override
  State<SecureAccountScreen> createState() => _SecureAccountScreenState();
}

class _SecureAccountScreenState extends State<SecureAccountScreen> {
  final TextEditingController _words = TextEditingController();
  bool _typing = false;
  bool _busy = false;
  AccountLockStatus? _failure;

  @override
  void dispose() {
    _words.dispose();
    super.dispose();
  }

  Future<T> _withController<T>(
    Future<T> Function(LinkCeremonyController controller) run,
  ) async {
    final connection = context.read<ConnectionProvider>();
    final auth = context.read<AuthProvider>();
    final encryption = context.read<EncryptionProvider>();
    final userId = connection.currentUserId ?? auth.currentUser!.id;
    final controller = buildLinkCeremonyController(
      connection: connection,
      encryption: encryption,
      auth: auth,
      userId: userId,
    );
    connection.registerProvisioningSink(controller);
    try {
      return await run(controller);
    } finally {
      connection.unregisterProvisioningSink(controller);
      controller.dispose();
    }
  }

  Future<void> _finish(AccountLockResult result) async {
    if (!mounted) return;
    // Locked is locked, whatever way it came about (the lock landed while a
    // lost answer was still being settled): done, not a failure.
    if (result.armed ||
        (result.status == AccountLockStatus.notEligible &&
            context.read<EncryptionProvider>().accountLocked == true)) {
      showTopSnackBar(context, AppLocalizations.of(context).secureAccountDone);
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _busy = false;
      _failure = result.status;
    });
  }

  /// New words: the words screen, then the shared tail.
  Future<void> _newWords() async {
    if (_busy) return;
    final encryption = context.read<EncryptionProvider>();
    setState(() {
      _busy = true;
      _failure = null;
    });
    final result = await _withController(
      (controller) => armAccountLock(
        controller: controller,
        encryption: encryption,
        requireKnownNotLocked: true,
        showWords: () async {
          final saved = await Navigator.of(context).push<bool>(
            MaterialPageRoute(builder: (_) => const RecoveryKeyScreen()),
          );
          return mounted ? saved : null;
        },
      ),
    );
    await _finish(result);
  }

  Future<void> _keepWords() async {
    if (_busy) return;
    final encryption = context.read<EncryptionProvider>();
    setState(() {
      _busy = true;
      _failure = null;
    });
    final result = await _withController(
      (controller) => keepWordsAndArm(
        controller: controller,
        encryption: encryption,
        typedWords: _words.text,
        codec: widget.codec,
        confirmReplaceCopy: _confirmReplaceCopy,
      ),
    );
    await _finish(result);
  }

  /// The stored copy holds other keys than this phone: say so, and send
  /// nothing unless the person agrees. Cancel is the default.
  Future<bool> _confirmReplaceCopy({required bool ownKeyUnreadable}) async {
    if (!mounted) return false;
    final l10n = AppLocalizations.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        // "Older keys" is only said when the copy really was compared with a
        // key this install could read.
        title: Text(
          ownKeyUnreadable
              ? l10n.secureAccountUnreadableCopyTitle
              : l10n.secureAccountOlderCopyTitle,
        ),
        content: Text(
          ownKeyUnreadable
              ? l10n.secureAccountUnreadableCopyBody
              : l10n.secureAccountOlderCopyBody,
        ),
        actions: [
          TextButton(
            key: const Key('secure-account-replace-cancel'),
            autofocus: true,
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(
              MaterialLocalizations.of(dialogContext).cancelButtonLabel,
            ),
          ),
          TextButton(
            key: const Key('secure-account-replace-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.secureAccountOlderCopyContinue),
          ),
        ],
      ),
    );
    return ok == true;
  }

  void _later() {
    final userId = context.read<AuthProvider>().currentUser?.id;
    if (userId != null) {
      context.read<SettingsProvider>().postponeLockOffer(userId).ignore();
    }
    Navigator.of(context).pop(false);
  }

  String? _failureText(AppLocalizations l10n) {
    final failure = _failure;
    if (failure == null) return null;
    return accountLockMessage(
      l10n,
      failure,
      accountLocked: context.read<EncryptionProvider>().accountLocked,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final encryption = context.watch<EncryptionProvider>();
    // The stored copy can be opened by the words only when there is one and
    // it is not a legacy verifier-only phrase (`recoveryKeyLegacy`).
    final canKeep =
        encryption.hasRecoveryPhrase == true &&
        encryption.hasIdentityBackup == true &&
        encryption.recoveryKeyLegacy != true;
    final hasWords = encryption.hasRecoveryPhrase == true;
    final failure = _failureText(l10n);
    final wrong = _failure == AccountLockStatus.wrongWords;

    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        backgroundColor: theme.scaffoldBackgroundColor,
        extendBodyBehindAppBar: true,
        appBar: GlassTopBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back),
            tooltip: MaterialLocalizations.of(context).backButtonTooltip,
            onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          ),
          title: Text(
            l10n.secureAccountTitle,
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
            children: [
              Text(
                l10n.secureAccountBody,
                key: const Key('secure-account-body'),
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 20),
              if (canKeep && _typing) ...[
                TextField(
                  key: const Key('secure-account-words-field'),
                  controller: _words,
                  enabled: !_busy,
                  autofocus: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  minLines: 2,
                  maxLines: 3,
                  onChanged: (_) {
                    if (_failure != null) setState(() => _failure = null);
                  },
                  decoration: InputDecoration(
                    hintText: l10n.secureAccountWordsHint,
                    errorText: wrong ? l10n.secureAccountWrongWords : null,
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  l10n.secureAccountAgeNote,
                  key: const Key('secure-account-age-note'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton(
                  key: const Key('secure-account-keep-submit'),
                  onPressed: _busy ? null : _keepWords,
                  child: _busy
                      ? const SizedBox(
                          height: 18,
                          width: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(l10n.secureAccountKeepAction),
                ),
                const SizedBox(height: 8),
              ] else if (canKeep) ...[
                FilledButton(
                  key: const Key('secure-account-have-words'),
                  onPressed: _busy ? null : () => setState(() => _typing = true),
                  child: Text(l10n.secureAccountHaveWords),
                ),
                const SizedBox(height: 8),
              ],
              if (hasWords) ...[
                Text(
                  l10n.recoveryKeyReplacesExisting,
                  key: const Key('secure-account-replaces-existing'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.error,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
              ],
              if (hasWords)
                OutlinedButton(
                  key: const Key('secure-account-new-words'),
                  onPressed: _busy ? null : _newWords,
                  child: Text(l10n.secureAccountNewWords),
                )
              else
                FilledButton(
                  key: const Key('secure-account-start'),
                  onPressed: _busy ? null : _newWords,
                  child: Text(l10n.secureAccountStart),
                ),
              if (failure != null && !wrong) ...[
                const SizedBox(height: 12),
                Text(
                  failure,
                  key: const Key('secure-account-error'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.error,
                  ),
                ),
              ],
              const SizedBox(height: 8),
              TextButton(
                key: const Key('secure-account-later'),
                onPressed: _busy ? null : _later,
                child: Text(l10n.recoveryKeyLaterAction),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

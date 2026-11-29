import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../providers/auth_provider.dart';
import '../providers/connection_provider.dart';
import '../providers/encryption_provider.dart';
import '../services/device_link/identity_backup.dart';
import '../theme/rpg_theme.dart';
import '../utils/account_lock_arming.dart';
import '../utils/account_lock_messages.dart';
import '../utils/web_display_mode.dart';
import '../widgets/recovery_words_field.dart';

/// Lock by default (0.2.114), items 10-13: the screen a FRESH install of a
/// NOT-locked account meets when the server holds a copy of its keys sealed
/// under the 12 words ([EncryptionProvider.keepKeysPending]).
///
/// `AuthGate` shows it in place of the shell (kept offstage, like the link
/// gate) and no identity is minted while it is up; a restart shows it again.
///
///  * the right words keep the account's identity (the stored keys are adopted
///    and published with the restore proof, so friends see no key change);
///    on a lock platform the lock is then armed with the SAME words, typed
///    once (they are held here for that one call and dropped);
///  * "Kontynuuj bez słów (nowe klucze)" is today's silent mint;
///  * a copy of OLDER keys is never used: only the mint is offered.
///
/// A plain browser tab never arms the lock (H4).
class KeepKeysWordsScreen extends StatefulWidget {
  const KeepKeysWordsScreen({super.key, this.codec});

  /// Test seam for the sealed-copy codec the arming sequence re-seals with.
  final IdentityBackupCodec? codec;

  @override
  State<KeepKeysWordsScreen> createState() => _KeepKeysWordsScreenState();
}

class _KeepKeysWordsScreenState extends State<KeepKeysWordsScreen> {
  final TextEditingController _words = TextEditingController();
  bool _working = false;
  bool _arming = false;
  KeepKeysResult? _failure;

  /// Set once the keys are kept but the person has something to read first.
  String? _notice;

  @override
  void dispose() {
    _words.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_working) return;
    final encryption = context.read<EncryptionProvider>();
    final typed = _words.text;
    setState(() {
      _working = true;
      _failure = null;
    });
    final result = await encryption.restoreKeptKeys(typed);
    if (!mounted) return;
    switch (result) {
      case KeepKeysResult.restored:
      case KeepKeysResult.restoredOldServer:
        _words.clear();
        await _afterRestore(
          typed,
          oldServer: result == KeepKeysResult.restoredOldServer,
        );
      case KeepKeysResult.busy:
      case KeepKeysResult.malformed:
      case KeepKeysResult.wrongWords:
      case KeepKeysResult.noCopy:
      case KeepKeysResult.fetchFailed:
      case KeepKeysResult.staleCopy:
      case KeepKeysResult.refused:
      case KeepKeysResult.failed:
        setState(() {
          _working = false;
          _failure = result;
        });
    }
  }

  /// The keys are kept. On a lock platform the lock is armed with the words
  /// just typed; in a plain tab nothing is armed (H4).
  Future<void> _afterRestore(String typed, {required bool oldServer}) async {
    final encryption = context.read<EncryptionProvider>();
    final l10n = AppLocalizations.of(context);
    if (!isLockPlatform()) {
      if (oldServer) {
        setState(() {
          _working = false;
          _notice = l10n.keepKeysOldServerNeedsLock;
        });
        return;
      }
      encryption.finishKeepKeys();
      return;
    }
    setState(() => _arming = true);
    final connection = context.read<ConnectionProvider>();
    final auth = context.read<AuthProvider>();
    final result = await withLockCeremony(
      connection: connection,
      auth: auth,
      encryption: encryption,
      run: (controller) => armAfterKeptKeys(
        controller: controller,
        encryption: encryption,
        typedWords: typed,
        codec: widget.codec,
      ),
    );
    if (!mounted) return;
    if (result.armed ||
        (result.status == AccountLockStatus.notEligible &&
            encryption.accountLocked == true)) {
      encryption.finishKeepKeys();
      return;
    }
    final why = accountLockMessage(
      AppLocalizations.of(context),
      result.status,
      accountLocked: encryption.accountLocked,
    );
    setState(() {
      _working = false;
      _arming = false;
      _notice = [
        AppLocalizations.of(context).keepKeysNotLockedYet,
        ?why,
      ].join('\n\n');
    });
  }

  Future<void> _continueWithout() async {
    if (_working) return;
    setState(() => _working = true);
    await context.read<EncryptionProvider>().continueWithoutWords();
    if (mounted) setState(() => _working = false);
  }

  String? _failureText(AppLocalizations l10n) => switch (_failure) {
    null || KeepKeysResult.wrongWords || KeepKeysResult.malformed => null,
    KeepKeysResult.staleCopy => l10n.keepKeysStale,
    KeepKeysResult.fetchFailed => l10n.keepKeysFetchFailed,
    KeepKeysResult.noCopy => l10n.keepKeysNoCopy,
    KeepKeysResult.refused => l10n.keepKeysRefused,
    KeepKeysResult.restored ||
    KeepKeysResult.restoredOldServer ||
    KeepKeysResult.failed ||
    KeepKeysResult.busy => l10n.keepKeysFailed,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final stale = _failure == KeepKeysResult.staleCopy;
    final fieldError = switch (_failure) {
      KeepKeysResult.wrongWords => l10n.secureAccountWrongWords,
      KeepKeysResult.malformed => l10n.recoveryPhraseMalformed,
      _ => null,
    };
    final failure = _failureText(l10n);

    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: theme.scaffoldBackgroundColor,
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      l10n.keepKeysTitle,
                      key: const Key('keep-keys-title'),
                      textAlign: TextAlign.center,
                      style: RpgTheme.bodyFont(
                        fontSize: 18,
                        color: colors.onSurface,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 16),
                    if (_notice != null) ...[
                      Text(
                        _notice!,
                        key: const Key('keep-keys-notice'),
                        style: theme.textTheme.bodyMedium,
                      ),
                      const SizedBox(height: 20),
                      FilledButton(
                        key: const Key('keep-keys-done'),
                        onPressed: () => context
                            .read<EncryptionProvider>()
                            .finishKeepKeys(),
                        child: Text(l10n.keepKeysDone),
                      ),
                    ] else ...[
                      Text(
                        l10n.keepKeysBody,
                        key: const Key('keep-keys-body'),
                        style: theme.textTheme.bodyMedium,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        l10n.keepKeysOnlyIfGone,
                        key: const Key('keep-keys-only-if-gone'),
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 16),
                      if (failure != null) ...[
                        Text(
                          failure,
                          key: const Key('keep-keys-error'),
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.error,
                          ),
                        ),
                        const SizedBox(height: 12),
                      ],
                      if (!stale) ...[
                        RecoveryWordsField(
                          key: const Key('keep-keys-field'),
                          controller: _words,
                          enabled: !_working,
                          autofocus: true,
                          errorText: fieldError,
                          onSubmitted: () => unawaited(_submit()),
                          onChanged: () {
                            if (_failure != null) {
                              setState(() => _failure = null);
                            }
                          },
                        ),
                        const SizedBox(height: 12),
                        if (_working)
                          Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const SizedBox(
                                height: 16,
                                width: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Text(
                                _arming
                                    ? l10n.accountLockInProgress
                                    : l10n.keepKeysWorking,
                                key: const Key('keep-keys-working'),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.onSurfaceVariant,
                                ),
                              ),
                            ],
                          )
                        else
                          FilledButton(
                            key: const Key('keep-keys-submit'),
                            onPressed: () => unawaited(_submit()),
                            child: Text(l10n.keepKeysSubmit),
                          ),
                        const SizedBox(height: 8),
                      ],
                      TextButton(
                        key: const Key('keep-keys-continue-without'),
                        onPressed: _working ? null : _continueWithout,
                        child: Text(l10n.keepKeysContinueWithout),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

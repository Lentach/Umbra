import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../providers/encryption_provider.dart';
import '../services/recovery_phrase.dart';
import '../widgets/input/composer_keyboard_signals.dart';
import '../widgets/recovery_words_field.dart';

/// The gate's third door (amendment (lxxviii) clause 3): restore this
/// account's identity from the 12-word recovery phrase.
///
/// Open by itself once the page is ready ([opensItself]): the words are the way
/// onto this phone. Where they would take this phone's old messages
/// ([EncryptionProvider.restoreMayStartFresh]) it stays a single button until
/// the person taps it. The field is inline — the gate is not a route, so there
/// is no Navigator to push a screen onto.
/// The section never closes the gate itself: a successful restore flips
/// `needsDeviceLink` through the adopt + rebind, and `AuthGate` unmounts the
/// whole screen.
///
/// What the words cost is said before they are typed, and the field is there
/// only once the server said that this account's words work
/// ([EncryptionProvider.hasRecoveryPhrase]): on a phone with old texts, words
/// that cannot work would take those texts for nothing.
class LinkRestoreSection extends StatefulWidget {
  const LinkRestoreSection({required this.opensItself, super.key});

  /// The page knows that this phone lacks the account's keys. False while it
  /// is still asking: then only a tap opens the section.
  final bool opensItself;

  @override
  State<LinkRestoreSection> createState() => _LinkRestoreSectionState();
}

class _LinkRestoreSectionState extends State<LinkRestoreSection> {
  final TextEditingController _controller = TextEditingController();
  bool _malformed = false;

  /// The person asked for the words here, by a tap or by sending them. Holds
  /// the section open also where it would not open by itself.
  bool _chosen = false;

  /// Whether the section is open, as the last build had it.
  bool _open = false;

  /// The server was asked whether the words work, and may still answer.
  bool _asking = false;

  /// Asks again while nobody has said whether the words work.
  Timer? _askAgain;
  static const Duration _askEvery = Duration(seconds: 10);

  Future<void> _ask() async {
    setState(() => _asking = true);
    await context.read<EncryptionProvider>().requestAccountLockStatus(
      _askEvery,
    );
    if (mounted) setState(() => _asking = false);
  }

  /// Follows the section open and shut, by whichever way. After the frame:
  /// asking tells the provider, which must not happen in the middle of a build.
  /// This very frame already says that it checks, never an older "no".
  void _follow({required bool open, required bool? wordsWork}) {
    if (open == _open) return;
    _open = open;
    _asking = open && wordsWork != true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || open != _open) return;
      _askAgain?.cancel();
      if (open) _askWhileOpen();
    });
  }

  /// A "no" is asked again too: new words may have been made on the old phone
  /// since the server said it.
  void _askWhileOpen() {
    if (context.read<EncryptionProvider>().hasRecoveryPhrase == true) return;
    unawaited(_ask());
    _askAgain = Timer.periodic(_askEvery, (timer) {
      if (context.read<EncryptionProvider>().hasRecoveryPhrase == null) {
        unawaited(_ask());
      } else {
        timer.cancel();
      }
    });
  }

  @override
  void dispose() {
    _askAgain?.cancel();
    _controller.dispose();
    super.dispose();
  }

  static bool _runs(IdentityRestoreStage stage) =>
      stage != IdentityRestoreStage.idle &&
      stage != IdentityRestoreStage.done &&
      stage != IdentityRestoreStage.failed;

  void _submit() {
    // Same local validation as the reset prompt: the BIP39 checksum catches a
    // typo before any server round trip is spent.
    final phrase = RecoveryPhrase.normalize(_controller.text);
    if (!RecoveryPhrase.isValid(phrase)) {
      setState(() => _malformed = true);
      return;
    }
    _chosen = true;
    final encryption = context.read<EncryptionProvider>();
    if (!_runs(encryption.restoreStage)) unawaited(_move(encryption, phrase));
  }

  /// Leaving the app in the middle does not lock it ([linkCeremonyActive]): the
  /// code typed on the return would start the keys beside the move, and the
  /// friends would not learn of this phone until the next start. It runs on
  /// when the page goes.
  static Future<void> _move(EncryptionProvider encryption, String words) async {
    linkCeremonyActive.value = true;
    try {
      await encryption.restoreFromPhrase(words);
    } finally {
      linkCeremonyActive.value = false;
    }
  }

  String _failureLabel(AppLocalizations l10n, IdentityRestoreFailure? failure) {
    return switch (failure) {
      IdentityRestoreFailure.wrongPhrase => l10n.linkGateRestoreWrongPhrase,
      IdentityRestoreFailure.noBackup => l10n.linkGateRestoreNoBackup,
      IdentityRestoreFailure.refused ||
      IdentityRestoreFailure.failed ||
      null => l10n.linkGateRestoreFailed,
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final stage = context.select<EncryptionProvider, IdentityRestoreStage>(
      (e) => e.restoreStage,
    );
    final failure = context.select<EncryptionProvider, IdentityRestoreFailure?>(
      (e) => e.restoreFailure,
    );
    final busy = _runs(stage);

    final wordsWork = context.select<EncryptionProvider, bool?>(
      (e) => e.hasRecoveryPhrase,
    );
    final startsFresh = context.select<EncryptionProvider, bool>(
      (e) => e.restoreMayStartFresh,
    );
    final resetRuns = context.select<EncryptionProvider, bool>(
      (e) => e.identityResetDeadline != null,
    );
    final soft = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    final aboutTheReset = [
      if (resetRuns && wordsWork == true) ...[
        Text(
          l10n.linkGateResetPendingWords,
          textAlign: TextAlign.center,
          style: soft,
        ),
        const SizedBox(height: 12),
      ],
    ];

    // Where the old messages would go only a tap opens the field; that no words
    // work opens none, so it is said there too.
    _follow(
      open:
          _chosen ||
          busy ||
          (widget.opensItself && (!startsFresh || wordsWork == false)),
      wordsWork: wordsWork,
    );
    if (!_open) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ...aboutTheReset,
          OutlinedButton(
            key: const Key('link-gate-restore'),
            onPressed: () => setState(() => _chosen = true),
            child: Text(l10n.linkGateRestoreAction),
          ),
        ],
      );
    }

    // A restore that runs keeps its field and its line: the server's word on
    // the words can change under it.
    if (!busy && wordsWork != true) {
      final waiting = _asking || wordsWork == null;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (waiting) ...[
            const Center(
              child: SizedBox(
                height: 16,
                width: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
            const SizedBox(height: 8),
          ],
          Text(
            waiting ? l10n.linkGateWordsChecking : l10n.linkGateWordsOutdated,
            key: const Key('link-gate-words-closed'),
            textAlign: TextAlign.center,
            style: soft,
          ),
          if (!waiting) ...[
            const SizedBox(height: 12),
            OutlinedButton(
              key: const Key('link-gate-check-again'),
              onPressed: _ask,
              child: Text(l10n.linkGateCheckAgain),
            ),
          ],
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ...aboutTheReset,
        Text(
          l10n.linkGateRestoreTitle,
          textAlign: TextAlign.center,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          l10n.linkGateRestoreBody,
          textAlign: TextAlign.center,
          style: soft,
        ),
        const SizedBox(height: 8),
        Text(
          startsFresh
              ? l10n.linkGateWordsStartFresh
              : l10n.linkGateSaveHistoryFirst,
          key: const Key('link-gate-words-cost'),
          textAlign: TextAlign.center,
          style: soft?.copyWith(color: colors.onSurface),
        ),
        const SizedBox(height: 12),
        RecoveryWordsField(
          key: const Key('link-gate-restore-field'),
          controller: _controller,
          enabled: !busy,
          onSubmitted: _submit,
          onChanged: () {
            if (_malformed) setState(() => _malformed = false);
          },
          errorText: _malformed ? l10n.recoveryPhraseMalformed : null,
        ),
        const SizedBox(height: 12),
        if (busy) ...[
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const SizedBox(
                height: 16,
                width: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 10),
              Text(
                l10n.linkGateRestoring,
                style: soft,
              ),
            ],
          ),
        ] else ...[
          if (stage == IdentityRestoreStage.failed) ...[
            Text(
              _failureLabel(l10n, failure),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(color: colors.error),
            ),
            const SizedBox(height: 8),
          ],
          if (stage == IdentityRestoreStage.done) ...[
            // Normally unseen — the gate unmounts on the rebind — but a slow
            // guard pass must not look like a hang.
            Text(
              l10n.linkGateRestoreDone,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
          ],
          FilledButton(
            key: const Key('link-gate-restore-submit'),
            onPressed: _submit,
            child: Text(l10n.linkGateRestoreAction),
          ),
        ],
      ],
    );
  }
}

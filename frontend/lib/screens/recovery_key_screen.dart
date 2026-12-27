import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../providers/encryption_provider.dart';
import '../services/device_link/identity_backup.dart';
import '../services/recovery_phrase.dart';
import '../services/recovery_phrase_export.dart';
import '../theme/rpg_theme.dart';
import '../utils/account_lock_arming.dart';
import '../utils/recovery_clipboard_wipe.dart';
import '../utils/recovery_phrase_picture.dart';
import '../widgets/glass/glass_top_bar.dart';
import '../widgets/top_snackbar.dart';

/// Recovery key enrolment (multi-device spec §6.2.1 + amendment (lxxviii)).
///
/// The phrase is a KEY BACKUP now, not just a reset-shortener: confirming it
/// seals the identity (+ DAK, when one exists) under a phrase-derived key and
/// uploads verifier + blob in one `setRecoveryKey`. Plan B7: what is uploaded
/// is an `authSecret` derived from the phrase, never the phrase. Presenting
/// the phrase later restores the account instantly ((lxxviii) clause 3).
///
/// The phrase is generated here, shown ONCE, and never written to local
/// storage: a phrase kept on the device would be destroyed by the same event
/// it exists to recover from. Before anything is uploaded the user must type
/// ONE randomly chosen word back — proof they actually saved the words, not a
/// tap-through.
///
/// Pops `true` ONLY when verifier + backup landed on the server; any other
/// exit (back, "Później", failure) pops nothing/`false`, and the enable-linking
/// flow treats that as an abort ((lxxviii) clause 4 / falsification F9), while
/// the registration offer treats it as "later" ((lxxxiii) clause 3).
class RecoveryKeyScreen extends StatefulWidget {
  const RecoveryKeyScreen({
    super.key,
    this.codec,
    this.deferrable = false,
    this.mandatory = false,
    this.export,
    this.pictureRenderer,
  });

  /// Test seam; production seals with the real PBKDF2 + AES-GCM pair.
  final IdentityBackupCodec? codec;

  /// Test seam: where Copy and "Save as picture" hand the words. Production
  /// uses [PlatformRecoveryPhraseExport].
  final RecoveryPhraseExport? export;

  /// Test seam: renders the words to a PNG (real drawing needs real async).
  final Future<Uint8List> Function(List<String> words)? pictureRenderer;

  /// (lxxxiii) clause 1: the offer at the door shows a "Później" action.
  /// Forcing the phrase on someone who came to chat loses more users than it
  /// protects.
  final bool deferrable;

  /// Lock by default (0.2.114): the registration door on a lock platform
  /// shows the words with no "Później" and no back arrow, because the words
  /// are what the account lock is armed with. The sign-up sequence
  /// (`armAccountLock`) pops this with `true` only after the sealed copy is
  /// confirmed stored.
  final bool mandatory;

  @override
  State<RecoveryKeyScreen> createState() => _RecoveryKeyScreenState();
}

/// Why there are no words, or why the ones on screen were not saved.
enum _Problem {
  /// Nothing was stored.
  notSaved,

  /// Nothing could be confirmed either way (no answer and the server's copy
  /// unreadable), not a refusal.
  unconfirmed,

  /// It could not be found out whether words made here would work.
  notNow,

  /// The key the account is locked with is on another phone.
  otherPhone,
}

class _RecoveryKeyScreenState extends State<RecoveryKeyScreen> {
  /// Held in memory only, for as long as this screen is open.
  List<String>? _words;

  /// 0-based index of the word the confirm step demands, or null while the
  /// words are still on screen.
  int? _confirmIndex;
  final TextEditingController _confirmController = TextEditingController();
  bool _mismatch = false;
  bool _saving = false;

  late final IdentityBackupCodec _codec =
      widget.codec ?? IdentityBackupCodec();
  late final RecoveryPhraseExport _export =
      widget.export ?? const PlatformRecoveryPhraseExport();
  late final Future<Uint8List> Function(List<String>) _renderPicture =
      widget.pictureRenderer ?? renderRecoveryPhrasePicture;

  bool _savingPicture = false;
  bool _failed = false;

  /// Asking whether words made here would work, before any are shown.
  bool _checking = false;

  /// What went wrong last; cleared when the next try starts.
  _Problem? _problem;

  /// Null until the platform said whether the picture can be stored; the
  /// button stays hidden until it is true (Android 9 and older: never).
  bool? _canSavePicture;

  @override
  void initState() {
    super.initState();
    unawaited(
      _export.canSavePicture().then((can) {
        if (mounted) setState(() => _canSavePicture = can);
      }),
    );
  }

  @override
  void dispose() {
    // Tries the wipe now; a read that cannot see the clipboard (the app is in
    // the background) is finished by [RecoveryClipboardWipe] on the next
    // resume, which outlives this screen.
    unawaited(RecoveryClipboardWipe.instance.wipeNow());
    // Not security theatre against a memory dump — just no reason to keep it
    // reachable once the screen is gone.
    _words = null;
    _confirmController.dispose();
    super.dispose();
  }

  /// Copy: the words go through [RecoveryPhraseExport] (a clip marked
  /// sensitive on Android), and [RecoveryClipboardWipe] takes the clipboard
  /// back [kRecoveryClipboardClear] later if it still holds exactly them,
  /// never what was copied since.
  Future<void> _copyWords(List<String> words, AppLocalizations l10n) async {
    // Tracked BEFORE the write: a close during the await must still find the
    // phrase to wipe.
    RecoveryClipboardWipe.instance.track(words.join(' '));
    await _export.copyWords(words.join(' '));
    if (mounted) showTopSnackBar(context, l10n.recoveryKeyCopied);
  }

  /// "Save as picture": NOTHING is rendered or written until the person
  /// confirms the warning; Cancel is the default action and a tap outside
  /// the dialog counts as Cancel.
  Future<void> _savePicture(List<String> words, AppLocalizations l10n) async {
    if (_savingPicture) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.recoveryKeySavePictureWarningTitle),
        content: Text(l10n.recoveryKeySavePictureWarningBody),
        actions: [
          TextButton(
            key: const Key('recovery-key-picture-cancel'),
            autofocus: true,
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(
              MaterialLocalizations.of(dialogContext).cancelButtonLabel,
            ),
          ),
          TextButton(
            key: const Key('recovery-key-picture-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n.recoveryKeySavePictureConfirmAction),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    _savingPicture = true;
    var saved = false;
    try {
      final png = await _renderPicture(words);
      saved = await _export.savePicture(png, kRecoveryPictureFileName);
    } on Object catch (_) {
      saved = false;
    } finally {
      _savingPicture = false;
    }
    if (!mounted) return;
    showTopSnackBar(
      context,
      saved ? l10n.recoveryKeyPictureSaved : l10n.recoveryKeyPictureFailed,
      backgroundColor: saved ? null : Theme.of(context).colorScheme.error,
    );
  }

  /// Words are shown only if they can move the account ([checkWordsCanMove]):
  /// the person writes them down before anything is stored, so afterwards is
  /// too late to find out.
  Future<void> _generate() async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _problem = null;
    });
    final check = await checkWordsCanMove(
      encryption: context.read<EncryptionProvider>(),
    );
    if (!mounted) return;
    setState(() => _checking = false);
    if (check != WordsCheck.ready) {
      setState(() {
        _failed = true;
        _problem = check == WordsCheck.otherPhone
            ? _Problem.otherPhone
            : _Problem.notNow;
      });
      return;
    }
    try {
      setState(() => _words = RecoveryPhrase.generate());
    } on Object catch (_) {
      setState(() => _failed = true);
    }
  }

  /// "I saved the words" → the one-random-word confirm step.
  void _startConfirm() {
    final words = _words;
    if (words == null) return;
    setState(() {
      _confirmIndex = Random.secure().nextInt(words.length);
      _mismatch = false;
      _confirmController.clear();
    });
  }

  /// Back from the confirm step to the SAME words (never new ones): a person
  /// who has not written them down, or wrote one down wrong, must not be
  /// stuck on a screen that no longer shows them.
  void _showWordsAgain() {
    if (_saving) return;
    setState(() {
      _confirmIndex = null;
      _mismatch = false;
      _confirmController.clear();
    });
  }

  Future<void> _confirmWord() async {
    final words = _words;
    final index = _confirmIndex;
    if (words == null || index == null || _saving) return;
    final typed = RecoveryPhrase.normalize(_confirmController.text);
    if (typed != words[index]) {
      setState(() => _mismatch = true);
      return;
    }
    final l10n = AppLocalizations.of(context);
    final encryption = context.read<EncryptionProvider>();

    setState(() {
      _saving = true;
      _problem = null;
    });
    // Enrolment and later verification MUST derive from byte-identical
    // strings — the server compares an Argon2id hash of the authSecret, so any
    // divergence fails the check and burns one of the few attempts before
    // lockout. Both sides go through normalize() so they cannot drift apart.
    // The SAME string derives the (independent) backup key, so the sealed blob
    // is always openable by the phrase the verifier accepts ((lxxviii): the
    // blob rides the latest phrase). The phrase itself is never sent.
    final phrase = RecoveryPhrase.normalize(words.join(' '));
    BackupStoreOutcome outcome;
    try {
      // The ONE copy of seal + store + wait ([sealAndStoreBackup]).
      outcome = await sealAndStoreBackup(
        encryption: encryption,
        codec: _codec,
        phrase: phrase,
        stillWanted: () => mounted,
      );
    } on Object catch (_) {
      outcome = BackupStoreOutcome.sealFailed;
    }
    // Closed under us: the user can no longer see this phrase.
    if (!mounted || outcome == BackupStoreOutcome.abandoned) return;
    setState(() => _saving = false);

    if (outcome == BackupStoreOutcome.stored) {
      // The PR2.4 phrase wrap of the contact-backup key is minted from
      // `EncryptionProvider.setRecoveryKey` (above), not here: this screen
      // must not acquire a dependency on the auth layer for a side effect.
      unawaited(RecoveryClipboardWipe.instance.wipeNow());
      setState(() => _words = null);
      showTopSnackBar(context, l10n.recoveryKeySaved);
      Navigator.of(context).pop(true);
      return;
    }
    // No answer and the server's copy unreadable: the words may or may not
    // work. Say THAT, never "saved" and never a flat "not saved" (CONT-13).
    // Otherwise nothing was stored, so the phrase on screen is worthless.
    final problem = switch (outcome) {
      BackupStoreOutcome.unconfirmed => _Problem.unconfirmed,
      BackupStoreOutcome.notNow => _Problem.notNow,
      BackupStoreOutcome.otherPhone => _Problem.otherPhone,
      _ => _Problem.notSaved,
    };
    setState(() {
      _failed = true;
      _problem = problem;
    });
    showTopSnackBar(
      context,
      _problemText(problem, l10n),
      backgroundColor: Theme.of(context).colorScheme.error,
    );
  }

  String _problemText(_Problem problem, AppLocalizations l10n) =>
      switch (problem) {
        _Problem.notSaved => l10n.recoveryKeySaveFailed,
        _Problem.unconfirmed => l10n.recoveryKeySaveUnconfirmed,
        _Problem.notNow => l10n.recoveryKeyLockKeyMissing,
        _Problem.otherPhone => l10n.recoveryKeyOnMainPhone,
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final words = _words;
    final problem = _problem;
    final confirmIndex = _confirmIndex;
    // (lxxxiii) clause 2: `exportIdentityForBackup` throws until
    // `initialize()` has run, and at the door the identity is minted seconds
    // after the shell appears. A disabled button for those seconds beats a
    // phrase-shaped failure.
    final encryption = context.watch<EncryptionProvider>();
    final e2eReady = encryption.isE2EReady;
    // (lxxxiii) clause 4: a phrase already enrolled (blob or not) is REPLACED
    // by confirming a new one. Said before the words exist, not after — the
    // field case was a user with an older phrase on paper and twelve new
    // words on screen, no hint which one counts.
    final replacesExisting = encryption.hasRecoveryPhrase == true;
    // The mandatory door must never trap a person: once saving failed (or E2E
    // is not ready, so it cannot succeed) they can leave to the app, where the
    // account is an ordinary not-locked one and the lock offer takes over.
    final leaveOpen = widget.mandatory && (_failed || !e2eReady);

    final scaffold = Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      extendBodyBehindAppBar: true,
      appBar: GlassTopBar(
        // The registration door on a lock platform cannot be postponed: no
        // back arrow either ([RecoveryKeyScreen.mandatory]).
        leading: widget.mandatory
            ? null
            : IconButton(
                icon: const Icon(Icons.arrow_back),
                tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                onPressed: _saving ? null : () => Navigator.of(context).pop(),
              ),
        title: Text(
          l10n.recoveryKeyTitle,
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
            if (widget.mandatory) ...[
              Text(
                l10n.recoveryKeyMandatoryLine,
                key: const Key('recovery-key-mandatory-line'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 12),
            ],
            Text(
              l10n.recoveryKeyBackupExplainer,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 20),
            if (words == null) ...[
              if (replacesExisting) ...[
                Text(
                  l10n.recoveryKeyReplacesExisting,
                  key: const Key('recovery-key-replaces-existing'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: colors.error,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 12),
              ],
              FilledButton(
                key: const Key('recovery-key-generate'),
                onPressed: e2eReady && !_checking ? _generate : null,
                child: _checking
                    ? const SizedBox(
                        height: 18,
                        width: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Text(l10n.recoveryKeyGenerateAction),
              ),
              if (widget.deferrable) ...[
                const SizedBox(height: 8),
                TextButton(
                  key: const Key('recovery-key-later'),
                  onPressed: () => Navigator.of(context).pop(false),
                  child: Text(l10n.recoveryKeyLaterAction),
                ),
              ],
            ] else if (confirmIndex != null)
              ..._confirmStep(context, confirmIndex)
            else
              ..._wordsStep(context, words),
            // The snackbar is gone in seconds; a person who looked away must
            // still see why the screen did not close (driven 2026-11-29).
            if (problem != null && !_saving) ...[
              const SizedBox(height: 12),
              Text(
                _problemText(problem, l10n),
                key: const Key('recovery-key-save-failed-note'),
                textAlign: TextAlign.center,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ],
            if (leaveOpen) ...[
              const SizedBox(height: 16),
              TextButton(
                key: const Key('recovery-key-leave'),
                onPressed: _saving ? null : () => Navigator.of(context).pop(false),
                child: Text(l10n.recoveryKeyLeaveAction),
              ),
            ],
          ],
        ),
      ),
    );
    // While the phrase is being saved, leaving would hide the outcome (and a
    // late success would enrol words the user never saw confirmed).
    return PopScope(
      canPop: !_saving && (!widget.mandatory || leaveOpen),
      child: scaffold,
    );
  }

  List<Widget> _wordsStep(BuildContext context, List<String> words) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    return [
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: colors.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: colors.outlineVariant),
        ),
        child: SelectableText(
          words.join('  '),
          style: const TextStyle(
            fontFamily: 'monospace',
            fontSize: 15,
            height: 1.7,
            letterSpacing: 0.5,
          ),
        ),
      ),
      const SizedBox(height: 12),
      Text(
        l10n.recoveryKeyShownOnceWarning,
        style: theme.textTheme.bodySmall?.copyWith(
          color: colors.error,
          fontWeight: FontWeight.w600,
        ),
      ),
      const SizedBox(height: 20),
      OutlinedButton.icon(
        key: const Key('recovery-key-copy'),
        onPressed: () => _copyWords(words, l10n),
        icon: const Icon(Icons.copy_outlined, size: 18),
        label: Text(l10n.recoveryKeyCopyAction),
      ),
      if (_canSavePicture == true) ...[
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const Key('recovery-key-save-picture'),
          onPressed: () => _savePicture(words, l10n),
          icon: const Icon(Icons.image_outlined, size: 18),
          label: Text(l10n.recoveryKeySavePictureAction),
        ),
      ],
      const SizedBox(height: 12),
      Text(
        l10n.recoveryKeyAdvice,
        key: const Key('recovery-key-advice'),
        style: theme.textTheme.bodySmall?.copyWith(
          color: colors.onSurfaceVariant,
        ),
      ),
      const SizedBox(height: 12),
      FilledButton(
        onPressed: _startConfirm,
        child: Text(l10n.recoveryKeySavedAction),
      ),
    ];
  }

  List<Widget> _confirmStep(BuildContext context, int confirmIndex) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    return [
      Text(
        l10n.recoveryKeyConfirmTitle,
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w600,
        ),
      ),
      const SizedBox(height: 8),
      Text(
        // 1-based for humans; the index is 0-based.
        l10n.recoveryKeyConfirmPrompt(confirmIndex + 1),
        style: theme.textTheme.bodyMedium?.copyWith(
          color: colors.onSurfaceVariant,
        ),
      ),
      const SizedBox(height: 12),
      TextField(
        key: const Key('recovery-key-confirm-field'),
        controller: _confirmController,
        enabled: !_saving,
        autofocus: true,
        autocorrect: false,
        enableSuggestions: false,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _confirmWord(),
        onChanged: (_) {
          if (_mismatch) setState(() => _mismatch = false);
        },
        decoration: InputDecoration(
          errorText: _mismatch ? l10n.recoveryKeyConfirmMismatch : null,
          border: const OutlineInputBorder(),
        ),
      ),
      const SizedBox(height: 16),
      FilledButton(
        key: const Key('recovery-key-confirm-action'),
        onPressed: _saving ? null : _confirmWord,
        child: _saving
            ? const SizedBox(
                height: 18,
                width: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Text(l10n.recoveryKeyConfirmAction),
      ),
      const SizedBox(height: 8),
      TextButton(
        key: const Key('recovery-key-show-again'),
        onPressed: _saving ? null : _showWordsAgain,
        child: Text(l10n.recoveryKeyShowWordsAgain),
      ),
    ];
  }
}

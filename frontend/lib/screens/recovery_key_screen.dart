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
import '../utils/recovery_phrase_picture.dart';
import '../widgets/glass/glass_top_bar.dart';
import '../widgets/top_snackbar.dart';

/// How long the copied words stay on the clipboard before they are taken back
/// (only while the clipboard still holds exactly them).
const Duration kRecoveryClipboardClear = Duration(seconds: 60);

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

class _RecoveryKeyScreenState extends State<RecoveryKeyScreen> {
  /// Held in memory only, for as long as this screen is open.
  List<String>? _words;

  /// 0-based index of the word the confirm step demands, or null while the
  /// words are still on screen.
  int? _confirmIndex;
  final TextEditingController _confirmController = TextEditingController();
  bool _mismatch = false;
  bool _saving = false;

  /// What the Copy button last put on the system clipboard, so it can be
  /// taken back off. Null until Copy was tapped.
  String? _copiedPhrase;

  late final IdentityBackupCodec _codec =
      widget.codec ?? IdentityBackupCodec();
  late final RecoveryPhraseExport _export =
      widget.export ?? const PlatformRecoveryPhraseExport();
  late final Future<Uint8List> Function(List<String>) _renderPicture =
      widget.pictureRenderer ?? renderRecoveryPhrasePicture;

  /// The 60 s wipe of the copied words; cancelled with the screen.
  Timer? _clipboardTimer;
  bool _savingPicture = false;
  bool _failed = false;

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
    _clipboardTimer?.cancel();
    unawaited(_clearClipboardIfStillPhrase());
    // Not security theatre against a memory dump — just no reason to keep it
    // reachable once the screen is gone.
    _words = null;
    _confirmController.dispose();
    super.dispose();
  }

  /// The Copy button leaves all twelve words on the system clipboard (and in
  /// any clipboard history that mirrors it). Once the phrase is enrolled or
  /// the screen is gone they are wiped — but ONLY if the clipboard still
  /// holds exactly them: something the user copied since is theirs.
  Future<void> _clearClipboardIfStillPhrase() async {
    _clipboardTimer?.cancel();
    final copied = _copiedPhrase;
    if (copied == null) return;
    _copiedPhrase = null;
    try {
      final current = await Clipboard.getData(Clipboard.kTextPlain);
      if (current?.text == copied) {
        await Clipboard.setData(const ClipboardData(text: ''));
      }
    } on Object catch (_) {
      // The platform refused the read (web without permission): leaving the
      // clipboard alone is the safe side — never wipe what cannot be checked.
    }
  }

  /// Copy: the words go through [RecoveryPhraseExport] (sensitive clip on
  /// Android 13+), and the clipboard is taken back [kRecoveryClipboardClear]
  /// later if it still holds exactly them — never what was copied since.
  Future<void> _copyWords(List<String> words, AppLocalizations l10n) async {
    // Recorded BEFORE the write: a close during the await must still find
    // the phrase to wipe.
    final phrase = words.join(' ');
    _copiedPhrase = phrase;
    _clipboardTimer?.cancel();
    _clipboardTimer = Timer(
      kRecoveryClipboardClear,
      () => unawaited(_clearClipboardIfStillPhrase()),
    );
    await _export.copyWords(phrase);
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

  void _generate() {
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

    setState(() => _saving = true);
    encryption.clearRecoveryKeySetResult();
    // Enrolment and later verification MUST derive from byte-identical
    // strings — the server compares an Argon2id hash of the authSecret, so any
    // divergence fails the check and burns one of the few attempts before
    // lockout. Both sides go through normalize() so they cannot drift apart.
    // The SAME string derives the (independent) backup key, so the sealed blob
    // is always openable by the phrase the verifier accepts ((lxxviii): the
    // blob rides the latest phrase). The phrase itself is never sent.
    final phrase = RecoveryPhrase.normalize(words.join(' '));
    try {
      final payload = await encryption.encryptionService
          .exportIdentityForBackup();
      final sealed = await _codec.seal(payload, phrase);
      // Left during the seal (the route was closed under us): the user can no
      // longer see this phrase, so it must not replace the one they hold.
      if (!mounted) return;
      encryption.setRecoveryKey(phrase, backup: sealed);
    } catch (_) {
      // Nothing reached the server; the phrase on screen enrolled nothing.
      if (!mounted) return;
      setState(() {
        _saving = false;
        _failed = true;
      });
      showTopSnackBar(
        context,
        l10n.recoveryKeySaveFailed,
        backgroundColor: Theme.of(context).colorScheme.error,
      );
      return;
    }

    // The server answers on the socket; wait briefly rather than claiming
    // success the moment the emit returns.
    bool? result;
    for (var i = 0; i < 60; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      result = encryption.recoveryKeySetResult;
      if (result != null) break;
    }
    if (!mounted) return;
    setState(() => _saving = false);

    if (result == true) {
      encryption.clearRecoveryKeySetResult();
      // The PR2.4 phrase wrap of the contact-backup key is minted from
      // `EncryptionProvider.setRecoveryKey` (above), not here: this screen
      // must not acquire a dependency on the auth layer for a side effect.
      unawaited(_clearClipboardIfStillPhrase());
      setState(() => _words = null);
      showTopSnackBar(context, l10n.recoveryKeySaved);
      Navigator.of(context).pop(true);
      return;
    }
    // Nothing was stored, so the phrase on screen is worthless — say so.
    setState(() => _failed = true);
    showTopSnackBar(
      context,
      l10n.recoveryKeySaveFailed,
      backgroundColor: Theme.of(context).colorScheme.error,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final l10n = AppLocalizations.of(context);
    final words = _words;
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
                onPressed: e2eReady ? _generate : null,
                child: Text(l10n.recoveryKeyGenerateAction),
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
    ];
  }
}

import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';

/// The field the 12 words are typed into: the device-link gate's restore door
/// and the keep-keys screen share it, so the two never differ.
///
/// The phrase is the account's master secret: the keyboard must not alter a
/// word nor learn the words (autocorrect and suggestions off, the IME hint
/// that stops personalised learning; a no-op off Android).
class RecoveryWordsField extends StatelessWidget {
  const RecoveryWordsField({
    required this.controller,
    required this.enabled,
    required this.onSubmitted,
    required this.onChanged,
    super.key,
    this.errorText,
    this.autofocus = false,
  });

  final TextEditingController controller;
  final bool enabled;
  final VoidCallback onSubmitted;
  final VoidCallback onChanged;
  final String? errorText;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      enabled: enabled,
      autofocus: autofocus,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      minLines: 2,
      maxLines: 3,
      textInputAction: TextInputAction.done,
      onSubmitted: (_) => onSubmitted(),
      onChanged: (_) => onChanged(),
      decoration: InputDecoration(
        hintText: AppLocalizations.of(context).recoveryPhrasePromptHint,
        errorText: errorText,
        // The wrong-words message is two sentences: the default single line
        // cut it off with an ellipsis in a 420 px column.
        errorMaxLines: 5,
        border: const OutlineInputBorder(),
      ),
    );
  }
}

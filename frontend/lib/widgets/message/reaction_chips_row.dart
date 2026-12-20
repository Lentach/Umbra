import 'package:flutter/material.dart';
import '../../l10n/app_localizations.dart';
import '../../utils/jumbo_emoji.dart';
import '../emoji/animated_emoji.dart';

/// Displays a row of emoji reaction chips with counts.
///
/// A chip's emoji plays its animation once when the chip appears or its count
/// rises while the row is on screen — never for what the row found when it
/// was first built (a chat opened or scrolled back to). So the row stays
/// mounted with no reactions (an empty row), or the first reaction on a
/// message would arrive as a first build.
class ReactionChipsRow extends StatefulWidget {
  final Map<String, List<int>> reactions;
  final int currentUserId;
  final void Function(String emoji, bool isMine) onTap;

  const ReactionChipsRow({
    super.key,
    required this.reactions,
    required this.currentUserId,
    required this.onTap,
  });

  @override
  State<ReactionChipsRow> createState() => _ReactionChipsRowState();
}

class _ReactionChipsRowState extends State<ReactionChipsRow> {
  /// Plays asked of each chip so far; a chip plays when its number goes up.
  final Map<String, int> _plays = {};

  @override
  void didUpdateWidget(ReactionChipsRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    for (final MapEntry(key: emoji, value: users) in widget.reactions.entries) {
      if (users.length > (oldWidget.reactions[emoji]?.length ?? 0)) {
        _plays[emoji] = (_plays[emoji] ?? 0) + 1;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final chips = widget.reactions.entries.where((e) => e.value.isNotEmpty).map(
      (
        e,
      ) {
        final isMine = e.value.contains(widget.currentUserId);
        final plays = _plays[e.key] ?? 0;
        return Semantics(
          // Keyed: a chip's play state must follow its emoji when one is added
          // in front of it.
          key: ValueKey(e.key),
          label: isMine
              ? l10n.messageReactionChipRemove(e.key, e.value.length)
              : l10n.messageReactionChipAdd(e.key, e.value.length),
          button: true,
          excludeSemantics: true,
          child: GestureDetector(
            onTap: () => widget.onTap(e.key, isMine),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              decoration: BoxDecoration(
                color: isMine
                    ? Theme.of(
                        context,
                      ).colorScheme.primary.withValues(alpha: 0.15)
                    : Theme.of(context).colorScheme.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: isMine
                      ? Theme.of(context).colorScheme.primary
                      : Theme.of(
                          context,
                        ).colorScheme.outline.withValues(alpha: 0.4),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  AnimatedEmoji(
                    emoji: e.key,
                    fontSize: 12,
                    // A chip that first appears after the row was built plays
                    // as it mounts; a count that rises plays as it updates.
                    playOnMount: plays > 0,
                    trigger: plays,
                    child: Text(
                      e.key,
                      style: const TextStyle(
                        fontSize: 12,
                        fontFamily: kEmojiFontFamily,
                        fontFamilyFallback: kEmojiFontFamilyFallback,
                      ),
                    ),
                  ),
                  Text(
                    ' ${e.value.length}',
                    style: const TextStyle(fontSize: 12),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ).toList();

    if (chips.isEmpty) return const SizedBox.shrink();
    return Wrap(spacing: 4, runSpacing: 2, children: chips);
  }
}

import 'dart:typed_data';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import '../../constants/app_constants.dart';
import '../../l10n/app_localizations.dart';
import '../../models/message_model.dart';
import '../../providers/settings_provider.dart';
import '../../services/link_preview_thumb.dart';
import '../../theme/rpg_theme.dart';
import '../../utils/anti_quantum_note_link.dart';
import '../../utils/jumbo_emoji.dart';
import '../../utils/linkify.dart';
import '../../utils/message_display_text.dart';
import '../emoji/animated_emoji.dart';
import 'anti_quantum_note_card.dart';

/// A lone jumbo emoji younger than this plays its animation when first shown:
/// the one just sent or just received, not history scrolled back into view.
const Duration kJumboEmojiFreshFor = Duration(seconds: 15);

/// The one identity a message keeps from first paint to ack: an own send is
/// painted with a temp id and a negative id, and the ack brings a new id (a
/// new list element) plus the wire id — while the temp id stays. A received
/// message has no temp id and arrives with its wire id.
String _playOnceKeyOf(MessageModel message) => switch (message) {
  MessageModel(:final String tempId) => 'temp:$tempId',
  MessageModel(:final String wireId) => 'wire:$wireId',
  _ => 'id:${message.id}',
};

/// Content widget for TEXT message type, including link detection, link preview
/// card, and Telegram-parity "Read more" collapse for long messages so one
/// long message cannot fill the whole screen.
class TextMessageContent extends StatefulWidget {
  final MessageModel message;
  final bool isMine;
  final Color textColor;
  final bool isDark;
  final double maxWidth;

  /// Which palette the bubble is painted in, passed down ONLY so the
  /// unreadable-reason caption can use [RpgTheme.messageBubbleMetaColor] —
  /// the same token the timestamp uses, because it plays the same role.
  /// Without it the caption would need its own alpha, and on the teal/blue
  /// palettes (where an own bubble's text is white) a hand-picked alpha and
  /// the timestamp's would visibly disagree inside one bubble.
  ///
  /// A plain default rather than a provider read: this widget is constructed
  /// directly by tests with no [SettingsProvider] above it.
  final String themePreference;
  const TextMessageContent({
    super.key,
    required this.message,
    required this.isMine,
    required this.textColor,
    required this.isDark,
    required this.maxWidth,
    this.themePreference = SettingsProvider.kDefaultThemePreference,
  });

  @override
  State<TextMessageContent> createState() => _TextMessageContentState();
}

class _TextMessageContentState extends State<TextMessageContent> {
  bool _expanded = false;

  /// The thumbnail's bytes, decoded once per `linkPreviewImage` string so the
  /// same [Uint8List] reaches `Image.memory` on every build (image-cache hit).
  Uint8List? _previewImage;

  @override
  void initState() {
    super.initState();
    _previewImage = LinkPreviewThumb.decode(widget.message.linkPreviewImage);
  }

  @override
  void didUpdateWidget(covariant TextMessageContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message.linkPreviewImage != widget.message.linkPreviewImage) {
      _previewImage = LinkPreviewThumb.decode(widget.message.linkPreviewImage);
    }
    // A recycled bubble (list virtualization) now shows a different message:
    // drop any expansion so it does not leak onto an unrelated message.
    if (oldWidget.message.id != widget.message.id) _expanded = false;
  }

  /// The string actually shown in the bubble: the shared sentinel mapping, else
  /// the real content untouched.
  ///
  /// The mapping itself lives in [sentinelDisplayText] because the
  /// context-menu replica draws a body too, and when the two decided
  /// separately they disagreed — the replica localized `[Decryption failed]`
  /// while this path printed the raw sentinel (live QA 2026-08-31). Add
  /// sentinels THERE, never here.
  ///
  /// Display-only: [MessageModel.content] is never rewritten, because
  /// `[Decryption failed]` is persisted for some failure kinds and the durable
  /// plaintext cache has to keep seeing the sentinel it stored.
  ///
  /// The tail deliberately differs from [messageDisplayContent]: an empty
  /// content stays empty here rather than becoming "unsupported message type",
  /// because a legitimately empty decrypted row renders through this path.
  String _displayBody(BuildContext context) =>
      sentinelDisplayText(context, widget.message, isMine: widget.isMine) ??
      widget.message.content;

  /// Builds the non-jumbo body spans: plain text + inline emoji + tappable URLs.
  List<InlineSpan> _buildBodySpans(BuildContext context) {
    final textStyle = RpgTheme.bodyFont(
      fontSize: 14,
      color: widget.textColor,
    );
    final linkColor = widget.isMine
        ? widget.textColor
        : Theme.of(context).colorScheme.primary;

    return buildLinkifiedSpans(
      _displayBody(context),
      style: textStyle,
      linkStyle: RpgTheme.bodyFont(
        fontSize: 14,
        color: linkColor,
      ).copyWith(decoration: TextDecoration.underline),
      runBuilder: (run, style) =>
          TextSpan(children: buildInlineEmojiSpans(run, textStyle: style)),
    );
  }

  /// Renders the body with a "Read more"/"Show less" toggle when it exceeds
  /// [AppConstants.maxCollapsedMessageLines] wrapped lines at the bubble width.
  Widget _buildCollapsibleText(BuildContext context) {
    final spans = _buildBodySpans(context);
    // Text always reads left-to-right inside the bubble, regardless of which
    // side the bubble sits on — matches WhatsApp/iMessage/Telegram/Signal.
    // The bubble itself is still right-aligned for sent messages (see the Align
    // in ChatMessageBubble); only the wrapped text lines align left.
    final rootSpan = TextSpan(children: spans);
    final direction = Directionality.of(context);

    // Measure with the SAME config the RichText below renders with, so the
    // toggle appears exactly when the collapsed view would clip.
    final painter = TextPainter(
      text: rootSpan,
      textDirection: direction,
      textAlign: TextAlign.left,
      textWidthBasis: TextWidthBasis.longestLine,
      maxLines: AppConstants.maxCollapsedMessageLines,
    )..layout(maxWidth: widget.maxWidth);
    final overflows = painter.didExceedMaxLines;
    painter.dispose();

    final collapsed = overflows && !_expanded;

    final textWidget = ConstrainedBox(
      constraints: BoxConstraints(maxWidth: widget.maxWidth),
      child: RichText(
        textAlign: TextAlign.left,
        textWidthBasis: TextWidthBasis.longestLine,
        maxLines: collapsed ? AppConstants.maxCollapsedMessageLines : null,
        overflow: collapsed ? TextOverflow.ellipsis : TextOverflow.clip,
        text: rootSpan,
      ),
    );

    if (!overflows) return textWidget;

    final l10n = AppLocalizations.of(context);
    // On the own bubble the toggle takes the body color and stands out by
    // weight: the theme accent sits on or next to the own-bubble fill in
    // every theme (1.0:1 on Honey, 1.5:1 on Blue/Teal). Received bubbles
    // keep the accent, mirroring the app's link/tab treatment.
    final toggleColor = widget.isMine
        ? widget.textColor
        : Theme.of(context).colorScheme.primary;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        textWidget,
        const SizedBox(height: 2),
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => setState(() => _expanded = !_expanded),
          child: Text(
            _expanded ? l10n.messageShowLess : l10n.messageReadMore,
            style: RpgTheme.bodyFont(
              fontSize: 13,
              color: toggleColor,
            ).copyWith(fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );
  }

  Widget _buildLinkPreviewCard(BuildContext context) {
    final message = widget.message;
    final previewImage = _previewImage;
    final cardBg = widget.isDark
        ? Colors.white.withValues(alpha: 0.06)
        : Colors.black.withValues(alpha: 0.04);
    final urlColor = widget.isMine
        ? widget.textColor
        : (widget.isDark
              ? RpgTheme.timeColorDark
              : RpgTheme.textSecondaryLight);

    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: GestureDetector(
        onTap: () => openHttpLink(message.linkPreviewUrl!),
        child: Container(
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(8),
          ),
          clipBehavior: Clip.hardEdge,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Only the sender-made thumbnail's bytes (C1): this widget never
              // loads an image from the network, so a link cannot learn who
              // read it. A legacy `imageUrl` record is never rendered.
              if (previewImage != null)
                Image.memory(
                  previewImage,
                  width: double.infinity,
                  height: 120,
                  fit: BoxFit.cover,
                  cacheWidth: 640,
                  gaplessPlayback: true,
                  errorBuilder: (_, err, st) => const SizedBox.shrink(),
                ),
              Padding(
                padding: const EdgeInsets.all(8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (message.linkPreviewTitle != null)
                      Text(
                        message.linkPreviewTitle!,
                        style: RpgTheme.bodyFont(
                          fontSize: 13,
                          color: widget.textColor,
                          fontWeight: FontWeight.w600,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    const SizedBox(height: 2),
                    Text(
                      message.linkPreviewUrl!,
                      style: RpgTheme.bodyFont(fontSize: 11, color: urlColor),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final message = widget.message;
    // An Anti-Quantum Note link renders as a trusted banner card, not as a
    // raw URL + generic preview. Own-origin covers both this build's BASE_URL
    // and the production origin (a prod link received in a dev build is still
    // OURS); genuinely foreign URLs stay plain links with external launch.
    if (isOwnOriginNoteUrl(message.content)) {
      return AntiQuantumNoteCard(
        noteUrl: message.content.trim(),
        isMine: widget.isMine,
        textColor: widget.textColor,
        isDark: widget.isDark,
        maxWidth: widget.maxWidth,
      );
    }

    // Telegram-parity jumbo rendering for emoji-only messages. Emoji-only
    // content is short by definition and never collapses. Size tiers live in
    // jumbo_emoji.dart. Emoji-only content cannot contain URLs, so the link
    // pipeline is safely skipped.
    final jumboSize = jumboEmojiFontSize(message.content);
    final Widget body;
    if (jumboSize != null) {
      final glyphs = RichText(
        textAlign: TextAlign.left,
        textWidthBasis: TextWidthBasis.longestLine,
        text: TextSpan(
          style: withEmojiFont(
            RpgTheme.bodyFont(fontSize: jumboSize, color: widget.textColor),
          ),
          children: [TextSpan(text: message.content)],
        ),
      );
      body = ConstrainedBox(
        constraints: BoxConstraints(maxWidth: widget.maxWidth),
        // A lone emoji animates (Telegram parity): once when fresh, again on
        // a tap.
        child: emojiOnlyCount(message.content) == 1
            ? AnimatedEmoji(
                emoji: message.content.trim(),
                fontSize: jumboSize,
                playOnMount:
                    clock.now().difference(message.createdAt).abs() <
                    kJumboEmojiFreshFor,
                playOnceKey: _playOnceKeyOf(message),
                replayOnTap: true,
                child: glyphs,
              )
            : glyphs,
      );
    } else {
      body = _buildCollapsibleText(context);
    }

    // The reason line sits under the body, never replaces it: the body states
    // WHAT happened in the app's voice, this states WHY in a quieter one.
    // Muted from the bubble's own text colour so it reads as a caption on
    // both palettes without introducing a second colour source.
    final reason = sentinelUnreadableReason(
      context,
      message,
      isMine: widget.isMine,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: widget.isMine
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        body,
        if (reason != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: widget.maxWidth),
              child: Text(
                reason,
                textAlign: widget.isMine ? TextAlign.right : TextAlign.left,
                style: RpgTheme.bodyFont(
                  fontSize: 11,
                  color: RpgTheme.messageBubbleMetaColor(
                    context,
                    isMine: widget.isMine,
                    themePreference: widget.themePreference,
                  ),
                ).copyWith(height: 1.3),
              ),
            ),
          ),
        if (message.linkPreviewUrl != null)
          Align(
            alignment: widget.isMine
                ? Alignment.centerRight
                : Alignment.centerLeft,
            child: _buildLinkPreviewCard(context),
          ),
      ],
    );
  }
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import '../../l10n/app_localizations.dart';
import '../../models/message_labels.dart';
import '../../models/message_model.dart';
import '../../providers/auth_provider.dart';
import '../../providers/encryption_provider.dart';
import '../../providers/messaging_provider.dart';
import '../../providers/settings_provider.dart';
import '../../theme/rpg_theme.dart';
import '../../utils/reply_preview_helper.dart';
import '../../utils/message_edit_eligibility.dart';
import '../../utils/jumbo_emoji.dart';
import '../../utils/message_display_text.dart';
import '../message_swipe_wrapper.dart';
import '../dialogs/message_delete_dialog.dart';
import '../top_snackbar.dart';
import 'message_context_menu_overlay.dart';
import 'reaction_tap.dart';
import 'message_context_menu_bubble_highlight.dart';
import 'context_menu_bubble_anchor.dart';
import 'failed_send_retry.dart';
import 'message_bubble_inline_time.dart';
import 'message_content_factory.dart';
import 'voice_message_content.dart';
import 'message_metadata_row.dart';
import 'reaction_chips_row.dart';
import 'reply_quote_card.dart';

export 'reaction_chips_row.dart' show ReactionChipsRow;

class ChatMessageBubble extends StatelessWidget {
  final MessageModel message;
  final bool isMine;

  /// True when the account-anchor gate is still refusing sends to this chat's
  /// peer (`EncryptionProvider.peersRefusedIdentity`), i.e. the fingerprint
  /// ceremony is outstanding.
  ///
  /// Passed in rather than derived here. `ChatDetailScreen` already computes
  /// it with a `context.select` from state it owns (`:1000-1004`), and it is
  /// the ONLY construction site — re-deriving it inside the bubble meant
  /// walking `ConversationsProvider` to find the peer, which also silently
  /// skipped the subscription whenever the conversation had not loaded yet.
  final bool peerRefusedIdentity;

  const ChatMessageBubble({
    super.key,
    required this.message,
    required this.isMine,
    this.peerRefusedIdentity = false,
  });

  String _displayContent(BuildContext context) => messageDisplayContent(
    context,
    message,
    isMine: isMine,
  );

  String _replyDisplayContent(BuildContext context, ReplyToPreview replyTo) {
    final l10n = AppLocalizations.of(context);
    final encryption = context.read<EncryptionProvider>();
    final messaging = context.read<MessagingProvider>();
    return replyDisplayContentForQuote(
      l10n,
      replyTo,
      encryption: encryption,
      conversationId: message.conversationId,
      createdAt: message.createdAt,
      messagesForLookup: messaging.messages,
    );
  }

  void _openContextMenu(BuildContext context) {
    final messaging = context.read<MessagingProvider>();
    final auth = context.read<AuthProvider>();
    final renderBox = ContextMenuBubbleAnchor.renderBoxOf(context);
    if (renderBox == null) return;
    final bubbleSize = renderBox.size;
    final themePreference = context.read<SettingsProvider>().themePreference;
    final l10n = AppLocalizations.of(context);
    // A message that goes out while the menu is open gets another bubble.
    final above = Navigator.of(context, rootNavigator: true).context;
    openMessageContextMenu(
      context: context,
      message: message,
      bubbleRenderBox: renderBox,
      isMine: isMine,
      currentUserId: auth.currentUser?.id,
      // The replica itself stays provider-free (it mounts in an Overlay).
      bubblePreviewBuilder: (_) => MessageContextMenuBubbleHighlight(
        message: message,
        isMine: isMine,
        maxWidth: bubbleSize.width,
        themePreference: themePreference,
      ),
      onReply: () => messaging.setReplyingTo(message),
      goneWatch: messageGoneWatch(messaging, () => messaging.messages, message),
      onCopy: !message.hasCopyablePlaintext
          ? null
          : () {
              Clipboard.setData(ClipboardData(text: message.content));
              showTopSnackBar(context, l10n.snackbarMessageCopied);
            },
      onEdit: messageEditEligible(message, isMine: isMine)
          ? () => messaging.beginEditMessage(message)
          : null,
      onPin: () => messaging.pinMessage(message.conversationId, message.id),
      onDelete: () => unawaited(
        askToDeleteMessage(above, messaging, message, isMine: isMine),
      ),
      onReaction: (emoji, alreadyReacted) {
        toggleReaction(
          context,
          message.id,
          emoji,
          alreadyReacted: alreadyReacted,
        ).ignore();
      },
    );
  }

  Widget _failedRetry(Color textColor, double contentAreaWidth) =>
      FailedSendRetry(
        message: message,
        isMine: isMine,
        textColor: textColor,
        maxWidth: contentAreaWidth,
        peerRefusedIdentity: peerRefusedIdentity,
      );

  Widget _buildContentColumn(
    BuildContext context,
    bool isDark,
    Color textColor,
    Color borderColor, {
    required double contentAreaWidth,
    Color? quoteMutedColor,
    bool withRetry = true,
  }) {
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: isMine
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        if (message.replyTo != null) ...[
          ReplyQuoteCard(
            replyTo: message.replyTo!,
            isDark: isDark,
            borderColor: borderColor,
            mutedColor: quoteMutedColor,
            content: _replyDisplayContent(context, message.replyTo!),
            currentUserId: context.read<AuthProvider>().currentUser?.id,
          ),
          const SizedBox(height: 8),
        ],
        MessageContentFactory.build(
          context: context,
          message: message,
          isMine: isMine,
          isDark: isDark,
          textColor: textColor,
          contentAreaWidth: contentAreaWidth,
          // Only the unreadable-reason caption consumes this, so it can share
          // `messageBubbleMetaColor` with the timestamp instead of inventing
          // an alpha that would disagree with it on the white-on-teal bubbles.
          themePreference: context.read<SettingsProvider>().themePreference,
        ),
      ],
    );
    if (!withRetry || !FailedSendRetry.shownFor(message, isMine: isMine)) {
      return content;
    }
    // The line below can be wider than the words. They stay at the left, where
    // a sent message has them (#479); the line ends at the right.
    // [IntrinsicWidth] dies over a [LayoutBuilder]: nothing with one may come into
    // [content] here (a photo or clip takes the branch above).
    return IntrinsicWidth(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          content,
          Align(
            alignment: Alignment.centerRight,
            child: _failedRetry(textColor, contentAreaWidth),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // A retired media row no longer has its one-shot media keys; render the
    // same factual placeholder as retired text instead of opening its decoder.
    if (message.messageType == MessageType.voice &&
        message.content != kRetiredMessageLabel) {
      return VoiceMessageContent(
        message: message,
        isMine: isMine,
        peerRefusedIdentity: peerRefusedIdentity,
      );
    }

    final isDark = RpgTheme.isDark(context);
    final bubbleColor = isMine
        ? FireplaceColors.of(context).mineMsgBg
        : FireplaceColors.of(context).theirsMsgBg;
    final borderColor = isMine
        ? Theme.of(context).colorScheme.primary
        : FireplaceColors.of(context).borderColor;
    final themePreference = context.read<SettingsProvider>().themePreference;
    final textColor = isMine
        ? switch (themePreference) {
            'teal' => Colors.white,
            'honey' => RpgTheme.inkHoney,
            _ => isDark ? RpgTheme.textColor : RpgTheme.textColorLight,
          }
        : (isDark ? RpgTheme.textColor : RpgTheme.textColorLight);
    final timeColor = RpgTheme.messageBubbleMetaColor(
      context,
      isMine: isMine,
      themePreference: themePreference,
    );
    // Accent details drawn ON the own bubble (the reply quote's bar + sender
    // label) take the bubble's own foreground, and the quoted text its meta
    // color: the theme accent sits on or next to the own-bubble fill in
    // every theme (1.0:1 on Honey, 1.5:1 on Blue/Teal). Emoji-only rows have
    // no bubble and keep [borderColor].
    final quoteAccent = isMine ? textColor : borderColor;
    final quoteMuted = isMine ? timeColor : null;

    final currentUserId = context.read<AuthProvider>().currentUser?.id;
    final messaging = context.read<MessagingProvider>();

    return MessageSwipeWrapper(
      isMine: isMine,
      onSwipeReply: () => messaging.setReplyingTo(message),
      onLongPress: () => _openContextMenu(context),
      child: Align(
        alignment: isMine ? Alignment.centerRight : Alignment.centerLeft,
        // The chip row's room above the bubble lives INSIDE the Stack: Flutter
        // hit-tests a Stack child only within the Stack's own bounds
        // (`Clip.none` paints outside, it does not take taps there), so a chip
        // pushed up with a negative `top` took taps on its lower edge only.
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Padding(
              padding: EdgeInsets.only(
                top: message.reactions.isNotEmpty ? 14.0 : 0.0,
              ),
              child: LayoutBuilder(
                builder: (context, layoutConstraints) {
                  final maxBubbleWidth = layoutConstraints.maxWidth * 0.85;
                  final contentAreaWidth = maxBubbleWidth - 32;

                  final isMediaMessage =
                      message.messageType == MessageType.gif ||
                      message.messageType == MessageType.image ||
                      message.messageType == MessageType.video;
                  final useTextOverlay =
                      message.messageType == MessageType.text &&
                      message.linkPreviewUrl == null;
                  final isEmojiOnlyText =
                      useTextOverlay &&
                      message.replyTo == null &&
                      emojiOnlyCount(message.content) != null;

                  final standardTimeWidget = MessageMetadataRow(
                    message: message,
                    isMine: isMine,
                    timeColor: timeColor,
                  );

                  final mediaTimeOverlay = Positioned(
                    bottom: 8,
                    right: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: MessageMetadataRow(
                        message: message,
                        isMine: isMine,
                        timeColor: Colors.white.withValues(alpha: 0.9),
                      ),
                    ),
                  );

                  Widget child;

                  if (isEmojiOnlyText) {
                    return ContextMenuBubbleAnchor(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: maxBubbleWidth),
                        child: Padding(
                          padding: EdgeInsets.only(
                            left: isMine ? 48 : 0,
                            right: isMine ? 0 : 48,
                            bottom: kContextMenuAnchorBottomMargin,
                          ),
                          // Emoji-only messages stack the metadata UNDER the
                          // emote (Telegram parity) so a single emote stays
                          // flush to its side instead of being shoved toward
                          // center by an inline time run. Metadata legibility on
                          // the bubbleless chat surface is handled by the
                          // on-surface color below, not by this layout.
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: isMine
                                ? CrossAxisAlignment.end
                                : CrossAxisAlignment.start,
                            children: [
                              // No bubble: an emote's place is the right edge.
                              _buildContentColumn(
                                context,
                                isDark,
                                textColor,
                                borderColor,
                                contentAreaWidth: contentAreaWidth,
                                withRetry: false,
                              ),
                              _failedRetry(textColor, contentAreaWidth),
                              const SizedBox(height: 4),
                              MessageMetadataRow(
                                message: message,
                                isMine: isMine,
                                // Emotes render with no bubble, so the metadata
                                // sits on the bare chat background. Use the
                                // received-side (background-readable) meta color
                                // regardless of sender — the on-bubble sent
                                // color is white and vanishes on a light chat
                                // surface (the persisted iOS light-theme bug).
                                timeColor: RpgTheme.messageBubbleMetaColor(
                                  context,
                                  isMine: false,
                                  themePreference: themePreference,
                                ),
                                onChatSurface: true,
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  }

                  if (isMediaMessage) {
                    // The Retry row sits BELOW the media Stack: inside it, the
                    // pill at the bottom right covered the button (A3-MSG-A-08).
                    child = Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: isMine
                          ? CrossAxisAlignment.end
                          : CrossAxisAlignment.start,
                      children: [
                        Stack(
                          children: [
                            _buildContentColumn(
                              context,
                              isDark,
                              textColor,
                              quoteAccent,
                              contentAreaWidth: contentAreaWidth,
                              quoteMutedColor: quoteMuted,
                              withRetry: false,
                            ),
                            mediaTimeOverlay,
                          ],
                        ),
                        if (message.waitingToSend)
                          // A picture has no inset of its own: the words would
                          // touch the edge.
                          Padding(
                            padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
                            child: _failedRetry(
                              textColor,
                              contentAreaWidth - 20,
                            ),
                          )
                        else
                          _failedRetry(textColor, contentAreaWidth),
                      ],
                    );
                  } else {
                    // Text bubble (with or without link preview): identical
                    // inline-vs-stacked time layout regardless of useTextOverlay,
                    // which now only gates isEmojiOnlyText above.
                    final displayContent = _displayContent(context);
                    final useInlineTime = messageBubbleUsesInlineTime(
                      message: message,
                      displayContent: displayContent,
                    );
                    if (useInlineTime) {
                      child = Wrap(
                        alignment: isMine
                            ? WrapAlignment.end
                            : WrapAlignment.start,
                        crossAxisAlignment: WrapCrossAlignment.end,
                        spacing: 6,
                        runSpacing: 2,
                        children: [
                          _buildContentColumn(
                            context,
                            isDark,
                            textColor,
                            quoteAccent,
                            contentAreaWidth: contentAreaWidth,
                            quoteMutedColor: quoteMuted,
                          ),
                          standardTimeWidget,
                        ],
                      );
                    } else {
                      child = Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: isMine
                            ? CrossAxisAlignment.end
                            : CrossAxisAlignment.start,
                        children: [
                          _buildContentColumn(
                            context,
                            isDark,
                            textColor,
                            quoteAccent,
                            contentAreaWidth: contentAreaWidth,
                            quoteMutedColor: quoteMuted,
                          ),
                          const SizedBox(height: 4),
                          standardTimeWidget,
                        ],
                      );
                    }
                  }

                  return ContextMenuBubbleAnchor(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: maxBubbleWidth),
                      child: Padding(
                        padding: EdgeInsets.only(
                          left: isMine ? 48 : 0,
                          right: isMine ? 0 : 48,
                          bottom: kContextMenuAnchorBottomMargin,
                        ),
                        child: Container(
                          key: ValueKey('message-bubble-surface-${message.id}'),
                          decoration: BoxDecoration(
                            color: isMediaMessage
                                ? Colors.transparent
                                : bubbleColor,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          foregroundDecoration: isMediaMessage
                              ? BoxDecoration(
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                    color: borderColor,
                                    width: 1.25,
                                  ),
                                )
                              : null,
                          clipBehavior: isMediaMessage
                              ? Clip.hardEdge
                              : Clip.none,
                          padding: isMediaMessage
                              ? (message.replyTo != null
                                    ? const EdgeInsets.only(
                                        top: 8,
                                        left: 12,
                                        right: 12,
                                      )
                                    : EdgeInsets.zero)
                              : const EdgeInsets.fromLTRB(16, 10, 16, 8),
                          child: child,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            // Mounted with no reactions too: the row animates a reaction that
            // arrives while it is on screen, and the FIRST one would otherwise
            // arrive as its first build, which plays nothing.
            Positioned(
              top: 0,
              left: isMine ? null : 8,
              right: isMine ? 8 : null,
              child: ReactionChipsRow(
                reactions: message.reactions,
                currentUserId: currentUserId ?? -1,
                onTap: (emoji, isMyReaction) {
                  toggleReaction(
                    context,
                    message.id,
                    emoji,
                    alreadyReacted: isMyReaction,
                  ).ignore();
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

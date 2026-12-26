import 'dart:typed_data';

import 'package:cross_file/cross_file.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../providers/conversations_provider.dart';
import '../../providers/messaging_provider.dart';
import '../top_snackbar.dart';

/// Utility class for file / image / video attachment handling.
///
/// Each static method receives a [BuildContext] and delegates to the
/// appropriate provider after gathering recipient / conversation context.
/// All UI error feedback uses [showTopSnackBar].
///
/// Note: Image picking and file picking are already fully implemented in
/// [ChatActionTiles]. This class exposes the core send helpers so they
/// can be reused independently of the action tiles widget.
class AttachmentHandler {
  const AttachmentHandler._();

  // ── image sending ─────────────────────────────────────────────────────────

  /// Sends an image from bytes (already loaded by the caller), with its
  /// [caption] under it ([MessagingProvider.sendImageMessage]). Done when it is
  /// out, red, or has to wait.
  static Future<void> sendImage(
    BuildContext context, {
    required Uint8List imageBytes,
    required String filename,
    required String mimeType,
    String caption = '',
  }) async {
    final messaging = context.read<MessagingProvider>();
    final convs = context.read<ConversationsProvider>();

    final conversationId = convs.activeConversationId;
    if (conversationId == null) {
      showTopSnackBar(
          context, AppLocalizations.of(context).snackbarNoActiveConversation);
      return;
    }

    final conv = convs.getConversationById(conversationId);
    if (conv == null) return;
    final recipientId = convs.getOtherUserId(conv);

    try {
      final xfile = XFile.fromData(
        imageBytes,
        name: filename,
        mimeType: mimeType,
      );
      await messaging.sendImageMessage(xfile, recipientId, caption: caption);
    } catch (e) {
      if (!context.mounted) return;
      showTopSnackBar(
          context, AppLocalizations.of(context).snackbarFailedToSendImage);
      debugPrint('AttachmentHandler.sendImage error: $e');
    }
  }

  // ── video sending ─────────────────────────────────────────────────────────

  /// Sends a picked video from bytes — IMMEDIATELY, with no staging step. Done
  /// like [sendImage].
  ///
  /// [width], [height] and [thumbHash] come from the composer's single
  /// `probeVideoPreview` pass and ride inside the E2E envelope, so the
  /// receiving bubble can size itself to the real aspect ratio and paint a
  /// placeholder before fetching anything. Any of them may be null when the
  /// platform could not read the container.
  static Future<void> sendVideo(
    BuildContext context, {
    required Uint8List videoBytes,
    int? durationSeconds,
    int? width,
    int? height,
    String? thumbHash,
  }) async {
    final messaging = context.read<MessagingProvider>();
    final convs = context.read<ConversationsProvider>();

    final conversationId = convs.activeConversationId;
    if (conversationId == null) {
      showTopSnackBar(
          context, AppLocalizations.of(context).snackbarNoActiveConversation);
      return;
    }

    final conv = convs.getConversationById(conversationId);
    if (conv == null) return;
    final recipientId = convs.getOtherUserId(conv);

    try {
      await messaging.sendVideoMessage(
        videoBytes,
        recipientId,
        duration: durationSeconds,
        width: width,
        height: height,
        thumbHash: thumbHash,
      );
    } on Object catch (e) {
      if (!context.mounted) return;
      showTopSnackBar(context, AppLocalizations.of(context).uploadFailed);
      debugPrint('AttachmentHandler.sendVideo error: $e');
    }
  }

  // ── document sending ──────────────────────────────────────────────────────

  /// Sends a picked document as a FILE message — immediately (documents never
  /// stage), with an uploading toast and a sent / failed toast after; none when
  /// it has to wait: its row says so.
  static Future<void> sendDocument(
    BuildContext context, {
    required Uint8List bytes,
    required String fileName,
    required String mimeType,
  }) async {
    final l10n = AppLocalizations.of(context);
    final messaging = context.read<MessagingProvider>();
    final convs = context.read<ConversationsProvider>();

    final conversationId = convs.activeConversationId;
    if (conversationId == null) {
      showTopSnackBar(context, l10n.snackbarNoActiveConversation);
      return;
    }
    final conv = convs.getConversationById(conversationId);
    if (conv == null) return;
    final recipientId = convs.getOtherUserId(conv);
    final errorColor = Theme.of(context).colorScheme.error;

    showTopSnackBar(context, l10n.snackbarUploadingDocument);
    try {
      final sent = await messaging.sendFileMessage(
        bytes,
        fileName,
        mimeType,
        recipientId,
      );
      if (context.mounted && sent != null) {
        if (sent) {
          showTopSnackBar(context, l10n.snackbarDocumentSent);
        } else {
          showTopSnackBar(
            context,
            l10n.uploadFailed,
            backgroundColor: errorColor,
          );
        }
      }
    } on Object catch (e) {
      if (context.mounted) {
        showTopSnackBar(
          context,
          '${l10n.uploadFailed}: $e',
          backgroundColor: errorColor,
        );
      }
    }
  }
}

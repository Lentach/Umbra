import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../../models/message_model.dart';
import '../../theme/rpg_theme.dart';
import '../../utils/download_utils_web.dart'
    if (dart.library.io) '../../utils/download_utils_io.dart'
    as download_utils;
import '../glass/glass_dialog.dart';
import '../top_snackbar.dart';
import '../../utils/encrypted_media_loader.dart';
import 'box_media_source.dart';

/// FILE/document message: its name; a tap fetches the file, decrypts it when it
/// carries a key, and saves it. One of ours that is not up yet has its name
/// alone (#509).
class FileMessageContent extends StatefulWidget {
  final MessageModel message;
  final Color textColor;

  const FileMessageContent({
    super.key,
    required this.message,
    required this.textColor,
  });

  @override
  State<FileMessageContent> createState() => _FileMessageContentState();
}

class _FileMessageContentState extends State<FileMessageContent> {
  String _filenameFor(AppLocalizations l10n) => widget.message.content.isNotEmpty
      ? widget.message.content
      : l10n.documentFallbackName;

  Future<void> _downloadDocument(BuildContext context) async {
    final l10n = AppLocalizations.of(context);
    final url = widget.message.mediaUrl;
    if (url == null || url.isEmpty) return;
    final box = boxMediaSourceFor(context, url);

    try {
      // One loader for keyed and keyless rows: a keyless (old-path) url is
      // sender-chosen too, so it takes the same host rule as all media.
      final plain = await loadDecryptedMediaBytes(
        url: url,
        key: widget.message.mediaKey,
        iv: widget.message.mediaIv,
        box: box,
      );
      // The fetch can outlive the chat (logout, a wipe): the saved copies
      // were deleted with the session, so a write now would leave a fresh
      // plaintext one behind (A3-MSG-A-04).
      if (!context.mounted) return;
      final saved = await download_utils.saveBytesAsDownload(
        plain,
        _filenameFor(l10n),
      );
      if (saved && context.mounted) {
        showTopSnackBar(context, l10n.documentDownloaded);
      }
    } catch (_) {
      if (context.mounted) {
        showTopSnackBar(
          context,
          l10n.documentDownloadFailed,
          backgroundColor: Theme.of(context).colorScheme.error,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final name = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        color: Theme.of(
          context,
        ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.description, color: widget.textColor, size: 24),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              _filenameFor(AppLocalizations.of(context)),
              style: RpgTheme.bodyFont(fontSize: 14, color: widget.textColor),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
    if (widget.message.mediaUrl?.isEmpty ?? true) return name;
    return GestureDetector(
      onTap: () {
        final l10n = AppLocalizations.of(context);
        showDialog<void>(
          context: context,
          builder: (ctx) => GlassDialog(
            title: Text(l10n.documentDownloadConfirmTitle),
            content: Text(l10n.documentDownloadConfirmMessage),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(),
                child: Text(l10n.cancel),
              ),
              TextButton(
                onPressed: () {
                  Navigator.of(ctx).pop();
                  _downloadDocument(context);
                },
                child: Text(l10n.download),
              ),
            ],
          ),
        );
      },
      child: name,
    );
  }
}

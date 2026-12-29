import 'dart:typed_data';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../../models/message_model.dart';
import '../../utils/gif_blob_url_stub.dart'
    if (dart.library.html) '../../utils/gif_blob_url_web.dart'
    as gif_blob;
import 'media_gallery.dart';
import 'media_load_retry.dart';
import 'media_preview_frame.dart';

/// GIF message: fetch, optional decrypt; web uses blob URL for animation. A
/// tap opens the chat's swipeable photo/GIF gallery at this GIF. One that did
/// not load is loaded again ([MediaLoadRetry]).
class GifMessageContent extends StatefulWidget {
  final MessageModel message;

  const GifMessageContent({super.key, required this.message});

  @override
  State<GifMessageContent> createState() => _GifMessageContentState();
}

class _GifMessageContentState extends State<GifMessageContent>
    with MediaLoadRetry {
  late Future<_GifDisplay> _future;
  String? _objectUrl;

  @override
  void initState() {
    super.initState();
    startLoad();
  }

  @override
  void dispose() {
    if (_objectUrl != null) {
      gif_blob.revokeGifObjectUrl(_objectUrl);
    }
    super.dispose();
  }

  @override
  void didUpdateWidget(GifMessageContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message.id != widget.message.id ||
        oldWidget.message.mediaUrl != widget.message.mediaUrl ||
        oldWidget.message.mediaKey != widget.message.mediaKey ||
        oldWidget.message.mediaIv != widget.message.mediaIv) {
      startLoad();
    }
  }

  @override
  void startLoad() {
    stopAwaitingFile();
    if (_objectUrl != null) {
      gif_blob.revokeGifObjectUrl(_objectUrl);
      _objectUrl = null;
    }
    _future = _load();
  }

  Future<_GifDisplay> _load() async {
    final url = widget.message.mediaUrl;
    if (url?.isEmpty ?? true) {
      return const _GifDisplay.error();
    }

    Uint8List bytes;
    try {
      bytes = await loadMessageMediaBytes(context, widget.message);
    } on Object {
      if (mounted && url == widget.message.mediaUrl) awaitFile(url!);
      return const _GifDisplay.error();
    }

    if (kIsWeb) {
      final blobUrl = gif_blob.createGifObjectUrl(bytes);
      if (!mounted) {
        // Disposed between create and here: dispose() already ran and saw a
        // null _objectUrl, so nothing else will ever revoke this handle and it
        // pins the full decoded GIF until the tab reloads.
        gif_blob.revokeGifObjectUrl(blobUrl);
        return const _GifDisplay.error();
      }
      setState(() => _objectUrl = blobUrl);
      return _GifDisplay.network(blobUrl);
    }
    return _GifDisplay.memory(bytes);
  }

  void _showFullscreen(BuildContext context, _GifDisplay display) {
    showMediaGallery(
      context,
      message: widget.message,
      bytes: display.memoryBytes,
    ).ignore();
  }

  @override
  Widget build(BuildContext context) {
    return MediaPreviewFrame(
      mediaWidth: widget.message.mediaWidth,
      mediaHeight: widget.message.mediaHeight,
      mediaThumbHash: widget.message.mediaThumbHash,
      child: FutureBuilder<_GifDisplay>(
        key: ValueKey(widget.message.mediaKey),
        future: _future,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done &&
              (snap.data?.isError ?? true)) {
            return const Center(
              child: CircularProgressIndicator(strokeWidth: 2),
            );
          }
          final display = snap.data;
          if (display == null || display.isError) {
            return MediaLoadFailed(
              onRetry: widget.message.mediaUrl?.isEmpty ?? true
                  ? null
                  : loadAgain,
            );
          }

          final Widget preview;
          if (display.networkUrl != null) {
            preview = Image.network(
              display.networkUrl!,
              fit: BoxFit.contain,
              loadingBuilder: (context, child, loadingProgress) {
                return loadingProgress == null
                    ? child
                    : const Center(
                        child: CircularProgressIndicator(strokeWidth: 2),
                      );
              },
              errorBuilder: (_, _, _) =>
                  const Center(child: Icon(Icons.broken_image, size: 48)),
            );
          } else {
            preview = Image.memory(
              display.memoryBytes!,
              fit: BoxFit.contain,
              gaplessPlayback: true,
            );
          }

          return GestureDetector(
            onTap: () => _showFullscreen(context, display),
            child: preview,
          );
        },
      ),
    );
  }
}

class _GifDisplay {
  final String? networkUrl;
  final Uint8List? memoryBytes;
  final bool isError;

  const _GifDisplay.network(this.networkUrl)
    : memoryBytes = null,
      isError = false;

  const _GifDisplay.memory(this.memoryBytes)
    : networkUrl = null,
      isError = false;

  const _GifDisplay.error()
    : networkUrl = null,
      memoryBytes = null,
      isError = true;
}

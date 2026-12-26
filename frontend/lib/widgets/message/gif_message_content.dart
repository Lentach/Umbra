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
        oldWidget.message.unsentImage != widget.message.unsentImage ||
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
    final Uint8List bytes;
    if (widget.message.unsentImage case final own?) {
      bytes = own;
    } else if (url?.isEmpty ?? true) {
      return const _GifDisplay.error();
    } else {
      try {
        bytes = await loadMessageMediaBytes(context, widget.message);
      } on Object {
        if (mounted && url == widget.message.mediaUrl) awaitFile(url!);
        return const _GifDisplay.error();
      }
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

  Widget _preview(_GifDisplay display) {
    if (display.networkUrl case final url?) {
      return Image.network(
        url,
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
    }
    return Image.memory(
      display.memoryBytes!,
      fit: BoxFit.contain,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => const SizedBox.shrink(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final notUp = widget.message.mediaUrl?.isEmpty ?? true;
    // One of ours that is not out: nothing to load, and not broken.
    final unsent =
        widget.message.unsentImage != null ||
        notUp && (widget.message.isOnItsWay || widget.message.ranOut);
    return MediaPreviewFrame(
      mediaWidth: widget.message.mediaWidth,
      mediaHeight: widget.message.mediaHeight,
      mediaThumbHash: widget.message.mediaThumbHash,
      child: FutureBuilder<_GifDisplay>(
        future: _future,
        builder: (context, snap) {
          final display = snap.data;
          final preview = display == null || display.isError
              ? null
              : _preview(display);
          if (unsent) {
            return UnsentPicture(message: widget.message, picture: preview);
          }
          if (snap.connectionState != ConnectionState.done) {
            return const Center(
              child: CircularProgressIndicator(strokeWidth: 2),
            );
          }
          if (preview == null) {
            return MediaLoadFailed(onRetry: notUp ? null : loadAgain);
          }
          return GestureDetector(
            onTap: () => _showFullscreen(context, display!),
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

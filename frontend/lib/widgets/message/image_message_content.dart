import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../models/message_model.dart';
import 'media_gallery.dart';
import 'media_load_retry.dart';
import 'media_preview_frame.dart';

/// IMAGE message: fetch URL, optional AES-GCM decrypt, display; a tap opens
/// the chat's swipeable photo/GIF gallery at this image. One that did not load
/// is loaded again ([MediaLoadRetry]).
class ImageMessageContent extends StatefulWidget {
  final MessageModel message;

  const ImageMessageContent({super.key, required this.message});

  @override
  State<ImageMessageContent> createState() => _ImageMessageContentState();
}

class _ImageMessageContentState extends State<ImageMessageContent>
    with MediaLoadRetry {
  late Future<Uint8List?> _future;

  @override
  void initState() {
    super.initState();
    startLoad();
  }

  @override
  void didUpdateWidget(ImageMessageContent oldWidget) {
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
    _future = _loadDecryptedBytes();
  }

  Future<Uint8List?> _loadDecryptedBytes() async {
    final url = widget.message.mediaUrl;
    if (url?.isEmpty ?? true) return null;
    try {
      return await loadMessageMediaBytes(context, widget.message);
    } on Object {
      // Any failure (fetch, oversize, decrypt) renders the same failure text
      // via the FutureBuilder null/error branch below.
      if (mounted && url == widget.message.mediaUrl) awaitFile(url!);
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return MediaPreviewFrame(
      mediaWidth: widget.message.mediaWidth,
      mediaHeight: widget.message.mediaHeight,
      mediaThumbHash: widget.message.mediaThumbHash,
      child: FutureBuilder<Uint8List?>(
        key: ValueKey(widget.message.mediaKey),
        future: _future,
        builder: (context, snap) {
          // Our own photo still uploading has no media yet: it is on its
          // way, not broken (owner report 2026-11-20: a red "failed to
          // load" showed for a few seconds on every send). A photo that
          // WAITS to be sent (`waitingToSend`) is on its way the same way.
          if ((snap.connectionState != ConnectionState.done && !snap.hasData) ||
              ((widget.message.deliveryStatus ==
                          MessageDeliveryStatus.sending ||
                      widget.message.waitingToSend) &&
                  (widget.message.mediaUrl?.isEmpty ?? true))) {
            return const Center(
              child: CircularProgressIndicator(strokeWidth: 2),
            );
          }
          if (snap.hasError || snap.data == null) {
            // An own photo too large to be sent has nothing to load: its
            // row offers to send it again.
            return MediaLoadFailed(
              onRetry: widget.message.mediaUrl?.isEmpty ?? true
                  ? null
                  : loadAgain,
            );
          }
          final bytes = snap.data!;
          return GestureDetector(
            onTap: () => showMediaGallery(
              context,
              message: widget.message,
              bytes: bytes,
            ).ignore(),
            child: Image.memory(
              bytes,
              fit: BoxFit.contain,
              gaplessPlayback: true,
            ),
          );
        },
      ),
    );
  }
}

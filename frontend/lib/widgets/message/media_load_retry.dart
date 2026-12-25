import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../l10n/app_localizations.dart';
import '../../providers/messaging_provider.dart';
import '../../services/box/box_media_url.dart';
import '../../theme/rpg_theme.dart';

/// A photo or GIF whose load failed is loaded again: ONCE when this device has
/// got the file after all (the app goes on fetching it in the background), and
/// at each tap on [MediaLoadFailed]. A file that can never be shown (gone from
/// the box, another key) is never told of again, so nothing tries on by itself.
mixin MediaLoadRetry<W extends StatefulWidget> on State<W> {
  StreamSubscription<String>? _fileKept;

  /// Begins the load of the row's file; the load that fails calls
  /// [awaitFile].
  void startLoad();

  void loadAgain() => setState(startLoad);

  /// The load of [url] failed: when its file is kept on this device, it is
  /// loaded once more.
  void awaitFile(String url) {
    stopAwaitingFile();
    if (!isBoxMediaUrl(url)) return;
    _fileKept = context.read<MessagingProvider>().boxMediaKept.listen((kept) {
      if (kept == url) loadAgain();
    });
  }

  void stopAwaitingFile() {
    _fileKept?.cancel().ignore();
    _fileKept = null;
  }

  @override
  void dispose() {
    stopAwaitingFile();
    super.dispose();
  }
}

/// What a photo or GIF that did not load shows in its frame. A tap anywhere on
/// it calls [onRetry]; without one there is nothing to load.
class MediaLoadFailed extends StatelessWidget {
  const MediaLoadFailed({required this.onRetry, super.key});

  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final canRetry = onRetry != null;
    return Semantics(
      button: canRetry,
      onTapHint: canRetry ? l10n.messageRetrySend : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onRetry,
        child: Center(
          child: Container(
            margin: const EdgeInsets.all(8),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            // Its own dark ground, as the viewer's buttons have: the frame
            // behind it is a blurred preview of any colour.
            decoration: BoxDecoration(
              color: Colors.black54,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (canRetry)
                  const Icon(Icons.refresh, size: 28, color: Colors.white),
                Text(
                  l10n.imageFailedToLoad,
                  textAlign: TextAlign.center,
                  style: RpgTheme.bodyFont(fontSize: 12, color: Colors.white),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

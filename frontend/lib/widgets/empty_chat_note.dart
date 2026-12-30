import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n/app_localizations.dart';
import '../providers/connection_provider.dart';
import '../theme/rpg_theme.dart';

/// What stands in a chat that shows no message, and under the messages of one
/// that waits for more of them (#456). "No messages yet" is a statement about
/// what this device keeps, so it is said only once that was read ([read]).
/// Until then the note says why there is nothing to see. What waits for the
/// encryption waits for the server, which starts it ([offline]); once it has,
/// messages are read without a connection.
///
/// The first second of a wait says nothing: on an everyday line the messages
/// are there by then, and a word that comes and goes reads like a fault.
class EmptyChatNote extends StatefulWidget {
  const EmptyChatNote({
    required this.read,
    required this.offline,
    required this.color,
    this.padding = EdgeInsets.zero,
    super.key,
  });

  final bool read;

  /// What it says without a connection; null when nothing here waits for one.
  final String? offline;
  final Color color;

  /// Around the words. A note that says nothing takes no room.
  final EdgeInsets padding;

  @override
  State<EmptyChatNote> createState() => _EmptyChatNoteState();
}

/// How long the wait has lasted, as far as the words go.
enum _Wait { quiet, loading, long }

class _EmptyChatNoteState extends State<EmptyChatNote> {
  static const Duration _quiet = Duration(seconds: 1);
  static const Duration _long = Duration(seconds: 20);

  _Wait _wait = _Wait.quiet;
  bool _offline = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _begin();
  }

  void _begin() {
    _timer?.cancel();
    _wait = _Wait.quiet;
    _timer = Timer(_quiet, () => setState(_loading));
  }

  void _loading() {
    _timer?.cancel();
    _wait = _Wait.loading;
    _timer = Timer(_long, () => setState(() => _wait = _Wait.long));
  }

  @override
  void didUpdateWidget(EmptyChatNote oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.read && !widget.read) _begin();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Absent in a screen built without a connection, as in most screen tests.
    final offline =
        context.watch<ConnectionProvider?>()?.connectionLost ?? false;
    // The line is back: a new wait, and one that surprises nobody.
    if (_offline && !offline) _loading();
    _offline = offline;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final words = switch (_wait) {
      _ when widget.read => l10n.noMessagesYet,
      _Wait.quiet => null,
      _ when _offline && widget.offline != null => widget.offline,
      _Wait.loading => l10n.chatLoading,
      _Wait.long => l10n.chatLoadingLong,
    };
    if (words == null) return const SizedBox.shrink();
    return Padding(
      padding: widget.padding,
      child: Text(
        words,
        textAlign: TextAlign.center,
        style: RpgTheme.bodyFont(color: widget.color),
      ),
    );
  }
}

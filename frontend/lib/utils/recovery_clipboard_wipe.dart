import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../services/recovery_phrase_export.dart';

/// Android only: how long after [kRecoveryClipboardClear] the system alarm
/// clears the clipboard if Dart did not settle the words. The margin keeps a
/// foreground "something else is there, keep it" from being followed by a
/// blind clear.
const Duration kRecoveryClipboardBackstopMargin = Duration(seconds: 5);

/// Takes the copied recovery words back off the system clipboard.
///
/// Lives OUTSIDE the words screen on purpose: the wipe has to survive the
/// screen. Android 10+ gives an app that is not in the foreground an EMPTY
/// clipboard, and a web page without focus gets an exception, so a read at
/// that moment proves nothing. The rules:
///
///  * the phrase is forgotten after a read that RETURNED CONTENT (and the
///    content was wiped, or was something else: never wipe what the person
///    copied since);
///  * a read that returns nothing or throws normally keeps the phrase and
///    defers the wipe to the next time the app is resumed. The ONE exception
///    settles it (forgets the phrase, cancels the alarm and the timer, writes
///    nothing): an EMPTY read that did not throw, on ANDROID, while the app is
///    resumed (the window has focus, so the read is real), when a blind clear
///    was already attempted for this phrase (that clear worked);
///  * the timer firing while the app is not resumed: on ANDROID one clipboard
///    clear is tried blind, without a read (decision 162; it may erase
///    something else copied in that minute, accepted by the owner). The
///    system may ignore it without any error (MIUI's foreground-only
///    WRITE_CLIPBOARD app-op, measured), so it proves nothing: the phrase
///    stays pending and the next resume runs the normal read-compare-wipe;
///  * [wipeNow] (confirm, dispose) always tries, and defers when it could not
///    read;
///  * on Android, Copy also schedules a system alarm
///    ([kRecoveryClipboardBackstopMargin] after the timer) that tries the
///    same blind clear when the process is frozen or gone. It is a second
///    best-effort attempt, not a settle: it is cancelled whenever the phrase
///    is really settled here (see the rules above) or by [reset];
///  * on an iPhone none of this reads the clipboard: the native half knows
///    whether anything was copied since, and the clip expires by itself when
///    the app is not there to clear it.
///
/// A process-wide singleton, because the observer that waits for the app to
/// come back must outlive the screen that asked.
class RecoveryClipboardWipe with WidgetsBindingObserver {
  RecoveryClipboardWipe._();

  static final RecoveryClipboardWipe instance = RecoveryClipboardWipe._();

  String? _phrase;
  Timer? _timer;
  bool _due = false;

  /// A blind clear was tried for the tracked phrase (cleared by every Copy).
  bool _blindTried = false;
  bool _observing = false;

  /// Whether a phrase is still waiting to be taken back.
  bool get pending => _phrase != null;

  /// Remembers [phrase] as what Copy put on the clipboard and starts the
  /// [kRecoveryClipboardClear] timer (a second Copy restarts it).
  void track(String phrase) {
    _phrase = phrase;
    _blindTried = false;
    _due = false;
    _timer?.cancel();
    _timer = Timer(kRecoveryClipboardClear, _onTimer);
    _observe();
    unawaited(
      PlatformRecoveryPhraseExport.scheduleClipboardWipe(
        kRecoveryClipboardClear + kRecoveryClipboardBackstopMargin,
      ),
    );
  }

  /// Confirm and dispose: try to take the phrase back at once. A read that
  /// cannot see the clipboard leaves it for the next resume.
  Future<void> wipeNow() => _attempt();

  /// Test seam: back to a clean slate between tests.
  @visibleForTesting
  void reset() {
    _timer?.cancel();
    _timer = null;
    _settle();
  }

  bool get _foreground {
    final state = WidgetsBinding.instance.lifecycleState;
    // Null before the first lifecycle message: nothing says it is hidden.
    return state == null || state == AppLifecycleState.resumed;
  }

  void _onTimer() {
    _timer = null;
    // Nothing tracked: a blind clear now would erase something else.
    if (_phrase == null) return;
    _due = true;
    if (_foreground) {
      unawaited(_attempt());
    } else if (PlatformRecoveryPhraseExport.isAndroid) {
      unawaited(_wipeBlind());
    }
  }

  /// Android, not resumed: a read would come back empty, so one blind clear
  /// is tried. It is NEVER proof: MIUI sets the WRITE_CLIPBOARD app-op to
  /// foreground-only and silently drops a background clear (measured on a
  /// Xiaomi, Android 11: `foreground; rejectTime=+39s ago`). The phrase stays
  /// pending and due, so the next resume reads, compares and wipes (an empty
  /// read then, with the window focused, means the clear did work).
  Future<void> _wipeBlind() async {
    _blindTried = true;
    await PlatformRecoveryPhraseExport.clearClipboardBlind();
  }

  /// The phrase is dealt with: forget it and take the alarm back.
  void _settle() {
    _timer?.cancel();
    _timer = null;
    _phrase = null;
    _blindTried = false;
    _due = false;
    _unobserve();
    unawaited(PlatformRecoveryPhraseExport.cancelClipboardWipe());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _due && _phrase != null) {
      unawaited(_attempt());
    }
  }

  Future<void> _attempt() async {
    _timer?.cancel();
    _timer = null;
    final phrase = _phrase;
    if (phrase == null) return;
    if (PlatformRecoveryPhraseExport.isIPhone) {
      await PlatformRecoveryPhraseExport.clearCopied();
      if (_phrase == phrase) _settle();
      return;
    }
    ClipboardData? data;
    var readFailed = false;
    try {
      data = await Clipboard.getData(Clipboard.kTextPlain);
    } on Object catch (_) {
      // Refused (web without focus): nothing was seen, so nothing is decided.
      readFailed = true;
      data = null;
    }
    if (_phrase != phrase) return;
    final text = data?.text;
    if (text == null || text.isEmpty) {
      // Resumed on Android means the window has focus, so after a blind
      // clear an EMPTY (not refused) read is real: the clear worked.
      if (!readFailed &&
          _blindTried &&
          _foreground &&
          PlatformRecoveryPhraseExport.isAndroid) {
        _settle();
        return;
      }
      // An empty read is what a background app gets: it is NOT proof the
      // phrase is gone. Wait for the app to be resumed.
      _due = true;
      _observe();
      return;
    }
    if (text == phrase) {
      try {
        await Clipboard.setData(const ClipboardData(text: ''));
      } on Object catch (_) {
        _due = true;
        _observe();
        return;
      }
    }
    if (_phrase == phrase) _settle();
  }

  void _observe() {
    if (_observing) return;
    _observing = true;
    WidgetsBinding.instance.addObserver(this);
  }

  void _unobserve() {
    if (!_observing) return;
    _observing = false;
    WidgetsBinding.instance.removeObserver(this);
  }
}

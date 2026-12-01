import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../services/recovery_phrase_export.dart';

/// How long the copied words stay on the clipboard before they are taken back
/// (only while the clipboard still holds exactly them).
const Duration kRecoveryClipboardClear = Duration(seconds: 60);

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
///  * the phrase is forgotten only after a read that RETURNED CONTENT (and the
///    content was wiped, or was something else: never wipe what the person
///    copied since), or after the Android blind clear below;
///  * a read that returns nothing or throws keeps the phrase and defers the
///    wipe to the next time the app is resumed;
///  * the timer firing while the app is not resumed: on ANDROID the clipboard
///    is cleared blind, without a read (decision 162; it may erase something
///    else copied in that minute, accepted by the owner); elsewhere, and when
///    the blind clear was refused, it defers the same way;
///  * [wipeNow] (confirm, dispose) always tries, and defers when it could not
///    read;
///  * on Android, Copy also schedules a system alarm
///    ([kRecoveryClipboardBackstopMargin] after the timer) that clears blind
///    when the process is frozen or gone; it is cancelled whenever the phrase
///    is settled here.
///
/// A process-wide singleton, because the observer that waits for the app to
/// come back must outlive the screen that asked.
class RecoveryClipboardWipe with WidgetsBindingObserver {
  RecoveryClipboardWipe._();

  static final RecoveryClipboardWipe instance = RecoveryClipboardWipe._();

  String? _phrase;
  Timer? _timer;
  bool _due = false;

  /// Bumped by every [track], so a blind clear in flight cannot settle the
  /// Copy that came after it (the same words can be copied twice).
  int _copy = 0;
  bool _observing = false;

  /// Whether a phrase is still waiting to be taken back.
  bool get pending => _phrase != null;

  /// Remembers [phrase] as what Copy put on the clipboard and starts the
  /// [kRecoveryClipboardClear] timer (a second Copy restarts it).
  void track(String phrase) {
    _phrase = phrase;
    _copy++;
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
    _due = true;
    if (_foreground) {
      unawaited(_attempt());
    } else if (PlatformRecoveryPhraseExport.isAndroid) {
      unawaited(_wipeBlind());
    }
  }

  /// Android, not resumed: a read would come back empty, a write still works.
  Future<void> _wipeBlind() async {
    final copy = _copy;
    final cleared = await PlatformRecoveryPhraseExport.clearClipboardBlind();
    // Refused: still due, so the next resume (or the alarm) finishes it.
    if (!cleared || _copy != copy || _phrase == null) return;
    _settle();
  }

  /// The phrase is dealt with: forget it and take the alarm back.
  void _settle() {
    _phrase = null;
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
    ClipboardData? data;
    try {
      data = await Clipboard.getData(Clipboard.kTextPlain);
    } on Object catch (_) {
      // Refused (web without focus): nothing was seen, so nothing is decided.
      data = null;
    }
    if (_phrase != phrase) return;
    final text = data?.text;
    if (text == null || text.isEmpty) {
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

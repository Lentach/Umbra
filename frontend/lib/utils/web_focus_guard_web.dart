import 'dart:js_interop';
import 'dart:math' show Point, Rectangle;

import 'package:web/web.dart' as web;

import 'web_ios_webkit.dart';

final Map<String, Rectangle<double>> _rects = {};
bool _installed = false;
JSFunction? _touchStartListener;
JSFunction? _mouseDownListener;
JSFunction? _endListener;

// Active element saved on touchstart so touchend can restore focus inside the
// user-gesture context — the only place iOS Safari accepts .focus() calls.
web.Element? _savedElement;

// Safari still owes a finished tap its mousedown and sends it 0.1 to 0.3 s
// later to where the finger was, although Flutter has cancelled the pointerdown.
// By then the tap has given the message box the focus, and the box is not under
// the finger any more: Flutter keeps the text element off-screen for 100 ms, and
// then the keyboard lifts it. The mousedown hits the empty view and takes the
// focus away: no keyboard, or one that goes again. Counted on an iPhone with iOS
// 27.3 (#479): 34 of 34 such taps went wrong, 0 of 11 with it held back.
const _lateMouseDownMs = 1000;

/// Whether the last press was a finger's; an iPad has a mouse too.
bool _finger = false;

/// When a finger tapped the message box, until its mousedown has come.
double? _messageBoxTappedAt;

void ensureFocusGuardListenerInstalled() {
  if (_installed) return;
  if (!isIOSWebKit()) return;
  _installed = true;
  _touchStartListener = _onTouchStartCapture.toJS;
  _mouseDownListener = _onMouseDownCapture.toJS;
  _endListener = _onTouchEndCapture.toJS;
  // passive: false is required so preventDefault() is allowed.
  final opts = web.AddEventListenerOptions(capture: true, passive: false);
  web.window.addEventListener('touchstart', _touchStartListener, opts);
  web.window.addEventListener('mousedown', _mouseDownListener, opts);
  web.window.addEventListener('touchend', _endListener, opts);
}

void registerFocusGuardRect(String id, Rectangle<double> rect) {
  if (!isIOSWebKit()) return;
  _rects[id] = rect;
}

void unregisterFocusGuardRect(String id) {
  _rects.remove(id);
}

void keepFocusAfterMessageBoxTap() {
  if (_finger) _messageBoxTappedAt = web.window.performance.now();
}

void _onTouchStartCapture(web.Event event) {
  _finger = true;
  _messageBoxTappedAt = null;
  _guardControls(event);
}

void _onMouseDownCapture(web.Event event) {
  final tappedAt = _messageBoxTappedAt;
  _messageBoxTappedAt = null;
  _finger = false;
  if (tappedAt != null &&
      web.window.performance.now() - tappedAt < _lateMouseDownMs) {
    final active = web.document.activeElement;
    if (_isEditable(active) && event.target != active) event.preventDefault();
    return;
  }
  _guardControls(event);
}

// 2026-07-07 device probe: this guard is LOAD-BEARING — with it disabled,
// EVERY send-button tap dismissed the keyboard (the 0.0.64 onTapOutside fix
// does not stop the DOM-level blur). Never remove without device re-proof.
void _guardControls(web.Event event) {
  _savedElement = null;

  // Only protect an active editing session; first-focus taps must work normally.
  final active = web.document.activeElement;
  if (!_isEditable(active)) return;
  final point = _eventPoint(event);
  if (point == null) return;
  for (final rect in _rects.values) {
    if (rect.containsPoint(point)) {
      _savedElement = active;
      event.preventDefault();
      return;
    }
  }
}

// touchend is a user-gesture context on iOS — .focus() called here is accepted
// by iOS and re-shows the keyboard. preventDefault stops iOS from synthesising
// a tap-focus-change (the click-based blur path).
void _onTouchEndCapture(web.Event event) {
  final el = _savedElement;
  _savedElement = null;
  if (el == null) return;
  event.preventDefault();
  if (el.isA<web.HTMLElement>()) {
    (el as web.HTMLElement).focus();
  }
}

bool _isEditable(web.Element? el) {
  if (el == null) return false;
  final tag = el.tagName.toUpperCase();
  if (tag == 'INPUT' || tag == 'TEXTAREA') return true;
  if (el.isA<web.HTMLElement>()) {
    return (el as web.HTMLElement).isContentEditable;
  }
  return false;
}

Point<double>? _eventPoint(web.Event event) {
  if (event.isA<web.TouchEvent>()) {
    final touches = (event as web.TouchEvent).touches;
    if (touches.length == 0) return null;
    final touch = touches.item(0);
    if (touch == null) return null;
    return Point(touch.clientX.toDouble(), touch.clientY.toDouble());
  }
  if (event.isA<web.MouseEvent>()) {
    final m = event as web.MouseEvent;
    return Point(m.clientX.toDouble(), m.clientY.toDouble());
  }
  return null;
}

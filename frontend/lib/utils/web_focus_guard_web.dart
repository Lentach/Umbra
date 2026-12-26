import 'dart:js_interop';

import 'package:web/web.dart' as web;

import 'web_ios_webkit.dart';

final _rects =
    <String, ({double left, double top, double right, double bottom})>{};
bool _installed = false;
JSFunction? _downListener;
JSFunction? _pointerListener;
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
//
// So for a second after a tap on the message box no mousedown moves the focus
// away from the field that has it. Not one mousedown for one tap: with quick
// taps the first one's comes when the second finger is down already. A tap on
// the chat still ends the typing: Flutter does that at the pointerdown.
const _lateMouseDownMs = 1000;
double _messageBoxTappedAt = double.negativeInfinity;

/// Whether the last press was a mouse's (an iPad can have one): it owes nothing.
bool _mouse = false;

void ensureFocusGuardListenerInstalled() {
  if (_installed) return;
  if (!isIOSWebKit()) return;
  _installed = true;
  _downListener = _guardControls.toJS;
  _pointerListener = _onPointerDownCapture.toJS;
  _mouseDownListener = _onMouseDownCapture.toJS;
  _endListener = _onTouchEndCapture.toJS;
  // passive: false is required so preventDefault() is allowed.
  final opts = web.AddEventListenerOptions(capture: true, passive: false);
  web.window.addEventListener('touchstart', _downListener, opts);
  web.window.addEventListener('pointerdown', _pointerListener, opts);
  web.window.addEventListener('mousedown', _mouseDownListener, opts);
  web.window.addEventListener('touchend', _endListener, opts);
}

void registerFocusGuardRect(
  String id, {
  required double left,
  required double top,
  required double right,
  required double bottom,
}) {
  if (!isIOSWebKit()) return;
  _rects[id] = (left: left, top: top, right: right, bottom: bottom);
}

void unregisterFocusGuardRect(String id) {
  _rects.remove(id);
}

void keepFocusAfterMessageBoxTap() {
  if (!_mouse) _messageBoxTappedAt = web.window.performance.now();
}

void _onPointerDownCapture(web.Event event) {
  _mouse = (event as web.PointerEvent).pointerType == 'mouse';
}

void _onMouseDownCapture(web.Event event) {
  if (web.window.performance.now() - _messageBoxTappedAt < _lateMouseDownMs) {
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
    if (point.x >= rect.left &&
        point.x < rect.right &&
        point.y >= rect.top &&
        point.y < rect.bottom) {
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

({double x, double y})? _eventPoint(web.Event event) {
  if (event.isA<web.TouchEvent>()) {
    final touches = (event as web.TouchEvent).touches;
    if (touches.length == 0) return null;
    final touch = touches.item(0);
    if (touch == null) return null;
    return (x: touch.clientX.toDouble(), y: touch.clientY.toDouble());
  }
  if (event.isA<web.MouseEvent>()) {
    final m = event as web.MouseEvent;
    return (x: m.clientX.toDouble(), y: m.clientY.toDouble());
  }
  return null;
}

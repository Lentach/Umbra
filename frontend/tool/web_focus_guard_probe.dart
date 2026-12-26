import 'dart:js_interop';

import 'package:fireplace/utils/web_focus_guard_web.dart';
import 'package:web/web.dart' as web;

/// The focus guard's promises to iOS, played as the iPhone of #479 played them:
/// the finger, the focus Flutter gives when it goes up, and about 0.2 s later
/// the mousedown Safari still owes the tap, on whatever lies there by then. A
/// mousedown that is not held back moves the focus to what it hits.
///
/// Run it with `node scripts/verify-focus-guard-probe.mjs`; the verdict names
/// every promise that is broken.
void main() {
  ensureFocusGuardListenerInstalled();
  final broken = <String>[];
  for (final MapEntry(key: promise, value: kept) in _promises.entries) {
    _putFields();
    unregisterFocusGuardRect('send');
    _skipTime(5000); // each promise starts with a clean slate
    try {
      if (!kept()) broken.add(promise);
    } on Object catch (e) {
      broken.add('$promise ($e)');
    }
  }
  final verdict = broken.isEmpty
      ? 'FOCUS_GUARD_PASS ${_promises.length}'
      : 'FOCUS_GUARD_FAIL: ${broken.join('; ')}';
  web.document.title = verdict;
  web.window.fetch(
    '/__probe_result?title=${Uri.encodeQueryComponent(verdict)}'.toJS,
  );
}

@JS('skipTime')
external void _skipTime(int ms);

late web.HTMLElement _box;
late web.HTMLElement _otherField;
late web.HTMLElement _view;

void _putFields() {
  web.document.body!.textContent = '';
  _box = web.document.createElement('textarea') as web.HTMLElement;
  _otherField = web.document.createElement('input') as web.HTMLElement;
  _view = web.document.createElement('div') as web.HTMLElement..tabIndex = 0;
  web.document.body!
    ..append(_box)
    ..append(_otherField)
    ..append(_view);
  _view.focus();
}

final _promises = <String, bool Function()>{
  'the late mousedown of a tap on the message box leaves it the focus': () {
    _fingerTaps(_box);
    return _heldBack('mousedown', _view);
  },
  // The latest one the iPhone sent came 0.35 s after the finger.
  'also when it comes half a second late': () {
    _fingerTaps(_box);
    _skipTime(500);
    return _heldBack('mousedown', _view);
  },
  'the late mousedown that hits the message box itself goes through': () {
    _fingerTaps(_box);
    return !_heldBack('mousedown', _box);
  },
  'of two quick taps neither takes the focus': () {
    _fingerTaps(_box);
    _heldBack('touchstart', _view);
    final first = _heldBack('mousedown', _view);
    keepFocusAfterMessageBoxTap();
    _heldBack('touchend', _view);
    return first && _heldBack('mousedown', _view);
  },
  'a quick tap from the chat into the message box': () {
    _fingerTaps(_view);
    _fingerTaps(_box);
    return _heldBack('mousedown', _view, y: 200) &&
        _heldBack('mousedown', _view);
  },
  'a quick tap from the message box to send does not end the typing': () {
    registerFocusGuardRect(
      'send',
      left: 330,
      top: 720,
      right: 378,
      bottom: 768,
    );
    _fingerTaps(_box);
    _heldBack('touchstart', _view, x: 350);
    final first = _heldBack('mousedown', _view);
    _view.focus();
    _heldBack('touchend', _view, x: 350);
    return first && web.document.activeElement == _box;
  },
  // Flutter has ended the typing at the pointerdown: nothing to protect.
  'a tap beside the message box ends the typing': () {
    _fingerTaps(_box);
    _heldBack('touchstart', _view, y: 200);
    _view.focus();
    _heldBack('touchend', _view, y: 200);
    return !_heldBack('mousedown', _view, y: 200) &&
        !_heldBack('mousedown', _box);
  },
  'a tap on another field stays as it was': () {
    _fingerTaps(_otherField);
    return !_heldBack('mousedown', _view);
  },
  "an iPad's mouse is no finger": () {
    _press('mouse');
    keepFocusAfterMessageBoxTap();
    _box.focus();
    return !_heldBack('mousedown', _view);
  },
  'a mousedown long after the tap is not of the tap': () {
    _fingerTaps(_box);
    _skipTime(1100);
    return !_heldBack('mousedown', _view);
  },
  'a tap on a control beside the text does not end the typing': () {
    registerFocusGuardRect(
      'send',
      left: 330,
      top: 720,
      right: 378,
      bottom: 768,
    );
    _box.focus();
    final held =
        _heldBack('mousedown', _view, x: 330, y: 720) &&
        _heldBack('touchstart', _view, x: 377, y: 767);
    _view.focus();
    final ended = _heldBack('touchend', _view, x: 377, y: 767);
    return held && ended && web.document.activeElement == _box;
  },
  'a tap right beside the control is none on it': () {
    registerFocusGuardRect(
      'send',
      left: 330,
      top: 720,
      right: 378,
      bottom: 768,
    );
    _box.focus();
    return ![
      _heldBack('touchstart', _view, x: 329),
      _heldBack('touchstart', _view, x: 378),
      _heldBack('touchstart', _view, x: 350, y: 719),
      _heldBack('touchstart', _view, x: 350, y: 768),
    ].contains(true);
  },
};

void _press(String kind) => _view.dispatchEvent(
  web.PointerEvent(
    'pointerdown',
    web.PointerEventInit(bubbles: true, cancelable: true, pointerType: kind),
  ),
);

/// A finger taps [field], which lies under the view as Flutter's fields do.
void _fingerTaps(web.HTMLElement field) {
  _press('touch');
  _heldBack('touchstart', _view);
  if (field == _box) keepFocusAfterMessageBoxTap();
  field.focus();
  _heldBack('touchend', _view);
}

/// Sends [type] to [target] and says whether the guard held it back.
bool _heldBack(String type, web.Element target, {int x = 200, int y = 740}) {
  final web.Event event;
  if (type.startsWith('touch')) {
    final finger = web.Touch(
      web.TouchInit(identifier: 1, target: target, clientX: x, clientY: y),
    );
    event = web.TouchEvent(
      type,
      web.TouchEventInit(
        bubbles: true,
        cancelable: true,
        touches: [if (type == 'touchstart') finger].toJS,
        changedTouches: [finger].toJS,
      ),
    );
  } else {
    event = web.MouseEvent(
      type,
      web.MouseEventInit(
        bubbles: true,
        cancelable: true,
        clientX: x,
        clientY: y,
      ),
    );
  }
  target.dispatchEvent(event);
  return event.defaultPrevented;
}

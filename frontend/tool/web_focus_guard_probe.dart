import 'dart:js_interop';
import 'dart:math' show Rectangle;

import 'package:fireplace/utils/web_focus_guard_web.dart';
import 'package:web/web.dart' as web;

/// The focus guard's promises to iOS, played as the iPhone of #479 played them:
/// the finger, the focus Flutter gives when it goes up, and about 0.2 s later
/// the mousedown Safari still owes the tap, on whatever lies there by then. A
/// mousedown that is not held back moves the focus to what it hits.
///
/// Run it with `node scripts/verify-focus-guard-probe.mjs`; the verdict names
/// every promise that is broken.
Future<void> main() async {
  ensureFocusGuardListenerInstalled();
  final broken = <String>[];
  for (final MapEntry(key: promise, value: kept) in _promises.entries) {
    _putFields();
    try {
      if (!await kept()) broken.add(promise);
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

final _promises = <String, Future<bool> Function()>{
  'the late mousedown of a tap on the message box leaves it the focus':
      () async {
        _fingerTaps(_box);
        return _heldBack('mousedown', _view);
      },
  'the late mousedown that hits the message box itself goes through': () async {
    _fingerTaps(_box);
    return !_heldBack('mousedown', _box);
  },
  'a tap has one late mousedown, the next one goes through': () async {
    _fingerTaps(_box);
    _heldBack('mousedown', _view);
    return !_heldBack('mousedown', _view);
  },
  'a tap beside the message box right after it is a tap of its own': () async {
    _fingerTaps(_box);
    _heldBack('touchstart', _view, y: 200);
    _heldBack('touchend', _view, y: 200);
    return !_heldBack('mousedown', _view, y: 200);
  },
  'a tap on another field stays as it was': () async {
    _fingerTaps(_otherField);
    return !_heldBack('mousedown', _view);
  },
  "an iPad's mouse is no finger": () async {
    // The finger before it must not lend it anything.
    _fingerTaps(_otherField);
    _heldBack('mousedown', _view);

    _heldBack('mousedown', _view);
    keepFocusAfterMessageBoxTap();
    _box.focus();
    return !_heldBack('mousedown', _view);
  },
  'a mousedown long after the tap is not of the tap': () async {
    _fingerTaps(_box);
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    return !_heldBack('mousedown', _view);
  },
  'a tap on a control beside the text does not end the typing': () async {
    registerFocusGuardRect('send', const Rectangle(330, 720, 48, 48));
    _fingerTaps(_box);
    _heldBack('mousedown', _box);
    final held =
        _heldBack('touchstart', _view, x: 350) &&
        _heldBack('touchend', _view, x: 350) &&
        web.document.activeElement == _box;
    final beside = _heldBack('touchstart', _view);
    unregisterFocusGuardRect('send');
    return held && !beside;
  },
};

/// A finger taps [field], which lies under the view as Flutter's fields do.
void _fingerTaps(web.HTMLElement field) {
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

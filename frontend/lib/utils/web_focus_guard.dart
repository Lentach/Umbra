import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/widgets.dart' show Rect;

import 'web_focus_guard_stub.dart'
    if (dart.library.js_interop) 'web_focus_guard_web.dart'
    as impl;

// Indirection so widget tests can observe register/unregister calls without the
// web implementation (which only loads under dart.library.js_interop).
void Function(String id, Rect rect) _registerImpl = _register;
void Function(String id) _unregisterImpl = impl.unregisterFocusGuardRect;
void Function() _keepFocusImpl = impl.keepMessageBoxFocus;

// The web half knows nothing of Flutter: a plain browser page plays it
// (scripts/verify-focus-guard-probe.mjs).
void _register(String id, Rect r) => impl.registerFocusGuardRect(
  id,
  left: r.left,
  top: r.top,
  right: r.right,
  bottom: r.bottom,
);

/// Installs the capture-phase touchstart/mousedown listener once (web/iOS only).
void ensureFocusGuardListenerInstalled() =>
    impl.ensureFocusGuardListenerInstalled();

/// Upserts the screen [rect] guarded under [id].
void registerFocusGuardRect(String id, Rect rect) => _registerImpl(id, rect);

/// Removes the guard rect for [id].
void unregisterFocusGuardRect(String id) => _unregisterImpl(id);

/// The message box has got the focus, or was tapped or asked for while it had
/// it: the mousedown iOS still owes the tap that led to it then cannot take the
/// focus away again. The box says so itself, whoever gave it the focus.
void keepMessageBoxFocus() => _keepFocusImpl();

@visibleForTesting
void setFocusGuardHooksForTest({
  void Function(String id, Rect rect)? register,
  void Function(String id)? unregister,
  void Function()? keepFocus,
}) {
  if (register != null) _registerImpl = register;
  if (unregister != null) _unregisterImpl = unregister;
  if (keepFocus != null) _keepFocusImpl = keepFocus;
}

@visibleForTesting
void resetFocusGuardHooksForTest() {
  _registerImpl = _register;
  _unregisterImpl = impl.unregisterFocusGuardRect;
  _keepFocusImpl = impl.keepMessageBoxFocus;
}

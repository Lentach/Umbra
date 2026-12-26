import 'dart:math' show Rectangle;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/widgets.dart' show Rect;

import 'web_focus_guard_stub.dart'
    if (dart.library.js_interop) 'web_focus_guard_web.dart'
    as impl;

// Indirection so widget tests can observe register/unregister calls without the
// web implementation (which only loads under dart.library.js_interop).
void Function(String id, Rect rect) _registerImpl = _register;
void Function(String id) _unregisterImpl = impl.unregisterFocusGuardRect;
void Function() _messageBoxTapImpl = impl.keepFocusAfterMessageBoxTap;

// The web half knows nothing of Flutter: a plain browser page plays it
// (scripts/verify-focus-guard-probe.mjs).
void _register(String id, Rect r) => impl.registerFocusGuardRect(
  id,
  Rectangle(r.left, r.top, r.width, r.height),
);

/// Installs the capture-phase touchstart/mousedown listener once (web/iOS only).
void ensureFocusGuardListenerInstalled() =>
    impl.ensureFocusGuardListenerInstalled();

/// Upserts the screen [rect] guarded under [id].
void registerFocusGuardRect(String id, Rect rect) => _registerImpl(id, rect);

/// Removes the guard rect for [id].
void unregisterFocusGuardRect(String id) => _unregisterImpl(id);

/// To be called when a tap on the message box is recognized: the mousedown iOS
/// still owes that tap then cannot take the focus the tap has just given.
void keepFocusAfterMessageBoxTap() => _messageBoxTapImpl();

@visibleForTesting
void setFocusGuardHooksForTest({
  void Function(String id, Rect rect)? register,
  void Function(String id)? unregister,
  void Function()? messageBoxTap,
}) {
  if (register != null) _registerImpl = register;
  if (unregister != null) _unregisterImpl = unregister;
  if (messageBoxTap != null) _messageBoxTapImpl = messageBoxTap;
}

@visibleForTesting
void resetFocusGuardHooksForTest() {
  _registerImpl = _register;
  _unregisterImpl = impl.unregisterFocusGuardRect;
  _messageBoxTapImpl = impl.keepFocusAfterMessageBoxTap;
}

import 'dart:math' show Rectangle;

/// Non-web / VM: focus guard is a no-op.
void ensureFocusGuardListenerInstalled() {}

void registerFocusGuardRect(String id, Rectangle<double> rect) {}

void unregisterFocusGuardRect(String id) {}

void keepFocusAfterMessageBoxTap() {}

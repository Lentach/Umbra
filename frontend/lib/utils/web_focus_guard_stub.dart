/// Non-web / VM: focus guard is a no-op.
void ensureFocusGuardListenerInstalled() {}

void registerFocusGuardRect(
  String id, {
  required double left,
  required double top,
  required double right,
  required double bottom,
}) {}

void unregisterFocusGuardRect(String id) {}

void keepFocusAfterMessageBoxTap() {}

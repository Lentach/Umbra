import 'dart:async';

import 'tab_visibility_stub.dart'
    if (dart.library.js_interop) 'tab_visibility_web.dart' as tab_visibility_impl;

/// Whether the page is out of sight: another tab in front, the window
/// minimised. A window that only lost the focus is still seen. Never on
/// native.
bool tabHidden() => tab_visibility_impl.tabHidden();

/// Registers [onChanged] for tab visibility (web only). Returns subscription or null.
StreamSubscription<dynamic>? registerTabVisibilityListener(
  void Function(bool isVisible) onChanged,
) {
  return tab_visibility_impl.registerTabVisibilityListener(onChanged);
}

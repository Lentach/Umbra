import 'dart:async';

bool tabHidden() => false;

/// No-op on non-web platforms.
StreamSubscription<dynamic>? registerTabVisibilityListener(
  void Function(bool isVisible) onChanged,
) =>
    null;

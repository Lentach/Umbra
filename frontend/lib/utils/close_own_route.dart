import 'package:flutter/material.dart';

/// Closes the screen [context] is in, and no other: `Navigator.pop` takes
/// whatever lies on top, a question or a screen opened over this one meanwhile
/// (#468). Does nothing for the first screen, which has none below it, and for
/// one that is closing already. True when it closed.
bool closeOwnRoute(BuildContext context) {
  final route = ModalRoute.of(context);
  if (route == null || route.isFirst || !route.isActive) return false;
  final navigator = Navigator.of(context);
  if (route.isCurrent) {
    navigator.pop();
  } else {
    navigator.removeRoute(route);
  }
  return true;
}

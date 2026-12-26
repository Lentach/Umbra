import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'web_ios_webkit.dart';

/// Brings the keyboard back to a field that HAS the focus while the keyboard is
/// away: in the phone apps, and on the web on the iPhone alone.
///
/// Never in the same breath as `requestFocus`: a field connects itself only once
/// the focus has come, and Flutter's web engine fails on a `TextInput.show`
/// before the first connection of a session, but takes itself for editing from
/// then on. No tap on the field opened the keyboard any more (#479).
void showSoftKeyboard(BuildContext context) {
  final ask = switch (defaultTargetPlatform) {
    // No look at the insets: harmless when the keyboard is up, and right while
    // it is still on its way down.
    _ when kIsWeb => isIOSWebKit(),
    TargetPlatform.android ||
    TargetPlatform.iOS => MediaQuery.viewInsetsOf(context).bottom == 0,
    _ => false,
  };
  if (!ask) return;
  unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.show'));
}

import 'dart:async';

import 'package:flutter/services.dart';

import 'web_ios_webkit.dart';

/// Brings the keyboard back to a field that HAS the focus while the keyboard is
/// away. iOS WebKit only; harmless when the keyboard is up.
///
/// Never in the same breath as `requestFocus`: a field connects itself only once
/// the focus has come, and Flutter's web engine fails on a `TextInput.show`
/// before the first connection of a session, but takes itself for editing from
/// then on. No tap on the field opened the keyboard any more (#479).
void showSoftKeyboard() {
  if (!isIOSWebKit()) return;
  unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.show'));
}

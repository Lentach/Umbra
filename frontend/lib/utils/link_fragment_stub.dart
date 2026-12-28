import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'anti_quantum_note_link.dart';

/// (lxxvii) clause 4: on Android the /link intent-filter's URL fragment
/// reaches Dart over this channel (MainActivity parks it; `consumeLinkFragment`
/// on the Kotlin side returns it ONCE).
const MethodChannel _linkChannel = MethodChannel('fireplace/link');

/// Native builds: takes the link code an older app's QR brought in, cold or
/// warm, and drops it. No phone can be linked any more; MainActivity still
/// owns the intent filter, so the code must not stay parked there. Never
/// logged. Returns null: there is no code for anybody.
String? consumeLinkFragment() {
  if (defaultTargetPlatform != TargetPlatform.android) return null;
  // A warm start (launchMode singleTop) pushes the fragment as a call.
  _linkChannel.setMethodCallHandler((_) async => null);
  _linkChannel
      .invokeMethod<String>('consumeLinkFragment')
      // MissingPluginException: an embedding without the channel (tests,
      // add-to-app) simply has no deep link to consume.
      .catchError((Object _) => null)
      .ignore();
  return null;
}

/// No-op on native — there is no address bar to scrub.
void stripLinkFragment() {}

/// A native install's QR points at the production web origin: the scanning
/// phone opens the PWA (or the native app via its intent filter) there.
Uri linkDeepLinkOrigin() => Uri.parse(kFireplaceProductionOrigin);

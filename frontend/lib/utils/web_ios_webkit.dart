import 'package:flutter/foundation.dart' show visibleForTesting;

import 'web_ios_webkit_stub.dart'
    if (dart.library.js_interop) 'web_ios_webkit_web.dart' as impl;

/// Set by a test that wants the web app of an iPhone.
@visibleForTesting
bool? iosWebKitForTest;

/// True on iPhone / iPad / iPod Safari and iPadOS desktop UA (WebKit).
bool isIOSWebKit() => iosWebKitForTest ?? impl.isIOSWebKit();

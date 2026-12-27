import 'web_ios_webkit_stub.dart'
    if (dart.library.js_interop) 'web_ios_webkit_web.dart' as impl;

/// What [isIOSWebKit] answers in a test that sets it; `kIsWeb` stays false. No
/// Flutter import here: the focus guard's probe compiles this file without it.
bool? iosWebKitForTest;

/// True on iPhone / iPad / iPod Safari and iPadOS desktop UA (WebKit).
bool isIOSWebKit() => iosWebKitForTest ?? impl.isIOSWebKit();

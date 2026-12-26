import 'dart:js_interop';

import 'package:web/web.dart' as web;

bool canRelaunchApp() => true;

/// Hard reload. Identical to the frozen-page replacement in
/// `page_lifecycle_web.dart`, deliberately: that path is already exercised on
/// every thaw of a backgrounded Android-Chrome PWA, so the boot it lands on is
/// the best-tested path this app has.
void relaunchApp() {
  web.window.location.reload();
}

/// Asks for the page itself, past every cache: what the reload would fetch.
Future<bool> ownSiteAnswers() async {
  try {
    final answer = await web.window
        .fetch(
          web.document.baseURI.toJS,
          web.RequestInit(
            method: 'HEAD',
            cache: 'no-store',
            signal: web.AbortSignal.timeout(5000),
          ),
        )
        .toDart;
    return answer.ok;
  } on Object catch (_) {
    return false;
  }
}

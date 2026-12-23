import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:fireplace/services/push_box_source.dart';
import 'package:fireplace/services/push_service.dart';
import 'package:flutter_test/flutter_test.dart';

class _LeavingPush extends PushService {
  final Completer<void> dropped = Completer<void>();

  @override
  Future<void> dropRegistration() => dropped.future;
}

/// The push part of a sign-out runs on after the sign-out itself. It deletes
/// the browser subscription or the FCM token of the whole app, so whoever
/// takes one for the next session waits for it. Every provider and screen
/// holds a [PushService] of its own: hence the different instances here.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// Which of the next session's two push steps are through.
  Set<String> startNextSession() {
    final through = <String>{};
    unawaited(PushService().initialize().then((_) => through.add('setup')));
    unawaited(PushBoxSource().target().then((_) => through.add('token')));
    return through;
  }

  test('the next session takes no push token before the last sign-out let '
      'its own go', () {
    fakeAsync((async) {
      final leaving = _LeavingPush();
      unawaited(leaving.unregister());
      final through = startNextSession();
      async.elapse(PushService.signOutLimit ~/ 2);
      expect(through, isEmpty);

      leaving.dropped.complete();
      async.flushMicrotasks();
      expect(through, {'setup', 'token'});
      expect(PushService.signingOut, isNull);
    });
  });

  test('the first of two sign-outs does not end the wait for the second', () {
    fakeAsync((async) {
      final first = _LeavingPush();
      final second = _LeavingPush();
      unawaited(first.unregister());
      unawaited(second.unregister());

      first.dropped.complete();
      async.flushMicrotasks();
      expect(PushService.signingOut, isNotNull);

      second.dropped.complete();
      async.flushMicrotasks();
      expect(PushService.signingOut, isNull);
    });
  });

  test('a push service that never answers holds it up only so long', () {
    fakeAsync((async) {
      unawaited(_LeavingPush().unregister());
      final through = startNextSession();
      async.elapse(PushService.signOutLimit - const Duration(seconds: 1));
      expect(through, isEmpty);

      async.elapse(const Duration(seconds: 1));
      expect(through, {'setup', 'token'});
    });
  });
}

import 'dart:async';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:fireplace/services/lock_clock_io.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('fireplace/clock');

  void phoneAnswers(Future<Object?> Function() answer) {
    messenger.setMockMethodCallHandler(channel, (call) {
      expect(call.method, 'starts');
      return answer();
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }

  test(
    'a start of an Android phone goes by its number, whatever the process',
    () async {
      phoneAnswers(() async => 12);

      expect(await PhoneLockClock(android: true).run(), 'start12');
      expect(await PhoneLockClock(android: true).run(), 'start12');
    },
  );

  test('without that number every process has a name of its own', () async {
    final answers = <Future<Object?> Function()>[
      () async => null,
      () async => throw PlatformException(code: 'no'),
    ];
    for (final answer in answers) {
      phoneAnswers(answer);
      final clock = PhoneLockClock(android: true);
      final name = await clock.run();

      expect(name, startsWith('process'));
      expect(await clock.run(), name);
      expect(await PhoneLockClock(android: true).run(), isNot(name));
    }
    final iphone = await PhoneLockClock(android: false).run();
    expect(iphone, startsWith('process'));
  });

  test('a phone that does not answer is not waited for', () {
    fakeAsync((async) {
      phoneAnswers(() => Completer<Object?>().future);
      String? name;
      unawaited(PhoneLockClock(android: true).run().then((n) => name = n));

      async.elapse(const Duration(seconds: 1));
      expect(name, startsWith('process'));
    });
  });

  // The same system call with the same number as on Android.
  test('counts since the system was started', () {
    final uptime = File('/proc/uptime').readAsStringSync().split(' ').first;

    expect(
      PhoneLockClock(android: true).nowMs() / 1000,
      closeTo(double.parse(uptime), 5),
    );
  }, testOn: 'linux');
}

import 'dart:ffi';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'lock_clock.dart';

/// The phones. A development host (`flutter test`, a desktop build) goes by
/// the date.
LockClock createLockClock() => Platform.isAndroid || Platform.isIOS
    ? PhoneLockClock()
    : const DateLockClock();

final class _Timespec extends Struct {
  @Long()
  external int seconds;

  @Long()
  external int nanoseconds;
}

@Native<Int Function(Int, Pointer<_Timespec>)>(
  symbol: 'clock_gettime',
  isLeaf: true,
)
external int _clockGettime(int clock, Pointer<_Timespec> into);

/// The time since the phone was started, asked of the system itself. A Dart
/// [Stopwatch] will not do: it stands still while the phone sleeps.
class PhoneLockClock implements LockClock {
  PhoneLockClock({@visibleForTesting bool? android})
    : _android = android ?? Platform.isAndroid;

  final bool _android;

  /// Android: `CLOCK_BOOTTIME`, what `SystemClock.elapsedRealtime()` reads.
  static const int _androidBoottime = 7;

  /// iOS: `CLOCK_MONOTONIC_RAW`, which goes on in sleep (its sibling
  /// `CLOCK_UPTIME_RAW` does not).
  static const int _darwinMonotonicRaw = 4;

  static const MethodChannel _channel = MethodChannel('fireplace/clock');

  @override
  bool get sinceStart => true;

  @override
  int nowMs() {
    final now = Struct.create<_Timespec>();
    final failed = _clockGettime(
      _android ? _androidBoottime : _darwinMonotonicRaw,
      now.address,
    );
    if (failed != 0) throw StateError('clock_gettime failed');
    return now.seconds * 1000 + now.nanoseconds ~/ 1000000;
  }

  late final Future<String> _run = _readRun();

  @override
  Future<String> run() => _run;

  Future<String> _readRun() async {
    if (_android) {
      try {
        final starts = await _channel
            .invokeMethod<int>('starts')
            .timeout(const Duration(seconds: 1));
        if (starts != null) return 'start$starts';
      } on Object catch (_) {
        // Named after the process then.
      }
    }
    return 'process${Random.secure().nextInt(1 << 32)}';
  }
}

import 'package:fireplace/services/lock_clock.dart';

/// A phone's clock for the app lock, moved by the test: how long the phone is
/// running, and how often it was started.
class FakePhoneLockClock implements LockClock {
  int sinceStartMs = const Duration(days: 3).inMilliseconds;
  int starts = 7;

  void pass(Duration time) => sinceStartMs += time.inMilliseconds;

  /// The phone is started anew and has been running for [running] since.
  void restart({Duration running = const Duration(seconds: 40)}) {
    starts++;
    sinceStartMs = running.inMilliseconds;
  }

  @override
  int nowMs() => sinceStartMs;

  @override
  bool get sinceStart => true;

  @override
  Future<String> run() async => 'start$starts';
}

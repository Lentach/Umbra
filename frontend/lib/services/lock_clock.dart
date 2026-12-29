import 'lock_clock_stub.dart' if (dart.library.io) 'lock_clock_io.dart' as impl;

/// The clock the app lock measures with: how long the app was away, and how
/// long a pause after wrong codes still lasts.
///
/// On the phones it is the time since the phone was started, its sleep
/// included; on the web the date, which every tab of the origin shares.
abstract interface class LockClock {
  /// Now, in milliseconds. Synchronous, because the moment the app is left has
  /// to be taken before anything else happens.
  int nowMs();

  /// True where [nowMs] counts since the phone was started.
  bool get sinceStart;

  /// Names a stretch of time in which the phone was not started anew: two
  /// values of [nowMs] taken under the same name can be compared. On Android
  /// it is the number of this start; elsewhere, and where that number cannot
  /// be read, it is made up for the life of the process, so nothing an earlier
  /// process has written carries it.
  ///
  /// Never throws. Meaningless unless [sinceStart].
  Future<String> run();
}

/// The one clock of this platform. `PasscodeStore.nowMs` hands it on.
final LockClock lockClock = impl.createLockClock();

/// Goes by the date.
class DateLockClock implements LockClock {
  const DateLockClock();

  @override
  int nowMs() => DateTime.now().millisecondsSinceEpoch;

  @override
  bool get sinceStart => false;

  @override
  Future<String> run() async => '';
}

import '../services/local_data_eraser.dart';

/// "Erase everything on this device": the one path of the lock screen and of
/// Settings. Each step waits for the one before it.
///
/// 1. [signOut] removes the stored login, makes sure that it is gone and ends
///    the session. It answers false when the login stays: the erase stops
///    there, before any store was emptied ([LocalDataEraseReport.started]).
/// 2. [disconnect] closes the connection and the stores it writes to, so
///    nothing that arrives now lands behind the eraser.
/// 3. [eraser] empties the stores.
/// 4. [reportPartial] when one of them refused, for the login screen: the
///    screen that asked for the erase is gone by then.
/// 5. [rereadPasscode] forgets the erased lock, reads the emptied store and
///    lifts the lock screen. Last, so what comes into view is the login screen.
Future<LocalDataEraseReport> eraseThisDevice({
  required Future<bool> Function() signOut,
  required void Function() disconnect,
  required LocalDataEraser eraser,
  required void Function() reportPartial,
  required Future<void> Function() rereadPasscode,
}) async {
  if (!await signOut()) return const LocalDataEraseReport.notStarted();
  disconnect();
  final report = await eraser.eraseEverything();
  if (!report.complete) reportPartial();
  await rereadPasscode();
  return report;
}

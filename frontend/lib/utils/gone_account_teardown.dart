import 'dart:async';

import 'e2e_diag_log.dart';

/// How long the wipe of a deleted account's keys waits for this device's box
/// queues to be deleted first. It runs alongside the retire (the store open
/// plus the delete's own 15 s deadline), not after it.
const Duration kGoneAccountRetireBudget = Duration(seconds: 20);

/// The other devices of an account deleted elsewhere leave in this order:
///
/// 1. [retireQueues] STARTS: this device's queues (and with them the push
///    registrations and waiting blobs the box ties to them) are deleted over
///    the box, which needs no account session. It must start before
///    [disconnect], which takes the box down, and it must END before
///    [wipeKeys], which destroys the queue keys the delete signs with.
/// 2. [disconnect] closes the connection.
/// 3. The retire is waited for, at most [budget]; a retire that fails or
///    runs out of time leaves the queues to the server's reaper (the owed
///    list `boxgone_v1` is `e2e_<uid>_`-prefixed, so the wipe takes it too),
///    never to a kept key. A retire still running at the budget is
///    [abandonRetire]d first: it must write nothing after the wipe — its
///    owed list holds queue auth keys, and would outlive the account.
/// 4. [wipeKeys] runs whatever happened above: the account is gone either
///    way, and its keys must not outlive it on this device.
Future<void> tearDownGoneAccount({
  required Future<void> Function() retireQueues,
  required void Function() disconnect,
  required Future<void> Function() wipeKeys,
  void Function()? abandonRetire,
  Duration budget = kGoneAccountRetireBudget,
}) async {
  Future<void> retiring;
  try {
    retiring = retireQueues();
  } on Object catch (e) {
    retiring = Future.error(e);
  }
  disconnect();
  try {
    await retiring.timeout(budget);
  } on TimeoutException {
    E2eDiagLog.add('GONE_ACCOUNT_RETIRE_TIMEOUT', const {});
    abandonRetire?.call();
  } on Object catch (e) {
    E2eDiagLog.add('GONE_ACCOUNT_RETIRE_FAILED', {
      'error': e.runtimeType.toString(),
    });
  }
  await wipeKeys();
}

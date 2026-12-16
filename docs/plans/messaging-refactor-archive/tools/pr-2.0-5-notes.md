# PR 2.0-5 notes (worktree C:\Users\olek2\Desktop\fireplace-msg-2.0-5, base 9c33ab0b)

## Verified facts
- 4 s retry: scheduled only from `_encryptAndSend`'s catch (send.dart:966) when `_isTimeoutError(e)` (send.dart:1008: 'timed out' | 'Timeout' | TimeoutException).
  An encrypt throw inside `_sealBoxFrames` (box_send.dart:557) propagates to that catch -> `encryptError = TimeoutException(...)` is enough.
- `_scheduleDelayedRetry` (send.dart:1029) one slot: cancels old timer, overwrites `_delayedRetryTempId`; fires `_retrySendInPlace(tid)` then `notifyListeners()`.
- `_retrySendInPlace` (send.dart:1044): row gone -> nothing; not failed -> nothing; waiting -> kickSendPumps; only text/ping; calls `_encryptAndSend` directly (no line join).
- A retry that times out again re-schedules: unbounded 4 s retries while it keeps timing out (no cap).
- `retryFailedMessage` (send.dart:562) cancels the slot for its tempId (`_cancelDelayedRetry`).
- Cancels: onConnect fresh (mp.dart:1087), reconnect (:1111), onDisconnect (:1119), clearAll (:1172).
- `_originDeviceIsLive` (decrypt.dart:72): no cached list -> one `getVerifiedDeviceList` (not forced); live -> read; not live -> refused; throw -> device 1 accepted, device >=2 withheld.
- box.dart:150-175: not live + list says revoked -> finished (true); else finished only past kBoxRedeliveryWindow (30 d, contact_store_inbox.dart:12) from receivedAt.
- Rebuilt kept row: failed unless `_boxInFlight` (box_local_rows.dart:225). `_boxInFlight` added only at `_sendOverBox` start (box_send.dart:305): the keep (send.dart:879) .. `_boxRoute` window is in flight but not in the set.
- After a reconnect `_boxLists.reset()`: a send needs `refreshBoxDeviceLists()` (ConnectionProvider runs it on socket-ready, connection_provider.dart:658/772).
- Link preview on VM: `LinkPreviewService.fetchPreview` -> top-level `http.get` -> `http.Client()` honours `http.runWithClient` zone.

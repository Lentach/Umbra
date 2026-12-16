# PR 2.0-3 notes (order and concurrency)

Worktree `C:\Users\olek2\Desktop\fireplace-msg-2.0-3`, branch `test/messaging-2.0-3-order`, base `9c33ab0b`.

Verified facts:
- `kickSendPump` (box_pump.dart:75-88): `_pumping.add` false -> `_pumpAgain.add` + return. `_runPump` (:117-133) loops while `_pumpAgain` holds the key; finally removes both.
- A second pump is invisible through the fixed entry points: `_sendWaiter` (:229-238) and `_claimWaiter` (:351-365) stand aside for a tempId in `_boxInFlight`/`_pumpOwned`/`_emittedSendTempIds`, and `_nextWaiter` returns the oldest one, which is the running pump's. Mutant O05 recorded as `survives`.
- The kick during a run only matters if the pump is between reading the waiting list and returning: a send while `_pumping` holds the key joins the line (`_friendQueueBusy`, :394) and `_holdForGate` kicks (:441-443). Test uses `ShellEncryption.waitingReadHold` to hold the pump's read of `boxUnsentWaiting` (empty) while the send joins.
- Shell `reconnect()` drops the per-connect device lists (`_boxLists.reset()`, messaging_provider.dart:1110): a retry right after a reconnect fails `BOX_ROUTE_UNVERIFIED` / "device list not looked up this connect" until `refreshBoxDeviceLists()` runs (ConnectionProvider does that on connect). Helper `refreshDeviceLists()` added.
- In-flight send across reconnect: killed by `_boxInFlight.clear()` on reconnect (O06) only when the chat is re-read after the reconnect (`_mergeLocalBoxRows`, box_local_rows.dart:43-48 guards with `_boxInFlight`).
- `_runDecryptSerialized` (messaging_provider.dart:863-880): per-sender chain; O03 drops the wait, O07 makes it one global chain.
- BoxInbox `_journal` (box_inbox.dart:263-291): journal -> `await _ack` -> `_queueRead`. With the ack unanswered the read must not start (M13).
- BoxSession `_onLost` (box_session_queues.dart:85-89): forgetting `_self` lets the next `ready` run `_ensureSelf` -> `QueueKeys._ensureOwn` (queue_keys.dart:237-258) sees the refusal, drops the row and creates a replacement (M14).
- Importing `package:fireplace/providers/messaging_provider.dart` in the shell test is needed: `sendMessage`, `kickSendPump`, `retryFailedMessage` are extension members in part files.

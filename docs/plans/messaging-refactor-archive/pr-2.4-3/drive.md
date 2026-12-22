# PR 2.4-3 (`ReadChains`, `ArrivalAlerts`, `ForeignHolds`, `SiblingRelay`, `SiblingAlive`): device drive, 2026-12-22

Two release web builds on staging `:3100` (backend 0.2.128, `059d5786`): the new one of `610ab162` (label `pr243-610ab162`) and master's app code (label `pr242-fee1d9db`, the oracle). After `610ab162` only two test bodies and documents changed. Six clients, each its own Chrome profile in standalone mode, accounts new for this drive: A (device 1 of account A), N (its linked device 2), friends B, D, E, F. A device moved from one build to the other with a restart, on the same data. No phone and no emulator: the moved code has no platform branch but the native card and the sound.

## How each instant was made

- **A friend with a new key.** B registers, logs in and taps "Później" (not enrolled). `localStorage['flutter.contact_backup_due_<uid>'] = '1'` on its page and a reload: the contact backup goes up (`contact_backups.rev` moves). Then `Storage.clearDataForOrigin {origin, storageTypes: 'all'}` over CDP from `about:blank`, open the app, log in, "Później": a new identity key, the friends back from the backup, and its first frames to A and N are under the new key. Done twice.
- **A device that is closed:** its Chrome process ended, not `about:blank` (that keeps the old page and its socket alive).
- **A read that hangs in its decrypt:** the page takes the Web Lock of that Signal session before the app starts (`navigator.locks.request('fireplace-e2e-session-<own id>-<peer id>', …)` in a new-document script), as a second tab of the app busy with the same friend would. (For a device of the friend other than 1 the name ends in `-d<device id>`: `EncryptionService._sessionLockName`.) Letting the promise go lets the decrypt go on. The first time this instant was driven at all.

## Steps

| # | Step | New build | Master's build |
|---|---|---|---|
| 1 | N closed. A fresh friend, who has no address for N, writes two texts to A, reacts to A's text, edits one, deletes one, writes a third. N opens | N's self-queue 1 → 8 frames, all quiet (A's own copy and six relays). N: the reaction, the edited text, the third text, the deleted one not there, badge 3 | The same, frame by frame, with another fresh friend |
| 2 | B is back with a new key and writes two texts. A and N have the chat list open | "Nowe urządzenie — dotknij, aby odebrać", chat on top with the time of the frame, badge 1, then 3 | The same, at the same moment |
| 3 | The chat is opened and a text is written | The line in the chat; the text waits: "Czeka: dotknij linii o nowym urządzeniu" | The same |
| 4 | The line is tapped | "klucze zaktualizowane", the two held texts, the waiting text goes out and arrives | The same |
| 5 | "Ostrzegaj o zmianie kluczy" on; B comes back with a third key and writes | Badge 1, then 2; the red bar; what is written goes out to the old key (one tick, B never sees it) | The same |
| 6 | The bar is opened and the key accepted | The new and the last trusted fingerprint, then the held text; both ways work again | The same, same fingerprints |
| 7 | D has 15 waiting messages, the first hangs in its decrypt. D signs out, another account signs in, the decrypt is let go. Then D signs in again | Nothing shown under the other account, none of its stored rows added; D's 15 journal rows stay; back in D: 15 of 15, in order, once each | The same |
| 8 | A pings B, B pings A, the chat open on both | Own and received effect play once and end | The same |
| 9 | Step 14 of the script: N closed for 11 minutes, A and B exchange six texts and two pings, N starts cold | Seconds after the start all eight are there, in order, badge 5 (what B sent), both queues of N empty; it asked A for what it had missed (`BOX_SYNC_ASKED`, 36 offered) | Not repeated on it |
| 10 | The unlink line (decision 101 B): A's clock 31 days ahead, N closed | No line, also after a chat was opened and left | The same. The chat list never listens: program §10 row 2 |

- Diagnostic logs: for steps 1, 2 to 4 and 5 to 6 the lines of A (new) and of N or A (old) are the same, in the same order. None refused or failed besides the one of step 7.
- The new build read what the old one had stored (A, D and N moved to it with their chats, sessions and queues), and the old one what the new one had stored (A went back to it for step 10).
- After step 8 all six Chromes were killed at once by accident (the harness restarted). A and B came back with everything, on the new and on the old build.
- **Step 7 does not prove `ReadChains.stale`:** that decrypt failed, and `_boxDecryptFailed` never asks the guard, so the step would look the same with the guard broken. Its proof is the shell tests with M05, M11, M12 and Z02 to Z16.
- Seen on master's build, not touched here: the chat list previews the message that was READ last, not the newest one (after step 4 N showed B's older text; program §10 row 29). The server hands a request to re-key to the friend again at its next start (row 27).

## Row 27, found in step 7 (program §10)

The hanging decrypt ends under the account signed in now and fails. The app then asks A to re-key, on that account's socket. A's log names an account A never met:

| | Master's build | New build |
|---|---|---|
| The other account's log | 17:14:58 `BOX_DECRYPT_FAILED`, `IDENTITY_RESET_REBUILD_REQUESTED` | 17:37:35, the same two |
| A's log | 17:14:58 `SESSION_REBUILD_RECEIVED {fromUserId: …}`, and again at A's next start, 17:27:36 | 17:37:36, the same |

Nothing was built for it here; the fix is the next PR's (rows 23, 24 and 27), and its drive repeats this step.

## Not driven

- The sound and the native card (Android): unit tests only. The 4a release script drives Android and iPhone.
- An account switch between a decrypt and its store: the shell tests hold both instants (`messaging_shell_resets_test.dart`).
- A key refused by the server, a tap nobody answers, a friend verified between the hold and the tap: unit tests only.
- A relay whose second device cannot even be looked up (`sessionUsable` throws after the first frame was sealed): by reading only, the first device's frame is dropped then. As before the move.

## The tests on the old code

- Commit 2's ledger, on commit 2's tree (`64b3e0e4`): 118 faults, 115 KILLED, three survived because the test or the fault was weak (FH22, SR16, SA05). Fixed in `2ea5ced7`, five added; the eight that changed: all KILLED there.
- The final bodies on that tree (the old code behind the adapter), with commit 2's `setUp`: 80 of 80 green. CH10, CH11, AA08, AA09, SR22 and SR17, the ones commit 4 added or moved: all KILLED there.
- By hand on it: the relay's inner `catch` rethrowing survives (a seal cannot throw, so the move dropped it); "the calm line is not drawn" is red in the shell test.
- On `53040095`: 183 faults (137 new, 46 older ones on this code), 180 KILLED, RC27 survives as recorded, F509 and SA05 did not compile (they named a type the moved file does not import). On `610ab162`: those two and 23 more that commit 4 touched, all KILLED.
- The overseer, in clones of his own on `610ab162`: 188 faults, 187 KILLED, RC27 as recorded.
- Killed by a hang the fault itself causes, up to the 30 s timeout: M11, M15 and CH11, all on one older shell test (under them the next session's read never starts), and FH37 and SA08. The last commit makes the tests of those two fail at once, checked on the new and on the old code.
- Full suite on the final code: 5,159 passed, 14 skipped. An earlier run beside the overseer's faults had one red test, `chat_detail_own_chat_test` ("text typed on bob's screen…"). Not this PR: the composer's send button drops a press of more than 300 ms by the wall clock (`trailing_slot.dart`, program §10 row 28), so a PC that stalls drops a tap. On master's code a 350 ms stall between down and up gives the same red test, 100 ms does not.

## What the older tests noticed (on commit 1, one fault at a time)

70 faults against `test/providers` and `test/services/messaging`. **Noticed by none (21):**
- **Chains, alerts:** a read that threw blocks its sender; a ping handed over again plays again; our own ping plays nothing.
- **Holds:** the mark stays after `settle`, or after the message was opened; the calm line is not drawn, or only after the announcement; "checking" is not drawn; a frame behind a held one of somebody who is no friend any more; at the end of a hold what waited is not failed, and the line is not redrawn.
- **Relay:** the friend device's word written again with every frame; to this device itself; without a session; one throw drops the others; a frame too long; it wakes the closed device.
- **Alive:** the unlink line on a device whose id is not confirmed; two passes at once; the line not redrawn after a pass; "reads relays" written again.

Each has a test now. The 49 others were caught, most by `messaging_provider_box_friend_crossing_test.dart` (22) and `messaging_provider_box_test.dart` (14).

## Recipes

- Settings rows under the bottom bar take no tap: scroll first. Scroll a page back up before looking for a row in it.
- "Leave the text field" by a click at the left edge (4, 300). A click in the middle of a full chat can hit the key-change note and opens the fingerprints.
- A page of the origin without the app, to run a script before it: let the drive's server answer one path with an empty page. `--app=about:blank` opens a normal new tab instead.
- One OMP tab takes one call at a time: click and film in the same `tab.run`, film the other device from its own.
- Starts: 22 in 53 minutes, never more than 10 in 15; no device went deaf (row 26).
- A browser started from OMP's eval kernel dies with it, and a cancelled cell can end the kernel. Keep the helpers in a file and attach again.
- The app with another clock: a new-document script that replaces `Date` by a subclass whose `now()` and empty constructor add the days. The sign-in survives it.

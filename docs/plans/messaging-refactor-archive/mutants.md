# Hand-made mutant sample (session 2, 2026-12-15, master `20abf630`)

Harness: `.planning/messaging-refactor/tools/mutants.py` (one exact text replacement per mutant, the WHOLE Flutter suite per mutant: `flutter.bat test`, 4,645 passing + 14 skipped at baseline; file restored with `git checkout`). Throwaway worktree `../fireplace-msg-cov`. Raw results: `tools/mutants.out.json`.

**18 mutants: 10 killed, 8 survived.** A survivor means: the line can be wrong and no test of 4,645 notices.

| Id | Mutant | Where | Result | Killed by (first failing test) |
|---|---|---|---|---|
| M01 | duplicate-send latch never blocks (SEND_DUPLICATE_BLOCKED) | `providers/messaging/messaging_provider.send.dart:786` | **KILLED** | 1 test(s); `providers/messaging_provider_no_route_test.dart: send guards a tempId goes out exactly once; a retry after a failure is allowed` |
| M02 | _markMessageFailed no longer releases the send latch | `providers/messaging/messaging_provider.send.dart:997` | **KILLED** | 65 test(s); `providers/messaging_provider_box_calm_send_test.dart: the tap that ends the line lets the row go, once, on a retry` |
| M03 | box send does not enter _boxInFlight | `providers/messaging/messaging_provider.box_send.dart:305` | **KILLED** | 1 test(s); `providers/messaging_provider_box_send_test.dart: decision 104: a box message that did not go out is kept reopening the chat while it is still going ad` |
| M04 | _storeBoxMessage: first stale-epoch exit removed | `providers/messaging/messaging_provider.box_store.dart:313` | **SURVIVED** |  |
| M05 | _storeBoxMessage: second stale-epoch exit removed | `providers/messaging/messaging_provider.box_store.dart:318` | **SURVIVED** |  |
| M06 | _friendQueueBusy always false (a send may overtake a waiting row) | `providers/messaging/messaging_provider.box_pump.dart:395` | **KILLED** | 2 test(s); `providers/messaging_provider_box_pump_test.dart: ORDER: two waiting rows and one typed while the first is going out arrive 1, 2, 3; a Retry on row 2 m` |
| M07 | recordExists early return removed (a stored frame is read again) | `providers/messaging/messaging_provider.box.dart:140` | **KILLED** | 1 test(s); `providers/messaging_provider_box_test.dart: an entry offered again after it was stored is not read twice` |
| M08 | clearAll no longer deletes the kept unsent copies (decision 104) | `providers/messaging_provider.dart:1163` | **KILLED** | 1 test(s); `providers/messaging_provider_box_send_test.dart: decision 104: a box message that did not go out is kept signing out destroys every kept one` |
| M09 | onConnect(reconnect) keeps _emittedSendTempIds | `providers/messaging_provider.dart:1102` | **SURVIVED** |  |
| M10 | onConnect(reconnect) drops every send token (a retry gets a new wire id) | `providers/messaging_provider.dart:1107` | **KILLED** | 1 test(s); `providers/messaging_provider_box_send_test.dart: the retry keeps the wire id across a same-user reconnect — the box is most often down exactly when th` |
| M11 | clearAll does not bump _boxSessionEpoch | `providers/messaging_provider.dart:1146` | **SURVIVED** |  |
| M12 | onConnect(fresh) does not bump _boxSessionEpoch | `providers/messaging_provider.dart:1080` | **KILLED** | 1 test(s); `providers/messaging_provider_box_test.dart: a held frame announces itself (decision 161) a read queued before a fresh connect sets nothing` |
| M13 | read queued BEFORE the ack (order swap) | `services/box/box_inbox.dart:288` | **SURVIVED** |  |
| M14 | _onLost ignores a refused self-queue | `services/box/box_session_queues.dart:88` | **SURVIVED** |  |
| M15 | clearAll keeps _decryptChainBySender | `providers/messaging_provider.dart:1143` | **SURVIVED** |  |
| M16 | sent message: the proof read is skipped (kept copy dropped unproven) | `providers/messaging/messaging_provider.box_send.dart:470` | **KILLED** | 1 test(s); `providers/messaging_provider_box_send_test.dart: decision 104: a box message that did not go out is kept one a peer device took but whose own copy cou` |
| M17 | clearAll does not clear the pump state | `providers/messaging_provider.dart:1154` | **SURVIVED** |  |
| M18 | delivery is never acked | `services/box/box_inbox.dart:288` | **KILLED** | 12 test(s); `services/box/box_inbox_test.dart: a blob pushed AGAIN after it was read (the ack answer was lost) is acked, never offered a second time` |

## Reading

- Reset and account-switch state is the weakest area: of 7 mutants on the RAM state of `clearAll` / `onConnect` / the stale-epoch guard (M04, M05, M09, M11, M12, M15, M17) 6 survived. The one killed is M12, by one test (a held frame's announcement after a fresh connect). The two reset mutants that touch persisted data or the wire id (M08, M10) were killed, by one test each.
- The send latches are pinned: M01, M02, M03, M06, M16 all killed, each by 1-2 tests (M02 by 65).
- Receive: M07 (stored frame offered again) and M18 (no ack) killed; M13 (read queued before the ack) survived: the documented order journal → ack → read is not pinned by a test.
- M14 survived: nothing tests a refused self-queue on reconnect.
- A killed mutant with ONE failing test (M01, M03, M07, M08, M10, M12, M16) is one edited test away from surviving. Those 7 tests are load-bearing: `messaging_provider_no_route_test.dart`, `messaging_provider_box_send_test.dart` (x4), `messaging_provider_box_test.dart` (x2).
- Not sampled: notification counts and order, media send, first contact, sibling flows, the pump's waiting-row order across a restart, anything in `services/box` beyond M13/M14/M18. 18 mutants are a sample, not a mutation score.

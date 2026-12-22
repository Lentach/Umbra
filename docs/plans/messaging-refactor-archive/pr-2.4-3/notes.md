# PR 2.4-3: working notes of the lead (2026-12-22)

For the session that goes on with branch `refactor/2.4-3-read-chains`. Design: `../../2026-12-22-messaging-refactor-release4-design.md` §3 "2.4-3", §4, §6, §9. When the PR is done this file becomes its record, or goes.

## Where it stands
- **Commit 1 `e524391f`:** five interfaces in `services/messaging/` (`read_chains`, `arrival_alerts`, `foreign_holds`, `sibling_relay`, `sibling_alive`), one adapter part `messaging_provider.reads_adapter.dart` over the old code, every call site switched. 3,400 tests of `test/providers` and `test/services` and the 4 screen files that name these members passed.
- **Commit 2, part 1 `bb4146e9`:** `read_chains_test` (5 tests) and `arrival_alerts_test` (3), through the test getters `readChainsForTest` and `alertsForTest`. Faults CH01-CH09, AA01-AA06.
- **Open: commit 2, part 2** (holds, relay, alive), then commit 3 (the move), reviews, drive, PR.

## Decided in commit 1
- Beyond the design's signatures: `ForeignHolds.stateOf` (the shell's `calmHoldState`) and `SiblingRelay.noteFriendIn` (a handoff on the request queue, whose envelope is not parsed yet).
- `ArrivalAlerts` has no notice. The shell's `clearPingEffect` keeps its own guard and notifies itself.
- **`settle` is called whatever `newIdentity` already is** (`P/box`): the old lines dropped the frame's mark in both cases, and `newIdentity || _holds.settle(msg)` would skip that.
- One reset call per module and list, in the old order: alerts, chains, holds. A reconnect calls none.
- The doc of `ReadChains.run` replaces the comment in `messaging_provider.dart` above `_runDecryptSerialized`; that comment goes with the function in commit 3.

## Ledger
- 35 older faults follow their call sites. M15 and RC11 sit in the adapter (a cell inside a module): re-point them at the module in commit 3, with CH06-CH09 and AA01-AA06.
- P01 and RC07 delete the same call now, and so do P02 and RC15. That is meant: each names another test file and proves its own cell.
- RC28 (a reconnect forgets that a friend's read still runs) still names `_decryptChainBySender`. In commit 3 its only form is `_chains.reset(ReadReset.signOut)`, which also makes the running read stale (that is R04). See that its test goes red for the chain, or drop it for CH07.
- NC4 and NC9: their replacements no longer name the chain's private parts.

## Commit 2, part 2: what the tests must see
- **Holds.** Settle: only the waiting key ends a calm hold, and then the pump is kicked; the re-mint mark survives and goes. Hold: unparseable is finished; a friend no more is finished and forgotten; a second foreign key is the visible hold; one `CalmHold` object is changed in place and keeps the earliest arrival; the notice comes BEFORE the announcement; the calm hold ends only AFTER the red one is set, and then the pump is kicked. Announce: once per frame (`claimHeldAnnouncement`), nothing from a stale read, the chat's time on every offer, unread and sound by which chat is on screen, muted, a chat deleted here comes back. Confirm: one run at a time; no longer eligible, refused, transient, confirmed; every `identical` check after an `await`. Behind: held once, false. End: what waited fails, the frames are released, one notice, none when nothing was held.
- **Relay.** Said again writes nothing, no address yet is still told; not to itself, not to who was addressed, not to a paused sibling, not without a session; one throw does not drop the frames already sealed; a delete of someone else's message is not passed on; quiet.
- **Alive.** The unlink line only on the confirmed primary with E2E up; one pass at a time, and it always ends; paused, no session, no address: skipped; sent only when taken or full; the line redrawn when the answer changes, on `keep` and on `heard`.
- **One more fault, asked by the overseer (note 42):** `newIdentity || _holds.settle(msg)` in `P/box`, with a shell test where `newIdentity` is already true and the frame has a mark.
- **Probed on commit 1 (70 faults, one at a time, against all of `test/providers` and `test/services/messaging`): 21 noticed by no older test, 49 caught, no timeout.** Anchors and descriptions: `probe.mjs`; results with the files that caught each: `probe.log` (most: `box_friend_crossing` 22, `box` 14, `box_alive` 8, `box_relay` 4, `messaging_shell_read_resets` 2, `box_first_contact` 1).
  - Chains and alerts, tested in part 1 now: a read that threw blocks its sender; a ping handed over again shows again. **Still without a test:** our own ping shows no effect (`P/send`, `_alerts.showPing()`): a shell test.
  - Holds: the mark stays after `settle` or after the message was opened; the calm line is not drawn, or only after the announcement; "checking" is not drawn; a frame behind a held one of somebody who is no friend any more; when a hold ends, what waited is not failed, and the line is not redrawn.
  - Relay: said again it writes again; to this device itself; without a session; one throw drops the others; too long a frame; it wakes the closed sibling.
  - Alive: the line on a device whose id is not confirmed; two passes at once; the line not redrawn after a pass; "reads relays" written again.

## Commit 3: the move
- `ReadChains`: map, epoch and zone key go into the module; the provider's `_boxReadEpochKey` goes with them (design §1: library variables 1 → 0).
- `ArrivalAlerts` owns the sound player and the hidden notifier. Twelve test files set `provider.boxHiddenNotifier`, so it stays on the shell as a getter and setter; the two sound seams forward. `_pingEffectConsumerDisposed` goes: `_account.disposed` says the same.
- `ForeignHolds` is the only one given the writable `CalmHolds`; `FrameSender` and `hasCalmHold` read the view. It gets the chains (for `stale`; `ReadChains` itself keeps no dependency), the outbox (`kick`, `endFriend`), the alerts, the open chat, and two ports that grow: `ChatDirectory` (`noteHeldArrival`, muted, `revealChat`, `incrementUnreadCount`, `postHiddenArrivalCard`, the claim on the contact store) and one for the encryption layer's holds (`calmHoldEligible`, `holdCalm`, `holdForeignFrame`, `releaseCalm`, `confirmCalmKey`, `drainReleasedFrames`). `calm_holds.dart` and plan §3 say "only the shell holds, ends or clears a hold": rewrite both. The two calm-hold test seams forward to the module.
- `SiblingRelay` and `SiblingAlive` need `FrameSender`, `DeviceSeals`, the box links and the own list held; alive also `DeviceLists` (`readyFor`, `ownLive`).
- Expected after it: S 10 (`_decryptChainBySender`, `_boxSessionEpoch`, `_boxHeld`, `_showPingEffect`, `_pingEffectFiredIds`, `_pingEffectConsumerDisposed`, `boxHiddenNotifier` leave), W 7 (`_incomingSound`), M 21, P 120, L about 6,040. **Stop line: L above 6,200.**

## Drive (design §9)
- A calm hold and its tap, a red hold, a relayed message with one sibling closed, script step 14, and **an account switch while messages arrive**, with master's build as the oracle (`../pr-2.4-2/drive.md`; the web build `.planning/messaging-refactor/web-pr242-fee1d9db` is master's app code). Count the starts: 20 in 15 minutes is the limit (program §10 row 26).

## Tools, this PC only (`.planning/msg-2.4-3/`)
- `probe.mjs`, `probe.log`: done. Its worktree is removed; to run a fault again: `git worktree add --detach ../fireplace-msg-2.4-3-probe e524391f`, then `node probe.mjs <id>` (40 s each).
- `commit1.mjs`, `ledger1.mjs`: already run, do not run again. From #392: `../msg-2.4-2/names.mjs`, `old-code.mjs`, `serve.mjs`.

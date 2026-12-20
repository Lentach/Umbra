# Release-3 design gate (step 2.3) — shared brief (master `9cc9f585`, repo `C:/Users/olek2/Desktop/fireplace`)

You are ONE of two independent designers. Do not coordinate; you will not see the other. You design, you do not build: **no edit to any repo file**. Your final answer IS your design (Markdown, the sections below); the lead saves it as `design-<YourName>.md` in this folder.

## Read first (whole)
- `docs/plans/2026-12-15-messaging-refactor-program.md` §2, §2.1, §3, §5, §10 (rules, owner decisions, lock, defect candidates 3, 7, 10).
- `docs/plans/2026-12-15-messaging-refactor-plan.md` §2 (target shape, rules 1-7), §3 (steps 2.1 and 2.2 as built, step 2.3), §4 (numbers), §5 (risk register rows 1, 2, 5, 7, 8).
- `docs/plans/2026-12-15-messaging-refactor-lead-handbook.md` §2-§4 (three commits, adapters without `async`, mutants, shell tests, the four lists).
- `docs/plans/2026-12-19-messaging-refactor-release2-design.md` — the previous gate's result: the format the lead's synthesis will take, the `clearAll` shell-test pattern (§5), ports keep today's null behaviour.
- `docs/plans/messaging-refactor-archive/designs/OutboundDeep.md`, `OutboundCore.md`, `OutboundLayered.md` — the Phase-1 sending designs. INPUT ONLY: their line numbers are from `20abf630` and stale, and three fields they list (`_boxActionRetries`, `_boxActionSends`, `_boxActionSendSeq`) already left in PR 2.2-2. Each of them ends with "what I would prefer"; read those. Re-open every line yourself; challenge them.
- The modules as built: every file in `frontend/lib/services/messaging/` (`frame_sender.dart`, `owed_frames.dart`, `action_sender.dart`, `signal_sender.dart`, `profile_sync.dart`, `open_chat_timeline.dart`, `timeline.dart`, `account_scope.dart`, `signal_port.dart`, `chat_directory.dart`, `box_link_holder.dart`, `calm_holds.dart`, `shell_notice.dart`, `send_wait_reason.dart`).
- The shell: `frontend/lib/providers/messaging_provider.dart` (fields, `onConnect`, `clearAll`, `onDisconnect`, `dispose`, the module constructors) and the part files below.
- `scripts/messaging-fields.json` (the authority on state / wiring / module) and `node scripts/messaging-metrics.mjs` (run it; numbers below).

## Release 3 (plan §3 step 2.3), 2 PRs — the PR budget is 2, no third PR
| PR | Module | Scope |
|---|---|---|
| 2.3-1 | `MessageOutbox` | The message send: the four per-message guards (plan rule 2), the pump, the 4-second retry slot, the wire-id pin, the kept unsent copy (decision 104), the box send of a message, media send, the re-send after an address change, the timer debt. Plan: "about 2,400 to 2,900 lines; 4 part files deleted, `send.dart` cut to its entry points". Tests that must exist FIRST (named by the Phase-1 designers): the 4-second slot (a second timeout cancels the first), the duplicate-send block (`SEND_DUPLICATE_BLOCKED`), the `_boxInFlight` window during a pump write. |
| 2.3-2 | Withdraw and restore | Deleting an unsent row; ending a friend's waiting rows; opening a chat with unsent rows (`box_local_rows`). About 300 lines; closes the outbox. |

Part files in play (lines on `9cc9f585`): `messaging_provider.send.dart` 1,121; `box_pump.dart` 542; `box_send.dart` 336; `box_resend.dart` 312; `box_media_send.dart` 282; `box_local_rows.dart` 529; `actions.dart` 183 (the unsent branch of `deleteMessage`). You decide which part files are deleted; justify each one kept.

State fields on the class that are send state (`scripts/messaging-fields.json`, `state` list; 19): `_delayedRetryTimer`, `_delayedRetryTempId`, `_emittedSendTempIds`, `_identityRefusedSendTempIds`, `_pumping`, `_pumpAgain`, `_pumpOwned`, `_ramWaiting`, `_sendNeverGoes`, `_timerOwed`, `_userDeletedTempIds`, `_boxResendDue`, `_boxSendSeq`, `_boxSentSeq`, `_sendTokenByTempId`, `_boxTempIds`, `_boxInFlight`, `_boxUnsentTempIds`, `_boxMediaBodies`. Verify each one's readers before you claim it moves; any you leave on the shell, say why and which PR takes it.

Numbers now (`messaging-metrics.mjs` on `9cc9f585`): **S 43, W 9, M 11, P 120, L 10,471**. Release targets when step 2.3 ends: **S ≤ 30, L ≤ 8,200** (−13 S, −2,271 L), "the four send guards in one module". W and P never rise in any PR; M rises only with the logic that uses the module's data (owner rule, plan §4). Plan §3: "If the proof for 2.3-1 is not strong enough at its gate, phase 2 stops after release 2" — say plainly if you believe that is the right answer.

## Your constraint
Given in your task. It is deliberately opposite to the other designer's. Design honestly under it, then judge it in section 10.

## Hard rules (binding; a design that breaks one is rejected)
1. A module counts only if: it owns its state (no field for it left on the shell), gets dependencies through its constructor, has no `part of`, and is built and tested WITHOUT `MessagingProvider`. A closure or callback that reaches the shell counts as a shell dependency and is listed in "still reaching the shell at merge" with the PR that removes it. Plan §3 allows two named leftovers at 2.3-1's merge: the chat-timer debt (until 2.5) and the rule-4 signal.
2. The module lives in `frontend/lib/services/messaging/` and never imports `messaging_provider.dart` or its parts (CI `scripts/verify-messaging-direction.mjs`).
3. The encryption layer is NEVER edited (`encryption_service.dart`, `encryption_provider.dart`, `providers/encryption/**`, `services/encryption/**`, libsignal). Calls into it may move behind a port; a port member over `EncryptionProvider` keeps today's null behaviour (`provider?.x`).
4. No behaviour, wire, persisted-key or notification-order change. Every `notifyListeners()` keeps its place relative to the state writes around it; one inside moved code becomes `ShellNotice.raise()` (no `try`, same stack). Mind the counts: `_markMessageFailed` notifies even when the row is gone; the row setter notifies only when found; the 4-second slot notifies unconditionally — re-open each and cite it.
5. Adapters and forwards are non-`async` (no extra event-loop turn): the "image before caption" test and the interleaved-send order depend on it.
6. Three commits per PR (handbook §2): interface + adapter over the old code + every call site; tests through the interface red under recorded mutants (commit 2, via a `@visibleForTesting` getter); the move (test diff = imports + setUp only).
7. Every stateful module has `reset(kind)` reproducing today's reset lines in `onConnect` (fresh / reconnect), `onDisconnect`, `clearAll`, `dispose` exactly; `_boxInFlight` is reset by nothing and stays a `Set`; one shell test per reset row with BOTH a swap mutant and a delete-the-call mutant (handbook §2, the 2.2-2 lesson).
8. The shell's fixed entry points (plan §2 rule 7) stay by name, including `retryFailedMessage`, `kickSendPumps`, `kickSendPump`, `deleteMessage`, `sendMessage` and the media send methods. `connection_provider_labelled_wiring_test.dart` pins the text `messaging.kickSendPumps` by regex. Composer-facing members and the composer test (`chat_input_bar_attachment_test.dart`, whose fake overrides `notifyListeners`) are not touched without the owner's OK (`frontend/docs/composer-media.md`).
9. One `/box` socket; no wire change. Locked paths: bug fixes only, so no "while we are here" fix: list a defect you find as a §10 candidate instead.
10. Every claim cites `file:line` on master `9cc9f585` that YOU opened.

## What your design must contain (≤ ~280 lines, English, plain)
1. **Interface** (Dart signatures), the ports it needs (reuse release-1/2 ports and modules: `FrameSender`, `OwedFrames`, `SignalSender`, `OpenChatTimeline`, `AccountView`, `SignalPort`, `ChatDirectory`, `CalmHolds`, `ShellNotice` — never a second of the same kind), who constructs it.
2. **State it owns** (each field, its `file:line`), and what stays on the shell and why.
3. **Reset table** per kind, each cell citing the shell line it reproduces.
4. **The PR cut**: exactly what 2.3-1 moves and what 2.3-2 moves, and why that cut holds rule 2 (the guards never split).
5. **Call sites changed** (shell parts, `ConnectionProvider`, screens such as `failed_send_retry.dart`, tests) with counts; existing test BODIES edited (each needs a program §7 ledger row) — list them, aim for zero.
6. **Still reaching the shell at merge**, per PR (each dependency and the later PR that removes it).
7. **Notifications**: every `notifyListeners()` in the moved code and how it is preserved.
8. **Numbers**: ΔL, ΔS, ΔW, ΔP, ΔM per PR, with how you counted. State whether S ≤ 30 and L ≤ 8,200 are reached.
9. **Mutants** for commit 2 (≥ 12 for 2.3-1, ≥ 5 for 2.3-2): exact code fault + the new test that goes red. Include the three "tests first" above, M08, M09, M16, M17 of the ledger (`scripts/messaging-mutants.mjs`), and one per reset cell.
10. **Risks** (how this could change behaviour on a device) + the test that catches each; and **your verdict on your constraint**: would you choose this design without it? What would you change?

End with a "Facts" section: verified `file:line` facts you found that the plan or the old designs get wrong. The lead and two reviewers re-open them.

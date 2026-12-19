# Release-2 design gate — shared brief (master `777188e7`, repo `C:/Users/olek2/Desktop/fireplace`)

You are ONE of several independent designers. Do not coordinate; you will not see the others. You design, you do not build: **no edit to any repo file**. Your only output is your design file (path in your task) plus a short final answer pointing at it.

## Read first (whole)
- `docs/plans/2026-12-15-messaging-refactor-program.md` §2, §2.1, §3, §5 (rules, owner decisions, lock).
- `docs/plans/2026-12-15-messaging-refactor-plan.md` §2 (target shape + rules 1-7), §3 (steps 2.1 as built, 2.2), §4 (numbers), Appendix (release-1 interfaces).
- `docs/plans/2026-12-15-messaging-refactor-lead-handbook.md` §2-§4 (how a PR is run: three commits, adapters without `async`, mutants, shell tests, four lists).
- `docs/plans/messaging-refactor-archive/designs/OutboundLayered.md` — the Phase-1 design that sketched SignalSender/ActionSender. INPUT ONLY: its line numbers are from `20abf630` and stale; re-open every line yourself. Do not copy it; challenge it.
- The release-1 modules as built: `frontend/lib/services/messaging/*.dart` (`frame_sender.dart`, `account_scope.dart`, `signal_port.dart`, `chat_directory.dart`, `box_link_slot.dart`, `calm_holds.dart`, `open_chat_timeline.dart`).
- The shell: `frontend/lib/providers/messaging_provider.dart` (fields, `onConnect`, `clearAll`, `dispose`, the lists-ready listeners) and the part files your module touches.

## Release 2 (plan §3 step 2.2), 3 PRs
| PR | Module | Fields that must leave the class (`scripts/messaging-fields.json`) |
|---|---|---|
| 2.2-1 | `SignalSender` (+ `MessageRows` port over `EncryptionProvider` storage if needed) | state: `boxOwedRandom`, `_boxOwedTimer`, `_boxOwedDue`, `_boxOwedFlushing`, `_boxOwedRerun`, `_boxReadReported`, `_boxTypingSentAt`, `_boxVoiceResends`; wiring: `receiptsAndTyping`. Code: `messaging/messaging_provider.box_receipts.dart` (`_boxOwedDue` also read in `box_pump.dart`) |
| 2.2-2 | `ActionSender` (+ the owed-frame retry ladder; WHERE the ladder lives is the open gate question) | `_boxActionFailures`, `_boxActionRetries`, `_boxActionSends`, `_boxActionSendSeq` (seq also used in `box_send.dart`). Code: `messaging_provider.box_actions.dart`; `boxActionFailures` read by `screens/chat_detail_screen.dart` |
| 2.2-3 | `ProfileSync` with a `PeopleSink` port (friends + chat-list providers) | `profilePhotoScaler`, `_announcingProfile`, `_profileAnnounceAgain`, `_syncingProfile`, `_profileSyncAgain`, `_profileFilesChecked`, `_profileSent`. Code: `messaging_provider.profile.dart`. Has notifications → plan rule 4 signal |

Release targets when step 2.2 ends: **S ≤ 48** (66 now; the 19 state fields above give 47), **L ≤ 10,500** (11,411 now: about −911 lines). W/P must not rise in any PR. M rises by the new module references; owner rule (plan §4): a new M reference must come with the logic that uses its data (no bare wrappers).

## Hard rules (binding; a design that breaks one is rejected)
1. A module counts only if: owns its state (no field left on the shell), dependencies through its constructor, no `part of`, built and tested WITHOUT `MessagingProvider`. A closure/callback that reaches the shell counts as a shell dependency and must be listed in "still reaching the shell at merge" with the PR that removes it.
2. Module lives in `frontend/lib/services/messaging/`; never imports `messaging_provider.dart` or its parts (CI `scripts/verify-messaging-direction.mjs`).
3. Encryption layer is NEVER edited (`encryption_service.dart`, `encryption_provider.dart`, `providers/encryption/**`, `services/encryption/**`, libsignal). Calls into it may move behind a port.
4. No behaviour, wire, persisted-key or notification-order change. All `notifyListeners()` keep their place relative to state writes; a notification inside moved code becomes a hand-written signal (no `try`, same stack) the shell listens to (owner item 3).
5. Adapters forward WITHOUT `async` (no extra event-loop turn).
6. Three commits per PR: interface + adapter part over the old code + every call site; tests through the interface red under recorded mutants; the move (test diff = imports + setUp only).
7. Every stateful module has `reset(kind)` reproducing today's reset lines exactly (read `onConnect` fresh/reconnect, `clearAll`, `onDisconnect`, `dispose` in the shell); one shell test per module through `clearAll`.
8. The shell's fixed entry points (plan §2 rule 7) stay by name; composer-facing members `sendTypingIndicator`, `sendRecordingVoiceIndicator`, `loadedMessagesForTest` are not touched without the owner's OK.
9. One `/box` socket; no wire change.
10. Every claim cites `file:line` on master `777188e7` that YOU opened.

## What your design file must contain (≤ ~250 lines, English, plain)
1. **Interface** (Dart signatures), ports it needs, who constructs it.
2. **State it owns** (each field, its current `file:line`), and what stays on the shell and why.
3. **Reset table** per kind, each cell citing the shell line it reproduces.
4. **Call sites changed** (shell parts, `ConnectionProvider`, screens, tests) with counts; existing test BODIES edited (each needs a §7 ledger row) — list them.
5. **Still reaching the shell at merge** (each dependency + which later PR removes it). Aim for empty.
6. **Notifications**: every `notifyListeners()` in the moved code and how it is preserved.
7. **Numbers**: expected ΔL, ΔS, ΔW, ΔP, ΔM for the PR, with how you counted.
8. **Mutants** for commit 2 (≥ 8): exact code fault + which new test goes red.
9. **Risks** (how this could change behaviour on a device) + the test that catches each.
10. **Your verdict on your constraint**: would you choose this design without it? What would you change?

Put verified `file:line` facts you found (not obvious from the plan) in a final "Facts" section — the lead re-opens them.

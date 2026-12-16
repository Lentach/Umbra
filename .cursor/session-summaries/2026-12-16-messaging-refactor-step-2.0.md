# Messaging refactor step 2.0 merged: metrics and direction check in CI, shell safety tests, mutant ledger; no app code changed

**Date:** 2026-12-16 · **Version:** unchanged (0.2.128) · **Tiers deployed:** none

## What was done
- #349 `scripts/messaging-metrics.mjs` + `messaging-fields.json` + `messaging-metrics-baseline.json`: L 11,808 / S 74 / W 20 / P 125 measured (the plan's estimates were exact); CI job "Flutter analyze" holds S, W, P and `libraryVars` (1) at EQUALITY. `scripts/verify-messaging-direction.mjs`: nothing under `frontend/lib/services/messaging/` (the decided module directory) reaches `MessagingProvider`; `services/box` imports nothing from `providers/` but one listed exception.
- #350 `frontend/test/support/messaging_shell.dart`: `MessagingShell`; tests see the provider only as `MessagingEntryPoints` (plan §2 rule 7, enforced by the compiler). `messaging_shell_resets_test.dart` (16). `scripts/messaging-mutants.mjs`: the mutant ledger as a command.
- #354 (replaces #351) `messaging_shell_notifications_test.dart` (16): notification count and listener-visible state per flow.
- #352 `messaging_shell_order_test.dart` (7), `test/services/box/box_inbox_ack_order_test.dart`, `box_session_refused_self_queue_test.dart`.
- #353 `messaging_shell_unrun_test.dart` (16: the 4-second automatic retry, a read whose sender has no held device list) and `messaging_shell_suspected_defects_test.dart` (2): defect candidates 7 and 3 pinned as they behave today, not fixed.
- Docs: program doc status, §2.1 items 12 to 14 (owner, 2026-12-16), §6, §7, §10 rows 3 and 7; plan status and §4 as measured; `traps.md` +6 lines.
- Owner (2026-12-16 form): merge the five PRs ("merge first tell me whats step 2"); device baseline in a fresh session; no go for release 1 yet.
- Out-of-repo: worktrees `../fireplace-msg-2.0-1` to `-5` removed; local and remote branches `test/messaging-2.0-*` and `docs/messaging-refactor-program` deleted; two superseded PR CI runs cancelled. No global config changed, nothing left running.

## Key files
- Edited: `.github/workflows/ci.yml` (two steps), `CLAUDE.md` (test count), the program doc, the plan, `docs/agents/traps.md`, `LATEST.md`
- New: three scripts and two JSON files under `scripts/` (named above), `frontend/test/support/messaging_shell.dart`, five `frontend/test/providers/messaging_shell_*_test.dart`, two `frontend/test/services/box/` tests, this summary
- Read only (load-bearing):
  - `frontend/lib/providers/messaging_provider.dart:1040-1182` (the three reset lists; line 1103 is candidate 7)
  - `frontend/lib/providers/messaging/messaging_provider.send.dart:827-879` (candidate 3)
  - `docs/plans/2026-12-15-messaging-refactor-plan.md` §3 (release 1 by PR)

## Verification
- CI: 13 rows `success` on master `77652eec` (the last code commit; "Verify CLAUDE.md frontend test counts" at 4,717).
  - Before merge: green on PR heads `5c7f7c39` (14 rows), `c89a05c8` (11), `b60a0bbe` (11).
  - #352 and #353 were merged from rebased heads `4fc6dec0` and `9450329b`; their trees equal those of `c89a05c8` and `b60a0bbe` (`git rev-parse <sha>^{tree}`), so their own PR runs were cancelled.
- `git diff --name-only 33176da0 77652eec -- frontend/lib backend/src`: 0 files (`33176da0` = master before step 2.0, the docs merge #348).
- On master `77652eec`: `node scripts/messaging-metrics.mjs --check` → `OK … S 74, W 20, P 125, libraryVars 1 equal the baseline`; `node scripts/verify-messaging-direction.mjs` → `OK: 0 module file(s) …`.
- `flutter test` on the stack tip (same tree as master): `+4704 ~14: All tests passed!` (14 skipped locally, 1 in CI: crypto tests that need the native library). Flutter tests 4,658 → 4,717 (+59).
- Mutants: `node scripts/messaging-mutants.mjs` on the stack tip: 69 faults, 67 killed, 0 owed. All 18 of the Phase 0 sample are killed (10 before). 2 survive and are recorded as not observable, with no test and no code change:
  - R03: the fault removes sign-out's clearing of the in-flight set; no entry point shows the difference.
  - O05: a second send pump; it stands aside at `_claimWaiter` for the message the first one holds.
- Metrics cross-checked once with `package:analyzer`: 94 fields, 125 public names, 1 library variable, 18 `@visibleForTesting`.
- Helper agents wrote 2.0-3, 2.0-4 and 2.0-5; the lead read every test, moved them onto `MessagingEntryPoints` and re-ran the tests and the mutants.
- Live drives: NONE (tests and tooling only). NOT verified: the device baseline; candidates 3 and 7 on a device; Android, iPhone, prod.

## Notes for next session
- Next action: the device baseline, the 20-step script of `docs/architecture/messaging.md` §10 on 0.2.128, on three surfaces; write what each step shows, then report to the owner and ask for the release-1 decision.
  - Web: the 0.2.128 build in a desktop browser.
  - Test Samsung: ask the owner for its PIN first (never write it). It holds debug 0.2.126: install a 0.2.128 debug build OVER the app, never uninstall. The script's cast puts account B on it.
  - Emulator: AVD `umbra_drive` (`emulator -avd umbra_drive -port 5560`). `emulator -list-avds` printed nothing this session (PATH, then `%LOCALAPPDATA%/Android/Sdk/emulator`): locate the binary and the AVD first.
- A lead with no memory of this work reads `docs/plans/2026-12-15-messaging-refactor-lead-handbook.md` FIRST (where the knowledge is, how a step is run, why the tools are as they are). The raw research (maps, designs, reviews, helper notes) is now in git: `docs/plans/messaging-refactor-archive/`, trust table in its README.
- Owner-owed: the go for release 1 (after the baseline); later the outbox go / no-go and phase 5.
- Release 1 (plan §3), web only, no backend deploy, no migration: 2.1-0 prerequisites, 2.1-1 `OpenChatTimeline`, 2.1-2 `BoxLinkSlot`, 2.1-3 `FrameSender`; targets S ≤ 67, W ≤ 12, L ≤ 11,300. Each PR = three commits and a device drive.
- Recipes:
  - mutants: `node scripts/messaging-mutants.mjs [ids] [--pr 2.0-N] [--list]`. A PR that moves code must re-point the faults it moved ("NOT APPLIED" fails the run).
  - a field or public member changes: list it in `scripts/messaging-fields.json`, run `node scripts/messaging-metrics.mjs --update`, commit the baseline.
  - shell tests: the API is the header of `frontend/test/support/messaging_shell.dart`; helper notes in gitignored `.planning/messaging-refactor/tools/pr-2.0-{3,4,5}-notes.md` (main checkout).
- Facts the tests rest on: after a reconnect a retry fails with "device list not looked up this connect" until the lists are refreshed; the 4-second automatic retry has no cap; with receipts off an inbound message to the open chat notifies twice.
- Not this task: LATEST's deploy line says the VM archive `~/avatars-archive-delete-after-2026-12-16.tar.gz.gpg` may be deleted from today; not done.
- Traps (also in `docs/agents/traps.md`):
  - `gh pr merge --delete-branch` on the base of a stacked PR closes the stacked PR for good;
  - a squash-merge makes the next stacked PR conflict; rebase `--onto`, compare trees;
  - `scripts/messaging-mutants.mjs` edits `frontend/lib` in place while it runs;
  - a chat's RAM cache entry is created only when `getMessages` runs with rows loaded;
  - a `task` agent can still finish on sonnet-low after `task:high` at spawn.

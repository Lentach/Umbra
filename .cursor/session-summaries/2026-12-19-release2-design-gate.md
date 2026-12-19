# Release-2 design gate passed: three PRs designed twice, stress-tested, owner said start

**Date:** 2026-12-19 · **Version:** unchanged (web 0.2.130 / `74eb874a`, backend 0.2.128 / `39e4116c`) · **Tiers deployed:** none

## What was done
- Ran the step-2.2 design gate of the messaging refactor (plan §3): one brief, six independent designs (two per PR under opposite constraints), two Opus reviewers (rules axis, code axis) on all six, a lead synthesis, a round-2 check of the synthesis by the same reviewers.
- Chosen design: `docs/plans/2026-12-19-messaging-refactor-release2-design.md`.
  - 2.2-1 `SignalSender` = narrow outbound receipts/typing + the peer's typing indicator behind one `ShellNotice` (S −12, W −1).
  - 2.2-2 `OwedFrameLadder` + `ActionSender` in one PR (S −4, M +2); settles the ladder question.
  - 2.2-3 `ProfileSync` = sending half only, no signal, no `PeopleSink` (S −7).
  - Expected after release 2: S 66 → 43, W 9, M 11, P 119, L 11,420 → about 10,455 (target ≤ 10,500; stop line 10,745 after 2.2-2).
- Rejected with reasons: SigDeep (module asks the shell to rewrite rows, owner item 3), ProfSignal (bare-wrapper port, moves code in commit 1, `provider!` throw), ActLadderIn (works, but leaves the message ladder inside the action module for 2.3-1 to cut out).
- Owner form (program §2.1 item 25): photo leftover (3 sealing calls into the shell until 2.5) accepted; "start step 2.2-1". He offered to delete user avatars if that helped; it does not (the leftover is shared code, not data), so nothing is deleted.
- Docs: program §2.1 item 25 and §6 L row (11,420 on `777188e7`, F3 +9); plan step 2.2 pointer; handbook §7 next + how a design gate is run; archive `release-2-gate/` (brief, 6 designs, 4 reviews) + README row.
- Out-of-repo changes: none.

## Key files
- New: `docs/plans/2026-12-19-messaging-refactor-release2-design.md`, `docs/plans/messaging-refactor-archive/release-2-gate/*` (11 files).
- Edited: `docs/plans/2026-12-15-messaging-refactor-program.md`, `-plan.md`, `-lead-handbook.md`, `docs/plans/messaging-refactor-archive/README.md`, `docs/agents/traps.md`.
- Read only (load-bearing): `messaging_provider.dart` (resets `:1008-1185`), parts `box_receipts`, `box_actions`, `profile`, `history`, `send`; `services/messaging/*`.

## Verification
- CI: NOT RUN on this session's commit: docs only (`docs/**`, `.cursor/**` are `paths-ignore`). Last code commit `74eb874a`: 13/13 success (checked this session).
- `node scripts/messaging-metrics.mjs` on `777188e7` (run by designers and the rules reviewer): L 11,420, S 66, W 10, M 7, P 119, libraryVars 1, notify sites 64. L drift since `525638a5` = F3 (`1c8dba69`, `send.dart` +9), checked with `git diff --stat`.
- Reviews: no behaviour change in any design's move; blockers and ~10 mutants that could not go red are listed and fixed in the chosen design (its §2-§5). Round 2: no blockers, no majors; 8 minors applied.
- No code changed, so no device drive (docs-only exemption).
- Blind quiz (Opus `reviewer`, repo files only): 12/12 from repo files. It noted that the plan's step-2.2 table still shows the pre-gate rows; that is intended (the pointer above the table names the design doc, and each PR rewrites its row).

## Notes for next session
- Next action: build PR 2.2-1 `SignalSender` per the design doc §2 and §5 (worktree `../fireplace-msg-2.2-1`, branch `refactor/2.2-1-signal-sender`, three commits, ledger, code-review skill, device drive), then ask the owner to merge.
- Measure L after each PR; above 10,745 after 2.2-2 → report to the owner before 2.2-3.
- Owner-owed: nothing new. Standing: PWA reopen on 0.2.130; backup passphrase copy.
- NOT verified: everything in the design is a plan; nothing built or run.
- The `clearAll` shell-test pattern for every module: `clearAll(); shell..reconnect()..refreshDeviceLists()`; through `signIn` a fresh connect clears the same state and hides the mutant.
- Traps: helper model drop (even two `task:high` writes); `clearAll` via `signIn` (both in `traps.md`).

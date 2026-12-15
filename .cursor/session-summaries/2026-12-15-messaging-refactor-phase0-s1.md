# Messaging refactor program: research and plan written; owner approved step 2.0 (tests and tooling); no code changed

**Date:** 2026-12-15 · **Version:** unchanged (0.2.128) · **Tiers deployed:** none

## What was done
- `docs/plans/2026-12-15-messaging-refactor-program.md` (new): the owner's brief as binding rules; §1.1 verdicts on the five claims; §6 baseline and measures; §9 owner questions; §10 seven defect candidates (none fixed, none driven).
- `docs/architecture/messaging.md` (new): how messaging and box are built today, with `file:line`, and the device regression script v0 (20 steps; the oracle is the previous release).
- `docs/plans/2026-12-15-messaging-refactor-research.md` (new): claims, constraints, line coverage, an 18-mutant sample, program membership, external patterns checked at pinned commits.
- `docs/plans/2026-12-15-messaging-refactor-plan.md` (new, version 3): target shape, step 2.0 and release 1 by PR, later steps behind design gates, numbers and stop rule, risk register, nine owner questions.
- Root `CLAUDE.md` §1 and `AGENTS.md`: feature lock on messaging and box code until the owner ends the program. Cleanup audit: O-21 marked reversed; cleanup program status CLOSED.
- Working files in gitignored `.planning/messaging-refactor/` (main checkout only): 11 code maps, `claims.md`, `coverage.md`, `mutants.md`, `tools/mutants.py`, `designs/` (9 designs, 2 reviews), `reading-notes.md`, `lead-notes.md`.
- Baton check of prod (read-only, about 04:00Z): backend `0.2.128 / 39e4116c` healthy; `box_notifiers` 182 rows unchanged; 0 errors since boot; the new notifier INSERT has still not run on prod.
- Out-of-repo: worktree `../fireplace-msg-refactor-docs` (branch `docs/messaging-refactor-program`) left for PR #348; throwaway worktree `../fireplace-msg-cov` removed. No global config changed, no service left running.

## Key files
- Edited: `CLAUDE.md`, `AGENTS.md`, `docs/plans/2026-11-23-cleanup-audit.md`, `docs/plans/2026-11-23-cleanup-program.md`, `docs/agents/traps.md`, `.cursor/session-summaries/LATEST.md`
- New: the four docs above, this summary
- Read only (load-bearing):
  - `frontend/lib/providers/messaging_provider.dart:1040-1182` (three hand-written reset lists)
  - `frontend/lib/providers/connection_provider.dart:340-382`, `:519-616` (connect order; 17 callbacks into `BoxSession`)
  - `frontend/lib/services/box/box_inbox.dart:262-294` (journal, ack, read)
  - `backend/src/box/box.gateway.ts`, `box.service.ts` (what is signed; the silent drop)

## Verification
- CI: 14 rows `success` on `aaa64aef` (PR #348, docs only); master code green on `39e4116c`. No code changed in this session.
- `flutter test --coverage` in a throwaway worktree at `20abf630`: `+4645 ~14: All tests passed!` (14 skipped locally: crypto tests that need the native library).
  - Line coverage: provider library 90.3%, `services/box` 96.7%, `ConnectionProvider` library 88.6%.
- Mutants (hand-made, whole suite each): 18 made, 10 killed, 8 SURVIVED, none fixed (read-only phase; killing them is plan step 2.0):
  - M04, M05: the two stale-session exits of `_storeBoxMessage`;
  - M09: a reconnect keeps the duplicate-send latch; M11: `clearAll` does not move the session epoch;
  - M13: the read queued before the ack; M14: a refused self-queue ignored;
  - M15: `clearAll` keeps the decrypt chains; M17: `clearAll` keeps the pump state.
  - 7 of the 10 kills hang on one test each. Table: research doc §4.
- External research: 9 cited source lines re-fetched at the pinned commits, 9 hold.
- Plan: 9 designs by independent agents (3 per seam); 2 reviewer agents, two rounds. Round 1: 7 blockers, all fixed. Round 2: no blocker, 6 major points, all applied. Version 3 was not re-read by a reviewer.
- NOT verified: nothing was driven on a device; the seven defect candidates; every [INFERENCE] in the flow maps; 4 maps without a verification pass (`wiring`, `notify`, `surface`, most of `external-research`).

## Notes for next session
- Next action: step 2.0, PR 2.0-1: `scripts/messaging-metrics.mjs` (prints L, S, W, P), the committed field classification list, the CI direction check with the one listed exception. Tests and tooling only; no app code in step 2.0.
- Owner's answers (2026-12-15) are in the program doc §2.1: step 2.0 approved, release 1 decided after its result; four-number rule; the old class may listen to a module; one APK after release 2; defect candidate 1 left for the reliability phase; PR #348 merged.
- Owner-owed: the decision on release 1 (after step 2.0); the go / no-go for the outbox PR (at its gate); phase 5 and the per-account runtime (at the phase 3 gate).
- Per-PR briefs for helpers use the plan template adopted from `shadcn/improve` (program doc §2.1 note): drift check, code excerpts, commands with expected results, scope lists, STOP conditions, done criteria.
- Recipes:
  - mutants: `python .planning/messaging-refactor/tools/mutants.py <worktree> <out.json> M01 …` (about 2 min per mutant);
  - import graph: `node .planning/messaging-refactor/tools/import_graph.js .`;
  - references: `lsp references --file <f> --line N --symbol X --timeout 120`.
- Helper agents: write `task:high` to `agent://<Name>/model` right after spawn; a usage limit froze lead and helpers twice (85 min, then about 8 h).
- Traps (also in `docs/agents/traps.md`):
  - an OMP `task` agent drops to a low-tier model at its first file write;
  - a usage limit freezes lead and helpers, and a helper's findings live only in its context;
  - Android `NativeContentStore` takes every `e2e_` key out of SharedPreferences.

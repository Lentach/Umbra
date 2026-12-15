# Messaging refactor program opened: program doc, feature lock, Phase 0 session 1 (reading, 11 code maps, five-claim verdicts); no code changed

**Date:** 2026-12-15 · **Version:** unchanged (0.2.128) · **Tiers deployed:** none

## What was done
- `docs/plans/2026-12-15-messaging-refactor-program.md` (new): the owner's brief as binding rules; §1.1 the lead's verdicts on the five claims; §6 baseline metrics plus the measures from the maps; §9 owner questions for the plan-approval form; §10 six defect candidates (none fixed, none driven).
- Root `CLAUDE.md` §1 and `AGENTS.md`: feature lock until the owner ends the program (bug and security fixes only) on `frontend/lib/providers/messaging_provider.dart`, `providers/messaging/**`, `frontend/lib/services/box/**`, `backend/src/box/**`.
- `docs/plans/2026-11-23-cleanup-audit.md`: O-21 marked reversed by the owner (2026-12-15). `docs/plans/2026-11-23-cleanup-program.md`: status CLOSED.
- Phase 0 session 1, read-only. Required reading done in full. 11 helper maps written to `.planning/messaging-refactor/` (gitignored, main checkout only): `fields.md`, `locks.md`, `surface.md`, `flows-outbound.md`, `flows-inbound.md`, `flows-topology.md`, `notify.md`, `wiring.md`, `keys-wire.md`, `encryption-map.md`, `external-research.md`.
- Same folder, written by the lead: `claims.md` (verdicts with `file:line`), `reading-notes.md` (what each required doc binds), `lead-notes.md` (state, measurements, which model wrote which map).
- Baton check of prod (read-only ssh, about 04:00Z): backend `0.2.128 / 39e4116c` healthy since 01:54:33Z; `box_notifiers` 182 rows, 57 tokens, unchanged; 0 errors in 94 log lines since boot. The new notifier INSERT has still not run on prod.
- Out-of-repo: worktree `../fireplace-msg-refactor-docs` (branch `docs/messaging-refactor-program`) left in place for PR #348. No global config changed, no service left running.

## Key files
- Edited: `CLAUDE.md`, `AGENTS.md`, `docs/plans/2026-11-23-cleanup-audit.md`, `docs/plans/2026-11-23-cleanup-program.md`, `docs/agents/traps.md`, `.cursor/session-summaries/LATEST.md`
- New: `docs/plans/2026-12-15-messaging-refactor-program.md`, this summary
- Read only (load-bearing):
  - `frontend/lib/providers/messaging_provider.dart:1040-1182` (three hand-written reset lists; `clearAll` also deletes the kept unsent copies, `:1161-1164`)
  - `frontend/lib/providers/connection_provider.dart:340-382` (connect order) and `:519-616` (17 closures into `BoxSession`, 7 fields set on the provider)
  - `frontend/lib/services/box/box_inbox.dart:262-294` (journal, then ack, then read)
  - `backend/src/box/box.gateway.ts`, `backend/src/box/box.service.ts` (what is signed; the silent drop)

## Verification
- CI: 14 rows `success` on `fce1202e` (PR #348 before this handoff commit); master code green on `39e4116c`. This session changed no code.
- No test was run, no mutant made, nothing driven on a device: the session was read-only.
- Commands: `wc -l` (library 11,808 lines; `services/box` 9,389; `traps.md` 728); `rg -c "^part '"` = 26; `gh api repos/Lentach/Umbra/commits/fce1202e/check-runs`.
- Claims: 1 and 2 true (2: five verbs signed over the socket id, not three); 3 and 4 partly; 5 half provable ("30 violations" is in no tracked file). Proof lines in the program doc §1.1.
- Maps with their own verification pass (7): `fields`, `keys-wire`, `flows-outbound`, `flows-inbound`, `flows-topology`, `locks`, `encryption-map`.
- Maps WITHOUT one (4): `wiring.md`, `notify.md`, `external-research.md` were finished by a low-tier model; `surface.md` has no pass. The lead re-opened 16 claims in the code; the rest are unverified.
- NOT verified: every interleaving marked [INFERENCE] in the flow maps; the sources of the external research; test strength (coverage and mutants not started); the six defect candidates on any device.

## Notes for next session
- Next action: Phase 0 session 2, test reality first. In a throwaway worktree measure per-file coverage of `lib/providers/messaging_provider.dart`, `lib/providers/messaging/**`, `lib/services/box/**` (skill `dart-test-coverage`); then hand-made mutants on the riskiest flows (send pump, receive order, `clearAll` during a read). After that write `docs/architecture/messaging.md` (map and device regression script) and `docs/plans/2026-12-15-messaging-refactor-research.md` from the VERIFIED part of the maps only.
- Blocker in front: PR #348 waits for the owner's merge OK. Until then this summary, the program doc and the lock rule exist only on branch `docs/messaging-refactor-program`.
- Owner-owed, asked on the plan-approval form with evidence, not before:
  - encryption rule: keep as written, or narrow to the cryptography (39.8% of `EncryptionService` is message storage);
  - does the lock cover `backend/src/box/**`;
  - APK cadence;
  - every phase-4 reliability change (decision 104 rejected automatic resend).
- Session 3 is the Phase 1 plan, then STOP for approval. No code before that.
- Recipes: import graph `node .planning/messaging-refactor/tools/import_graph.js . > .planning/messaging-refactor/tools/import_graph.out.txt`; references `lsp references --file <f> --line N --symbol X --timeout 120` (cold start about 95 s).
- Helper agents: right after spawn write `task:high` to `agent://<Name>/model`; tell each to save verified parts as it goes and to write its file once. A usage limit froze lead and helpers twice (85 min, then about 8 h).
- Traps (also in `docs/agents/traps.md`):
  - an OMP `task` agent drops to a low-tier model at its first file write;
  - a usage limit freezes lead and helpers, and a helper's findings live only in its context;
  - Android `NativeContentStore` takes every `e2e_` key out of SharedPreferences.

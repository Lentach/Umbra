# Release-3 design gate passed (owner GO, stored records first); #329 web-storage study written

**Date:** 2026-12-20 · **Version:** unchanged (0.2.131) · **Tiers deployed:** none

## What was done
- **Step 2.3 design gate** (handbook "A design gate is run as release 2's was"):
  - brief `docs/plans/messaging-refactor-archive/release-3-gate/brief.md`;
  - two designs under opposite constraints, both as `reviewer` agents on Opus high: `design-OutboxDeep.md` (one class) and `design-OutboxLedger.md` (a synchronous ledger under an async outbox);
  - two Opus reviews (`review-rules.md`, `review-code.md`), then a round-2 check of the synthesis (`review2-*.md`). No blocker, all must-fixes applied.
- **Synthesis:** `docs/plans/2026-12-20-messaging-refactor-release3-design.md`.
  - **2.3-1 `StoredRecords`:** the stateless record writer and reader, plus `messageTypeOfWire`.
  - **2.3-2 `MessageOutbox`:** all 19 send fields, `_mediaCrypto`, the chat override and `_tempIdSeq` as a timeline instance counter. It also takes withdraw, restore, the friend end and the F1 promotion, because those flows write the send guards.
  - **Targets:** S 43 → 21, L 10,471 → ≈ 7,900 (≤ 8,200), W 8, M 13, P 120.
- **Owner form:** program §2.1 items 35 and 36.
  - "Small 'save a message' step first" and "Yes, start step 1" (item 35).
  - #329 stays with the phase-4 decision (item 36), confirmed in chat after a plain explanation of the impact and three timings (item 37: "do as recomended"; no rollback counter is built).
  - The plan's §3 step 2.3 rows were rewritten; handbook §7 items 10-11 and its design-gate line were updated.
- **#329 study:** `docs/research/2026-12-web-storage-durability.md` (+ README row).
  - **Cause:** Chrome commits localStorage at least 5 s after the first change, and rate limits stretch that to minutes.
  - **Proper fix:** move the web E2E keyspace to IndexedDB, with writes that resolve on `complete`, behind a fence release. It lives inside the frozen layer.
  - Nothing proper exists outside that layer.
- Out-of-repo: none changed. The staging stack is still running (up 24 h at session start). `dzwonek-postgres` belongs to another project.

## Key files
- New: `docs/plans/2026-12-20-messaging-refactor-release3-design.md`, `docs/plans/messaging-refactor-archive/release-3-gate/*` (brief, 2 designs, 4 reviews), `docs/research/2026-12-web-storage-durability.md`.
- Edited:
  - `docs/plans/2026-12-15-messaging-refactor-program.md` §2.1 items 35-37, §10 row 12 (new) and the note under §10 (row 11's study);
  - `docs/plans/2026-12-15-messaging-refactor-plan.md` §3 step 2.3;
  - `docs/plans/2026-12-15-messaging-refactor-lead-handbook.md` §7;
  - `docs/plans/messaging-refactor-archive/README.md`, `docs/research/README.md`, `docs/agents/traps.md`.
- Read only (load-bearing): the send part files (`messaging_provider.{send,box_pump,box_send,box_resend,box_media_send,box_local_rows,actions}.dart`), `scripts/messaging-fields.json`, `scripts/messaging-mutants.mjs`.

## Verification
- CI: docs only, no code commit this session. The last code commit `409e7174` had 13/13 success on master (re-checked this session). `9cc9f585` showed CodeQL + gitleaks only (docs-only, expected).
- `node scripts/messaging-metrics.mjs` on `9cc9f585`: L 10,471, S 43, W 9, M 11, P 120, notify sites 61.
- Model check: all 4 design and review agents ran `anthropic/claude-opus-5-5:high`, per their result headers. The #329 research `task` ran on **sonnet-low** although `task:high` was written, so the lead re-opened every code citation and every browser-source citation of the study: all match (list in the study's header, "Checked by the lead").
- Blind quiz: 12/12 from repo files (Opus `reviewer`, working tree only). The one confirmed gap was fixed: plan risk row 5 and the step-2.3 stop line still named 2.3-1 as the outbox PR.
- No app code changed, so nothing was driven on a device (docs-only exemption).

## Notes for next session
- **Next action:** PR 2.3-1 `StoredRecords`, design §2, three commits (handbook §2, the 2.1-3 function pattern), in worktree `../fireplace-msg-2.3-1`.
  - Before any edit, count every mutant `find` near the renamed sites (M04, M05, M07, `messaging-mutants.mjs:145-170`).
  - C01-C06 must all be killed in commit 2; no ledger fault covers the record writer today.
  - In the same PR, update the `modules` description in `scripts/messaging-fields.json` and plan §4's M rule: "moved state, wiring or stateless logic".
  - Use the CORRECTED call-site list (design §2, from `review2-code.md`): about 33 shell sites, `messageTypeOfWire` moves in this PR, `ChatDirectory.chat(id)` lands here, `ownDeviceId` stays behind an `isWired` guard.
  - Its device drive covers BOTH directions (design §5): received text, photo, voice, edit, delete, reaction; a sent row after reopen and restart; a countdown after restart; the chat list's last message after restart.
  - Each PR merges only on the owner's OK after its drive (item 35); the release only after the full device script.
- **After that:** PR 2.3-2 `MessageOutbox` (design §3-§4). It needs a `@visibleForTesting` state snapshot and fill seam for the LR table. Re-point R01-R03/O06 (they no longer compile once the field leaves), the `inReconnect` helper (`:119`), `RECONNECT_END`, U03 and U04. Delete the `survives` notes of R03 and O05.
- **Owner-owed:**
  - reopen the PWA on 0.2.131;
  - a copy of the backup passphrase;
  - whether the Xiaomi goes back to his own account.
- **#329** waits for the phase-4 gate. The study's four questions are in its §8.
- **NOT verified:**
  - the update prompt on a phone still on 0.2.120;
  - Web Push on web;
  - the iPhone;
  - Samsung steps 2, 7, 10, 11 and 13-15;
  - from the study: whether an iOS swipe-away loses data; power-loss durability.
- **Suspected defect, filed this session as program §10 row 12 (the in-flight window):** a send whose record is unproven can be restored as failed and waiting while the pump writes the `q` flag (`box_send.dart:320-322` frees in-flight before `box_pump.dart:289-302`). [INFERENCE], NOT driven. PR 2.3-2 pins today's answer, behaviour unchanged; a fix is a separate bug-fix PR on the owner's word.
- **#329 (program §10 row 11):** the owner kept it for the phase-4 gate twice (items 36, 37: "do as recomended"). Do not build a fix or the rollback counter (study §6) without his new word. The study's four owner questions (§8) are asked at the phase-4 gate.
- **Owner style:** verdict first, plain words, numbers; one short form with the recommended answer preselected; record his words verbatim in program §2.1 the same day.
- **Machine state:** the staging stack (`fireplace-staging-*`, port 3100) is up 26 h (which build it serves was not checked). A parallel session works on emoji in worktree `../fireplace-emoji` (services `emoji-*`): not ours, leave it alone. Phones: both free at the last check, but ask first.
- **Recipes:** run `flutter` through `powershell -NoProfile -Command "flutter …"` (bash shim CRLF); a fresh worktree needs `flutter pub get` before `dart analyze`; run the commit-2 ledger in a detached worktree (handbook §2).
- **Transcript:** `read session://01a29164-b775-76d1-93d4-459d08d7803c` (this PC only).
- **Traps:** `task` helpers still finish on sonnet-low despite a `task:high` write (third time). Use `reviewer` agents for read-only design and review work.

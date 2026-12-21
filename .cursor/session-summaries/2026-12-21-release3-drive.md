# Release 3 shipped as web 0.2.133, then its bug fixes as 0.2.134: B2's reset bug (#379), kept copies after a purge (#380), a stuck pending DAK (#384)

**Date:** 2026-12-21 · **Version:** 0.2.132 → 0.2.133 → 0.2.134 (web) · **Tiers deployed:** web

## What was done
- Release-3 review and drive (owner item 43, "Samsung first, drive the calm hold"): record `docs/plans/messaging-refactor-archive/release-3/drive.md`. Three Opus reviewers on `b902ad52...93f3bce1`: no drift. Samsung, then `umbra_drive` and web: rollback (old over new) and upgrade, script steps 1-19 vs the baseline: no difference.
- Calm hold and unfriend driven on new AND old build: same behaviour; two pre-existing defects filed as #380 (kept copies survive unfriend/clear, the discarded row comes back red) and #381 (half-friendship), program §10 rows 13-14.
- B2's failed invite diagnosed as a product bug (reset re-enrol emitted before `socketReady`); PR #379 built (test first), two Opus rounds ("No HARD findings."), driven on staging (PASS), rebased, ledger F541-F543 KILLED, CI 15/15 on `ddbda7e0`. NOT merged.
- Released: `aa7ea326` "release: 0.2.133" (pubspec, program §8 row + rollback, §2.1 item 44); `deploy-web.ps1`.
- Fit study (owner: "research"): #379 safe mid-refactor; #380 fix now; #381 design, build in step 2.5; #383 to phase 3's gate; #384 small PR now. Recorded in the drive record. Issues #383 and #384 filed.
- After the owner's "yes do all 4" (item 45) and "merge both / release now" (item 46): #379 squash `0fe7b5ef`; #386 (#380: `MessageOutbox.dropKeptOfChats` from `_purgeConversationsLocally`, running sends registered via `sendStarted`/`sendEnded`, mutants Y01-Y09, 4 review rounds) squash `9727ea9a`; #385 (#384: `DakStore.promotePendingNamed`, the one owner for both the controller's verified list and the reset pass, engine re-armed; 2 rounds) squash `e96caa5a`; released `ca30e7a9` "release: 0.2.134". #381 → step 2.5, #383 → phase-3 gate (labels and comments on the issues).
- Docs: release-3 Standards HARD (`traps.md:90` stale pointer) and stale lines in `docs/architecture/messaging.md`, program §6 headlines; handbook §5 and §7.
- Out of repo: the backup passphrase copied off the VM to `C:\Users\olek2\umbra-backup-passphrase.txt` on the owner's "do it for me" (hash equal, today's backups decrypt). Docker Desktop died twice; staging restarted with `docker start` and left UP. Emulator `umbra_drive` left running; web servers on :8301-:8304, :8311, :8312 left running; worktrees `../fireplace-rel3-old`, `../fireplace-rel3-new`, `../fireplace-fix-reenroll` kept.

## Key files
- Edited: `frontend/pubspec.yaml`, `docs/plans/2026-12-15-messaging-refactor-program.md`, `…-lead-handbook.md`, `docs/architecture/messaging.md`, `docs/agents/traps.md`, `.cursor/session-summaries/LATEST.md`.
- New: `docs/plans/messaging-refactor-archive/release-3/drive.md`; gitignored `.planning/messaging-refactor/rel3-build.ps1`, `rel3-web-only.ps1`, `rel3/adbh.py`, `rel3/runs.py`, `drive-rel3-accounts.json`, `drive-379-accounts.json`, `drive-379/`.
- PR branch `fix/reset-reenroll-after-ready` (#379).

## Verification
- CI: 15/15 success on `aa7ea326` (release 3). 14/14 `ci.yml` + analyze on `ca30e7a9` (0.2.134) and on `e96caa5a`. PR heads: #379 `ddbda7e0`, #386 `2c5425dd`, #385 `383568134` all 15/15.
- Smoke 0.2.134: PASSED (bundle contains `ca30e7a9`). Prod log watch 11 min: 0 error lines, 0 lines in total (quiet backend).
- Fix drives (staging web, no phone: both busy): #379 reset → invite in 19 s; #385 reset → link a second device → revoke → invite; #386 calm-hold unfriend → re-created chat empty, clear chat with a red row → nothing after reload, final head text/video/GIF once each; 0.2.134 bundle upgraded in place: text both ways, an offline send flushed once.
- Smoke 0.2.133: `post-deploy-smoke.mjs` PASSED (bundle contains `aa7ea326`, `/version.json` 0.2.133). Prod log watch 11 min: 0 error/exception lines, and 0 lines in total (a quiet backend, not proof of traffic).
- `messaging-metrics.mjs`: S 21, W 8, M 13, P 120, L 7,815 (= baseline).
- Driven: Samsung debug 22138 (old) → 22139 (new), emulator 24138 → 24139; web new on :8311/:8312/:8303, old on :8302-:8304. Steps 8 and 9 ×3 on the Samsung, step 10 ×3 on web.
- NOT verified: step 13 (web `bla1216` not on this profile); emulator → Samsung media; Web Push; the Xiaomi; iPhone; "Ponów" on a resurrected #381 row; #380's clear-chat path ([INFERENCE] from code).
- Blind quiz (Opus helper, repo files only): 12/12 answered with a file citation; its injected context held CLAUDE.md and a stale memory summary, none of the answers.

## Notes for next session
- Next action: step 2.4 of the plan (`docs/plans/2026-12-15-messaging-refactor-plan.md` §3), its design/brief first, per handbook §2. Phones are busy: ask the owner (or the Claude Code agent on them) before touching either.
- Owner-owed: the APK after release 3 (he said "ask me again when it is ready", Xiaomi); the passphrase into a password manager; the Xiaomi's account (he will do it).
- Recipes: `release-3/drive.md` § Recipes learnt here; the build scripts take `-Tree -Label -Build`.
- Transcript: this OMP session (`session://`, 2026-12-21 release 3). It holds the Samsung PIN: point to it, never paste.
- Traps (also in `traps.md`): Docker Desktop as a deadline job; a missed `pkill`; the Android list reorders after a relaunch; build numbers now 22139 / 24139.

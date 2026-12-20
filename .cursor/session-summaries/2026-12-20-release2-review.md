# Release-2 review passed on web + emulator: no drift, no difference from the baseline; #370 merged, #371 filed

**Date:** 2026-12-20 · **Version:** unchanged (web 0.2.130 / `74eb874a`, backend 0.2.128 / `39e4116c`) · **Tiers deployed:** none

## What was done
- Session start: the baton was fresh; handbook §0 check 8/8 from the files (after an advisory, read the E2E traps group whole and the baseline's "Not covered" list).
- Owner: the photo/receipt box-ready gap does not fit the refactor phases (a delay, not a loss; one event changes retry timing, so it cannot ride a structural PR) → filed as **#371** (`needs-triage`), no program §10 row, no plan line (program §2.1 item 31).
- **#370 squash-merged as `293e806f`**; worktrees `../fireplace-msg-2.2-3` and `-c2` removed.
- **Code review** of `74eb874a...94ba4468` by three Opus `reviewer` agents (behaviour, spec, standards): no behaviour drift, spec met (S 43, L 10,471), one P2 (four reset call sites without a deletion mutant), P3 comments/smells. Full report: `docs/plans/messaging-refactor-archive/release-2/drive.md`.
- Doc drift fixed: `docs/architecture/messaging.md` (18 `BoxSession` callbacks, 16 of them provider methods; the profile fields now in `BoxProfileSync`), plan §4 baseline (17 → 18).
- **Device drive** on staging: the upgrade drive (old `74eb874a` → new `94ba4468`, web and `umbra_drive` debug 20134 → 20135) and script steps 1-19, plus the release's own E19m/n/o probes. B was a second web origin (the Samsung is busy).
- Out-of-repo: `../fireplace-rel2-new` (detached `94ba4468`) kept, holding the debug APK 20135 for the owed Samsung part; `../fireplace-rel2-old` deleted; emulator stopped, reverse rules removed; staging left running; web servers stopped; `.planning/release2-review/` (build script, progress, diag copies; gitignored).

## Key files
- New: `docs/plans/messaging-refactor-archive/release-2/drive.md`.
- Edited: `docs/architecture/messaging.md`, `docs/plans/2026-12-15-messaging-refactor-plan.md`, `…-program.md` (§2.1 item 31), `…-lead-handbook.md` (§7 items 8-10), `docs/agents/traps.md`.
- Read only (load-bearing): `messaging_provider.dart:383` `onReady`, `messaging_provider.box_friend_read.dart:553` `onBoxReady`, `box_session_queues.dart:32`, `box_session_connection.dart:160` `onEachReady`.

## Verification
- CI: 13/13 success on `293e806f` (the merge); later commits on master are docs-only.
- Reviewers re-ran `node scripts/messaging-metrics.mjs` (L 10,471, S 43, W 9, M 11, P 120), `--check`, `verify-messaging-direction.mjs`: pass; 245 mutant anchors match once (mutants not run: no code changed).
- Upgrade drive: footer `0.2.130 · rel2-94ba4468`; unread kept; a swallowed web row and an offline-cold-start A2 row stayed red across the upgrade and went once on "Ponów"; no re-login on A2, `firstInstallTime` kept; old history and media intact.
- Script steps 1-17 and 19: no difference from the baseline / release 1 (row by row in the record). Diag: 0 failures and 0 of the five markers on web A, C, d210a and A2.
- E19m + E19n: an unanswered pin stood on A, went 2.0 s after a box-only reconnect, C showed it. E19o: an unanswered delete for everyone stayed on A and C, snackbar at ~16 s.
- Blind quiz: 10/10 from repo files (Opus `reviewer` helper, working tree only); release 1's record says nothing about M (expected, not a gap).
- NOT verified: the Samsung (B on Android), Web Push on web, iPhone, the Xiaomi, a linked sibling for the photo, the sign-out reset's effect, step 20 (deploy only).

## Notes for next session
- Next action: ask the owner for the release-2 GO with the review result; his options: release web 0.2.131 now, or run the Samsung part first (debug APK 20135 in `../fireplace-rel2-new`, needs his PIN). Then the APK of program §2.1 item 9, gated by his smoke on the Xiaomi.
- Owner-owed: the GO; the Samsung part before or after; whether the P2 test gap (deletion mutants + shell tests for `SignalReset.disconnect/dispose`, `SendReset.dispose` on the ladder and ActionSender) is a test-only PR before 2.3 (not a release, item 5) or folded into 2.3; the APK after release 2 still stands (item 9). Standing: PWA reopen on 0.2.130; backup passphrase copy.
- Release-form notes from the spec review: M 11 does not mean eleven finished modules (three still lean on the shell, accepted by item 25); the release holds six merged PRs (three bug fixes).
- Recipes: the record's § Recipes (swallow hook for a never-sent row, 3 s hold-to-clear, in-place web upgrade, A2 diag via `Get-Clipboard`). Build script: `.planning/release2-review/build.ps1` (gitignored; args `-Tree 'C:/…' -Label -BuildNumber`).
- Traps (also in `docs/agents/traps.md`): `page.close()` under CDP offline still delivers held frames; headless hold-to-clear needs ~3 s; `$ErrorActionPreference='Stop'` breaks flutter builds in PowerShell; `umbra_drive` now holds 20135.

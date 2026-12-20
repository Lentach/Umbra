# Messaging refactor release 2 live as web 0.2.131 with the F5 fixes; APK 0.2.131 signed, waiting for the Xiaomi smoke

**Date:** 2026-12-20 · **Version:** 0.2.130 → 0.2.131 · **Tiers deployed:** web

## What was done
- Session start: the baton was fresh; handbook §0 check 8/8 from the files (the E2E traps group and the baseline's "Not covered" list read whole after an advisory).
- Owner: the photo/receipt box-ready gap is a delay, not a loss, and cannot ride a structural PR → **#371** (`needs-triage`), outside the phases (program §2.1 item 31). **#370 merged as `293e806f`.**
- **Release-2 review** of `74eb874a...94ba4468`: three Opus `reviewer` agents (no drift; spec met, S 43, L 10,471; one P2: four reset call sites without a deletion mutant). Device drive on staging: the upgrade drive (web + `umbra_drive` debug 20134 → 20135) and script steps 1-19, plus E19m/n/o probes; a second web origin played B. Record: `docs/plans/messaging-refactor-archive/release-2/drive.md`.
- **Owner GO** (form, item 32): release now and skip the Samsung; a tests-only PR for the P2 before the next step; the APK stands, gated by his Xiaomi smoke. Chat: "both phones are cureently busy ask for them".
- **Released web 0.2.131** (`ccda92c1` bump + §8 release row; deployed HEAD `9d34ea19`, which adds two docs commits of another session): backup `20261220T010818Z` offsite 3/3, `deploy-web.ps1`, smoke, 10-minute log watch.
- **APK:** tag `v0.2.131` on `9d34ea19` → `release-apk.yml` (both jobs success, assets by `github-actions[bot]`) → `sign-ci-apk.ps1 -Tag v0.2.131 -PublishChecksum` on the PC. NOT copied to `~/fireplace/apk/`, `/version` android block unchanged.
- **PR #372** (tests-only, branch `test/reset-call-site-mutants`): `messaging_shell_reset_calls_test.dart` (+5, CLAUDE.md 4887), mutants X01-X06, handbook §3 ids. Built by a helper that ran on sonnet-low despite `task:high`; the lead read the tests and re-ran them and the mutants.
- Out-of-repo: worktree `../fireplace-msg-reset-tests` (PR #372) and `../fireplace-rel2-new` (debug APK 20135 for a later Samsung drive) kept; `../fireplace-rel2-old` deleted; emulator stopped; staging left running; `dist/apk/umbra-0.2.131.apk(.sha256)` on the PC; `.planning/release2-review/` (build/deploy/sign logs, diag copies).

## Key files
- New: `docs/plans/messaging-refactor-archive/release-2/drive.md`.
- Edited: `frontend/pubspec.yaml` (0.2.131), program doc (§2.1 items 31-32, §8 row), handbook §7, plan §4, `docs/architecture/messaging.md`, `docs/agents/traps.md`.
- Read only (load-bearing): `messaging_provider.dart` `onReady` / `onDisconnect` / `dispose`, `box_session_queues.dart:32`, `box_session_connection.dart:160`.

## Verification
- CI: 13/13 success on `9d34ea19` (covers the release commit `ccda92c1`, whose own run was cancelled by that push); `293e806f` 13/13. Release APK run `50563883343`: both jobs success. PR #372: see its check-runs.
- Prod: smoke PASSED (bundle contains `9d34ea19`, `/version.json` 0.2.131, backend 0.2.128 / `39e4116c` unchanged, app boot); 10-minute log watch 01:14:29-01:24:30Z: 0 lines, 0 errors.
- APK: signed `c17f423ab027…` (53,851,986 bytes), unsigned CI `84974702255e…`; "signed APK = unsigned + signature, byte for byte"; 18/18 64-bit libs 16KB-aligned.
- PR #372: lead re-run of the new file 5/5 passed; `--pr reset-tests` X01-X06 KILLED; metrics `--check`, direction check OK.
- Drive (release-2 record): upgrade drive and steps 1-19 match the baseline; diag 0 failures on web A, C, d210a, A2. Blind quiz 10/10 from repo files.
- NOT verified: the Samsung (skipped by the owner), the APK on any device, Web Push on web, iPhone, the owner's phones on 0.2.131, a linked sibling for the photo.

## Notes for next session
- Next action: when the owner frees the Xiaomi, run the device smoke on `dist/apk/umbra-0.2.131.apk` over its 0.2.120 (`android-release.md` § Device smoke checklist; install -r, never uninstall); on pass copy the APK and its `.sha256` to `~/fireplace/apk/`, `sha256sum -c`, set `ANDROID_APK_VERSION_CODE=20131` / `_NAME=0.2.131` / `_URL` in `~/fireplace/.env`, `./deploy-backend.sh` (backend code unchanged since `39e4116c`; it will report 0.2.131), verify `/version`.
- Also owed: the owner's merge OK for #372 after its CI; then step 2.3 (the outbox go / no-go gate, handbook §7 item 10).
- Phones: ASK before touching the Samsung or the Xiaomi (owner 2026-12-20). The Samsung part of release 2 was skipped, not owed.
- Owner-owed standing: PWA reopen on 0.2.131; backup passphrase copy.
- Recipes: release-2 record § Recipes; `.planning/release2-review/build.ps1` (`-Tree 'C:/…' -Label -BuildNumber`).
- Traps (in `docs/agents/traps.md`): `page.close()` under CDP offline still delivers held frames; headless hold-to-clear needs ~3 s; `$ErrorActionPreference='Stop'` breaks flutter builds; `umbra_drive` holds 20135; a `task:high` helper again ran on sonnet-low.

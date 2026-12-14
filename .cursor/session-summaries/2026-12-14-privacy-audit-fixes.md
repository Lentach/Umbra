# Privacy audit fixes in PR #346; deps PR #345 merged; per-account voice cache on master

**Date:** 2026-12-14 · **Version:** unchanged (0.2.126) · **Tiers deployed:** none

## What was done
- On master:
  - `fcf0b1f3` and `b442224c`: agent docs and the box metadata audit write-up.
  - `70d6a830`: per-account voice cache; account delete wipes audio, media copies and the diag log.
  - `d19ee23b` = PR #345: in-range deps, glob override for #204, skeletonizer 3, argon2 PHC order tests.
- PR #346 (`fix/privacy-audit-2026-12`, 5 commits) carries the owner-approved fixes:
  - **(b)** `EncryptionProvider.onSessionRebuildNeeded` ignores box-made friends.
  - **(e)** `tearDownGoneAccount`, `ConnectionBox.abandonRetire` and the `AuthGate` `_leavingGoneAccount` hold.
  - **(d)+(f)** `box-time.ts`, `box_msgs.seq`, `UnknownSidBudget`, migration 0034.
  - **Contact backup:** `stampDay` (migration 0035) and the 0–6 h client jitter with a persisted due time.
  - **F10:** delete-for-me clears quotes.
  - **(g)** `logout_dialog.dart` (web opt-in erase) and the passcode copy.
  - **(a)** policy retention ranges.
  - The honey PL text.
- Final review (agent `FinalPrivacyReview`) found 0 must-fix items. Both should-fix bugs and all doc fixes/nits are fixed in the PR:
  - A late wipe could reset a sign-in made during the window; sign-in now waits for the wipe.
  - A timed-out retire could write `boxgone_v1` after the wipe; it is now abandoned first.
- Out of repo:
  - Samsung `R8YW3175YJY` now runs a 0.2.126 debug APK (`BASE_URL=http://localhost:3100`) over 0.2.111, same debug key, no uninstall; it is signed in as staging `sbob1412rive1x6`.
  - The staging stack was taken down at the end.
  - The `fireplace-deps` worktree was removed.

## Key files
- Edited: `backend/src/box/box.service.ts`, `box-media.controller.ts`, `box-notifier.service.ts`, `backend/src/backup/contact-backup.service.ts`, `frontend/lib/main.dart`, `providers/connection/connection_provider.box.dart`, `providers/encryption_provider.dart`, `services/contacts/contact_backup_service.dart`, `screens/settings_screen.dart`, docs (METADATA, wire.md, e2e-invariants, threat model, policy EN/PL, decisions, traps, CLAUDE.md counts).
- New:
  - Backend: `backend/migrations/0034_box_coarse_timestamps.sql`, `0035_contact_backup_day_stamp.sql`, `backend/src/box/box-time.ts`, `box-unknown-sid-budget.ts`.
  - Frontend: `frontend/lib/utils/gone_account_teardown.dart`, `widgets/dialogs/logout_dialog.dart`.
  - Docs: `docs/plans/2026-12-14-box-connection-split.md`.

## Verification
- CI: green on `bfda7042` (PR #346 head): 14/14 check-runs succeeded. These include the backend tests, the four Flutter test legs, the frontend count verify (4658/1), the E2E wire harness, the isolated probes, the Web Lock probe and gitleaks. The APK build job is not part of a PR run.
- Backend:
  - jest: 57 suites, 939 tests (verify script OK).
  - `lint-ratchet.mjs`: PASS, 244 against a baseline of 250.
  - knip: clean.
  - tsc: clean.
  - box int-spec: 64/64 on Postgres 16, run via `BOX_IT_DATABASE_URL` on the staging db.
- Frontend:
  - `flutter analyze`: 0 errors, 0 warnings, 2460 infos (baseline).
  - dart ratchet: PASS.
  - `flutter test`: 4645 passed, 14 skipped locally (= 4658/1 on CI).
- Staging:
  - 0034 and 0035 applied on boot.
  - harness: 33 pass.
  - `box_roundtrip_test` with `BOX_PROBE=true`: pass.
- Mutants:
  - `abandonRetire` made a no-op → the provider test went red (a delete on a new socket).
  - The leaving-screen guard removed → `auth_gate_account_gone_test` went red.
  - The jitter "failed upload" test was red under its mutation (checked earlier).
- Live drives (Samsung debug APK + headless Chromium against staging):
  - Migrated rows correct.
  - Queued order kept by seq.
  - Photo delivered; media expiry at midnight, +15 d.
  - Dead-sid upload: 201, then GET 200.
  - F10 persists across a restart.
  - A forged rebuild was logged as `SESSION_REBUILD_IGNORED`.
  - Backup PUT delayed (+36 min web, +5.9 h phone); a past due time fired after reload.
  - An account deleted by API retired its 3 queues and wiped its keys, on the final build too.
  - Web logout: keep and erase both work.
  - Android logout is one tap.
  - Copy is correct.
  - After the rebase: web→Samsung messages arrive.
- NOT verified:
  - Web Push one-wake-per-message (headless has no push).
  - A pre-box friend's rebuild being honoured (unit only).
  - The sign-in hold on screen (retire < 0.8 s; widget test only).
  - iOS.
  - The Xiaomi release gate.
  - prod.

## Notes for next session
- Next action: the owner reviews and merges PR #346. Before any backend deploy, rehearse 0034 and 0035 on staging with a restored prod dump (`staging.ps1 restore`, with the owner's gpg consent). Both are one-way.
- Owner-owed decisions:
  - Accept or close the pre-box friend rebuild probe.
  - The 429-vs-201 difference while the open band is full (decision 65).
  - Whether to keep the delayed upload for changes made before the backup service is ready.
- Recipes:
  - Forge a socket event with `backend/node_modules/socket.io-client`: take the `flutter.jwt_token` from the tab's localStorage, wait 2 s after `connect` (the server sets `client.data.user` asynchronously), then emit.
  - Simulate "deleted elsewhere" with `DELETE /users/account {password}` using the device's token.
- Traps: Chromium portrait viewport; Samsung logcat silent (use the in-app diag log); `staging.ps1` via `-File`. All are in `docs/agents/traps.md` (Tests group).

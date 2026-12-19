# F4 fixed and live as web 0.2.130: the primary writes the owed contact backup before staging a link

**Date:** 2026-12-19 · **Version:** web 0.2.129 → 0.2.130 (`74eb874a`); backend unchanged 0.2.128 `39e4116c` · **Tiers deployed:** web

## What was done
- F4 (found in the release-1 untested-surfaces drive, since 0.2.128 / #346): a device linked within the random 0-6 h contact-backup upload delay restored a backup without the newest friend. Fixed test-first in PR #362, two-axis reviewed, squash-merged as `955d6baf` on the owner's "merge and deploy", released as `74eb874a`.
- `ContactBackupService.flushOwedNow`: waits out a write already in flight, then writes an owed store-driven upload at once; a failure re-arms its due timer.
- `approvePrimary` awaits the ctor hook `flushContactBackup` (`Future<bool>`, ≤ 5 s) BEFORE `_stageProvisionDevice`; a refusal, error or timeout is logged `LINK_BACKUP_FLUSH_FAILED` and never holds the link; a cancel, dispose or NEW ceremony (keyed on the ceremony's ephemeral) stages nothing. Wired in `buildLinkCeremonyController`.
- `applyRestore` now logs `CONTACT_BACKUP_RESTORED {count, contacts}` for an empty restore too (the spec's second half).
- Privacy: the server sees the link at that moment anyway; a friend's PUT stays jittered (Spec reviewer agreed F2 is not weakened).
- Review (2 Opus reviewers): Standards found the in-flight-upload race (F4 again), the dropped bool, a test that could not fail and an "only once" half that could not fail; Spec found the missing restore marker and the silent refusal. All fixed in `f6ea85da` before the merge.
- Answered the owner: O1 waits for the reliability phase; the Xiaomi keeps both Umbra icons; no iPhone check from this PC; the Samsung was not needed after the first drive (another agent uses it).
- Out-of-repo: Docker Desktop had been closed for 28 h; restarted it and `docker start`ed the staging containers (`:3100`, `:5533`). Python static servers (8301/8302/8311/8312) and four headed Chrome windows (`.planning/qa-0129/chrome-f4{c,n,g,m}`) die with the session. Staging accounts `f4c1217`, `f4g1219` (`.planning/qa-0129/accounts-f4.txt`).

## Key files
- Edited: `frontend/lib/services/contacts/contact_backup_service.dart`, `frontend/lib/services/device_link/link_ceremony_controller.dart`, `link_ceremony_controller.primary.dart`, `frontend/lib/utils/account_lock_arming.dart`, `frontend/docs/e2e-invariants.md`, `CLAUDE.md` (count), `frontend/pubspec.yaml` (0.2.130).
- Tests: `test/services/contacts/contact_backup_service_test.dart` (3), `test/services/device_link/stage_waits_for_list_test.dart` (3).

## Verification
- CI: 14/14 on PR head `f6ea85da`; 13/13 success on master `74eb874a` before the deploy.
- Mutants, all killed: flush not awaited; `flushOwedNow` returns true without uploading; no re-arm after a failed flush; no wait for the write in flight; no new-ceremony guard. Two tests no bug could fail were deleted or trimmed (test bar).
- Local: full `flutter test` 4779 passed + 14 skipped (CI count 4786 → 4792); `dart-lint-ratchet` held; messaging direction + metrics OK.
- Drive 1 (staging, bundle `qa-f4`, desktop Chrome + Samsung debug app): `f4c1217` befriended `blb1216` (due ~5.1 h ahead); linking a fresh web device → PUT 200 at approve, new device GET 64 ms later, friend shown at once, its message reached the Samsung once.
- Drive 2 (staging, reviewed bundle `qa-f4b`, desktop only): `f4g1219` befriended `f4c1217` (due ~3.4 h ahead); link → PUT at approve +6 ms (200), new device GET +86 ms, friend shown at once, diag `CONTACT_BACKUP_RESTORED {count: 1, contacts: 1}` (and `{0, 0}` for the pre-link life), message reached `f4c1217` once.
- Prod: `deploy-web.ps1` exit 0, smoke PASSED (bundle contains `74eb874a`, `/version.json` 0.2.130); backend healthy, 0 error lines in 10 min of logs.
- NOT verified: Android primary approving a link; the flipped flow (both reach `approvePrimary`); iPhone; the owner's phones have not reopened 0.2.130.

## Notes for next session
- Next action: the release-2 design gate (design first, then a form for the owner, no code before his OK).
- Owner: fully close and reopen the PWA on his phones (never uninstall); footer should read `0.2.130 · 74eb874a`. Rollback = web 0.2.129 from `e507e404`, no DB change.
- O1 (own-list announce seals to a paused device) stays for the reliability phase; trap in `traps.md`.
- Drive recipe: `.planning/qa-0129/build-f4.ps1` builds a staging bundle; serve on a CORS-allowed port (8301-8304, 8311, 8312); headed `chrome.exe --user-data-dir --remote-debugging-port --app=` driven by `playwright-core` `connectOverCDP`; copy the link code through a hooked `navigator.clipboard.writeText`; read `flutter.contact_backup_due_<uid>` in localStorage to confirm the upload is owed before linking.
- Traps: CRLF `flutter` shim under bash; `playwright-core` lost on kernel restart; staging CORS includes 8312 (all in `traps.md`).

# F4 fixed in PR #362: the primary writes the owed contact backup before staging a link

**Date:** 2026-12-19 · **Version:** unchanged (prod web 0.2.129 `e507e404`, backend 0.2.128 `39e4116c`) · **Tiers deployed:** none

## What was done
- F4 (found in the release-1 untested-surfaces drive, since 0.2.128 / #346): a device linked within the random 0-6 h contact-backup upload delay restored a backup without the newest friend. Fixed test-first on branch `fix/f4-link-backup-flush`, PR #362 (`b6083a2d`), NOT merged.
- `ContactBackupService.flushOwedNow` (`contact_backup_service.dart`): writes an owed store-driven upload at once; a failed write re-arms its due timer, a success settles it.
- `LinkCeremonyPrimary.approvePrimary` awaits the new ctor hook `flushContactBackup` (≤ 5 s, `_kBackupFlushBudget`; an error or timeout is logged `LINK_BACKUP_FLUSH_FAILED` and never holds the link) BEFORE `_stageProvisionDevice`; a cancel, restart or dispose during the flush stages nothing. Wired in `buildLinkCeremonyController` (`account_lock_arming.dart`).
- Privacy: the server sees the link at that moment anyway, so the immediate PUT shows nothing the jitter hides. Doc: `frontend/docs/e2e-invariants.md` jitter bullet.
- Answered the owner: O1 waits for the reliability phase (box code is bug-only, one seal per own-list change); the Xiaomi keeps both Umbra icons; no iPhone check is possible from this PC.
- Out-of-repo: staging stack `:3100` still up; two `python -m http.server` (8311, 8312) serving `frontend/build/web-f4` die with the session; Chrome profiles `.planning/qa-0129/chrome-f4c`, `chrome-f4n` and account `f4c1217` (staging only) left; Samsung `adb reverse tcp:3100` set.

## Key files
- Edited: `frontend/lib/services/contacts/contact_backup_service.dart`, `frontend/lib/services/device_link/link_ceremony_controller.dart`, `link_ceremony_controller.primary.dart`, `frontend/lib/utils/account_lock_arming.dart`, `frontend/docs/e2e-invariants.md`, `CLAUDE.md` (count).
- Tests: `test/services/contacts/contact_backup_service_test.dart` (2), `test/services/device_link/stage_waits_for_list_test.dart` (3).

## Verification
- CI: 14/14 success on PR #362 head `b6083a2d`. Master CI unchanged (this handoff is docs-only).
- Red first: the controller test file failed to compile without the hook; tests went green after the fix.
- Mutants, all killed: flush not awaited (`unawaited(flush())`) → "hangs" + "cancel" tests; `flushOwedNow` returns true without uploading → "writes at once"; no re-arm after a failed flush → "failed flush keeps it owed". A "nothing owed sends nothing" test passed with its guard removed (uploadNow no-ops on the fingerprint) and was DELETED per the test bar.
- Local: full `flutter test` 4778 passed + 14 skipped (CI count 4786 → 4791, `CLAUDE.md` updated, CI count check green); `flutter analyze` + `dart-lint-ratchet` held at 2458; messaging direction + metrics OK.
- Device drive (staging, release bundle `qa-f4` on 8311/8312, headed desktop Chrome + the Samsung debug app): fresh primary `f4c1217` befriended `blb1216` (Samsung); `flutter.contact_backup_due_11` sat ~5.1 h ahead, server `rev` 2. Linked a fresh web device: `PUT /backup/contacts` at approve 19:00:52.0 → 200 at .039, new device `GET` at .103, `rev` 3, due cleared; the new device showed `blb1216` at once and its message "f4 from new device" reached the Samsung once.
- NOT verified: the Android primary approving a link (same Dart path, not driven); the flipped flow (primary shows the code) — it also ends in `approvePrimary`, not driven.

## Notes for next session
- Next action: owner OK to squash-merge PR #362; then it ships with the next web release (bump PATCH, `deploy-web.ps1`). Not urgent: F4 is from 0.2.128, and a later reload or the 0-6 h timer heals it.
- After that: release-2 design gate (design first, then a form for the owner, no code before his OK).
- Owner-owed: merge #362; the iPhone checklist (`.planning/qa-0129/iphone-checklist.md`) has no runner — no iPhone here.
- O1 (own-list announce seals to a paused device) stays for the reliability phase; trap in `traps.md`.
- Drive recipe: `.planning/qa-0129/build-f4.ps1` builds a staging bundle; serve on 8311/8312 (staging CORS); register in a headed `chrome.exe --user-data-dir --remote-debugging-port --app=`, driven by `playwright-core` `connectOverCDP`; copy the link code through a hooked `navigator.clipboard.writeText`.
- Traps: CRLF `flutter` shim under bash; `playwright-core` lost on kernel restart; staging CORS includes 8312 (all in `traps.md`).

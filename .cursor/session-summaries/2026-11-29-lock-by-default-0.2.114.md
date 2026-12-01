# 0.2.114 released: the account lock is on by default on Android and installed web, and the 12 words bring the key back

**Date:** 2026-11-29 · **Version:** 0.2.113 → 0.2.114 · **Tiers deployed:** both (backend first), plus the signed APK

## What was done
- `utils/account_lock_arming.dart` (`armAccountLock`, `enrolAfterBackup`, `keepWordsAndArm`): the ONE arming sequence (words confirmed, DAK, sealed copy confirmed stored, first publish, enrol), one in-flight latch, a status question before every enrolment. `isLockPlatform()` in `utils/web_display_mode.dart`.
- `conversations_screen.dart`: sign-up on a lock platform shows `RecoveryKeyScreen(mandatory: true)`; a plain tab keeps the deferrable offer. `screens/secure_account_screen.dart`: the postponable offer for existing accounts (7 days per tap, an agent number), "Mam swoje 12 słów" / "Daj mi nowe słowa".
- `providers/encryption/encryption_provider.keep_keys.dart` + `screens/keep_keys_words_screen.dart`: a new install of a NOT-locked account with a sealed copy asks for the words before minting, on every platform; the adopt is unsettled until the server's ack and holds the link Web Lock.
- Backend `key-bundles.service.ts` / `chat-key-exchange.service.ts`: a valid restore proof on a NOT-enrolled account skips the roster teardown (one-time pre-keys purged, ack `restored:true` only); enrolled restores unchanged; the enrolment is read twice.
- `recovery_key_screen.dart`: "Zapisz jako obraz" behind a warning (`SensitiveExport.kt`, MediaStore on API 29+, web download), "Pokaż słowa ponownie", sensitive clip + 60 s wipe (`RecoveryClipboardWipe`), a failure note that stays.
- Docs: `multi-device.md` (xci) and §6.2/§6.2.1 corrected (6 h / 1 h, no push); decisions 157-160; `wire.md`; `e2e-invariants.md`; traps; `AGENTS.md` + `skills-and-mcp.md` §4a (Maestro is installed and allowed for Android drives, owner).
- Out of repo: prod `.env` `ANDROID_APK_*` → 20114 (copy `.env.bak.pre-apk-0.2.114`); Xiaomi left with the signed 0.2.114, logged out, stay-awake off; compose projects `fp15` and `fp16` removed; folder `Desktop/fp16-lock` could not be deleted (held by a process), the worktree is unregistered.

## Key files
- Edited: the files above; `devices_screen.dart`, `link_ceremony_controller*.dart`, `encryption_service.dart`, `encryption_provider.dart`, `connection_provider.events.dart`, l10n ARB + generated, `CLAUDE.md` counts.
- New: `account_lock_arming.dart`, `secure_account_screen.dart`, `keep_keys_words_screen.dart`, `encryption_provider.keep_keys.dart`, `recovery_phrase_export.dart`, `recovery_phrase_picture.dart`, `recovery_clipboard_wipe.dart`, `widgets/recovery_words_field.dart`, `SensitiveExport.kt`.
- Read only (load-bearing): `reset-roster.service.ts`, `device-list.service.ts`, `identity-reset.service.ts`.
- Working files (gitignored): `.planning/keychange/` (`build-spec-lock.md`, `review-lock-1..3.md`, `scout-lock-item7.md`), drive rows L1-L15 in `.planning/cleanup/batches.md`.

## Verification
- CI: 13 rows success on `7712d1f0` (master), 15 with the tag's two release rows; PR #320 head `01e99c33` 15 success + release row skipped.
- Backend `npm test` 934 / 58 suites, knip clean, backend lint ratchet PASS. `flutter test` +4495 ~14 locally (no native webcrypto) = 4508 / 1 skipped in CI (count job green); analyze clean; Dart lint ratchet PASS at 2463.
- Reviews: 1 NOT OK (3 P1: second enrolment deleted the DAK, confirm-step trap, clipboard never wiped in background), 2 NOT OK (2 P2 in the restore: reconnect, app kill), 3 RELEASE OK (4 P3, fixed after it; that last fix commit `61629949` and the failure note were not reviewed again).
- Driven locally (Xiaomi API 30 debug APK, Chrome `--app` window, plain tab): sign-up locked on phone and installed web, plain tab not locked; picture on phone and web; existing account upgraded; keep-keys in a tab (stays unlocked) and installed (ends locked, words once); reset started and cancelled; a wiped phone restored with the words: no key-change line for the web friend and a message written while it was wiped arrived (the 0.2.113 re-send, first time on a device); failed save with the backend stopped.
- Driven on prod: plain-tab sign-up with words, storage cleared, words typed: same identity, log `enrolled=false teardown=false`; the same account in an installed window: "Mam swoje 12 słów", wrong word refused, right words locked it; signed 0.2.114 over signed 0.2.113 on the Xiaomi: offer shown, "Później" line, keep-my-words locked it, Devices shows the primary, picture saved. Smoke PASSED after each deploy. Throwaways deleted in-app; users 31, DAK rows 2, recovery rows 7 (as before).
- Copy button driven on the Xiaomi on 2026-12-01 (paste into the Settings search field with `input keyevent 279`, read with `adbui ls`): pasted at once = the 12 words; app kept in front, after 60 s = empty; app left in the background, after 90 s = STILL the words; after one return to the app = empty. So the wipe is foreground-only (`RecoveryClipboardWipe` defers to the next resume). AOSP `ClipboardService.clipboardAccessAllowed`: "Writing is allowed without focus", reads are not, so a background wipe is possible but blind. Throwaway deleted, users 31.
- NOT verified: the sensitive mark on the phone; a connection lost during the enrolment then Retry on a device (tests only); Android 13+; a second phone; iOS; two tabs during a restore; a new client against an old server; picture on Android 9 and older.

## Notes for next session
- Next action: none decided by the owner. Candidates: the audit close-out (BOX-02, A3-SVC-C-1, `findings.md:367,369`, P1 count, `metrics.md`, 9 P2 test gaps, owner sign-off), Release B (avatar file deletion) on or after 2026-12-08, the carried backlog below.
- Owner-owed: blind background wipe of the copied words or leave as built (decision 160); whether "7 days" for the lock offer and "60 s" for the clipboard are the numbers he wants.
- Prod after this release: accounts are locked only as people sign up or accept the offer; the 29 not-locked accounts see "Zabezpiecz konto" at their next start on Android or the installed web app.
- Known limits shipped: the reset screen says "za 5 godzin" at the start of a 6 h wait (rounding, older than this release); on a lock platform a lost device WITHOUT the words waits 6 h and gets new keys; password + words adopt a not-locked account with no key-change line (decision 158).
- Carried backlog: web composer takes no text after a key-change line is tapped until reload; G6; diag "Copy" on web; "connect again"; forged red bar exposure; `_clearBoxQuotes`; `stageAccountIdentity` race; R12Screens N7; R12Messages N4; R11Svc S3/N1; UI-13; UI-17; invite card taps; raw `unknown_stage`; privacy-policy drafts; licence lawyer; key-warning toggle subtitle.
- Recipes: an installed-mode web window is `chrome --app=<url>` on the CDP profile, attached with `browser.open({target:'<url>'})` (`display-mode: standalone` true); on the Xiaomi `adb reverse --remove` does NOT cut a live socket; `input keyevent 279` does not paste into a Flutter field.
- Traps: three lines in `docs/agents/traps.md` name this file.

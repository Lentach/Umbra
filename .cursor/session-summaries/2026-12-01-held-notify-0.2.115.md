# 0.2.115 released: a held message announces itself; copied words are also cleared blind in the background (Android)

**Date:** 2026-12-01 · **Version:** 0.2.114 → 0.2.115 · **Tiers deployed:** both (frontend-only change; backend redeployed for the version and the APK channel), plus the signed APK

## What was done
- Owner's start: "when someone's keys change I must confirm to send; rethink it". Brainstormed, then driven on prod 0.2.114: a message held for a key change raised NO card, sound or badge while the app process was alive (a dead process got the generic FCM card). Owner: "the tap can stay but the user must be notified" (decision 161). The automatic key take-over was NOT chosen; 152/153 stand.
- `messaging_provider.box.dart` `_announceHeld` (calm and red hold): stale check, `ConversationsProvider.noteHeldArrival` (RAM row time/order), `ContactStore.claimHeldAnnouncement` (journal row mark `BoxInboxEntry.heldAnnounced`, JSON `held`), then `revealChat`, card, unread mark, web card, in-view sound. Once per frame across re-offers and restarts. `conversation_tile.dart` / `conversations_screen.dart` show the held arrival time.
- Clipboard (decision 162, amends 160): `recovery_clipboard_wipe.dart` clears blind on Android when the 60 s timer fires while not resumed; `RecoveryClipboardWipeReceiver.kt` + manifest: one inexact alarm at 65 s; a blind clear never settles the words; a focused empty read after a blind attempt settles without a write.
- Docs: decisions 160 (corrected), 161, 162; `multi-device.md` (xcii); `e2e-invariants.md`; one trap; `CLAUDE.md` count 4548.
- Filed issue #322 (older defect): a deletion the server refuses after the password check has already told friends goodbye and retired the queues.
- Out of repo: prod `.env` `ANDROID_APK_*` → 20115 (copy `.env.bak.pre-apk-0.2.115`); Xiaomi left with the signed 0.2.115, logged out, stay-awake off; worktrees `fp17-notify`, `fp17-clip` and their branches removed.

## Key files
- Edited: the files above; `contact_store_inbox.dart`, `conversations_provider.dart`, `recovery_phrase_export.dart`, `SensitiveExport.kt`, `AndroidManifest.xml`, tests next to them.
- New: `RecoveryClipboardWipeReceiver.kt`, `test/utils/recovery_clipboard_wipe_test.dart`.
- Working files (gitignored): `.planning/keychange/` (`build-spec-0.2.115.md`, `scout-held-notify.md`, `review-115-1..3.md`, builder results), drive rows K1-K6 in `.planning/cleanup/batches.md`.

## Verification
- CI: PR #321 head `c77261ca` 15 success + release row skipped; master `4897f89a` 13 project rows success, 15 with the tag's two. One extra FAILED row on master is a Dependabot security-update job (`glob` in `/backend`), not a check of the code: the lead deployed with it and told the owner.
- `flutter test` +4533 ~14 locally before the last two tests (4548 / 1 skipped in CI, count job green); analyze clean; Dart lint ratchet at 2463.
- Reviews: 1 NOT OK (P2 hidden chat + 5 P3), 2 NOT OK (P2: words pending forever on stock Android + 2 doc P3), 3 RELEASE OK (2 P3). All fixed; the last comment/test commit was not reviewed.
- Driven before release (debug build against prod): Xiaomi MIUI 12.5: held frame with the app alive in the background = card in < 6 s, row time + badge + calm preview, no second card after a restart, in-view sound, tap releases; red hold announces too. Clipboard: Xiaomi keeps the words in the background (app-op `WRITE_CLIPBOARD: foreground`, `rejectTime`) and wipes at one return; stock emulator API 36: nothing pasted after 80 s, and after a foreign copy the app made no clipboard read.
- Driven live on prod 0.2.115: web receiver (badge, time, preview, tap) and the Xiaomi with signed 0.2.115 over signed 0.2.114 (card at the friend's login and at its message, tap releases). Smoke PASSED after each deploy; users 31.
- NOT verified: the web hidden-tab card for a held frame (tests only); the alarm backstop with a dead process; Android 12+ on a real phone; iOS; a roll back to 0.2.114 and forward.

## Notes for next session
- Next action: none set by the owner. Candidates: issue #322; the Dependabot `glob` advisory in `/backend`; audit close-out; Release B (avatar file deletion) on or after 2026-12-08; the carried backlog in `2026-11-29-lock-by-default-0.2.114.md`.
- Shipped limits the owner was told: a friend's new install sends its first frame at login, so the card can come before it writes and the badge can be one above the messages written; the held badge is lost at a restart; on MIUI the copied words stay until the app is reopened, and for good if the process died first; forged frames can raise the signals.
- Owner-owed: whether "7 days" (lock offer) and "60 s" (clipboard) stay (the form answer equalled the defaults; only the blind wipe was confirmed in chat); whether a failed Dependabot row should block a deploy.
- Side findings, not investigated: the Android card (id 0, tag `fireplace-message`) stays in the shade after the chat is opened; a debug build shows "Nowa wersja aplikacji. 0.2.114. Dostępna jest wersja 0.2.114"; a web row showed unread 1 after a reload for a message read in the open chat.
- Drive notes: the account delete is limited to 5 per hour per IP and a backend restart clears the count; `am kill <pkg>` gives a dead-but-wakeable process (never `force-stop`); read a notification by its `when=` in `dumpsys notification --noredact`; the Xiaomi sleeps despite `stayon usb` unless `screen_off_timeout` is raised; own emulator: `F:/Android/Sdk/emulator/emulator.exe -avd umbra_drive -port 5580 -no-window` (emulator-5570 belongs to another project).
- Traps: one line in `docs/agents/traps.md` names this file.

# The setup code reaches the page by IndexedDB too, and a failed setup rests across launches (0.2.124)

**Date:** 2026-12-08 · **Version:** 0.2.123 → 0.2.124 · **Tiers deployed:** web (backend stays `0.2.122 / 0a1e23e6`; APK stays 20120)

## What was done
- Owner after 0.2.123: "Notifications are on" at every app open, and messages arrive with no notification. His log (27 friends, enrolled, `PUSH_SW {version: 7}`): `BOX_NOTIFIER_NO_CODE` 30 s after launch; server: no webpush group of about 27 queues. So the push arrives (the card of decision 164) and the SW's `postMessage` never reaches the open page; `BoxNotifiers` kept its rest in RAM, so every launch challenged again. WHY the message is lost on that phone is not known.
- A first log he sent was another account's (2 friends, install 92 days old): it shows `BOX_ROUTES {friends: 2, routed: 1, owed: 1}` and `BOX_SIGNAL_DROPPED {why: no_route}`, likely the saraLee fault (whose phone it is was not confirmed; not investigated).
- `frontend/web/web-push-sw.js` (`SW_VERSION` 8): `handleNotifierChallenge` also writes `{code, at, endpoint, clients, visible}` to IndexedDB `fireplace-push`/`kv` `notifier-code` (`keepNotifierCode`); the write and the Apple card run side by side.
- `box_push_nids_web.dart` `takeKeptNotifierCode` (take = read + delete), `WebPushBridge.takeKeptBoxCode`, `PushBoxSource.keptCode` (only a code pushed to the target's own endpoint; logs `BOX_NOTIFIER_KEPT_CODE {pages, visible, ageS, ours}`).
- `box_notifiers.dart`: `BoxPushSource.keptCode`; a pass that has something owed takes the kept code first (as the late code) and looks again every `codePoll` (1 s) while it waits; a challenge with no code is stored (`boxntf_v1` `noCode {target, n, at}`) and the rest grows 15 min, 1 h, 4 h, 16 h, 24 h, checked before every challenge; a code that comes clears it. `BOX_NOTIFIER_NO_CODE` gains `n`.
- Decision 165 (amends 79's "in memory only" for the SW's copy; owner told and answered "ok"). PR #343, squash `91f07270`.

## Key files
- Edited: `frontend/web/web-push-sw.js`, `frontend/lib/services/box/box_notifiers.dart`, `box_push_nids_web.dart`, `frontend/lib/services/contacts/contact_store_notifiers.dart`, `push_box_source.dart`, `web_push_bridge_web.dart`, `web_push_bridge_stub.dart`, `frontend/test/services/box/box_notifiers_test.dart`, `backend/src/box/web-push-sw.spec.ts`, docs, `CLAUDE.md`, `pubspec.yaml`.
- Read only: `backend/src/box/box-notifier.service.ts`, `box.gateway.ts` `registerNotifier`, `box-push.transport.ts` (challenge push: TTL 600 s, urgency high).

## Verification
- CI: PR head `61192ddd` 15 success + 1 skipped; master `91f07270` 13 project rows success.
- Local: `box_notifiers_test.dart` 31 passed (+5), `web-push-sw.spec.ts` 35 passed (+2), `test/services/contacts` + `box` 626 passed before the review fixes; ratchet 2462; counts 4624 / 928.
- Review (independent): no P1; P2-1 (kept code taken and lost by a pass on a closed store) and P2-2 (an IndexedDB read with no end held the registrar) fixed, re-checked closed; N1, N3 fixed. Left: a miss caused by backgrounding grows the rest on FCM; the kept code survives a logout; a take that ends after the 3 s timeout still deletes the code. `.planning/keyloss/review-notifier-mailbox.md`.
- Staging drive (Chrome started by hand, real FCM subscription, an init script swallowing `box-notifier-challenge` to copy the iPhone fault): the push arrived, the page took the code from IndexedDB within 1 s, log `BOX_NOTIFIER_KEPT_CODE {pages: 1, visible: 0, ageS: 0, ours: true}` then `BOX_NOTIFIERS {registered: 2, owed: 2}`, 2 rows in staging `box_notifiers`. A stale code under another endpoint logged `ours: false` and was dropped.
- Prod: `deploy-web.ps1` smoke PASSED, `/version.json` `0.2.124 / 91f07270`, served SW 8. About 30 min later `box_notifiers` gained one `web.push.apple.com` group, token hash `2eab12`, 27 queues, all verified 2026-12-08 01:54:35Z, no `web push refused` line. Attributed to the owner's iPhone BY QUEUE COUNT only (his log: 27 friends; the table has no user and the server has no friend table to count other accounts by): a deduction.
- NOT verified: which road delivered that code (the kept copy or `postMessage`): his next log's `BOX_NOTIFIER_KEPT_CODE` line says, and that line is the evidence for decision 165; a message notification on his phone; that the card stopped; the growing rest in a browser (tests only); a `--platform chrome` test of `takeKeptNotifierCode` hung at "loading" on this PC and was dropped; Android.

## Notes for next session
- Next action: ask the owner whether a message notification arrives with the app closed and whether the card stopped; get his log for the `BOX_NOTIFIER_KEPT_CODE` line (`pages`/`visible` = what the SW saw; no such line with `BOX_NOTIFIERS {registered: 27}` = `postMessage` worked this time). NEVER a reinstall.
- Owner's standing wish (decision 91): no notification without a message. Still open: one card per successful setup on iPhone, and its English wording.
- saraLee: the first log above; a friend with no box route to the owner after his restore.
- Rig: push works only in a Chrome started by hand (`Start-Process chrome --remote-debugging-port=9334 --user-data-dir=%TEMP%\mix-m`), attached with `browser.open({app: 'http://127.0.0.1:9334'})`; build with `--dart-define=WEB_PUSH_VAPID_PUBLIC_KEY=<staging key>`; CDP `Browser.grantPermissions` with `clipboardReadWrite` in the list turned notifications to `denied` (reset, then grant `notifications` alone). Closing every page of a Chrome over `/json/close` ends that Chrome.
- Out of repo: worktree `Desktop/fp27-notify-park` (merged, with `backend/node_modules`); `%TEMP%\mix-push` profile.

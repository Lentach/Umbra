# The notifier setup push no longer costs an iPhone its notifications: post-and-close on Apple, refused queues remembered, late codes used (0.2.123)

**Date:** 2026-12-07 · **Version:** 0.2.122 → 0.2.123 · **Tiers deployed:** web (backend stays `0.2.122 / 0a1e23e6`; APK stays 20120)

## What was done
- Owner report after his reinstall + restore: no notifications, the red "Powiadomienia są wyłączone" line comes back after each tap; do83rman reports the same. Server: no `box_notifiers` group of about 27 queues verified on 12-07 (his restored device has 27 friends); his log shows `BOX_NOTIFIER_NO_CODE` twice.
- Cause, read in code and already recorded as decision 137's accepted cost: the `notifier_challenge` push posted nothing, Safari revokes a subscription after 3 such pushes and never resets the count; a restore, a reinstall or a tap on the red line challenges again; `BoxNotifiers` kept refused nids in RAM only, so a phone with a refused queue challenged at every launch and return to screen; a code later than the 30 s wait was dropped.
- `frontend/web/web-push-sw.js` `handleNotifierChallenge` (`SW_VERSION` 7): after handing the code to pages, an Apple endpoint posts a silent card (`notifier-setup`, "Umbra / Notifications are on") and closes it at once. Decision 164 (amends 137), owner OK in chat.
- `contact_store_notifiers.dart`: `boxntf_v1` gains `refused` (nid → ms), `notifierRefusedAt`, `markNotifiersRefused`; `BoxNotifiers` offers a refused nid again only after `refusedRest` (24 h).
- `box_notifiers.dart`: `start()` listens to `challengeCodes`; a code that arrives with no pass waiting is kept (`_late`, stamped with `_challenged`) and tried once before any new challenge; a resting target un-parks only when an owed queue was answered for; a rate-limited late try re-parks.
- PR #342, squash `ce0ba96d`. Docs: decision 164 row, `frontend/CLAUDE.md`, `docs/contracts/wire.md`, two amended trap lines, counts.
- Out of repo: staging stack UP on backend `913d7189`; service `notify-serve` on :8080 and two Chrome tabs (`$TEMP/mix-m`, `mix-j`) open; worktrees `Desktop/fp26-notify`, `fp25-search-order` (both merged, each with `backend/node_modules`); `/tmp/nw.sql` on the VM (a read-only query).

## Key files
- Edited: `frontend/web/web-push-sw.js`, `frontend/lib/services/box/box_notifiers.dart`, `frontend/lib/services/contacts/contact_store_notifiers.dart`, `frontend/lib/services/web_push_bridge_web.dart` (comment), `backend/src/box/web-push-sw.spec.ts`, `frontend/test/services/box/box_notifiers_test.dart`, docs, `CLAUDE.md`, `pubspec.yaml`.
- Read only (load-bearing): `push_box_source.dart`, `web_push_bridge_web.dart` (`boxToken`, `_refreshWorker`), `backend/src/box/box-notifier.service.ts`, `box.gateway.ts` `registerNotifier`, decisions 34, 39, 79, 96, 137.

## Verification
- CI: PR head `4288ca00` 15 success + 1 skipped; master `ce0ba96d` 13 project rows success, `Dependabot` row failed (alert #204, unchanged).
- Local: `box_notifiers_test.dart` 26 passed (+5), `web-push-sw.spec.ts` 33 passed (+1), `test/services/contacts` 165 passed; analyze clean on changed files; Dart ratchet 2462 (floor 2463); counts 4619 / 926.
- Review (independent): no P1; P2-1 (a rate-limited late try stranded the park) and P2-2 (an unsent late try un-parked and lost the code) fixed and re-checked closed; P3-1 narrowed, not gone: `_challenged` holds the LAST challenged target, so after two targets parked in a row a slow code of the first is used under the second. `.planning/keyloss/review-notifier.md`.
- Staging drive (web 0.2.123 build, backend 0.2.122): served `SW_VERSION` 7, mixme and mixjarek send and receive, no failure lines.
- Prod: `deploy-web.ps1` smoke PASSED, `/version.json` `0.2.123 / ce0ba96d`, served SW 7.
- NOT verified: anything on an iPhone (Safari's count with post-and-close, the card flash, the code reaching the page); the registration flow in a real browser (Chrome on the rig has no push permission; only unit tests ran it); Android (not built). No apple notifier group was verified on the server in the 20 min after the deploy: the owner had not yet retried.

## Notes for next session
- Next action: when the owner (bob208, device 22, 27 friends) reports he turned notifications on with footer `0.2.123 · ce0ba96d`, check `box_notifiers` for a webpush group of about 27 queues verified that minute (query: `.planning/keyloss/notifier-watch.log` header; group by `md5(token)`), and ask for his log if none (`PUSH_SW {version: 7}`, `BOX_NOTIFIER_NO_CODE`, `BOX_NOTIFIERS`).
- If it fails: NEVER a reinstall. Read the log first; next try an in-app unsubscribe + subscribe (a new endpoint). Open question: whether Safari's count is per subscription or per installed app.
- Still open from tonight: saraLee cannot send to the owner (her log is owed; guess: her app's lookup budget for him is spent, a restart of her app should clear it); the client half of the 0.2.122 lockout; the master-key plan; `searchUsers` 600 vs 300.
- Owner-owed: Dependabot #204; an APK (0.2.123 carries the `BoxNotifiers` changes for Android too); which notification wording to fix (the setup card and the message cards are English).
- Traps: the two amended lines in traps.md (Safari rule, decision 137/164) plus "never guess a reinstall" above.

# Messaging refactor release 1 live as web 0.2.129, with the F3 fix

**Date:** 2026-12-17 · **Version:** 0.2.128 → 0.2.129 · **Tiers deployed:** web

## What was done
- Release-1 review (program §4): three Opus `reviewer` agents (behaviour, spec, standards) over `f3b8722e^...06012c16`: no behaviour drift, all four plan rows met, no code-rule breach. Judgement items and doc fixes are in `docs/plans/messaging-refactor-archive/release-1/drive.md` § Code review (L is 11,411, not 11,412; plan row 2.1-1's `replaceAt` claim corrected).
- Device script §10 run 19/19 on staging (web A, Samsung B, emulator A2, new first-contact account) and compared row by row with the 0.2.128 baseline; upgrade drive 0.2.128 → 0.2.129 on web and Android. Record: `release-1/drive.md`.
- Found F3 (pre-existing on 0.2.128): an Android text sent during an offline cold start was lost after a restart. Owner: fix first (program §2.1 item 23).
- F3 fixed in #361 (`1c8dba69`): `messaging_provider.send.dart` `_encryptAndSend` writes the decision-104 kept copy (`keep()`) before the not-ready failure; test in `messaging_provider_no_route_test.dart`; fault F301 in `scripts/messaging-mutants.mjs`.
- Released: `e507e404` (pubspec 0.2.129), backup with offsite copy, `deploy-web.ps1`, smoke, log watch. Owner items 23-24 and the §8 release row with rollback in the program doc; handbook §5/§7 updated.
- Out of repo:
  - the Samsung now holds debug 0.2.129 build 20132 (local messages wiped by step 16);
  - `umbra_drive` holds debug of the F3 fix, build 20133, its chat with blb1216 muted 1 h;
  - new staging accounts `rel1c1217` (`:8311`), plus a `d210c` login there;
  - staging `:3100` left RUNNING; emulator, web servers, adb reverse and stayon stopped;
  - worktrees removed.

## Key files
- Edited: `frontend/lib/providers/messaging/messaging_provider.send.dart`, `frontend/test/providers/messaging_provider_no_route_test.dart`, `scripts/messaging-mutants.mjs`, `CLAUDE.md` (4786), `frontend/pubspec.yaml`, program, plan, handbook, `docs/agents/traps.md`.
- New: `docs/plans/messaging-refactor-archive/release-1/drive.md`.
- Read only (load-bearing): `docs/architecture/messaging-baseline-0.2.128.md`, `docs/architecture/messaging.md` §10, `docs/contracts/wire.md` line 89 (decision 104).

## Verification
- CI: 13/13 success on `e507e404` (master); #361 head `8a43f78c` 14/14.
- #361 locally: test red before the fix (kept copy empty), green after; F301 KILLED; full ledger OK; `flutter analyze` 0 errors/warnings, Dart ratchet 2458; `messaging-metrics --check` S 66, W 10, M 7, P 119; direction OK; full `flutter test` 4773 passed, 14 skipped.
- Review of #361 (Opus `reviewer`): no hard finding; the test was tightened to pin the kept words and the sent row.
- Drives (staging):
  - script steps 1-17 and 19 match the baseline, except step 8: red offline rows now turn sent by themselves once the friend's receipt arrives (F1 fix);
  - step 3: web voice plays on Android (F2 fix);
  - typing line and first contact driven (were NOT verified in #360);
  - upgrade: history, unread 1 and the red row kept, no re-login, sibling still linked;
  - F3 fix driven on `umbra_drive`: offline cold start red → restart online still red → one tap → sent once, B got it once.
- Prod: smoke PASSED (bundle contains `e507e404`, `/version.json` 0.2.129, backend 0.2.128 / `39e4116c` unchanged); offsite backup 3/3 verified; 10-minute log watch 0 lines, 0 errors.
- NOT verified: Web Push on web, iPhone, Xiaomi, a full queue and its probe, the relay and `rl`, a revoked device, a new device life, daily `alive`; owner phones not reopened on 0.2.129.
- Blind quiz (`task` agent, Opus high, repo files only): 10/10 answered from files; its one gap (LATEST had no 0.2.129 entry yet) was already being written and is fixed in this commit.

## Notes for next session
- Next action: the design gate before release 2 (plan §3 "Step 2.2"; handbook §7 item 4): design, then one owner form, no code before his OK.
- Owner-owed: nothing open from this session. Issue #358 waits for the reliability phase.
- The empty chat history during an Android offline cold start is unchanged (not F3).
- Recipes: `release-1/drive.md` § Recipes (clipboard hook, Android offline start, closing a page offline) plus the earlier `pr-2.1-*/drive.md` and `drive-kit.md`.
- Traps (also in traps.md): staging CORS ports; E2E init waits for `socketReady`; `svc wifi` does not cut `adb reverse`; device build numbers 20132/20133; clipboard read in headless Chromium; `browser.close` only releases.

# A carried device list at the pinned version is held again when none is held (0.2.125); saraLee unstuck

**Date:** 2026-12-08 · **Version:** 0.2.124 → 0.2.125 · **Tiers deployed:** web

## What was done
- Owner report: after his 12-07 restore saraLee could not send to him for 26 h (retry button); `Ol321654` failed on 12-07 only (the lockout hour 0.2.122 ended) and sent normally on 12-08.
- Server evidence without any log: `devices."requestSid"` → `box_queues.sid` → `box_msgs` shows waiting request-queue frames per user. His first handoff to her (12-07 16:21Z) was consumed without routing her; his device re-handed after `kFriendHandoffResend` (12-08 16:24Z and 17:46Z, 17 friends); she read it 18:13:35Z and sent at once. Owner confirmed.
- `frontend/lib/services/device_list/device_list_cache.dart` `adoptCarried`: the PINNED version while no list is held (`invalidate` drops the list, keeps the pin) now runs the I7 chain + `_serverDak` pin and is held again. Any failure on that path is `stale`: never `refused`/`unpinned`, so no lookup. Before, the carrying device was refused `not_live` and the friend handed again only after 24 h.
- Docs in the same commit: E50a (`metadata-privacy-decisions.md`), `wire.md` Item 6, `e2e-invariants.md`, a trap; counts 4629; `pubspec` 0.2.125. Decision 68 untouched.
- Parked, not released: branch `fix/friend-handoff-unchecked` (worktree `Desktop/fp28-handoff-keep`): keep a request-queue handoff read while NO list of the friend is held. Needs the owner's yes to amend decision 68 and six P2 fixes (`.planning/keyloss/review-handoff-kept.md`).
- Out of repo: none on prod besides the web deploy and read-only SQL. Staging `mixme` got new recovery words and a new device 9 (old devices revoked). Rig torn down.

## Key files
- Edited: `device_list_cache.dart`; `test/providers/encryption_provider_carried_device_list_test.dart` (+4), `test/providers/messaging_provider_box_lists_test.dart` (+1); the docs above; `CLAUDE.md`; `pubspec.yaml`.
- Read only (load-bearing): `messaging_provider.box_friend_read.dart` (`_friendDeviceIsLive`, `_adoptCarriedList`), `encryption_provider.dart` (`invalidateDeviceList`, `_owedRelookup`), `box_friend_handoff.dart`.
- Evidence: `.planning/keyloss/` `scout-restore-handoff-refused.md`, `review-carried-rehold.md`, `drive-0.2.125-mixjarek-log.txt`, `deploy-web-0.2.125.log`.

## Verification
- CI: 13 project rows success on `5e56122b` (master); PR #344 head 15 success + 1 skipped.
- Red first: both new test groups fail on master's `adoptCarried` (`stale`; handoff not learned), pass with the fix. `flutter test`: 4616 passed, 14 skipped locally (= 4629 / 1 in CI). Dart ratchet 2462 (floor 2463).
- Review (`reviewer`): no P1; P2 (three docs) fixed. P3 open: a forged request frame with the genuine pinned list can time `refreshBoxDeviceLists` (same as pinned+1 before); pin saved but list not (crash) still `not_live`; missing-identity branch untested.
- Live drive, staging web build of the branch: enrolled `mixme` restored with 12 words on a fresh Chrome profile while unenrolled `mixjarek`'s tab was open; POST-1 and BACK-2 delivered both ways; his log `BOX_LIST_CARRIED adopted`, `BOX_FRIEND_HANDOFF acked handedBack`. That drive took the newer-version path.
- Deploy: `deploy-web.ps1` SMOKE PASSED, `/version.json` `0.2.125 / 5e56122b`.
- NOT verified: the pinned-version branch on any device (tests only); iPhone PWA; Android; that this branch is what refused saraLee's first frame (her refusal line was RAM only).

## Notes for next session
- Next action: none forced. Ask the owner whether any of the 16 friends who had not opened the app since his restore reports the retry button; the server query above shows who still has frames waiting.
- Owner-owed: yes/no on the kept-handoff change (decision 68); the 24 h lookup stamp burned by a failed or useless lookup (decision 120); client half of the 0.2.122 lockout; master-key durable fix; "Notifications are on" card wording; `searchUsers` limit; Dependabot #204; an APK (0.2.121–0.2.125 unpublished).
- Recipe: read a user's waiting request frames with `decode(rpad(translate("requestSid",'-_','+/'), 4*ceil(length("requestSid")/4.0)::int,'='),'base64') = box_queues.sid`.
- Recipe: read the app log in a rig tab by wrapping `navigator.clipboard.writeText` before tapping Copy (159,261).
- Three rig Chromes started in one bash call all died together after minutes; start them in separate commands.
- Traps: the pinned-version carried list (in traps.md, E2E group).

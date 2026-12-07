# A restored 27-friend device locked itself out of sending: `searchUsers` answers in arrival order, limit 600 / 15 min (0.2.122)

**Date:** 2026-12-07 · **Version:** 0.2.121 → 0.2.122 · **Tiers deployed:** backend (web stays 0.2.121 / `97a4b377`; APK stays 20120)

## What was done
- Incident, same evening as the master-key loss: after the owner's restore (bob208, 27 friends, device 22) every send failed with `box peer N: no search answer`, and friends could not reach him.
- Cause (his logs + code + staging): a never-stamped device asks the server for EVERY friend's list at each start (`EncryptionProvider.peerListOwedByServer`, stamp only when all answered). 27 `searchUsers` go out at once; `FriendsProvider._takeSearchWaiter` pairs answers by ORDER and completes every waiter queued ahead of a non-empty answer with null. The server answered concurrently, quick lookups overtook slow ones, 25 of 27 were dropped, each is asked again up to `kBoxLookupRetries` (3) times: one start spent the 100 / 15 min `searchUsers` throttle. No list verified: no send, no list announcement to friends.
- `backend/src/chat/services/chat-search.service.ts`: `handleSearchUsers` chains each socket's searches on a `WeakMap<Socket, Promise<void>>` (`answerSearch` never throws).
- `backend/src/chat/chat.gateway.ts`: `searchUsers` throttle 100 → 600 / 15 min. Pools are protected by `SEARCH_OTP_BUDGET` (5 per target device per hour), not by this limit.
- Docs: `docs/contracts/wire.md`, `backend/docs/runtime-reference.md`, `docs/agents/traps.md`, `docs/plans/2026-11-17-d2-box-flood.md`; root `CLAUDE.md` backend count 925.
- PR #341, squash `0a1e23e6`. Deployed first from the green PR head `67f25c3b` (owner blocked), then from master.
- Out of repo: staging stack left UP on the fix build (volumes kept); `drive-serve` on :8080 and two Chrome tabs (`$TEMP/mix-m`, `mix-j`) left open; worktree `Desktop/fp25-search-order` (merged) with its own `.env.staging` copy; prod backup `20261207T170540Z` (offsite 3/3); a prod test account `xiord…` was registered from the Xiaomi and deleted again through `DELETE /users/account` (users 31).

## Key files
- Edited: `chat-search.service.ts`, `chat-search.service.spec.ts` (+2 tests), `chat.gateway.ts`, the four docs, `CLAUDE.md`, `frontend/pubspec.yaml`.
- New: `.planning/keyloss/search-order-probe.cjs` (untracked), `review-search-order.md`, `probe-before.txt`, `probe-after.txt`.
- Read only (load-bearing): `friends_provider.dart` (`lookupHandle`, `_takeSearchWaiter`), `encryption_provider.dart` (`_takeLookup`, `_lookupUnanswered`, `markBoxListsReady`), `box_device_list_refresh.dart`, `ws-throttler.guard.ts`, `@nestjs/throttler` storage.

## Verification
- CI: PR head `67f25c3b` 15 success + 1 skipped; master `0a1e23e6` 13 project rows success, `Dependabot` row failed (alert #204, unchanged).
- Local: `chat-search.service.spec.ts` 32 passed; `tsc --noEmit` clean; count gate 925 / 55. ESLint on the three files: no finding on changed lines (older lines report 8 errors; the backend ratchet was NOT run).
- Review (independent): no P1/P2; P3 docs fixed; P3-3 open (below).
- Staging probe (27 searches at once on one socket): master answers out of order (`inOrder=false`), fix `inOrder=true` 3 of 3.
- Staging drive (web 0.2.121 build, fixed backend): mixme (device 7) and mixjarek sent and received.
- Prod: smoke PASSED; no `REFUSED` line since the deploy; the owner reports he sends and receives, saraLee included.
- NOT verified: a 27-friend restore on a device other than the owner's; the Xiaomi (drive stopped at the recovery-word confirmation, nothing sent); his log after the fix (not sent), so `RESTORE_LIST_PUBLISHED` / the box-ready stamp on his phone are unseen.

## Notes for next session
- Next action: the client half, with the owner's OK (needs a web + APK release):
  - obey the throttle's `error { message: rate_limited, event, retryAfterMs }` (today ignored: lookups time out and retry);
  - a friend that can never answer (deleted account, `[]`) must count as answered for the box-ready stamp;
  - pace or correlate lookups instead of pairing by order; show "wait" instead of an endless retry; the retry button fired the same send ten times in two seconds.
- Then the master-key plan of `2026-12-07-web-master-key-replaced-0.2.121.md` (own key custody on web, way out of `keys-unavailable`, re-login reaches the gate). Rehearse every restore with an account of about 30 friends.
- Owner-owed: 600 or 300 for the limit (review P3-3: 600 makes a tag guess of a known username about 6× faster, under 4 h per account); Dependabot #204; APK 0.2.121/0.2.122 publish; which notification to fix.
- Evidence: `.planning/keyloss/findings.md`, `throttle-watch.log`, `review-search-order.md`.
- Traps (also in traps.md): searchUsers answers pair by order; the throttle's `retryAfterMs` is the window, not the block; Xiaomi BACK on the login screen; recovery words are hidden from `uiautomator`.

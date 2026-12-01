# 0.2.116 released: goodbye only after the server deleted the account (#322); four dependency advisories patched

**Date:** 2026-12-01 · **Version:** 0.2.115 → 0.2.116 · **Tiers deployed:** both, plus the signed APK

## What was done
- Owner: "look at those 4 vulnerabilities and fix them, then do issue 322".
- Dependabot alerts #187-#190, all closed after the merge: `engine.io` 6.6.10 → 6.6.13 (the only one in the running server: Socket.IO upgrade DoS), `cross-spawn` 7.0.6 → 7.1.2 (backend and `scripts/smoke` lockfiles; a Windows-only flaw), `glob` 13.0.6 → 14.0.7 (dev tools; by per-package `overrides` for `@nestjs/cli`, `jest-config`, `jest-runtime`, `@jest/reporters`), plus `zod` 4.6.7 (knip, dev).
- Issue #322, owner's form answer "delete first, then say goodbye" = decision 163 (amends 113). `AuthProvider.deleteAccount(password, sealGoodbyes:)`: verify password → `MessagingProvider.sealAccountGoodbyes` seals a goodbye per friend device (nothing sent, 10 s budget) → `DELETE /users/account` → the returned send step delivers the frames and retires the queues (10 s budget) → logout. A 4xx is a refusal: nothing sent. A failure without a 4xx (no answer, timeout, 5xx) is checked once with `GET /users/me`; only `401 Account not found` finishes the goodbye and logs out. `goodbyeToBoxFriends` and `beforeDelete` are gone.
- Docs: decision rows 113 (amended note), 163, E114h, E114i; `wire.md` account-delete paragraph; `2026-11-17-play-policy-gaps.md`; `CLAUDE.md` count 4556.
- Out of repo: prod `.env` `ANDROID_APK_*` → 20116 (copy `.env.bak.pre-apk-0.2.116`); Xiaomi left with the signed 0.2.116, logged out, stay-awake off; worktree `fp18-deps` and its branch removed.

## Key files
- Edited: `frontend/lib/providers/auth_provider.dart`, `frontend/lib/providers/messaging/messaging_provider.first_contact_end.dart`, `frontend/lib/screens/settings_screen.dart`, `backend/package.json`, `backend/package-lock.json`, `scripts/smoke/package-lock.json`, the three delete test files.
- Working files (gitignored): `.planning/delete322/` (`spec.md`, `build-result.md`, `review-116-1.md`, `review-116-2.md`), drive rows L1-L3 in `.planning/cleanup/batches.md`.

## Verification
- CI: PR #326 head `400dbb53` 15 success + release row skipped; master `68e3dfd9` 16 rows success, 18 with the tag's two. The first PR run failed at `npm ci` (see Traps).
- Backend on the new lockfile: build, 934 tests, lint ratchet, knip. Flutter: +4543 ~14 locally (4556 / 1 skipped in CI, count job green).
- Reviews: 1 RELEASE OK with a P2 (a delete the server performed but answered as failed told nobody; fixed by the one check) and two P3; 2 RELEASE OK with two P3 (docs corrected; see Notes).
- Driven on a local stack built from the branch (two Chrome profiles, release web): a 429 injected on the DELETE keeps the account, and a message each way arrives afterwards; a DELETE performed on the server but answered 500 to the app is detected and finished (requests: verify-password, DELETE, `GET /users/me`, logout), the friend's chat ends; a plain accepted delete (on the build before the review fix).
- Driven live on prod 0.2.116: Xiaomi with signed 0.2.116 over signed 0.2.115, new account with a web friend, account deleted on the phone: login screen, the friend's chat disappeared, user row gone. Prod container holds engine.io 6.6.13. Smoke PASSED after each deploy; users 31.
- NOT verified: a refused deletion on Android or against the real server limit; a lost connection; a slow box; a friend with several devices; iOS.

## Notes for next session
- Next action: none set by the owner. Candidates: audit close-out; Release B (avatar file deletion) on or after 2026-12-08; the carried backlog in `2026-11-29-lock-by-default-0.2.114.md`.
- Accepted limits of decision 163 (in the row): an app killed in the seconds after the delete tells nobody; a client timeout (20 s) while the server is still working can end with the account deleted and nobody told; a DELETE that itself answers `401 Account not found` counts as a refusal.
- Review 2 P3 left open: no test fails when `_accountDeleteInFlight` is lowered before the one check.
- `npm audit` still lists 17 moderate in `backend` (all one chain: `glob` 10.5.0 under `test-exclude`, test tooling) and 3 in `scripts/smoke` (1 high, 2 moderate, not inspected). `npm audit fix` downgraded jest and rewrote 13 000 lockfile lines: reverted.
- Owner-owed, unchanged: "7 days" (lock offer) and "60 s" (clipboard) confirmation.
- Side findings from 0.2.115 not investigated: see `2026-12-01-held-notify-0.2.115.md`.
- Drive notes: a refusal can be injected in web with puppeteer request interception on `DELETE /users/account` (respond 429, or run the real DELETE with `fetch` and respond 500); the local stack runs from a worktree with `docker compose -p <name> up -d` after copying the main checkout's `.env`, and `ALLOWED_ORIGINS` must name the static server's origin; the invite search needs `username#tag`.

## Traps
- One line in `docs/agents/traps.md` (Deploy / CI / release) names this file: lockfiles and range-keyed overrides under npm 11 vs npm 10.

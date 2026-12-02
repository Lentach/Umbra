# 0.2.119: Release B, the legacy server avatars are deleted

**Date:** 2026-12-02 · **Version:** 0.2.118 → 0.2.119 · **Tiers deployed:** backend, web, signed APK 20119

## What was done
- Owner chose to run Release B of decision 138 on 12-02, six days before the planned 12-08, accepting that an account which never moved its old server photo shows initials (8 of 31 accounts still had a server photo; which of them had moved is not knowable from the server).
- Backend: migration `0033_drop_legacy_avatars.sql` drops `user_profile_photos`, `users."profilePictureUrl"`, `"profilePicturePublicId"`; hand-run inverse `migrations/down/0033_drop_legacy_avatars.down.sql` (shape only). Removed: `ProfilePhoto` entity (TD-13), `src/media/` whole (`MediaModule`, `MediaController`, `LocalStorageService`), `GET /media/avatars/:filename`, the avatar unlinks in account delete. `GET /users/me` is `{id, username, tag, about}`.
- Client: removed the one-time migration (`legacy_photo.dart`, `migrateOwn`, the `migrated` flag, `avMigrated`), `UserModel.profilePictureUrl`, `ContactRecord.avatarUrl`, the profile key `a` reader, and the `imageUrl` / `avatarUrl` parameters of the avatar widgets. Stored legacy keys and a received `a` are ignored.
- Prod, by hand: 15 files deleted from `/app/media/avatars` (the folder too).
- Out of repo: VM `~/avatars-archive-delete-after-2026-12-16.tar.gz.gpg` (copy of the pre-release encrypted media backup; owner: keep 14 days, then delete); `.env.bak.pre-apk-0.2.119`; backup `20261202T035056Z` (offsite listed). Older encrypted media backups, on the VM and offsite, still contain the photo files until they rotate out.

## Key files
- Edited: `backend/migrations/0033_*`, `backend/src/users/*`, `backend/src/auth/strategies/jwt.strategy.ts`, `frontend/lib/services/profile/profile_photos.dart`, `services/contacts/contact_store.dart`, `contact_record.dart`, `utils/e2e_envelope.dart`, the avatar widgets and their call sites; docs: both tier files, `backend/docs/*`, `frontend/docs/e2e-invariants.md`, `docs/contracts/wire.md`, `docs/METADATA.md`.
- Read only (load-bearing, gitignored): `.planning/releaseB/` (`spec.md`, `be-result.md`, `fe-result.md`, `review-1.md`), `.planning/cleanup/batches.md` rows L10, L11.

## Verification
- CI: PR #337 head `1419b5ab` 15 success + 1 skipped; master `cc49f627` 13/13 project rows success plus the tag's two release rows. Dependabot: 0 open alerts.
- Tests: backend 923 / 55 suites (was 934 / 58), Flutter 4604 in CI (was 4620); the count gate is green.
- Review 1: OK, three P3 (stale comment and docs), fixed.
- Migration rehearsed on the live schema (`pg_dump -s`): scratch Postgres (0033, down, 0033 twice; after down the dump equals live), then the staging stack in prod mode (boot applied 0033).
- Driven on staging, web (L10): a 0.2.119 build and a 0.2.118 build as friends against the new backend; texts and photos both ways; the 0.2.118 profile switched in place to 0.2.119 kept chat and photos; photo removal; account delete.
- Driven live on prod (L11): Xiaomi on signed 0.2.118 against the new backend, then signed 0.2.119 installed over it, with a web friend; smoke PASSED after each deploy; users 31.
- NOT verified: setting a photo on the phone, iOS, an account with only an old server photo, contact-backup restore, two devices of one account (tests only).

## Notes for next session
- Next action: the owner wants to work on notifications and will say what; nothing is decided or started.
- On or after 2026-12-16: delete `~/avatars-archive-delete-after-2026-12-16.tar.gz.gpg` on the VM.
- Rollback: a backend image ≤0.2.118 cannot query `users` after 0033; run `migrations/down/0033_drop_legacy_avatars.down.sql` by hand first.
- Not removed (ops change on the live server, owner not asked): the `/media/` forward in `infra/nginx/fireplace.conf` (the backend answers 404); the dead `/internal/media/` and `/media/upload` blocks in `frontend/nginx.conf`.
- Still open, unchanged: plan for issue #329 (owner first); audit §9 open list; `npm audit` leftovers; owner-owed gap report §6 answers, privacy-policy re-read, licence question, the "recording cancelled" notice, the cleared-quote wording.
- Traps: two lines added to `docs/agents/traps.md` (Deploy / CI / release).

# 0.2.117: the eight open P2 audit rows closed, nine Dependabot alerts patched, audit signed off

**Date:** 2026-12-02 · **Version:** 0.2.116 → 0.2.117 · **Tiers deployed:** both (backend, web) + signed APK 20117

## What was done
- BE-04 `box.service.ts` `deleteMedia(ids, sid)` + `box-media.controller.ts` `upload`: a failed media upload gives its daily-budget charge back in the transaction that deletes the row; a partial file that cannot be unlinked keeps row and charge for the reaper.
- UI-25 `chat_action_tiles.dart` (pop removed, `onChatCleared`) + `messaging_provider.events.dart` `_clearChatLocally`: clear chat stays in the chat, closes the panel, drops a reply/edit target of that chat. UI-13 `recording_controller.dart`: `startRecording` refuses while `_isStopping`.
- UI-03 `download_utils_io.dart` `_claimFreeFile` / `suffixedFileName`: "name (2).ext", exclusive create, 255-byte cap. UI-09 `voice_player_web.dart` `_starting` / `_startGen` (no committed test).
- BOX-15 `box_catch_up.dart` `forgetAnswer` + `_answerCatchUp`: a failed answer is forgotten (not on queue-full). CONT-13 `account_lock_arming.dart` `sealAndStoreBackup` (`BackupStoreOutcome.unconfirmed`, server-copy read, late answer), `EncryptionProvider.recoveryKeyStoredByServerCopy`, l10n `recoveryKeySaveUnconfirmed`; phrase window 10 s → 15 s.
- ENC-09 closed as not a defect; `_wipeSignalMaterial` docstring corrected. Audit doc §9 rewritten; owner SIGNED OFF the audit on 12-02 with an open list.
- PR #335: overrides raise ws 8.23.1, websocket-driver 0.8.3, terser 5.51.4, minimatch 11.0.10 (alerts 193-201, published during the release; 0 open afterwards).
- Issue #329 filed: web keeps messages in localStorage, Chrome commits it in batches, a killed browser comes back seconds behind.
- Out of repo: VM `.env.bak.pre-apk-0.2.117`, backup `20261201T232348Z`; leftover folders `Desktop/fp20-composer`, `Desktop/fp20-int` (worktrees unregistered, delete failed); Xiaomi has signed 0.2.117, logged out.

## Key files
- Edited: the files above, `docs/contracts/wire.md`, `frontend/docs/composer-media.md`, `backend/package.json` + lock, `scripts/smoke/package.json` + lock, `docs/plans/2026-11-23-cleanup-audit.md`, `docs/agents/traps.md`.
- New: `frontend/test/utils/seal_and_store_backup_test.dart`, `frontend/test/widgets/input/chat_input_bar_clear_chat_test.dart`.
- Read only (load-bearing): `.planning/closeout/` (`spec-p2-batch.md`, `review-*.md`, `clear-probe.md`, `notes-user.md`, `notes-internal.md`), `.planning/cleanup/batches.md` rows L4-L7.

## Verification
- CI: 13/13 project rows success on `d5428e04` (master, both PRs squashed: #328 `9beca299`, #335), plus the tag's two release rows. PR heads: 15 success on `6764e266`, 14 on `97d6a0d5`.
- On `9beca299` two "Dependabot" rows FAILED: Dependabot's own update jobs (`security_update_not_possible`), not project CI; the owner chose to fix the alerts before deploying.
- Local: `flutter test` 4597 passed (= 4610 in CI), analyze 0 warnings, Dart ratchet 2463; backend 934 unit, 94 int (throwaway Postgres), ESLint ratchet at baseline, knip clean. Lockfiles written and `npm ci` proven in `node:22-alpine`.
- Reviews: BE-04 (P2 orphan file, fixed), composer (P2 reply target survives clear, fixed), rest (P2 late answer dropped, fixed), second review of CONT-13 (P2 late `false` overrode a proven copy, fixed). Mutants listed in the review files; all caught.
- Driven, local stack + web build: CONT-13 with the backend paused ("could not confirm", then saved on retry), UI-25 phone-size and wide, UI-13, UI-09 (one `start` per triple click), chat both ways on the patched backend.
- Driven live on prod: Xiaomi signed APK over 0.2.116: sign-up with 12 words, UI-13 (three notes arrived), UI-25. UI-03 on a debug build of the same tree: three copies `p2note.txt`, `p2note (2).txt`, `p2note (3).txt`, same md5. Smoke PASSED after each deploy; users 31.
- NOT verified: BE-04 and BOX-15 on devices (no linked second device), the CONT-13 "stored, answer lost" branch, the UI-09 resume race in a real PWA, push, iOS.

## Notes for next session
- Next action: 0.2.118 = the two privacy items the owner approved: `_clearBoxQuotes` re-creating a deleted reply, and the `stageAccountIdentity` / `saveIdentity` anchor race. Builder branch `fix/privacy-two` in `Desktop/fp21-priv`; review, drive, owner OK, release.
- Open list (audit §9): MC-W6, MC-05, Release B on or after 2026-12-08, issue #329, the still-true notes of 0.2.107-0.2.111 (`.planning/closeout/notes-user.md`, `notes-internal.md`), `npm audit` leftovers (17 moderate backend, 3 in `scripts/smoke`; its ws 8.21.3 not raised).
- Owner-owed: gap report §6 answers, privacy-policy re-read, licence question; whether the "recording cancelled" notice on back is wanted.
- #329 not examined: what a rolled-back Signal session state does to later decryption; Android and iOS stores.
- Another project's app (`pl.defendu.dzwonek.debug`) came to the front of the Xiaomi mid-drive; one tap landed in it.
- Traps: four lines added to `docs/agents/traps.md` (Deploy ×1, E2E ×1, Android ×1, Agent tooling ×1).

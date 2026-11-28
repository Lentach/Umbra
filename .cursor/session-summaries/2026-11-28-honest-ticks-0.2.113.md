# 0.2.113 released: honest delivery ticks (arrival confirmation for everyone, same-key re-send, local tombstones)

**Date:** 2026-11-28 · **Version:** 0.2.112 → 0.2.113 · **Tiers deployed:** both (backend, web) + signed APK

## What was done
- PR #319 squash-merged as `acf5c894` (decisions 155/156, owner by form and confirmed in chat). Client only, no backend or wire change.
- Arrival for everyone: `rcpt d` is sent and honoured with no switch (`messaging_provider.box_receipts.dart`: `onBoxReadsIdle`, `_owedBoxDelivered`, `_takeBoxSignal`); read receipts and typing stay behind `receiptsAndTyping`. Owed `(peer, wire)` pairs are persisted, sent after a random 2-45 s delay per drain, kept until taken. A peer duplicate and a locally tombstoned copy owe `rcpt d` again (`box_store.dart` `_consumeBoxMessage`).
- Ticks (`message_metadata_row.dart`, `voice_message_content.dart`, `message_context_menu_bubble_highlight.dart`): one = sent, two neutral = arrived, two coloured = read. Settings subtitle reworded (l10n pl/en).
- Re-send (`messaging_provider.box_resend.dart`, new): an own row at `sent` goes again only to the identity it was sealed for (record keys `sf`, `wh` in `plaintext_record_codec.dart`), triggered only by a friend address stored under the pinned identity, to that device only, ≤64 rows, no timer rows, only rows newer than the newest own row that friend confirmed.
- Local tombstone (`encryption_service.dart` `tombstoneDestroyed`, negative stamp in `e2e_<uid>_boxdel_v1`): delete-for-me, chat clear, timer / 30-day sweep, purge-backlog replay. Not the wipe, not cap eviction; the import snapshot honours delete-for-everyone only.
- Review 1 found a P1 that came from the lead's own spec (accepting a new key re-sent up to 200 earlier rows to the NEW key) plus three P2; all fixed in `d84f3114`; review 2: release OK. Files: `.planning/keychange/review-ticks-1.md`, `review-ticks-2.md`, `build-spec-ticks.md`, `design-honest-ticks.md`.
- Release: backup `20261128T212616Z` (offsite 3/3), backend, tag `v0.2.113`, web, CI-built APK signed on the PC (signed `03516d1d9d9595d341f624d93dcace4fc430d0fa5f6c34bf7442e036faf82733`, unsigned `a819725c5f70c6848bf799c7e17a39e057372d22977fc51587710c9dbc27f07e`), APK channel 20113.
- Out of repo: VM `.env` three `ANDROID_APK_*` lines (copy `.env.bak.pre-apk-0.2.113`); worktree `fp15-ticks` and branch `feat/honest-ticks` removed (local + remote); Docker Desktop was NOT running at teardown, so the local stack `fp15` and its volumes still exist: `docker compose -p fp15 down -v` once Docker is up; empty folders `Desktop/fp15-ticks/frontend` and `Desktop/fp14-kc/frontend` are held by a process. Xiaomi: signed 0.2.113, logged out, stay-awake off.

## Key files
- Edited: the files named above, `messaging_provider.box_pump.dart`, `box_send.dart`, `box_friend_read.dart`, `messaging_provider.dart`, `encryption_provider.dart`, `privacy_safety_screen.dart`, `docs/contracts/wire.md` (Item 8), `frontend/docs/e2e-invariants.md`, `docs/plans/metadata-privacy-decisions.md` (155, 156), `docs/agents/traps.md`, `CLAUDE.md` (4323 Flutter tests).
- New: `messaging_provider.box_resend.dart`, tests `messaging_provider_box_resend_test.dart`, `privacy_safety_receipts_row_test.dart`.

## Verification
- CI: 13 rows success on `acf5c894` (master), 15 with the tag's two release rows; PR head `fbc2cd93` 15 success + release row skipped. The handoff commit is docs-only.
- Local on `d84f3114`: `flutter test` `+4310 ~14: All tests passed!` (13 skips = no native webcrypto here); analyze 0 errors/warnings; Dart ratchet PASS 2463; count gate and context budget OK.
- Deploy: `/version` = `0.2.113 / acf5c894`, android 20113; `post-deploy-smoke.mjs` SMOKE PASSED after the APK flip; `deploy-web.ps1` PUBLISHED_OK + SMOKE PASSED; `sha256sum -c` OK on the VM; signer pinned, 16 KB alignment OK, signed = CI file + signature.
- Local drives (rows T1-T8 in `.planning/cleanup/batches.md`): one tick then two; frame recorder on web: after storing a message the friend's app sent exactly one box send, no lookup, no `rcpt r`, no `typ`; a row written before a key change is NOT re-sent after the calm tap and never reaches the friend; Xiaomi confirms arrival; a 0.2.112 friend works both ways and rows to him stay at one tick.
- Live on prod (throwaways `zzt113p`/`zzt113w`, deleted, users 31): signed 0.2.112 phone ↔ new web (row to the old phone app stays at one tick); signed 0.2.113 installed over it, history kept; after the upgrade the web's row turns two ticks.
- NOT verified on a device: the re-send itself and the local tombstone (need a friend returning with the SAME key = an enrolled account, hidden in a plain tab); an old-path chat; waiting photo or voice; notifications; two phones; iOS.

## Notes for next session
- Next action: design part A (owner decision 2026-11-28): the identity lock on by default on Android and installed web, plain tabs stay opt-in; amendment in `docs/design/multi-device.md` reversing (lxxiii) clause 1 where storage is stable; owner-class questions in ONE `ask` form. It also unlocks driving the 0.2.113 re-send on a device.
- Open for part A: reuse of the sign-up phrase when the lock is armed later (G3 issued a new one); the 30 existing accounts; the 6 h reset path never driven; reinstall drives on Android.
- Residuals shipped (decision rows 155/156): re-send is tried once per trigger and lost if the app is killed first; an edited row is re-sent without the "edited" mark; a friend on ≤0.2.112 with receipts ON can get a message back that he deleted for himself; "delete all local messages" leaves earlier local tombstones.
- Not fixed: on web the composer takes no text after a key-change line is tapped until a reload (seen with semantics OFF); G6; diag "Copy" on web.
- Audit close-out and the carried backlog: unchanged, listed in `2026-11-27-keychange-send-invariant.md`.
- Traps: three lines in `docs/agents/traps.md` name this file.

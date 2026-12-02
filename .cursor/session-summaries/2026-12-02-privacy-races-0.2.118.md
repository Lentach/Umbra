# 0.2.118: deleted records stay deleted; the first-contact account anchor has one writer at a time

**Date:** 2026-12-02 · **Version:** 0.2.117 → 0.2.118 · **Tiers deployed:** both (backend carries the version only; web) + signed APK 20118

## What was done
- `messaging_provider.box_actions.dart` `_clearBoxQuotes`: a row whose id is in `_deletedMessageIds` is skipped at the write, so a reply deleted while quote clearing awaits is not written back to disk.
- `messaging_provider.actions.dart` `_revertPendingEdit`: same guard; a message deleted while its edit is in flight is not written back when nobody takes the edit (found by review 1, same class; owner told before release).
- `services/encryption/signal_stores.dart`: `stageAccountIdentity`, the first-contact pin in `saveIdentity` and the legacy adopt of `getAccountIdentity` run on the per-peer `_serializePending` chain. `getAccountIdentity` is split: public getter (plain read, adopt on the chain if absent), `_readAnchor`, `_anchorOrAdoptLegacy` (no queueing; the only form a chain holder may call). No trust rule changed; an existing anchor never moves.
- Audit doc §9 open list: the two approved privacy notes marked FIXED in 0.2.118.
- Out of repo: VM `.env.bak.pre-apk-0.2.118`, backup `20261202T011752Z`; leftover folders `Desktop/fp20-composer`, `Desktop/fp21-priv` (unregistered worktrees, "Permission denied" on delete); Xiaomi has signed 0.2.118, logged out, timeout 60 s.

## Key files
- Edited: the three lib files above, `frontend/pubspec.yaml`, root `CLAUDE.md` (count), `docs/plans/2026-11-23-cleanup-audit.md`, `docs/agents/traps.md`.
- Tests: `test/providers/messaging_provider_box_actions_test.dart` (+2), `test/services/signal_stores_test.dart` (+8, two storage fakes that park anchor writes).
- Read only (load-bearing): `.planning/priv118/` (`build-result.md`, `review-1.md`, `review-2.md`), `.planning/closeout/notes-internal.md`, `.planning/cleanup/batches.md` rows L8, L9.

## Verification
- CI: 13/13 project rows success on `f4f19a60` (master, PR #336 squashed), plus the tag's two release rows; PR head `cb282711` 15 success. Dependabot: 0 open alerts.
- Local: `flutter test` 4607 passed (= 4620 in CI), analyze 0 warnings, Dart ratchet 2463, context budget OK. No backend change.
- Review 1 NOT OK: the legacy adopt still raced on every first contact through device 1 (reproduced: `stage` true while the other key was stored, two pins); fixed. Review 2 OK: no path awaits the chain while holding it; probe ends with one key, one pin.
- Mutants, all caught: `_deletedMessageIds` check removed (both sites); `stage` out of the chain; `saveIdentity` anchor write out of the chain; getter adopting without the chain. `stage` calling the queueing getter is caught only by the 30 s test timeout (review P3, not changed).
- Driven, local stack + web build (L8): first contact both ways, quoted message deleted for everyone, reply edited, deleted for me, reload: nothing came back.
- Driven live on prod (L9): Xiaomi signed APK over 0.2.117, same paths with a web friend, app killed and relaunched; smoke PASSED after each deploy; users 31.
- NOT verified: the three races themselves (not producible by hand: tests and the reviewer's probe only), iOS, a friend with two devices, two web tabs (the chain is per engine).

## Notes for next session
- Next action: write the plan for issue #329 (web storage loses the last seconds after a killed browser) and put it to the owner before any code; first establish what a rolled-back Signal session state does to later decryption (`.planning/closeout/clear-probe.md` has the measurements and the repro).
- Then: Release B (avatar file deletion, TD-13) on or after 2026-12-08.
- Open list: audit §9 (MC-W6, MC-05, the still-true visible and diagnostic notes, `.planning/closeout/notes-user.md`, `notes-internal.md`); `npm audit` leftovers (17 moderate backend, 3 in `scripts/smoke`).
- Owner-owed: gap report §6 answers, privacy-policy re-read, licence question; whether the "recording cancelled" notice on back is wanted; whether a cleared quote reading "Wiadomość zaszyfrowana" is the wanted wording (seen in L8/L9, not judged).
- Seen at the L9 unlock: the Xiaomi showed Settings > UsbDetailsActivity in front, not opened by this session.
- Traps: one line added to `docs/agents/traps.md` (E2E).

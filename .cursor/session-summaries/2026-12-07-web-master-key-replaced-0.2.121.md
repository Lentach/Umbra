# Owner's iPhone lost its web master key; read-only probe shipped (0.2.121), account restored with the 12 words

**Date:** 2026-12-07 · **Version:** 0.2.120 → 0.2.121 · **Tiers deployed:** both (backend, web); APK NOT published (stays 20120)

## What was done
- Incident (bob208, iOS PWA 0.2.120): a launch from a notification showed the LOGIN screen; the next launch went in without typing, with names only, nothing arriving or sending. Log: `SIG_KEY_UNAVAILABLE keys-unavailable`, `CONTENT_STORE_FALLBACK web-inventory`, `E2E_INIT_FAIL`, `CANARY_OK ageDays 0`, all boot markers present.
- Cause chain read in code and reproduced on staging (matches his log line for line): `flutter_secure_storage_web` 1.2.1 ignores `WebOptions.dbName` (ONE store, raw master key in localStorage entry `FlutterSecureStorage`) and generates + stores a NEW master key whenever that entry is missing; on a boot where localStorage looks empty `ContentKeyCanary._arm` writes through the plugin and mints it; when the old storage is back, `fp_sig_key_*` and `fp_content_key_*` no longer open. NOT explained: why iOS showed an empty localStorage for one launch.
- New `frontend/lib/utils/secure_store_probe{,_logic,_stub,_web}.dart`, called from `EncryptionProvider._recordBootMarkersOnce`: reads localStorage and WebCrypto directly (never the plugin, never writes) and records `SECURE_STORE_PROBE` durably when the store is not fully readable. PR #340, squash `97a4b377`.
- His probe: `entries: 3, ok: 1 (canary), fail: 2, canaryH: 0` = master key replaced; local history on the phone is unrecoverable.
- Restore rehearsed on staging on an ENROLLED account with a phrase backup, then done by the owner: app deleted from the home screen, added again, login, gate "Mam frazę odzyskiwania", the 12 words of 2026-11-25 (found as the saved picture). Prod: device 1 revoked, device 22 primary, same identity key, no `identity_change_audit` row, list version 14; he sent and received.
- Out of repo: staging stack down (volumes kept); Chrome profiles `$TEMP/mix-m|j|n`, `rig-new` on disk; worktrees `Desktop/fp23-chatmix`, `fp24-keyprobe` left (both merged); prod backup `20261207T153826Z`.

## Key files
- New: the four probe files; `frontend/test/utils/secure_store_probe_logic_test.dart` (4 tests).
- Edited: `frontend/lib/providers/encryption_provider.dart`, root `CLAUDE.md` (Flutter count 4614), `frontend/pubspec.yaml`.
- Read only (load-bearing): `services/encryption/sealed_web_signal_kv.dart`, `content_key_manager.dart`, `content_key_canary.dart`, `auth_token_store.dart`, the plugin's `flutter_secure_storage_web.dart`.

## Verification
- CI: PR head 15 success + 1 skipped; master `97a4b377` 13 project rows success, plus a FAILED `Dependabot` row (its own job: open alert #204, `glob`, medium, backend dev dependency). Deployed anyway for a blocked owner; told him.
- Local: full Flutter suite 4601 passed, 14 skipped (+4); Dart ratchet 2462 (floor 2463); analyze clean.
- Staging drives: healthy store records nothing durable; replaced key records `ok: 1, fail: 2`; old master key put back = full recovery; restore on a second browser; the broken device stays broken after re-login (no gate) until its storage is removed; direct path (storage removed, login, words) restored and received a message sent while broken. Details: `.planning/keyloss/findings.md`.
- Prod: smoke PASSED after the deploy; owner's phone shows 0.2.121 and works after the restore.
- NOT verified: the iOS empty-localStorage launch itself; that deleting a home-screen web app clears its storage in general (it did on his phone); the reset path ("Rozpocznij reset"); `/auth/recover` with the words; Android (probe is a no-op there).

## Notes for next session
- Next action: plan the durable fix with the owner. Candidates: never let a read or the canary mint a master key when sealed rows or other markers exist (own key custody instead of the plugin, e.g. a non-extractable IndexedDB `CryptoKey`); a way out of `keys-unavailable` inside the app (restore from phrase without deleting the app); a re-login on a device with dead sealed rows must reach the gate.
- Found on the way: after a restore elsewhere, a re-login on the broken device was given a session for the restored device's id (staging: device 3) and skipped the gate; after a SECOND restore incoming messages arrived only after a reload.
- Owner-owed: Dependabot #204; publish APK 0.2.121 or fold into the next release; notifications (he wants "that notification" fixed, which of the five is not said); #329; audit §9; VM archive delete on or after 12-16.
- Traps (also in traps.md): the web secure store is one localStorage key; a broken web device cannot heal by re-login.

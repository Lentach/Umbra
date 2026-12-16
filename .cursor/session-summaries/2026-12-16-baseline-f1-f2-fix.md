# Baseline F1 and F2 fixed in PR #355 (not merged): a red send confirmed by the friend turns sent; web voice notes carry their length

**Date:** 2026-12-16 · **Version:** unchanged (0.2.128) · **Tiers deployed:** none

## What was done
- F1 (a red "Ponów" web text was delivered anyway): `messaging_provider.box_local_rows.dart` `_promoteConfirmedUnsent` + `_showPromoted`, called from `box_receipts.dart` `_takeBoxReceipt` when a peer's `rcpt` names the wire id of a decision-104 kept send. The send becomes the sent record at the receipt's tick, the kept copy is dropped, and the red row is replaced in place in `_messages` and `_conversationCache`. Nothing is re-sent. Client-only; `wire.md` decision-104 and rcpt bullets amended.
  - Guards (one synchronous step with the claim): the user deleted the row, the send is in flight, emitted, owned by the pump, or waiting in line.
- F2 (a web voice note showed 0:00/0:00 on Android): new `utils/fragmented_mp4_duration.dart` `withFragmentedMp4Duration` writes the summed fragment length into mvhd/tkhd/mdhd in place.
  - Applied at the web send (`recording_controller.dart`) and before native playback (`voice_player_native.dart`, for older notes).
  - Bounds-checked; it does not loop over a sample count the file names; 64-bit fields are written as 32-bit halves (dart2js); unreadable input is returned untouched.
- Code review (Opus reviewer) found 6 must-fix items plus test gaps. All fixed before the re-drive: cache replace, an atomic guard against a running Retry, no promotion of a deleted row, in-place position, the stride-0 loop, and dart2js `ArgumentError`.
- Mutant ledger `scripts/messaging-mutants.mjs`: F101–F105 (`--pr F1`).
- Docs: baseline file "The fixes"; program doc §6 (4,728) and §7 ledger line; `frontend/docs/composer-media.md` (fMP4 + getUint64); CLAUDE.md 4728.
- Out-of-repo: the staging stack (`:3100`) and service `web8301` were left running; the Samsung holds debug `f1f2rev` (staging `BASE_URL`, `svc power stayon usb`, `adb reverse tcp:3100`).

## Key files
- Edited: `frontend/lib/providers/messaging/messaging_provider.box_local_rows.dart`, `…box_receipts.dart`, `frontend/lib/widgets/audio/voice_player_native.dart`, `frontend/lib/widgets/input/recording_controller.dart`, `scripts/messaging-mutants.mjs`, `docs/contracts/wire.md`, `frontend/docs/composer-media.md`, `docs/architecture/messaging-baseline-0.2.128.md`, program doc, `CLAUDE.md`.
- New: `frontend/lib/utils/fragmented_mp4_duration.dart`, `frontend/test/utils/fragmented_mp4_duration_test.dart` (7 tests).
- Tests added: 6 in `frontend/test/providers/messaging_provider_box_receipts_test.dart` (group 'rcpt received (E61f)').

## Verification
- CI: success on PR head `e385cda9` (14 check runs, including test counts, E2E wire harness and isolated probes).
- Full `flutter test` locally: 4715 passed / 14 skipped (= 4728 / 1 with native webcrypto; `verify-claude-frontend-test-counts.mjs --log` agrees).
- Dart lint ratchet: held at 2460. Messaging metrics: S 74 / W 20 / P 125, equal. Direction check: OK.
- Mutants `--pr F1`: F101–F105 all KILLED on the committed tree.
- F2 hostile-input tests: removing the header bounds check, or looping over the count, each turns a test red (hand-checked, reverted).
- F1 drive (release web on `:8301` ↔ Samsung debug, staging):
  - `docker pause` of the staging backend during the web send "f1 rev" → red at 15 s → unpaused → the Samsung got it → the web row turned ✓✓ in place;
  - leaving and reopening the chat, and a full reload, each showed one row;
  - "f1probe" (never delivered) stayed red.
- F2 drive: on the new APK an unpatched old web note counted 0:00 → 0:07/0:07, and a web-patched note counted 0:00 → 0:05/0:05. Pre-review: a new web note on the OLD APK counted 0:01 → 0:03/0:05.
- NOT verified: the emulator sibling during F1; iPhone; the Xiaomi / published APK 0.2.120 as a receiver (the send-side fix covers it, driven only on an old debug build); Retry tapped during the pause, on a device.

## Notes for next session
- Next action: the owner's merge OK for PR #355 (squash; recheck CI on its head first). Then release 1 (plan §3, PRs 2.1-0 to 2.1-3; GO given, program doc §2.1 item 15).
- This summary and its LATEST entry ride on the PR branch; they reach master with the merge.
- Drive recipe: `docker pause fireplace-staging-backend-1` during a web send reproduces "frame delivered, answer lost" on demand.
  - Web build: `.planning/build-web-f1f2.ps1` (gitignored), served from `frontend/build/web` on `:8301`.
  - Accounts: bla1216 (web) and blb1216 (Samsung). Passwords are not written down; the owner has them.
- Traps (also in traps.md): dart2js has no `getUint64`; a stride-0 `trun` fixture must drop the size flag; the Samsung contact-backup sheet after a reinstall; `git apply --unidiff-zero`; the edit tool's bracket repair; `commit.draft()` and formatter lines.

# F5 fixed on a branch: a box action whose answer never came stands on the sender and is re-sent (PR #366, not merged)

**Date:** 2026-12-19 · **Version:** unchanged (web 0.2.130 / `74eb874a`, backend 0.2.128 / `39e4116c`) · **Tiers deployed:** none

## What was done
- Owner form (program §2.1 item 27): "Keep it and finish sending it (recommended)" over "undo it and send an undo". Built as decision E19m (`docs/plans/metadata-privacy-decisions.md`, amends E19l/E93a).
- `services/box/box_outbox.dart`: `BoxSendOutcome.unknown` (frame emitted, no answer: 15 s timeout, socket dropped after the emit, unreadable answer) and getter `takenOrFull`. `box_session.dart` `deliverFriend`: `BoxUnknown(offline)` → `failed`, any other `BoxUnknown` → `unknown`.
- `services/messaging/action_sender.dart` `send`: true on `taken` OR `unknown` (no revert, no snackbar); every device not known to hold the action is owed it by `OwedFrameLadder`.
- Every other reader (box_send, box_alive, box_relay, box_sync ×2, `FrameSender.noteAnswer`, `owed_frames`) treats `unknown` exactly as the old `failed`.
- Branch `fix/f5-action-unknown-outcome`, 7 commits (`8e31fc0f` red → `27721ffb`), PR #366. Docs on the branch: wire.md item 4, e2e-invariants, program §2.1/§7/§10 (row 8 fixed, new row 9), handbook §7, `messaging-refactor-archive/f5/drive.md`, CLAUDE.md count 4858.
- Out-of-repo changes: worktrees `../fireplace-msg-f5` (the branch) and `../fireplace-msg-f5-mut` (detached, drive build + mutant runs) left in place until the merge; staging stack left running as found; web services `:8303`/`:8304` stopped; d210a/d210b's site data now holds the `f5-1515832e` bundle.

## Key files
- Edited: `frontend/lib/services/box/{box_outbox,box_session}.dart`, `frontend/lib/services/messaging/{action_sender,owed_frames,frame_sender}.dart`, `frontend/lib/providers/messaging/messaging_provider.box_{actions,alive,relay,send,sync}.dart`, `scripts/messaging-mutants.mjs` (F501-F512, L06 re-pointed).
- New: `frontend/test/providers/messaging_shell_unanswered_actions_test.dart`; new tests in `box_session_test`, `action_sender_test`, `owed_frame_ladder_test`, `frame_sender_test`, `messaging_provider_box_{send,alive,sync}_test`; `test/support/box_send_fakes.dart` `unanswered`.
- Read only (load-bearing): `services/box/box_client.dart` `_call` (offline vs disconnected vs timeout), `box_session_deliver.dart` `_sealAndSend`.

## Verification
- CI: PR #366 head `27721ffb` (code `aaf77022`): 14/14 success, incl. "Verify CLAUDE.md frontend test counts" (4858) and E2E wire harness.
- Red first: `8e31fc0f` 5 tests red on assertions against the old code (session mapping, 2 `ActionSender`, 2 shell: edit reverted, delete not done).
- Full Flutter suite (services, providers, screens, widgets) on `1515832e`: 4345 passed, 14 skipped (local run without native webcrypto; +11). The CI number is 4858 (branch `CLAUDE.md`; master says 4847 until the merge). `flutter analyze` 0 warnings/errors; Dart ratchet held 2458; `messaging-metrics --check` (S 50, W 9, M 10, P 119 equal) and the direction check OK on `aaf77022`.
- Mutants on `aaf77022`: F501-F512 12/12 KILLED, L06 KILLED. On `b124faa9` F502 first SURVIVED (the existing offline test refuses the address before the box client); a sibling-address send with no connection was added in `1515832e`, then KILLED.
- Review: two Opus `reviewer` agents (Standards + Spec, fixed point `433bbb55`): no code defect; a wrong comment, four doc lines and the `answered` name fixed in `aaf77022`.
- Blind quiz (Opus `task` helper, repo files only): 10/10 from repo files; its gaps (CI line still open, local vs CI test count) closed here.
- Drive (staging web, `f5-1515832e` on `:8303`/`:8304`, d210a/d210b): pin and edit with `docker pause` on the backend stay on the sender past 15 s, no snackbar, reach B after unpause; unpin with the page offline (the original F5 path) stays and reaches B on return; control: a pin after 51 s offline reverts at once with the snackbar (`BOX_ACTION_FAILED why: unverified`), B unchanged. Diag shows `BOX_ACTION_SEND {accepted: 0, unanswered: N}`. Record: `docs/plans/messaging-refactor-archive/f5/drive.md`.
- NOT driven: reaction and delete with the answer lost, the app closed before the network returns, Android, iPhone.

## Notes for next session
- Next action: get the owner's merge OK for PR #366 once its CI is green (squash-merge, then delete both F5 worktrees). Then PR 2.2-3 `ProfileSync` (release-2 design §4; L must reach ≤ 10,500 at the release).
- Owner-owed: the merge of #366. Standing: PWA reopen on 0.2.130; backup passphrase copy.
- Open, recorded not fixed: program §10 row 9 (owed frames are re-sent at once only on account reconnect / E2E ready, not when the box socket alone comes back; pre-existing E19l gap, now carrying every all-unanswered action); E19m residuals (RAM-only retry; a delete standing on `unknown` alone already removed its attachment).
- The owner's form said the app re-sends "at once" when the network returns: true when the account socket reconnects (it calls `refreshBoxDeviceLists`); if only the box socket drops and returns, the next ladder step (30 s, 2, 10, 30 min) sends it. Tell him with the merge form.
- Recipes: drive build `.planning/build-web-f5.ps1` (gitignored; copy of the 2.2-2 one with the worktree and label swapped); "answer lost" = `docker pause fireplace-staging-backend-1`; diag via hacker-mode Copy with `navigator.clipboard.writeText` hooked in the page.
- Traps (also in `docs/agents/traps.md`): mutant ids and `--pr` together select nothing; a `BoxSession` deliver test to a non-own-lane sid never reaches the box client; `e2eFlowLog` does not reach the release web console; owed frames are not re-sent on box-socket ready.

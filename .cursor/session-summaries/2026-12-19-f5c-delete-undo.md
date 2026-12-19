# A delete for everyone no device took is undone again (E19o, PR #369, not merged); #367 merged, the RAM-only retry filed as #368

**Date:** 2026-12-19 · **Version:** unchanged (web 0.2.130 / `74eb874a`, backend 0.2.128 / `39e4116c`) · **Tiers deployed:** none

## What was done
- Owner "ok file the issue and merge 367": #367 squash-merged as `8db61eff` (master CI 13/13); the RAM-only retry filed as issue #368 (program §2.1 item 29, §10 row 10). F5b worktrees and branch removed.
- Owner asked what the lead meant by the delete case, then "yes do the delete only undo pr" (program §2.1 item 30, decision E19o).
- `services/messaging/action_sender.dart` `ActionSender.send`: an unanswered frame stands for react, pin and edit only (`unansweredStands = type != typeDelete && answers.contains(unknown)`). A delete no device took is `ActionDelivery.failed`: not done, reported (`BoxActionFailure.delete`), owed to nobody. A delete our own sibling took still stands (E19l), file kept (E19n).
- Branch `fix/f5c-delete-undo`, PR #369, 5 commits (`fe0023cc` red → `bfc0ab01`). Docs on the branch: E19o, wire.md item 4, e2e-invariants, program §2.1/§6/§7 (ledger row for the one edited test body)/§10, handbook §7, traps, `messaging-refactor-archive/f5c/drive.md`, CLAUDE.md count 4864.
- Out-of-repo: worktrees `../fireplace-msg-f5c` (branch) and `../fireplace-msg-f5c-build` (detached `1a5d7ba4`, the drive build) left until the merge; staging left running; drive servers stopped; d210a/d210b site data hold the `f5c-1a5d7ba4` bundle (and "f5edited" pinned); `.planning/build-web-f5c.ps1`, `.planning/f5c-mutants.log` (gitignored).

## Key files
- Edited: `frontend/lib/services/messaging/action_sender.dart`, `frontend/lib/providers/messaging/messaging_provider.box_actions.dart` (comments), `scripts/messaging-mutants.mjs`.
- Tests: `action_sender_test.dart` (+1), `messaging_shell_unanswered_actions_test.dart` (the delete test's body now asserts E19o).
- Read only (load-bearing): `_deleteOverBox` (`box_actions.dart`, removes nothing until a device took it), `messaging_provider.actions.dart` `deleteMessage` (the only caller sending `typeDelete`).

## Verification
- CI: PR #369 head `bfc0ab01`: 14/14 success, incl. "Verify CLAUDE.md frontend test counts" (4864) and E2E wire harness. Master `8db61eff` (the #367 merge): 13/13 success.
- Red first: `fe0023cc` 2 tests red on assertions (`failed` expected, `unconfirmed` actual; `'regret'` expected, `null` actual).
- Full Flutter suite on `b77d57bf`: 4351 passed, 14 skipped (local, +1); analyze 0 warnings/errors; Dart ratchet 2458; metrics S 50, W 9, M 10, P 120 equal; direction OK.
- Mutants: F531-F534 4/4 and F503-F505 3/3 KILLED on `8cc4bd9e`; `--pr F5` 12/12, `--pr F5b` 7/7, `--pr 2.2-2` 23/23 on `1a5d7ba4`.
- Review: two Opus reviewers (fixed point `f0ac2535`): spec met, no scope creep. Fixed: `mayHaveArrived` → `unansweredStands`; F534 added (the "nothing is owed" assertion had no fault); F525's stale wording; E19o row order. Kept: the per-type check in `ActionSender` (one site).
- Drive (staging web `f5c-1a5d7ba4`, d210a/d210b): image deleted with the frame dropped in the page → stays on A, snackbar "Nie udało się usunąć wiadomości u wszystkich. Spróbuj ponownie." at ~15 s, nothing re-sent after a box-only reconnect, no `DELETE /box/media`; deleted again online → gone on both, file deleted. Backend `docker pause` (frame held, flushed on unpause) → B's copy gone, A keeps it, A deletes again. Control: an unanswered pin stands, re-sent 1 s after the box reconnects. Record: `docs/plans/messaging-refactor-archive/f5c/drive.md`.
- NOT driven: a delete only our sibling took (unit-tested, F533), the app closed during the outage, Android, iPhone.

## Notes for next session
- Next action: the owner's merge OK for PR #369 (CI 14/14 on `bfc0ab01`); squash-merge, remove `../fireplace-msg-f5c` and `../fireplace-msg-f5c-build`, comment on #368 that the all-unanswered delete is fixed. Then PR 2.2-3 `ProfileSync` (release-2 design §4; L must reach ≤ 10,500 at the release).
- Owner-owed: the merge of #369. Phase 4: #368 (pin, edit, reaction and a sibling-only delete still lost on a restart; decision 19 / 104). Standing: PWA reopen on 0.2.130; backup passphrase copy.
- NOT verified: sibling-only delete on a device, Android, iPhone.
- Recipe: the box-only outage scaffold of `f5b/drive.md`; for "frame out, answer lost" use `docker pause fireplace-staging-backend-1` (the socket flushes the frame on unpause). A `tab.run` over 30 s resets the tab's viewport: reset it with `page.setViewport({width: 420, height: 860})`.
- Traps (also in `docs/agents/traps.md`, on the branch): a delete for everyone stands only on a frame a device TOOK (E19o).

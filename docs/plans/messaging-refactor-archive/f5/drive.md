# F5 fix (#365): device drive and ledger record

Decision E19m (`docs/plans/metadata-privacy-decisions.md`), owner's choice in program §2.1 item 27: a box frame that went out but whose answer never came (`BoxSendOutcome.unknown`) may be stored, so a box action stands on it and is sent again; a refusal or no connection still undoes it and reports.

## Device drive (2026-12-19, staging `:3100`, backend `059d5786` unchanged)

- **Web:** a release web build of `1515832e` (`GIT_COMMIT=f5-1515832e`, footer `0.2.130 · f5-1515832e · 2026-12-19T06:25:37Z` on both origins), built in a detached worktree (`../fireplace-msg-f5-mut`), served on `:8303` (d210a, A) and `:8304` (d210b, B), headless Chromium with the standalone shim. Each origin was upgraded in place from `pr222`: service worker and Cache Storage dropped, site data kept.
- "Frame sent, answer lost" made with `docker pause fireplace-staging-backend-1` (drive-kit §1); the original F5 path with `page.setOfflineMode(true)`.
- Times are UTC; the diag lines are the page's local time (UTC+1).

| # | Surface | Step | Result | Diag (A) |
|---|---|---|---|---|
| 1 | A → B | A sends "f5target" | B shows it | `BOX_SEND` 07:27:59 |
| 2 | A | backend paused 06:28:08; A pins "f5target" | the pin banner stays on A 2 s and 20 s after the tap (past the 15 s answer timeout); no revert. On `03e76b24`/`pr222` the same step reverted the pin and showed "Nie udało się zmienić przypięcia" | `BOX_ACTION_SEND {t: pin, accepted: 0, unanswered: N}` 07:28:28 |
| 3 | A → B | backend unpaused 06:28:38 | B shows the pin within 10 s; A still pinned: in sync | `BOX_ACTION_RETRY {accepted: N}` 07:28:38 |
| 4 | A | backend paused 06:29:08; A edits "f5target" to "f5edited" | A shows "f5edited · edytowano" 21 s after the send; no revert | `BOX_ACTION_SEND {t: edit, accepted: 0, unanswered: N}` 07:29:26 |
| 5 | A → B | backend unpaused 06:29:38 | B shows "f5edited · edytowano" and the pin banner names it: in sync | |
| 6 | A | A offline (`setOfflineMode`), unpins by the banner's ✕ | the banner stays gone 20 s later; no revert, no snackbar (the F5 path: the socket still looked live, the frame was held) | `BOX_ACTION_SEND {t: pin, accepted: 0, unanswered: N}` 07:30:09; `BOX_ACTION_RETRY {accepted: 0}` 07:30:11 (still offline) |
| 7 | A → B | A online | B's banner gone within 12 s; both unpinned: in sync | `BOX_ACTION_RETRY {accepted: N}` 07:30:39 |
| 8 | A | control: A offline for 51 s, then pins (twice) | the pin reverts at once and "Nie udało się zmienić przypięcia. Spróbuj ponownie." shows (seen 0.3 s after the tap): nothing was emitted, nothing can arrive | `BOX_ACTION_FAILED {t: pin, why: unverified}` 07:31:33, 07:31:51 |
| 9 | A → B | A online, 20 s | B stays unpinned: in sync | |

The diag export (`.planning/f5-drive-diagA.txt`, gitignored) redacts the frame counts as `peer#C`.

Row 8 failed at the route (`unverified`: no device list could be confirmed offline), before any frame was sealed. The `BoxSession` branch "no connection, nothing emitted → `failed`" (F502) is proven by the unit test only.

NOT driven:
- a reaction or a delete for everyone with the answer lost (same `ActionSender.send` branch as the pin and the edit; pinned by F503-F506 and the shell test's delete);
- an unanswered frame on the other readers (a message, a sibling's `alive`, catch-up, the pause): their behaviour is unchanged by design and pinned by F507-F512 only;
- the app closed before the network returns (the retry is RAM only, decision 19: the residual E19m names);
- the box socket coming back before the account socket: the owed frames then wait for the ladder's next step (program §10 row 9, pre-existing); rows 3 and 7 converged on the 30 s step;
- Android, iPhone.

## Mutant ledger

- `node scripts/messaging-mutants.mjs --pr F5` on the fix commit `b124faa9` (detached worktree): F501 KILLED, F502 SURVIVED, F503-F512 KILLED. F502 (no connection read as unanswered) survived because the existing "box not connected" test refuses the address before the box client is reached; the next commit added a sibling-address send with no connection to the F5 session test, and F501, F502 were run again: both KILLED.
- L06 (re-pointed at the ladder's `answered` check) and F102 (spot check): KILLED.
- Review commit `aaf77022` (`answered` renamed `takenOrFull`, anchors re-pointed): `--pr F5` 12/12 KILLED, L06 KILLED.
- Review (two Opus `reviewer` agents, Standards + Spec, fixed point `433bbb55`): no code defect; fixed in `aaf77022`: a wrong comment (`disconnected` before any emit cannot happen for `send`), four doc lines (wire.md item 4, E19m's "at once", program §10 intro, the §7 bullet's length), the `answered` name. Recorded, not fixed: program §10 row 9 (owed frames are not re-sent when the box socket alone comes back; pre-existing E19l gap) and E19m's delete-media residual.
- Red first: commit `8e31fc0f` held the five consumer tests (session mapping, two action-sender, two shell) red against the old `ActionSender` and `BoxSession`, for the right reason (assertions, not compile errors).

# Delete-only undo (E19o): device drive and ledger record

Decision E19o (`docs/plans/metadata-privacy-decisions.md`), owner in program §2.1 item 30: a delete for everyone stands only on a device that took it. A delete whose answers were all lost is failed like a refused one: not done on the sender, reported, owed to nobody. React, pin and edit keep E19m (an unanswered frame stands and is re-sent). Why: since E19m such a delete completed on the sender and was owed in RAM only, so a lost frame plus a closed app left the friend a message the sender could no longer delete (issue #368).

## Device drive (2026-12-19, staging `:3100`, backend `059d5786` unchanged)

- **Web:** a release web build of `1a5d7ba4` (`GIT_COMMIT=f5c-1a5d7ba4`, footer `0.2.130 · f5c-1a5d7ba4 · 2026-12-19T16:03:57Z` on both origins), built in a detached worktree (`../fireplace-msg-f5c-build`), served on `:8303` (d210a, A) and `:8304` (d210b, B), headless Chromium with the standalone shim; each origin upgraded in place (service worker and Cache Storage dropped, site data kept).
- **Scaffold:** the box-only outage of `f5b/drive.md` (a `WebSocket` subclass; `window.__box.swallow` drops the box's `send` frames in the page, so the frame never reaches the server; `window.__box.sockets.at(-1).close()` closes only the box socket) plus `docker pause` of the staging backend for "the frame went out, its answer was lost" (the socket holds the frame and flushes it on unpause, F5's mechanism). Times are UTC.

| # | Surface | Step | Result |
|---|---|---|---|
| 1 | A → B | A sends an image (file chooser) | shown on both |
| 2 | A | box sends swallowed; A deletes the image for everyone at 16:06:30 | the image stays on A past the 15 s timeout; one frame swallowed, no `DELETE /box/media` |
| 3 | A | 16:07:07: A's box socket alone closed, sends let through | a new box socket; NOTHING re-sent (frame log unchanged); B and A both still show the image |
| 4 | A | the same delete again with sends swallowed (16:07:29) | at ~15 s the snackbar "Nie udało się usunąć wiadomości u wszystkich. Spróbuj ponownie."; the image stays |
| 5 | A → B | A deletes it again, box answering (16:08:34) | gone on A and on B; `DELETE /box/media/<id>` 16:08:34 (plan D3 unchanged) |
| 6 | A → B | A sends "f5c flush"; backend paused 16:08:55; A deletes it for everyone at 16:09:08 (the frame left the page) | at ~15 s the same snackbar; the message stays on A |
| 7 | B | backend unpaused 16:09:30 | the flushed frame reached B: "f5c flush" gone on B, still on A (the harmless direction E19o chose); no re-send from A |
| 8 | A → B | A deletes it again, box answering (16:09:48) | gone on A; both sides match |
| 9 | A → B | control (E19m unchanged): sends swallowed, A pins "f5edited" (16:10:03), box socket alone closed at 16:10:24 | the pin stays on A past the timeout with no snackbar; the owed pin went out at 16:10:25; B shows it |

NOT driven: a delete only our sibling took (it still stands, E19l; unit-tested by F533 and `messaging_provider_box_send_test.dart`; d210a has no linked device); the app closed during the outage (#368: after this fix the all-unanswered delete leaves the copy on the sender, by construction); Android, iPhone.

## Mutant ledger

- Red first: `fe0023cc` held two tests red against master for the right reason (assertions): `action_sender_test.dart` (Expected `failed`, Actual `unconfirmed`) and `messaging_shell_unanswered_actions_test.dart` (Expected `'regret'`, Actual `null`).
- `node scripts/messaging-mutants.mjs --pr F5c` on `1a5d7ba4`: F531, F532, F533 KILLED.
- Re-pointed: F503/F504 at `|| mayHaveArrived` (renamed `unansweredStands` in review), F505 at its `answers.contains(unknown)`. `--pr F5` 12/12, `--pr F5b` 7/7 (F524 dropped earlier), `--pr 2.2-2` 23/23 KILLED on `1a5d7ba4`.
- Review (two Opus `reviewer` agents, Standards + Spec, fixed point `f0ac2535`): spec met, no scope creep. Fixed: `mayHaveArrived` renamed `unansweredStands` (an unanswered delete MAY have arrived; the flag says whether it counts); the "nothing is owed" assertion had no fault behind it, so F534 (a failed delete still owes its frames) was added; F525's description and a mutants comment still described E19m; the E19o decision row moved after E19n. Kept: the per-type check sits in `ActionSender` (one site; the owe bookkeeping lives there).
- One existing test body edited by the behaviour change (program §7 row 2026-12-19 F5c): the shell delete test asserted E19m and now asserts E19o.
- On the review head `8cc4bd9e`: F503-F505 and F531-F534 7/7 KILLED. The review commit changes no runtime behaviour in `frontend/lib` (a local renamed), so the drive on `1a5d7ba4` stands for it. Full Flutter suite on `b77d57bf` (same `frontend/lib` behaviour): 4351 passed, 14 skipped locally (+1); `flutter analyze` 0 warnings/errors; Dart ratchet 2458; metrics S 50, W 9, M 10, P 120 equal the baseline; direction OK.

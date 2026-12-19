# F5 follow-up (E19n): device drive and ledger record

Decision E19n (`docs/plans/metadata-privacy-decisions.md`), owner in program §2.1 item 28: (1) owed box frames go out again at every box ready, a box-only reconnect included (program §10 row 9); (2) a delete for everyone that no device of the friend took (only our own devices took it, or no answer came) keeps its box file until the box's 14-day expiry.

## Device drive (2026-12-19, staging `:3100`, backend `059d5786` unchanged)

- **Web:** a release web build of `9b134abe` (`GIT_COMMIT=f5b-9b134abe`, footer `0.2.130 · f5b-9b134abe · 2026-12-19T07:10:17Z` on both origins), built in `../fireplace-msg-f5b-mut`, served on `:8303` (d210a, A) and `:8304` (d210b, B), headless Chromium with the standalone shim; each origin upgraded in place (service worker and Cache Storage dropped, site data kept).
- **Box-only outage, on demand:** an init script subclasses `WebSocket`. A socket that sends `40/box…` is the box connection (the account socket uses the root namespace). While `window.__box.swallow` is set, its `42/box,<id>["send",…]` frames are dropped in the page and never reach the server: the box's 15 s answer timeout fires (`unknown`). `window.__box.sockets.at(-1).close()` then closes ONLY the box connection; the account socket stays up. A second init script logs every XHR/fetch method and path (`window.__xhr`).
- Times are UTC (the page's frame log); the ladder's first retry would come 30 s after the owe, i.e. about 45 s after the tap.

| # | Surface | Step | Result |
|---|---|---|---|
| 1 | A | box sends swallowed; A pins "f5edited" at 07:12:31 (the frame swallowed) | the pin stays on A past the timeout, no snackbar |
| 2 | A → B | 07:12:49: A's box socket closed, sends let through | a new box socket; the owed pin frame went out at 07:12:50 (1 s after the drop, about 26 s before the ladder's step); B shows the pin |
| 3 | B → A | B sends an image (file chooser); A shows it | `POST /box/media` 07:13:40 |
| 4 | B | box sends swallowed; B deletes the image for everyone at 07:14:08 | the image is gone on B; NO `DELETE /box/media` (the delete stood on an unanswered frame only); A still shows it |
| 5 | B → A | 07:14:32: B's box socket closed, sends let through | the owed delete went out at 07:14:33; the image is gone on A |
| 6 | B → A | control: B sends another image and deletes it for everyone with the box answering | `DELETE /box/media/<id>` at 07:14:58 (plan D3 unchanged for a delete a device took); gone on A |

The drive above ran on `9b134abe`. The review commit `b99943e7` renamed `onConnectionReady` → `onEachReady` and `ActionDelivery.taken`/`unanswered` → `peerTook`/`unconfirmed`, and narrowed the file decision to a FRIEND device taking the delete (a copy only our sibling took no longer counts). Re-driven on `b99943e7` (footer `0.2.130 · f5b-b99943e7 · 2026-12-19T07:23:54Z`), same scaffold:

| # | Step | Result |
|---|---|---|
| R1 | A unpins (banner ✕) with box sends swallowed, 07:25:37 | stays unpinned past the timeout, no snackbar |
| R2 | A's box socket alone closed 07:25:54 | owed unpin out at 07:25:55; B unpinned |
| R3 | B sends an image (`POST /box/media` 07:26:07), deletes it for everyone with sends swallowed (07:26:24) | gone on B; no `DELETE /box/media`; A still shows it |
| R4 | B's box socket alone closed 07:26:49 | owed delete out at 07:26:50; gone on A; still no `DELETE` |
| R5 | control: B sends another image and deletes it, box answering | `DELETE /box/media/<id>` 07:27:08; gone on A |

The sibling-only case is unit-tested (F527, F528), not driven: d210b has no linked device.

NOT driven: the old build's timing on the same steps (the red-first unit tests carry it: on `f1b8c193` the session never reported a second ready and `ConnectionProvider` re-sent nothing); the 14-day expiry itself (server reaper, unchanged); Android, iPhone.

## Mutant ledger

- Red first: `f1b8c193` held three tests red against the old behaviour for the right reason (assertions): the session's second ready, the `ConnectionProvider` re-send on a confirmed box reconnect, the box file of an unanswered delete.
- `node scripts/messaging-mutants.mjs --pr F5b` on `13f450fc`: F521, F522, F523, F525, F526, F527 KILLED; F524 ("the re-send also looks up the device lists") SURVIVED: `refreshBoxDeviceLists` looks up nothing a connect already verified, so the fixture cannot tell it from `retryNow`. The fault and its assertion were dropped in `9b134abe` (a test no plausible bug fails is deleted).
- `--pr F5` 12/12 KILLED again; A01, A04 (re-pointed at `ActionDelivery`) KILLED.
- Review (two Opus `reviewer` agents, Standards + Spec, fixed point `84b945af`): one spec gap fixed (a delete only our sibling took still deleted the file: `ActionDelivery.peerTook` now counts the friend's devices only; F527 re-pointed, F528 added); a timer race in the new session test replaced by polling for the reconnect; names (`onEachReady`, `delivery`, the box-actions test title); `refreshBoxDeviceLists` calls `resendOwedFrames`; program §6 rows P and tests updated; long doc lines split.
- On the review head `b99943e7`: `--pr F5b` F521-F523, F525-F528 7/7 KILLED; `--pr F5` 12/12 KILLED; A01, A04 KILLED. Full Flutter suite (services, providers, screens, widgets): 4350 passed, 14 skipped locally (+5); `flutter analyze` 0 warnings/errors; Dart ratchet 2458; metrics S 50, W 9, M 10, P 120 (+1, `resendOwedFrames`), baseline committed.

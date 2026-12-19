# PR 2.2-3 (`ProfileSync`, the sending half): device drive and ledger record

## Device drive (2026-12-20, staging `:3100`)

- **Web:** a release web build of `372a8dae` (`GIT_COMMIT=r223-372a8dae`, footer `0.2.130 · r223-372a8dae · 2026-12-19T23:03:34Z` on both origins), built in a detached worktree (`../fireplace-msg-2.2-3-c2`), served on `:8303` (d210a, A) and `:8304` (d210b, B), headless Chromium with the standalone shim; each origin upgraded in place (service worker and Cache Storage dropped, site data kept). The page hooks count A's box `send` frames (and can swallow them) and B's `/box/media` fetches.

| # | Surface | Step | Path | Result |
|---|---|---|---|---|
| 1 | A, B | Settings footer | | `r223-372a8dae` on both |
| 2 | A → B | A changes the photo (user card, "Zmień zdjęcie", file picker) | `setOwnProfilePhoto` → `BoxProfileSync.setOwn` → upload → `_announce` | one `POST /box/media`, one box `send`; B fetched the file in the same second and shows the new avatar |
| 3 | A → B | A removes the photo ("Usuń zdjęcie", confirm) | `removeOwn` → cleared reference | one `send`; B shows the initials "D" |
| 4 | A | A sets a photo with its box `send` frames swallowed (in place of design §9's "friend's device offline": a friend's box queue takes frames while its device is offline, so that leaves no debt) | the frame gets no answer (15 s) → not taken → the debt stays (`avPending`) | nothing reached B in 18 s |
| 5 | A → B | A's box socket alone closed and reopened | (box ready) | nothing re-sent: see the observation below |
| 6 | A → B | A's page reloaded (an app restart with the photo still owed) | box first ready → `onBoxReady` → `syncOwnPhoto` → `sync` | the frame went 2 s after the reload; B shows the photo |
| 7 | A → B | A sets a photo with `send` swallowed, then BOTH sockets closed (account + box reconnect) | `onConnect(true)` → the device-list pass → `onReady` → `syncOwnPhoto` | the owed frame went 1 s after the sockets came back; B fetched the file |
| 8 | A → B | A logs out (data kept) and back in, then sets a photo | `clearAll` → `reset(signOut)`, fresh connect → `reset(freshConnect)`, then `setOwn` | the frame went at once; B fetched the file 1 s later and shows the new avatar. This shows the module working after a sign-out and sign-in, NOT the reset's effect: a new photo has a new counter, so its frames go either way; the reset is seen only on a debt a device partly took (two friend devices or a sibling), which these accounts cannot make. R-Q1 and R-Q2 pin it |

Observation (pre-existing, NOT caused by this PR): a lost `profile` frame is not re-sent when only the box socket reconnects (step 5). The photo pass runs from the device-list pass of an account connect (`onReady`, `messaging_provider.dart`) and from the box's FIRST ready (`onBoxReady`, `box_friend_read.dart`); neither call site is in this PR's diff. The debt is persisted (`avPending`), so it goes at the next account connect or app start (steps 6, 7). On a real network loss both sockets drop together (step 7).

NOT driven:
- a linked sibling (the staging accounts have none): the sibling seal and its no-permit hand-over are pinned by the module test (Q10, Q12, against the test copies of the seals) and through the shell's own seals by the shell test (Q20, Q21, added by the review);
- the sign-out reset's effect on a device (step 8);
- the refresh before a friend request or an accept (`refreshIfStale`, four first-contact call sites): needs a photo older than 7 days and a new friend; pinned by Q14, Q16 and the existing first-contact suites;
- Android, iPhone.

## Mutant ledger

- Commit 2 (`0d260ff7`, old code behind the adapter), in a detached worktree: `--pr 2.2-3` Q01-Q19, R-Q1-R-Q3: 22 KILLED; U04, P01 (re-pointed in commit 1): KILLED.
- Head `372a8dae`, the whole ledger: 243 faults, 241 KILLED, R03 and O05 SURVIVED as recorded; R-Q4 (the module built with a frame sender of its own, head only) among the killed. The shell test file of `372a8dae` (R-Q4's test included) also ran green on the commit-2 tree.
- Review fix: Q20 and Q21 (Q10 and Q12 through the shell's own `ownLiveDevices`, `encryptForOwnDevice` and `_sealFriend`), named by the new shell test, which also ran green on the commit-2 tree; `--pr 2.2-3` on the review tree: 25/25 KILLED (Q01-Q21, R-Q1-R-Q4).
- Q10 is the design's fault retargeted (release-2 review): this device has no sibling address, so dropping the self check sends no frame; the test asserts that the debt clears.

## Recipes

- **A box frame with no answer, on demand:** the page hook from `../f5b/drive.md` with `window.__box.swallow = true` swallows A's `42/box,…["send"` frames; the send times out after 15 s as `unknown`.
- **Both sockets dropped:** CDP `page.setOfflineMode(true)` does NOT close an open WebSocket (the box and account sockets stayed up through 4 s offline). Install `window.WebSocket = new Proxy(WebSocket, {construct: …push to window.__allSockets…})` with `evaluateOnNewDocument`, reload, then `for (const s of window.__allSockets) s.close()`.
- **Log back in on a drive account:** the password is the `password` key of the gitignored `.planning/messaging-refactor/drive-2.1-0-accounts.json` in the main checkout; read it in the kernel, never print it.

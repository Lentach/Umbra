# PR 2.2-2 (`OwedFrameLadder` + `ActionSender`): device drive and ledger record

## Device drive (2026-12-19, staging `:3100`)

- **Web:** a release web build of commit 3 `938fc69f` (`GIT_COMMIT=pr222`, footer `0.2.130 · pr222 · 2026-12-19T05:29:20Z`), built in a detached worktree (`../fireplace-msg-2.2-2-c2`), served on `:8303` (d210a, A) and `:8304` (d210b, B), headless Chromium with the standalone shim. Each origin was upgraded in place from `pr221`: service worker and Cache Storage dropped, site data kept.

| # | Surface | Step | Path | Result |
|---|---|---|---|---|
| 1 | A | Settings footer | | `0.2.130 · pr222` |
| 2 | A → B | A sends "pr222 target" | message send; the owe site goes through `OwedFrames.owe` / `nextSeq` | B shows it |
| 3 | A → B | A reacts 👍 | `_reactOverBox` → `ActionSender.send` | B shows 👍 1, also after a reload of B |
| 4 | A → B | A edits it to "pr222 edited" | `_editOverBox` → `send` | B shows "pr222 edited · edytowano" |
| 5 | A → B | A pins it | `_pinOverBox` → `send` | the pin banner on both |
| 6 | A → B | A unpins (banner ✕) | `_unpinOverBox` → `send` | the banner gone on both |
| 7 | A | A offline (`setOfflineMode`), pins | `send` false → revert → `reportFailure` → `failures` → `boxActionFailures` → chat screen | banner reverted, then "Nie udało się zmienić przypięcia. Spróbuj ponownie." (seen about 10 s after the tap; the box's answer timeout is 15 s, `box_client.dart:193`) |
| 8 | A → B | A back online | | **B shows the pin A reverted** (finding F5 below) |
| 9 | A → B | A pins, then unpins, online | `send` | both in sync again |
| 10 | A → B | A deletes "pr222 edited" for everyone | `_deleteOverBox` → `send` | gone on both |

NOT driven:
- a partial take (one device took a frame, another refused) and the ladder's retries: a box queue of an OFFLINE device still takes frames, so a refusal needs a box error on one queue only, which no drive tool produces. Pinned by L01-L10, A01, A02, A08 and the existing retry tests (`messaging_provider_box_actions_test.dart`, `messaging_provider_box_send_test.dart`);
- a reaction failure (`toggleReaction`'s own `Future<bool>`, no stream), logout/login, Android, iPhone.

## Finding F5 (pre-existing, NOT caused by this PR): an action reported failed offline can still be delivered

- What: A pins while offline. Within the box's 15 s answer timeout (the drive saw about 10 s) the send answers "no device took it", so A reverts the pin and shows the failure. When the network returns, the browser flushes the held websocket frame and B applies the pin. A and B now disagree, until A pins or unpins again.
- Same mechanism as baseline finding F1 (`docs/architecture/messaging-baseline-0.2.128.md`): the browser holds the frame while the old box socket is not yet closed and sends it on reconnect. F1's fix (a peer's receipt promotes the kept message) covers messages only. Actions have no receipt and no repair.
- Reproduced on master `03e76b24` (`GIT_COMMIT=master-03e76b24`, same origins and accounts): 1 of 2 runs leaked. On `pr222`: 1 of 1. Timing-dependent, as F1 was.
- The send path is unchanged by this PR (both reviewers compared it line by line); the timeout and the socket are in `services/box`, untouched.
- Not fixed here: a structural PR changes no behaviour. A fix is a behavioural PR under the lock (failing test first), and the owner decides.

## Mutant ledger

- Commit 2 (`ff380e8c`, old code behind the adapter), in a detached worktree: `--pr 2.2-2` L01-L11, R-OW, A01-A09: 21 KILLED; U03 (re-pointed): KILLED.
- Commit 3 (`938fc69f`): the whole ledger, 196 faults: 194 KILLED, R03 and O05 SURVIVED as recorded.
- Review fix (`c40bd6e2`): A10 KILLED (new, named by the new shell test); L11, R-OW, A09 KILLED again on the edited shell test.
- Merged as `2fb6dbda` (#364), tree equal to `c40bd6e2`.

## Recipes

- Build: the command of `drive-kit.md` §2, run in a detached worktree of the commit with `GIT_COMMIT=pr222` (the master comparison: a worktree of `03e76b24`, `GIT_COMMIT=master-03e76b24`), served with `python -m http.server <port> --bind 127.0.0.1` on `:8303`/`:8304` so the same site data is used. Local copies of the scripts: `.planning/build-web-2.2-2.ps1`, `.planning/build-web-master-03e76b24.ps1` (gitignored).
- Swap the served build under a live tab: unregister the service worker and delete Cache Storage in the page, then `goto` the origin (site data stays).
- Keep every drive cell under 30 s: a cell that times out resets the tab's viewport, and a backgrounded cell released both tabs; reopening without `headed: false` landed in a different (windowed) Chromium profile with no session.

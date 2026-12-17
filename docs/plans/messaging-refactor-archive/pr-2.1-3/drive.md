# PR 2.1-3 (`FrameSender`): device drive and ledger record

## Device drive (2026-12-17, staging `:3100`, backend `059d5786`)

- **Web:** a release web build of the head `229d2af4` (`GIT_COMMIT=pr213`, footer `0.2.128 · pr213 · 2026-12-17T01:46:53Z`), built in a second detached worktree (`../fireplace-msg-2.1-3-build`), in headless Chromium with the standalone shim. Each origin was upgraded in place from `pr212`: service worker and Cache Storage dropped, site data kept.
  - Origins: `:8303` d210a (A), `:8304` d210b (B), `:8301` bla1216 (C).
- **Android:** emulator `umbra_drive`, bla1216's linked device, with a debug APK of the head installed over `pr212` (`install -r`, no uninstall).

| # | Surface | Step | Path through `FrameSender` | Result |
|---|---|---|---|---|
| 1 | A | Settings footer after the upgrade | | `0.2.128 · pr213` |
| 2 | A → B | send "s1 pr213 a to b" | `route` → `seal` → `deliver` (message) | B shows it; A's tick turns ✓✓ |
| 3 | B → A | the ✓✓ on A | `route(peerOnly)` → `seal` → `deliverOne` → `noteAnswers` (receipt) | delivered tick on A |
| 4 | B → A | send "s2 pr213 b to a" | message path | shown on A |
| 5 | A | edit s1 to "s1 pr213 edited" | action path (`deliver`, `message: false`, quiet) | B shows the new text with "edytowano" |
| 6 | B → A | send an image (file picker) | `permitFor` before the upload, `route`, media frames | A shows it, decrypted |
| 7 | A | react 👍 to s1 | action path | B shows the 👍 1 chip |
| 8 | A | delete s1 for everyone | action path | gone on A and B |
| 9 | emulator | open the chat after the upgrade | sibling copy queued while off | "reply to samsung" (sent from C) is there |
| 10 | emulator | send "pr213android" | `route` with the sibling C, sent copy | ✓ on the emulator; C shows it as its own |
| 11 | C | send "pr213 web sibling" | sent copy to the emulator | the emulator shows it |
| 12 | A | log out (data kept), log in again, send "s3 pr213 after relogin" | `clearAll` → `reset(signOut)`, account scope, new connect's lists | B receives it |

NOT driven:
- a full queue (`queue_full`) and its probe on a device (pinned by S09-S11, S17, S22, S26, S27);
- the relay and the relay vouch (`rl`) on a device (S30, S31);
- the Samsung (attached, not unlocked this session) and the Xiaomi (release-gate phone, left alone);
- the typing line (the receipts-and-typing switch is off on these accounts);
- first contact, a revoked device, a new device life, the daily `alive`, iPhone.

## Mutant ledger
- Commit 2 (`e8d431c7`, old code behind the adapter): S01-S31, P06, P07: 33 KILLED. After the commit was amended (`df007209`: the dispose test replaced), S26, S27, S29 re-run: KILLED.
- Commit 3 (`e872fb17`): the whole ledger, 145 faults: 143 KILLED, R03 and O05 SURVIVED as recorded.
- Head (`229d2af4`, after the review fixes): S01-S31, P06, P07: 33 KILLED.

## Recipes
- Commit-2 ledger in a second detached worktree (`../fireplace-msg-2.1-3-c2`) while commit 3 is written in the main one.
- `tab.run` runs in its own runtime: pass values in with `{args: [...]}`, never by closure.
- Emulator composer at 1080×2400: `input text <word>` in one call is fine; the send button with the keyboard up sits at (963, 1431).

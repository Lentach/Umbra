# PR 2.4-1 (`DeviceLists` + `DeviceSeals`): device drive, 2026-12-22

Release web build of `93088425` (label `pr241-93088425`, seen in the app's footer) on staging `:3100` (backend 0.2.128, `059d5786`). Three clients, each its own Chrome profile in standalone mode: A (device 1 of account A), N (linked to A during the drive), B (the friend). Accounts new for this drive. No phone and no emulator: the moved code has no platform branch. After this build only the ledger text of DL41 and docs changed.

## Steps

| # | Step | Seen |
|---|---|---|
| 1 | A finds B by handle and asks; B accepts; one message each way (script step 11) | Request, accept and both messages arrive; A's first message gets its second tick |
| 2 | N logs in as A and is linked (code typed on A, same check number on both) | A lists device 2. B adopts the list N's handoff carries (`BOX_LIST_CARRIED adopted`) with no lookup |
| 3 | B, then N, then A send one message | All three on A and on B, once each, in order; N shows the three sent since it was linked. B's send is 2 frames, 1 before the link |
| 4 | A sets a profile photo | B (chat header) and N (own profile) show it; `PROFILE_ANNOUNCED all: true`, `BOX_PROFILE_TAKEN` on B |
| 5 | A removes N | N is signed out (`device_revoked`). A: `BOX_SELF_QUEUE_ROTATED {gone: [2]}`, `BOX_OWN_LIST_ANNOUNCED {all: true}`, once. B: `BOX_LIST_CARRIED adopted`, `BOX_FRIEND_QUEUE_ROTATED` |
| 6 | B and A send again | Both arrive; B's send is 1 frame again |
| 7 | A and B reload (cold start), one more message each way | History whole, both messages arrive |

- **Lookups:** every `DEVICE_LIST_FETCH_EMIT` on A and B names the own account and stands at a connect or a list change; none beside a message or a friend's frame.
- Nothing withheld, refused or failed in either diagnostic log.

## Not driven

- An account switch in the middle of a read or an announcement (unit tests only).
- A friend whose list the server owes after more than 30 days off the box (DL18), a full queue, the account-delete goodbye under an unjudged journal (DS06), `rl` on a handoff (DS16).
- Android and iPhone. The 4a release script drives Android.

## The final tests on the old code

The final test bodies and fakes, put on commit 2's tree and its `setUp` (the old code behind the adapters): 31 of 32 green. The red one is DL39's: commit 1 had dropped the second look at the held list after a failed lookup, which commit 4 restored.

## Recipes

- OMP's shared Chromium keeps the sessions of older drives on every origin staging allows. Start own Chromes (drive kit §3a: `--user-data-dir`, `--remote-debugging-port`, `--app`) and attach with `browser.targets({app: 'http://127.0.0.1:<port>'})`, then `browser.open({name, app, target})`.
- Click `flt-semantics-placeholder` once after a load; then every control has a name and a rectangle to click.
- After the first send the composer takes no inserted text: the page's field and the app's are apart. Click the chat background, empty the page's `textarea`, click the composer, then `Input.insertText`.
- A value behind a copy button (link code, diagnostic log): replace `navigator.clipboard.writeText` in the page, click the button, read what it was given. The PC's clipboard is never touched.

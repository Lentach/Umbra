# PR 2.5-2 (`FriendshipEnd`, `FriendshipNews`: how a friendship ends, and the word about one): device drive, 2026-12-24

Two release web builds beside each other: the new one is this PR's code (tree `05e6eccc` of `frontend/`), the other one master `b269adfa` (tree `c40ff23b`), the oracle. They ran on a small server of their own: two containers from the staging image (backend `838e1fca`, no difference to master under `backend/`) with an empty database in memory, reached by Chrome's `--host-resolver-rules`. Nothing ran on staging. Six clients, each its own Chrome profile, accounts new for this drive: per build one account with two linked devices (A1, A2) and a friend with one (B). Every step ran on both builds at the same time with the same script.

**How the two were compared.** After each step the script reads all three devices of a build: is the other one a contact, the rows of the chat list, the timer line above the text box, the rows of the chat. Then the new lines of the app's diagnostic log about requests, friendships, goodbyes, copies between own devices, timers and lookups (a start empties that log, so it is read before each one too). Names, tags and times are taken out, and every line of one build must equal the same line of the other. In every step below they did.

## Steps

| # | Step | Seen, on both builds |
|---|---|---|
| 1 | A1 invites B, B accepts, a text from each device | Contact and chat on all three, on A2 without a tap; the three texts on all three. `BOX_FRIENDSHIP_MADE` on each |
| 2 | The timer, one hour: on from A1, off from A2, on from B with a text from each, off from B | The line "Znikające · 1 godzina" stands on all three or on none after each of the four. The texts sent under it show `59m` on all three, and still do when it is off |
| 3 | A2 closed. A1 blocks B. A2 starts again | The page closed after 473 ms (master 472). Contact and chat gone on all three, B in the block list of A1 and of A2. `BOX_FRIENDSHIP_ENDED` on each |
| 4 | Unblocked on A1 and on A2 (an unblock stays on its device, program §10 row 64). B's own invitation still stands on B; A1 invites B | The two invitations cross: friends on all three without a tap. No old text in the new chat; the three new ones on all three |
| 5 | B removes A | 474 ms (485). Contact and chat gone on all three |
| 6 | Friends again, texts. A1, on a line of 300 ms, removes B; then it starts again on a good line | 1,284 ms (1,278). Gone on all three, on A1 also after the start |
| 7 | B invites, A1 accepts, texts. "Delete the chat on this device" on A1, then a start of A1 | The chat is empty on A1, also after the start, and B is still a contact; A2 and B keep the three texts |
| 8 | B starts over: browser data gone, the same account under new keys, a text | "Writes from a new device" on A1 and A2. One tap takes it on each (273 to 285 ms), the text that waited is there, then a text from each on all three |
| 9 | A1 deletes the account | `BOX_ACCOUNT_GOODBYE {told: 1, missed: 0}`. Contact and chat gone on B, also after a start; A1 and A2 stand at the sign-in page |
| 10 | Across the builds: B of the new one invites the friend of master's; timer on from one, off from the other, texts, removed by the other | As in steps 1, 2 and 5, at both ends |

## Not as planned: three mistakes of the script, none of the app

- **Step 1 ran twice.** On an empty server the accounts are 1, 2, 3 and 4, and the diagnostic log writes `me` over the own account number wherever that number stands: `devices: 1` read `devices: me` on account 1. With accounts from 731 up the lines were the same.
- **Step 4 was to be "B invites, A1 accepts".** The first tap on "Unblock" hit the middle of the row, which does nothing, so B invited while still blocked; A's devices dropped that invitation, as they must, and on B it stands as waiting. Then came the real unblock and the crossing above. "B invites, A1 accepts" is step 7.
- **Step 9 stopped once at the password box,** which shows dots to a script too, and went on from there.

## Not driven

- **Android: not with this half.** An emulator as the second device played steps 1, 2, 3, 5 and 9 the same afternoon with PR 2.5-3: `../pr-2.5-3/drive.md`, there 11, 14, 17, 15 and 19.
- An iPhone.
- **A friend with several devices:** tests only (FE01, FE02, FE17, FE35, FE38). B had one.
- Tests only as well: a goodbye the box does not take (FE07), an account deleted right after the start (FE08), a friend whose clock runs ahead (FE20), a search answer that names another account (FE21, FE22).

## Recipes

- **Give the accounts of an empty server high numbers** before the first registration: `select setval(pg_get_serial_sequence('users','id'), 730)`.
- **The server itself:** one start with `NODE_ENV=development` makes the tables, the second with `production` is the live server's way. A restart clears the limits per address (30 sign-ins and 60 `subscribe` in 15 minutes, 10 registrations an hour).
- **A slow line for one client only:** `slow-line.mjs` before the server, and that client's `--host-resolver-rules` maps the build's address to it.
- **A row may be one node.** In the block list the whole row is the button "Unblock" for a script; the real one stands at its right end. Look at a picture before the first tap on a new page.

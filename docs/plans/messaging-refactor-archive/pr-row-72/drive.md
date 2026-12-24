# Row 72 (a new account and its copy of the contacts): device drive, 2026-12-24

Two release web builds beside each other, the same script on both at the same moment. **Before:** #436 (tree `40f58ec5` of `frontend/`). **After:** this change on #433 (tree `2e880d80`). Between them lie only this change, #433 and the version line. A small server of their own, from the kit (`scripts/situations`); nothing ran on staging. All accounts new for this drive.

## New accounts, twelve on each build at each speed

| | Before | After |
|---|---|---|
| 60 ms there and back, an idle PC: no copy on the server after the first sign-in | 0 of 12 | 0 of 12 |
| 400 ms there and back: the same | 12 of 12 | 0 of 12 |
| The next start asks for the password to make one | 12 of 24 | 0 of 24 |

Nothing was refused: each of the twelve asked once, heard "no copy" and sent nothing.

The line decides, not the PC: what counts is which of two answers comes first. At 60 ms the earlier counts of the same day were 5 of 12 on a busy PC, 2 of 7 in the kit with nothing beside it and 0 of 19 on a quiet one.

## Phones

| What was done | Before | After |
|---|---|---|
| Signed up at 400 ms, a friend made, a second phone linked at once | No copy; the second phone shows "Brak czatów" | The copy is there; the second phone has the friend |
| An empty browser signs in at 60 ms: its friends given back in that first session | 5 of 5 | 5 of 5 |
| The same at 400 ms | 0 of 5 | 5 of 5 |
| A phone linked at 400 ms, one brought back with the twelve words at 400 ms | Not played | The friend in the first picture, never an empty list; the next start the same, and it asks nothing |
| An account without a copy: a second browser signs in, gives up at its gate and is closed; then the first phone starts | The second one's EMPTY copy went out; the first phone asks no more and cannot write its own | Nothing went out; the first phone still asks, and the password typed there makes the copy with its friend |
| The first question for the profile and the first for the copy get lost, the app tries again by itself | A new account has no copy, an empty browser no friends in that session | The copy is there, and so are the friends |

## Row 74, for the record

The second browser of the last line but one, linked afterwards without a new sign-in, has no friends on either build. After: `CONTACT_BACKUP_LOCKED {wraps: 1, hadSecret: false}`, the copy stands under the first phone's key and this one has another. Before: its own empty copy is what stands there.

## Not driven

- Android, an iPhone, Safari: no line of the change depends on the platform.
- Tests only: a sign-out while a question waits (NC06), "no row" answered behind the landed copy (NC02).
- By reading only: two installs of a new account that both hear "no keys yet" in the same second. One copy wins, as before.

## Recipe

- **The server's limits count per address:** ten copies and thirty questions about one a minute, thirty sign-ins in a quarter of an hour, ten sign-ups an hour. In a drive everybody has the same address, so start the server anew before every four accounts; else a refused copy looks like a lost one. More accounts than ten: rows in `users` with the tag and the password of the first.
- **A question that covers the app:** behind the sheet for the password no button of the app can be found. Look for the sheet or the app; the first count here took twelve such starts for apps that did not open.
- **Lose only the first try:** a page route that aborts the first GET of `/users/me` and of `/backup/contacts` and lets everything after it through.
- **An account without a copy, on purpose:** delete its row in `contact_backups` while its phones are closed.
- The picture of a phone that was just linked shows the notice "To urządzenie jest połączone i gotowe" over the first row: the friend stands beneath it. The log says it: `BOX_ROUTES {friends: 1, …}`.

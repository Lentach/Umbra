# Web 0.2.143: the release build as a whole, and the live version, 2026-12-24

What changes for a person on the web:

- **The chats are there at once after the passcode** (#419). When the code was typed before the server had answered, the list said "Brak czatów", and it stayed so until the app was opened again or the line broke.
- **A friend who lost every phone and started the account over is no longer silent** (#431, row 65; driven there: `../pr-row-65/`): a line in the chat, a tap leads to the check of the numbers.

Live for the first time, and nothing a person sees: the end and the beginning of a friendship as modules of their own (#428, #434).

## Before: the finished build, 17:03 to 17:28

The one build of `76976ba7` (#437). Driven was a copy that differs from it in one string, the server's address. The old page is the finished 0.2.142, `ab21f1f2`, with the same string changed. The server: two containers of our own from the staging image (`838e1fca`; `backend/src` is the live one). Chrome, a profile for each device: A and N are two devices of one account, N with a passcode; B is the friend; D somebody new.

| Step | Seen |
|---|---|
| All three on 0.2.142: texts, two photos, two voice notes, a passcode on N | 17 rows each |
| The new version over it on all three; back to 0.2.142 over the same profiles; forward again | 17 → 17, 20 → 20, 23 → 23 rows on each device; after each change everybody hears everybody within 0.1 s |
| A break of 20 s, twice | The first text 5.1 and 4.3 s after the line is back |
| The texts written during the break, "Ponów" | Each once on every device |
| The friend invites somebody, they accept, the friend taps the name on the line at the top (0.2.142's cure) | The new chat opens |
| **N starts while the server is away, the code is typed, the server comes back** | **0.2.142: "Brak czatów", and still so when the server is back. 0.2.143: the chats at once** |
| A invites D, D accepts, a text each way; the timer on one minute, a text; the timer off, a text; A removes D; A invites D again, a text each way. N looks on | Contact, gone and contact again on all three; every text on both sides and on N; the text with the timer is gone on both sides after a minute, the one after it stays |
| `scripts/situations` on the finished files themselves | `passcode` 11 of 11, `reset` 13 of 13. On 0.2.142's code `passcode` had 7 of 11, and `reset` was wrong at "the old friend" |

## After: the live version

Published at 17:30 (16:30 UTC) with `deploy-web.ps1 -SkipBuild`, after a dry run that compared the saved live folder on the server (100 files) with the live one. `version.json` says 0.2.143, `76976ba7`; `main.dart.js` as served is the finished one, byte for byte; the smoke check passed. The server was not touched: 0.2.140, `4ba7a4d7`, the same containers. The sign-in page in a fresh profile loads without an error of the app; nobody signed in there. The way back: the folder `~/web-rollback-ab21f1f2` on the server.

## Not driven

A real phone, an iPhone, Safari. A history of more than 40 rows. Both erases and an old voice note (0.2.142 did both; nothing about them changed).

## Recipes

- **The passcode before the server:** stop the server's container, start the device, type the code, look at the list, start the container again. One start of each version says everything; a slow line shows the fault only in some of the starts.
- **"Brak połączenia" on one device of a kit, while `curl` reaches the server:** that device goes through a line of its own (`--host-resolver-rules`), and the line is not running. Chrome says `ERR_CONNECTION_REFUSED` for that one address only.

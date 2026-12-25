# Web 0.2.144: the release build as a whole, and the live version, 2026-12-24 and 25

What changes for a person on the web:

- **A new account keeps its contacts from the first minute** (#439, row 72; driven there: `../pr-row-72/`). Before, a sign-up on a slow line could leave the account without its copy of the contacts: a second phone linked right away then said "Brak czatów"; without a second phone, the next start of the first one asked for the password. (These are two different people. The text of #444 joins them in one sentence.)
- **Our second device and a friend who has new keys: one half of that mistake is cured** (#436, row 66; driven there: `../pr-row-66/`). Only if that device is opened before the first one has sent its copy, which can take up to six hours; later it is row 71. Nobody is promised anything.

Live for the first time, and nothing a person sees: what happens to a message that comes in, as modules of their own (#438); the web's part of #433.

## Before: the finished build, 22:26 to 23:08

The one build of `17d6dda8` (#444). Driven was a copy that differs from it in one string, the server's address. The old page is the finished 0.2.143, `76976ba7`, with the same string changed. The server: two containers of our own from the staging image (`838e1fca`; `backend/` is the live one, line for line). Chrome, a profile for each device: A and N are two devices of one account, N with a passcode; B is the friend; D somebody new.

| Step | Seen |
|---|---|
| All three on 0.2.143: texts, two photos, two voice notes, a passcode on N | 17 rows each |
| The new version over it on all three; back to 0.2.143 over the same profiles; forward again | 17 → 17, 20 → 20, 23 → 23 rows on each device; after each change everybody hears everybody within 0.1 s |
| A break of 20 s, twice | The first text 2.2 and 4.8 s after the line is back |
| The texts written during the break, "Ponów" | Each once on every device |
| The friend invites somebody, they accept, the friend taps the name on the line at the top | The new chat opens |
| A invites D, D accepts, a text each way; the timer on one minute, a text; the timer off, a text; A removes D; A invites D again, a text each way. N looks on | Contact, nothing, and contact again on all three; the texts each way on both sides and on N; the text with the timer comes to D and is gone on both sides after a minute, the one after it is on D (these two were not looked for on N) |
| **A text file and a PDF, both ways** (owed since `../pr-2.4-4/`) | Each once on all three devices, and saved from the chat they are byte for byte the files, on the friend's device and on N |
| **Two texts for a page that is really hidden** (owed since `../pr-2.4-4/`) | "Umbra / New message", then "Umbra / 2 new messages"; the page still says `hidden`. Shown again: 2 unread in the list, each text once, and no card is left once the chat is open |
| **A text for a hidden page whose chat is muted** (owed too) | No card in 12 s; shown again: 1 unread and the text, once |
| N starts while the server is away, the code is typed, the server comes back | The chats at once, on both versions |
| At the end, all of it | 39 rows on each of the three, none twice, none unsent or unreadable; nothing waits on the server |
| **`scripts/situations`, all five, on the finished files themselves** | 65 of 65: a second device is linked 19, a device is removed 12, the web with a code 11, a new phone with thirty friends 10, all keys are lost 13 |
| **A sign-up on a line of 400 ms, a friend, a second phone linked at once**, on the finished files of both versions | 0.2.143: no copy on the server and "Brak czatów" on the second phone, 3 of 3. 0.2.144: the copy is there, the second phone has the friend, all three write to each other, and the next start of the first phone asks nothing, 4 of 4 (three beside 0.2.143, one alone) |

In the first picture of that second phone the friend's row lies under the line "To urządzenie jest połączone i gotowe." for the 2.5 s the line stands there; it was seen by eye in the round that looked again without the line.

## After: the live version

Published on 25 December at 02:21 (01:21 UTC) with `deploy-web.ps1 -SkipBuild`, right after the saved live folder on the server (100 files) had been compared with the live one once more. `version.json` says 0.2.144, `17d6dda8`. All 66 files of the build stand on the server byte for byte, the 34 packed copies unpack to the same bytes, and `main.dart.js` as served is the finished one. The smoke check passed. The server was not touched: 0.2.140, `4ba7a4d7`, the same containers. The sign-in page in a fresh profile loads without an error of the app; nobody signed in there. The way back: the folder `~/web-rollback-76976ba7` on the server.

## Not driven

Before it went live: a real phone, an iPhone, Safari. On the live version: anything behind the sign-in page. A history of more than 40 rows. Both erases and an old voice note (0.2.142 did the erases; nothing about them changed).

## Recipes

- **The card of a page that is really hidden.** A page that a driver is attached to stays `visible`, and the permission for cards ends with the connection that gave it. So: `Browser.grantPermissions` over a connection to the browser itself, kept open; a new start of the page, so that it registers its worker; then let go of the page and minimise its window (`../tools/hide-window.js`). The cards are read over a raw connection, `getRegistration('/web-push-scope/')` and `getNotifications()`, and the page says `hidden` before and after. A browser without the switches that keep a hidden page awake is hidden like a person's; `--suppress-message-center-popups` with `--disable-features=NativeNotifications` keeps the cards off the screen of whoever sits at the PC.
- **A document out of a chat:** `Browser.setDownloadBehavior` with a folder, a tap on the row, "Pobierz", then the hash of what was saved against the file.
- **A window under a full-screen game draws 1.5 pictures a second.** A script that taps "back" a second time after 900 ms hits the button that lies there by then. Wait until the page has changed, not for the clock.

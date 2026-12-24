# Web 0.2.142: the release build as a whole, and the live version, 2026-12-24

What changes for a person on the web: the first tap on a new friend's chat (#426). Rebuilt underneath: catch-up between an account's own devices (#417, #421; driven there: `../pr-2.5-1/`, `../pr-row-1/`). This is the version as it went out, all of it together for the first time. 0.2.141 is not used on the web: the number belongs to Android's way-back file.

## Before: the finished build, 13:04 to 13:32

The one build of `ab21f1f2` (#430). Driven was a copy that differs from it in one string, the server's address. The old page is the published bundle of 0.2.139, `af3c97fe`, with the same string changed. The server: two containers of our own from the staging image (`838e1fca`; its `backend/` is the live one, file for file), because one step deletes waiting messages. Three devices: A and N of one account, N with a passcode, and B, the friend.

| Step | Seen |
|---|---|
| All three on 0.2.139: texts, two photos, two voice notes | 17 rows each |
| The new version is put in its place, the pages stay open | The old pages go on, send and get |
| N is closed for 685 s; three texts and a photo of the friend and two texts of the own device wait for it and are deleted on the server, as if they had run out. Its next start is 0.2.142 | The passcode asks, a wrong code is refused. N asks A (still on 0.2.139) and stores 6 of the 23 messages it is offered; the photo opens; 17 → 23 rows, none gone, none twice, in the right order |
| The new version over the old one on all three; back to 0.2.139 over the same profiles; forward again | 23 → 23, 26 → 26, 29 → 29 rows on each device; after each change everybody hears everybody within 0.1 s |
| A break of 20 s on a line of 50 ms, twice | The first text 3.1 and 5.1 s after the line is back (0.2.139: 2.6 to 5.6 s) |
| The texts written during the break, "Ponów" | Each once on every device |
| The friend invites somebody, they accept, the friend taps the name on the line at the top, as a finger does it | The new chat opens |
| The passcode turned off, the next start | No lock, 36 → 36 rows |
| "Erase everything" from Settings and from the lock screen | The app's own one-line note is left; a new sign-in works |

## The first tap (#426), before and after

0.2.139: for 2.5 s after the acceptance a tap on the friend's name does nothing, 12 of 12 rounds. With the change 12 of 12 open the chat; 6 of 6 as a finger does it, at the line's edges too. Just below the line the second row opens, and a line without a button lets the tap through, as before.

## After: the live version

Published at 13:36 (12:36 UTC) with `deploy-web.ps1 -SkipBuild`, after a dry run that saved the live folder on the server (100 files) and compared it. `version.json` says 0.2.142, `ab21f1f2`; `main.dart.js` as served is the finished one, byte for byte; the smoke check passed. The server was not touched: 0.2.140, `4ba7a4d7`, the same containers, the Android offer 20140. Every one of the 65 files the site serves was then compared with the build by a second pair of eyes: all the same. The sign-in page in a fresh profile loads without an error and asks only our host and the fonts'. Nobody signed in. The way back is the saved folder, `~/web-rollback-af3c97fe`; its two `mv` were not run, 0.2.139 over data of 0.2.142 was (above).

## Not driven

A real phone, an iPhone, Safari. A history of more than 36 rows. Playing an old voice note, saving an old photo (0.2.139 did both; nothing about them changed).

## Recipes

- **A tap is not a tap while the accessibility tree is on.** Our browser kits switch it on to read the page (`flt-semantics-placeholder`). From then on the browser gives a click to the tree's element under it, not to what lies on top: a thing without an element of its own is tapped THROUGH, and a click can reach the app by both ways. For the question "what catches this tap": start the page anew, tap by place, read the tree only afterwards, and look at a picture from right before the tap.
- **After such a start the app may ask first** ("Chroń swoje kontakty", while the copy of the contacts is still due): the question lies over the list, and the tap goes to it. The picture shows it, a result does not.
- **A device misses messages:** a server of your own, the queues counted before it closes and after the texts were written, only those that grew are emptied, with the server's own counters (`../pr-2.5-1/drive.md`, Recipes). Then 11 minutes. In the app's log: `BOX_SYNC_ASKED`, `BOX_SYNC_IMPORTED | offered, stored`; on the other device `BOX_SYNC_ANSWERED`.
- **The passcode of a try lives in the driver's memory only:** write it down for a restart of the driver, or the profile is lost.
- **Rehearse the kit on a stand-in first** (any build of the same code): four faults of the kit came out before the real build stood, none after.

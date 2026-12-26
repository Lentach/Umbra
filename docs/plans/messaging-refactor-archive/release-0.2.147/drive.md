# Web 0.2.147: the release build as a whole, and the live version, 2026-12-25 and 26

What changes for a person on the web:

- **What you type stays in its chat** (#464), also when you edit a message, give the edit up, or look into another chat. It is only in memory: a reload empties the field.
- **A photo or a GIF that broke off while loading comes by itself, or with a tap** (#460). Before, it stayed broken until the next start.
- **The search says what is wrong with a name** (#458): the number is missing, or the name cannot exist. Before, it waited ten seconds and blamed the connection. Spaces around the `#` do not matter any more.
- **"Zapisano kopię" only when the copy was saved** (#459).

#462 is Android only.

## Before: the finished build, 25 December, 16:44 to 17:36

The one build of `4e826efe` (#470). Driven was a copy that differs from it in one string, the server's address. The old page is the finished 0.2.144, `17d6dda8`, with the same string changed. The server: two containers of our own from the staging image (`838e1fca`; `backend/` is the live one). Chrome, a profile for each device: A and N are two devices of one account, N with a passcode; B is the friend.

| Step | Seen on 0.2.147 | On 0.2.144 |
|---|---|---|
| A history (17 rows, photos, voice notes), the new version over it, back, forward again | 17, 20, 23 rows on each device, none gone, none new; after each change everybody hears everybody within 0.2 s | |
| A break of 20 s, twice | The friend's text 4.1 and 1.7 s after the line is back; the red texts tapped once: each once on all three | |
| The first tap on a new friend's line; invite, accept, timer on and off, remove, invite again | Right on all three devices | |
| 20 texts each way at once; 12 each way with one line cut for 10 s; 40 that waited while the app was closed | 40 of 40, 24 of 24, 40 of 40 on both sides, none twice, in order; nothing left on the server | |
| A text file and a PDF both ways; a really hidden page; a muted chat | Byte for byte, each once; one card, then "2 new messages"; no card | |
| A name without its number; one nobody can have; spaces around the `#`, with somebody never searched before | Said after 0.5 s; found after 0.5 s | "Sprawdź połączenie" after 10.2 s; nothing in 15 s |
| A photo and a GIF broken off while loading | By themselves 24 s after the line is back; with a tap 0.2 s after it, the chat open all the time | Broken for good, a tap does nothing |
| Half a sentence: an edit sent, an edit given up, another chat, two chats side by side | There each time, and nowhere readable in what the browser keeps; gone after a reload; empty once sent | Lost each time |
| **WebKit 26.5** (Playwright's; the engine of the iPhone): start, wrong code, right code, text and photo both ways, padlock, away for 30 and 70 s (played), typed text | 22 of 22 | 11 of 11 |
| **`scripts/situations`, all five, on the finished files themselves** | 65 of 65 | |

**The app lock with two real tabs**, for the first time in a browser: `frontend/docs/passcode-lock.md`, "Driven in a browser".

## After: the live version

Published on 26 December, 01:06:05 to 01:06:23, with `deploy-web.ps1 -SkipBuild`, right after the saved live folder (100 files) had been compared with the live one. The smoke check passed, `main.dart.js` as served is the finished one, all 66 files fetched from outside are the build's, the containers were not touched. A second look at 01:37: the same. The way back: `~/web-rollback-17d6dda8`.

## Not driven

An iPhone, a phone, the app on the home screen, a real push. Behind the sign-in page of the live version.

## Older faults seen on the way

- Two tabs of the web open: only the one opened last shows new texts; the other has them after its next start (#472).
- After signing in with the app lock on, the code can be asked once more than needed (#473).

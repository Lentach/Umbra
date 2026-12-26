# Web 0.2.150: the release build, and the live version, 2026-12-26

What changes for a person on the web:

- **Chats are no longer lost (#488).** Three ways led there: the app lock turned on in two tabs one after the other; the old code typed in one tab after the lock was turned off in another (0.2.149 survives this one, it would have come with #482); "Log out" with "Usuń też dane Umbry z tej przeglądarki" and a sign-in on the same page, with or without the lock.
- **After such an erase every other open tab forgets the person as well** and shows the sign-in page.
- **The lock's time counts in a hidden tab, too (#482):** when it is up, the page locks itself there.
- **A tab that goes away hands its messages over (#482).**
- **A chat that is not read yet no longer says "Brak wiadomości" (#483):** it says "Wczytuję wiadomości…", or without a line "Brak połączenia. Czat wczyta się, gdy połączenie wróci."

## The erase and the lock in two tabs: before and after

Real tabs of one Chrome window, throwaway accounts, one server. "Lost" = after closing and opening the browser the list says "Brak czatów". Each play ends with the browser closed and opened again, every message looked for.

| Play | 0.2.149 | 0.2.150 |
|---|---|---|
| Lock off in tab B, the old code in tab A | nothing lost | right |
| No lock; turned on in B, and in A as well | **every chat lost** | right: A starts anew and asks for B's code |
| The code changed in B, the old one typed in A | looks lost until the next start | right: the old one does not open, the new one does |
| Erase and a new sign-in on the same page, lock on | **what the next person wrote is lost** | right |
| The same without a lock | **the same** | right |
| The same with a second tab open, with and without a lock | without a lock: the second tab goes on showing the erased person | right: it starts anew at once |
| "Nie pamiętam kodu", erase, a new sign-in | | right |
| The friend writes one text after the other while everything is erased | | nothing of the erased person comes back |
| The second tab has no line during the erase | | it starts anew 3 s after the line is back; an unsent text typed there meanwhile stays on the disk, the next person has everything |
| **Android 16, the app's own encrypted store:** erase, a new sign-in without closing the app | **lost** | right, with the next Android version |

Each open store holds its keys in memory. The erase therefore runs twice: forget, wipe, forget, wipe. In a build with readable names every touch of the storage was written down with its time: from the first forgetting to the wipe 1 ms, then, about 20 ms later, the sign-out opened a store once more (`clearBoxUnsent`), and the second round took that away.

## Before: the finished build, 09:12 to 09:40

The one build of `b1b5830f` (#490 on `974f6932`). The old page is the finished 0.2.149, `ba4f389b`. Server and devices as at 0.2.147 (`../release-0.2.147/`). "Try" = played on the build of `c70ba1c2`: the same tree, but built in a worktree without `deploy-web.config.ps1`, so without the GIF search; a second build there with the key was the release byte for byte, except for the second of the build, the service worker's number, the build id and line endings in `jsqr.js`.

| Step | Seen on 0.2.150 |
|---|---|
| `scripts/situations`, all five, on the finished files and on the try build | 65 of 65, twice |
| Lock at once, after 1 min, after 1 h, side by side; 0.2.150 over 0.2.149, back, forward | 57 of 57 |
| Lock 1 min and 1 h (try) | 37 of 37 |
| Two tabs; work in hand: an upload, a recording, half a sentence (try) | 30 of 30; 19 of 19 |
| Slow line, sign-in with the lock on, leaving in the wrong moment | 50 of 50 |
| The friend's second tick waits for the code | 13 of 13 |
| A window beside another one | 16 of 17: the driven window never loses the focus, so no card is made; the same on 0.2.149 |
| WebKit 26.5, 0.2.149 and 0.2.150 over it | 22 of 22 |
| A history of 0.2.149 on three devices, the new version over it, back, forward (try) | 19, 22, 25 rows on each, none gone, none new; everybody hears everybody within 0.2 s |
| Two breaks of 20 s; the red texts tapped once (try) | The friend's text 3.0 and 2.4 s after the line is back; each red text once on all three |
| Invited, a text each way, the timer on and off, removed, invited again, on three devices (try) | Right; at the end 32 rows on each, none twice, none unsent, nothing left on the server |
| GIF search | The question, one word, one GIF, the friend has it |
| A chat that is not read yet (#483) | "Wczytuję wiadomości…", without a line "Brak połączenia. Czat wczyta się, gdy połączenie wróci."; "Brak wiadomości" only in an empty chat |
| The list, a chat, the settings, the lock screen beside 0.2.149 | The same to the last pixel |

## After: the live version

Published on 26 December, 09:44:16 to 09:44:35, with `deploy-web.ps1 -SkipBuild`, right after the saved live folder (100 files) had been compared with the live one. The smoke check passed, `main.dart.js` as served is the finished one, all 66 files fetched from outside are the build's, the sign-in page opens and shows `b1b5830f`, the server's log stayed without an error, the containers were not touched (server 0.2.145, `166b4add`). The way back: `~/web-rollback-ba4f389b`; before the upload it was compared file by file and played on copies on the server.

## After: the phone's browser, 10:33 to 13:14

These three plays belonged before the release and were missing there. Chrome 133 on Android 16 (emulator), lock after 1 minute, the finished files of both versions.

| Play | 0.2.149 | 0.2.150 |
|---|---|---|
| Android's file picker open for 70 s, closed with "back" | not played | right: the chat is still open, nothing starts anew |
| A file sent just before leaving, back after 150 s | right | right: the friend has it after 2 s, the lock asks, it stands once in the chat |
| A file that needs 85 s, back after 150 s | **does not arrive** | **does not arrive**: on the return a red "Nie udało się przesłać" for about 2.5 s, no row in the chat |

The last one is no change: the code that sends a file is the same in both versions. The page seems to stop sending once the phone's browser is in the background; the slowed line alone lets the same 4 MiB through in 85.5 s. On 0.2.149 the emulator drew nothing in that play, so the result was read from the page's text and at the friend's; the red text was seen there in a run with a slower line.

## Not driven

An iPhone, a real push card, a computer that was asleep. A tab that still runs 0.2.149 beside one on 0.2.150 does not look at the disk: until it is loaded again, chats can still be lost from there. After "I forgot the code" on Android the loss is cured in the code and reaches the phones with their next version; there somebody who has lost nothing can still be told that stored messages were lost (#493).

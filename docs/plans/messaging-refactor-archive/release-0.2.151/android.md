# Android 0.2.151 over the published 0.2.145 and 0.2.137, 2026-12-26

Tag `v0.2.151` on `ef14677e`, the commit of web 0.2.151. Against 0.2.145 (the code of 0.2.140 plus the app lock): 103 commits without the merges, 51 of them in `frontend/lib` (153 files); nothing under `frontend/android`, no new package, no line of the server. Both hashes: `docs/runbooks/android-release.md`. The way back: `way-back.md` beside this page.

## The update, row by row

| Android | On | File | Server | Before → first start → second start | Gone |
|---|---|---|---|---|---|
| 11 | emulator | **the signed file** over the published one | live | 14 → 15 → 19 | none |
| 11 | emulator | **the signed file, offered to 0.2.137 and taken by taps** | live | 14 → 15 → 17 | none |
| 11 | emulator | the tag's code for the test server, two friends | staging image | 23 → 24 → 28, 31 at the third start | only the deleted one |

- On the test server the history held a reply, an edit, a reaction, a pin, a photo and a voice note from each side, **a red text and a text that waited for a friend's new key.** Both stood as before and went once after a tap.
- Signed in as before, the first install date kept, the lock asks after more than a minute, a wrong code is refused. An old photo opens, the old voice notes play, two new ones sound 4.8 and 5.0 s of five.
- Signed out and in again: the same 31 rows. The app's log has none of the lines that `docs/runbooks/android-update-signs.md` calls a loss.
- **Push to the closed app,** live server: the card after 4.0 s, twice; a tap opens the app, the lock stands before it (closed for 68 s), the card goes once the text is read.
- **Android 10** starts with the signed file in 1.1 s; the form and the keyboard are right.

## The offer, taken by somebody with 0.2.137

Offered since 20:36 UTC. Minutes before, the published 0.2.137 was signed in on the live server with a friend, ten texts, two photos and two voice notes, and closed. After the offer: a cold start, "Nowa wersja aplikacji, 0.2.151, Pobierz" above the chats, Chrome, the install, "Open". The pages are those of `docs/runbooks/android-update-signs.md`, word for word. Still signed in, the line gone, also at the second start; the installed file has the signed hash. The server was healthy after 10 s, and the web server's error log has no line of that evening.

## On a real phone, after the offer

A Xiaomi with Android 11 and MIUI 12.5, by the owner's yes, 21:08 to 21:36 UTC. The published 0.2.145 with a real account in it took the offer by taps alone: the pages are in `docs/runbooks/android-update-signs.md`. Signed in as before, the same chat list at the first and at the second start (the app swiped away in between), first install date kept, the installed file has the signed hash. Then with one throwaway friend on the live server:

| What | Seen |
|---|---|
| Texts, replies, edits, photo, voice note, short video, ping, both ways; an invitation, a heart and a deletion for both from the phone | right |
| A file and a GIF from the friend | right. From the phone not played: MIUI drops a script's tap on a file in Android's picker, and the GIF search was off |
| Push: the app behind; swiped away; swiped away and the screen off for 5 minutes | the card after 0.5 s, 3.7 s, 3.3 s. The phone hung on its charger, so it never slept deeply |
| Keyboard and message box | one tap opens it, the box goes up with it and back down, also after Home |
| A text without a line (Wi-Fi off for a minute) | red with "Ponów" at once; it does not go by itself when the line is back; one tap, at the friend once |
| The app's log | no line of a loss |

**A phone whose clock is ahead shows quick answers the wrong way round, on its own screen only.** Its clock was 1.9 s ahead of the friend's, and the friend's answer came sooner than that: it stood above the text it answered, twice. At the friend the order was right.

## What Android gets for the first time

Android 16, the tag's code built for the test server, friends in browsers on 0.2.151. 47 numbered checks, 46 right; the other one stands under "Two things" below.

| What | Seen |
|---|---|
| Both ways, the app open | 23 of 23: friendship, texts, replies, reactions on, changed and taken back, pins, edits, photo, voice note, deletion for both, the timer |
| INTO the phone with the app behind, and closed (#438): a text with its edit, a reply, a reaction, a photo, a voice note, a deletion | right, both; the deleted one never shows |
| An edit, a heart and a pin without a line (#368) | "Czeka na wysłanie. Pójdzie samo, gdy wróci połączenie."; after the app was closed they go within 2 s; also when the app is killed 7 s after the line died in silence |
| A lost answer (#479) | red, "Znajomy mógł ją już dostać."; one tap, at the friend once |
| A photo deleted during its upload | gone here, never at the friend |
| "Usuń" then "Zablokuj", 0.8 s apart on a slow line (#468) | blocked, their new invitation does not show |
| The phone's own keyboard, "Odpowiedz", Home and back | right in seven looks |
| A second device, the phone as the first and as the new one | the same six digits, every text everywhere once, a friend made on the one is on the other |
| Closed and switched off for 15 minutes, the three texts no longer on the server (#421) | the other device brought all three texts 4.8 s after the start |

**"I forgot the code" with chats in it (#490), Android 11:** erased, signed in again without closing the app, a text each way, closed by Android, started: both are there. 0.2.149 lost them (Android 16, `../release-0.2.150/drive.md`).

## Two things that are not as they should be

- **#493 is real.** A message deleted, the code "forgotten" seconds later, half a minute at the sign-in page: the next sign-in is greeted by the page "Lokalna pamięć tego urządzenia została utracona". Nothing is lost by it, and everything works after "Kontynuuj".
- **Two texts over a silent break can stand the wrong way round at the friend** until he opens the chat again. Old: by reading, 0.2.145 does the same; #479 has it.

## Recipes

- **Eyes that need 10 ms instead of 2 s.** `uiautomator dump` starts a program for every look and waits until nothing moves. A small class run by `app_process` keeps one connection to the accessibility tree open: one line in, one line out; it taps, holds, swipes and types too. With it the kit of `scripts/situations` drives the app on an emulator as it drives a browser: private diary repository, `designs/android-update-kit/0.2.151/` (`eyes/Eyes.java`, `phone.mjs`, `driver.mjs`).
- **Any server for the app:** the test build speaks to `localhost:3100`; `adb reverse tcp:3100 tcp:<port>` leads it to a server or a slow line of your own.
- **A tall screen shows every row at once:** `wm size 1080x4800`; `wm size reset` before anything about the keyboard.
- **The copied twelve words** can only be read by the shell user, not by root.
- Android 16's emulator dies when the message menu opens (`traps.md`, Vulkan): `--ez enable-impeller false`. When an emulator dies, the last minute of the app's store goes with it (program §10, row 42).

## Not shown

- A month of history, a phone on its side, a phone that sleeps deeply on its battery.
- A file and a GIF sent from an Android phone.
- An update from anything older than 0.2.137.

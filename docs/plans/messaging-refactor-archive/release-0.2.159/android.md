# Android 0.2.159: photos, voice notes, videos and files that did not go out stay

Against the published 0.2.157: #549, #550, #551 and #552 (#455). No new package, nothing under `frontend/android`, no change in the encryption files; the server stays as it is. How it works: `frontend/docs/e2e-invariants.md` (the entry and its file), `frontend/docs/composer-media.md` (the send).

## What people get

| When | 0.2.157 | 0.2.159 |
|---|---|---|
| A photo, voice note, video, GIF or file did not go out, then the app is closed, crashes, or the phone is restarted | Gone | There, with its picture or sound; "Retry" sends it |
| One that waits for a friend's new device, then the app is closed | Gone | There, still waits |
| A waiting one is refused, or gets no answer for two minutes | Waits again; the texts behind it too | Red with "Retry"; the texts go |
| No room for it (a nearly full phone, more than 200 MB waiting) | Gone at closing | The row says "Keep Umbra open until this is sent" |
| The message, the chat or the friend is deleted, a sign-out, "I forgot the code" | - | The file goes too |

**With the update itself** what is still red and was never uploaded in 0.2.157 is lost: that version keeps it in memory only. The release page says so.

## The tries

GitHub's own build of pull request #559, signed for tries on the PC, against a test server with the live server's code. Its tree is the tree of the tagged commit. After the tag GitHub's real file was compared with it: 503 entries, 500 the same; in the three `libapp.so` not one byte of machine code and no text differs but commit and time.

| Round, release files on an Android 11 emulator closed off from the live server | Result |
|---|---|
| The published 0.2.157: two friends, 14 rows, among them photos and voice notes from both sides, a red text, a red photo that was uploaded already, a text that waits for a friend's new device. The app's own offer, by taps alone | 17 s from "Pobierz" to the open app; no row gone or moved; the red ones went once each, the waiting one after its tap; the same rows at a second start |
| A photo, a voice note, a video, a PDF and a text without a line; closed; opened | All five there; "Retry" sent each once; no file left |
| A red photo deleted by hand, one never uploaded and one uploaded | File, own copy and key gone; the friend got nothing |
| The way back 0.2.160 over it and forward again, with unsent ones of every kind | `way-back.md` |
| The published 0.2.145, then straight 0.2.159: 7 rows, two of them red | None gone or moved; the red ones went once each; a new unsent photo stays |
| The real file (`dcce1d4a0bf3883c…`), by the app's own offer over the published 0.2.157, a red text and a photo that never went up in it | 12 s of taps; 5 rows before and after; the red text went once; the photo that 0.2.157 had only in memory is gone, as said above. A new unsent photo and voice note stay after closing and went once each |

| Round, test builds of the same app code | Result |
|---|---|
| Every kind of attachment without a line, ended by closing, a crash, the phone switched off; in the middle of an upload; opened again without a line | There; each sent once |
| A power cut 3 s and 6 s after an upload | Red with its picture, sent once. In the first seconds after the tap it is gone, as a text is |
| A nearly full phone, and one with nothing free | The sentence; sent while the app was open, or once there was room |
| A chat cleared, a friend removed, "delete all messages", a timer, a sign-out, "I forgot the code", each with an uploaded photo and one that was not | No unsent file left; the friends got nothing |
| A 16 MB video that waits, a text behind it, a slow line | The text went, the video red after two minutes, sent once |
| A Samsung (Android 15) and a Huawei (Android 10), a test copy: a voice note and a photo taken in the app, without a line, swiped away | Gone with 0.2.157; there with the new code, each sent once |

One picture could not be loaded at the friend in the first round: the test server had been started anew in between and keeps its files in its container. From 0.2.145, without that, it loads.

## On the live server

2026-12-29, 18:54 to 19:11: two throwaway accounts, each on an Android 11 emulator, both deleted in the app at the end (the server answers 401 for both). The signed file, before it went to the server:

| Round | Result |
|---|---|
| The published 0.2.157 with 9 rows, among them photos and voice notes from both sides; the friend on the published 0.2.145. Closed, a text meanwhile, the file over it | No row gone or moved, the text there; the same at a second start |
| A photo, a voice note, a video, a PDF and a text to the friend; a photo, a voice note and a text back | Shown on both sides |
| No Wi-Fi and no mobile data: a photo, a voice note, a video, a text; closed; opened, still without a line; the line back | All four there; "Retry" sent each once; no file left |
| A push to the closed app, twice | A card after 4.6 and 4.9 s; the tap on it opens the app |

At 19:04 the file went to the server, at 19:05 it was offered. The friend's 0.2.145, signed in and closed before that, took the offer by taps alone: 20 s from "Pobierz" to the open app, 26 rows before and after, none gone. Then a text and a photo each way with 0.2.159 on both.

That offer needed a second try: the Chrome 83 of that emulator, used before, loaded the file and closed its tab together with its own question. Not the app, and not a Chrome of today: `../../../runbooks/android-update-signs.md`.

## Known and left

- An uploaded one that ends by its timer, its age or a sign-out leaves its own encrypted copy on the phone, without a key: #555.
- "Retry" more than 14 days after the upload brings the message without its picture: #553.
- Deleted during its upload and a quick sign-out and sign-in: read, not seen: #556.
- Red texts on a phone with nothing free are lost at closing: #557. A GIF that was never fetched has a "Retry" that does nothing: #558.
- Opened without a line, a chat shows only what did not go out: #456, as before.

## Not shown

- A real iPhone; the app builds from this code.
- This very file on a real phone: there a test copy of the same code ran.
- A real mobile line; cut and slow lines were made on the PC.
- 32-bit phones; Android 7 to 9, 12 to 14 and 16.
- A phone that runs full in the middle of an upload.

# Android 0.2.161: a message with a timer waits until it is opened

Against the published 0.2.159: #568 (#532, one half of #531), decision 176. No new package, nothing under `frontend/android`, no change in the encryption files, no new kind of record; the server stays as it is.

## What people get

| When | 0.2.159 | 0.2.161 |
|---|---|---|
| A received message in a chat with a timer is not opened for a day | Gone, nobody is told | There, with its number in the list, for up to 30 days; its time starts when the chat is opened |
| It arrives more than a day after it was sent | A flash of 0.1 s, then gone | There |
| A pinned message whose time is over | With #568 alone its words would have stayed in the bar | Bubble and bar go together |

**What it costs:** an unopened message can lie on the friend's phone for up to 30 days, and once the sender's own copy has ended they can no longer delete it there. **Once, with the update:** what an older version stored and nobody opened still goes one day after it was sent. The receiving phone decides: on an older version nothing changes.

## The tries

| Round, a test copy of this code on two real phones (Samsung, Android 15; Huawei, Android 10) | Result |
|---|---|
| The released code; a friend whose clock stands 26 h back sends a text, a photo and a voice note | Never shown, on both phones |
| The new code over it, the same again | All three there on both; the Huawei's list says 3; on the Samsung still there after the app was swiped away and opened |
| A timer of 41 s, text, photo, voice note, unopened for 52 s (Huawei), then opened | There, then gone after 40.7 s (Samsung). The Huawei put its screen out after 29 s, its rows were gone at the next look; a text watched to its end there: 41.2 s |
| Pinned before the chat was opened | Bubble and bar go together: 40.8 s and 41.2 s |
| A photo from the phone's own camera and a voice note, from each phone to the other, the timer on, both clocks right | There, gone 40.9 s and 41.0 s after the opening; the sender's copy 41 s after the send |
| The encrypted files of what had ended | Wiped about five minutes later; those of the seven-day messages stay |

The clocks and settings of the two phones were not touched; an installed Umbra there was only looked at.

GitHub's own build of pull request #570, signed for tries on the PC, on an Android 11 emulator closed off from the live server. Its tree is the tree of the tagged commit.

| Round, release files | Result |
|---|---|
| The published 0.2.159 with 12 rows, one of them red, and one with a seven-day timer that nobody had opened; the app's own offer, by taps alone | 13 s from "Pobierz" to the open app; no row gone or moved, the unopened one with its number; the red one went once; the same rows at a second start |
| A text, a photo and a voice note a day old, unopened; closed and opened | All three in the chat |
| A timer of 20 s, unopened for more than 24 s, then opened | There, then gone after 21.1 s |
| The way back 0.2.162 over it and forward again | `way-back.md` |

## On the live server

2026-12-30, 20:41 to 21:16: two throwaway accounts, each on an Android 11 emulator, both deleted in the app at the end (the server answers 401 for both). The signed file (`56fcc0a2bebf78fa…`), before it went to the server:

| Round | Result |
|---|---|
| The published 0.2.159 with a few texts, the friend on the published 0.2.145; closed, a text meanwhile, the file over it | No row gone or moved, the text there; the same at a second start |
| A photo, a voice note, a video, a PDF and a text to the friend; a photo, a voice note and a text back | Shown on both sides |
| The friend sets a timer of 41 s and sends a text and a photo; unopened for 63 s, the app closed and opened meanwhile | Both there with their number; gone 40.9 s after the opening |
| No Wi-Fi and no mobile data: a photo, a voice note, a video, a text; closed; opened, still without a line; the line back | All four there; "Retry" sent each once; no file left |
| A push to the closed app, twice | A card after 4.9 and 5.3 s; the tap on it opens the app |

At 21:12 the file went to the server, at 21:14 it was offered. The friend's 0.2.145, signed in and closed before that, took the offer by taps alone: 19 s from "Pobierz" to the open app, 23 rows before and after, none gone. Then a text and a photo each way with 0.2.161 on both.

The first two pushes of that round never came. Not the app: both emulators had been started from one image and were one phone for Google, so A's pushes went to B (`../../../agents/traps.md`). With Google's services off on B, and once the app had proved its address again, they came.

## Known and left

- An unread message can lose its number in the list after a restart when it is older than the newest one already seen in that chat (it came late); the message is there. Older than this version: #453.
- An own message with a timer that never went out is lost silently at a restart: #569.
- A pinned message deleted "for me" keeps its words in the bar until the next start: #571, older than this version, seen on 0.2.159.
- For about a day after the update: a message stored by an older version, never opened and then pinned by the friend, can keep its words in the bar until the next start. By reading.
- The other half of #531: a chat left open while the phone sleeps can show an ended message for up to a second.

## Not shown

- A whole real day of waiting on a real phone: the friend's clock was turned back instead. On an emulator the phone's clock was moved by up to three days.
- This very file on a real phone: there a test copy of the same code ran.
- A real iPhone; the app builds from this code. The web test version (0.2.151) keeps the old rule.
- 32-bit phones; Android 7 to 9, 12 to 14 and 16.

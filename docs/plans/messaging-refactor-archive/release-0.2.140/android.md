# Android 0.2.140 over the published 0.2.137, 2026-12-24

Tag `v0.2.140` on `4ba7a4d7`. New for Android: the message box after the keyboard is gone (#415), and #410 and #411, which the web has had since 0.2.139. Both hashes: `docs/runbooks/android-release.md`. The way back: `way-back.md` beside this page. The steps and the recipe are those of `../release-0.2.137/android.md`; here stands what was different.

## The update: rows of the chats, compared row by row

| Android | On | File | Server | Before → first start → second start | Gone |
|---|---|---|---|---|---|
| 11 | emulator | **the signed file** | live | 14 → 15 → 18 | none |
| 16 | emulator | **the signed file** | live | 14 → 15 → 18 | none |
| 11 | emulator | the tag's code for the test server | staging | 14 → 15 → 18, later 19 after one deletion | only the deleted one |
| 15 | **a Samsung** (arm64, its own keyboard) | the tag's code for the test server | staging | 57, 22 and 1 → the same → the same; a new friend's chat 3 → 7 | none |

- 14 rows are five texts, a photo and a voice note from each side. One text more came each time while the app was closed; then a text and a photo out, a text in, 35 to 40 s in the background, closed by Android, a second start.
- Signed in as before, the first install date kept. The hash of the installed app was the signed file's.
- **Push to the closed app,** live server: woken 4.4 s after the friend began to type, on 11 and on 16.
- Android 11, staging: old and new photos open, old and new voice notes sound to their end; signed out and in again, the same 19 rows; the app's log has none of the lines that `docs/runbooks/android-update-signs.md` calls a loss.
- Android 10 starts and its keyboard moves the page as before (the code of #415, sign-in form only).

## The message box (#414, program §10 row 60)

"Held" = the app's process stopped from outside for 150, 300 or 600 ms from the moment it is left: a phone with much to do.

| Where | Way | Published 0.2.137 | With the cure |
|---|---|---|---|
| Android 11, sign-in form | Home and back, held | 15 of 15 wrong | 0 of 15 |
| Android 11, a chat | Home and back, held | 15 of 15 wrong | 0 of 15; **the signed file:** 0 of 12 |
| Android 11, a chat | the gallery and back, held | 0 of 15 | 0 of 15 |
| Samsung, Android 15, a chat | Home 6 times, gallery 4 times, not held | not tried | 0 of 10 |
| Android 16, a chat | Home and back, not held | not tried | the signed file: 0 of 3 |

One tap afterwards brings the keyboard, the letters land, a half-written text is still there: 10 of 10 on the emulator, 1 of 1 on the Samsung.

## As somebody who is offered it

Offered since 09:55:55 UTC by the way of the runbook, "Rehearse the update, then give it out", item 7: the server deployed anew from `4ba7a4d7` in 57 s, healthy after 10 s, the smoke check passed before and after. Right after it, live, Android 11: the published 0.2.137, signed in, showed the line at its first start. By taps only, page by page as in `docs/runbooks/android-update-signs.md`: 19 rows before, 19 after, 21 at the second start (a text each way in between), none gone; signed in, the line gone, the installed file is the signed one. The three accounts of the day were deleted 36 minutes after the first sign-up; the server answers 401 for each.

## What came to Android for the first time

- **Two devices of one account** (the phone and a browser): a text from each of three sides stood everywhere once. A friend accepted on the phone 6 s after a break of 20 s: the browser had the friend 1 s later, and the friend's first text stood on both.
- **A break of 20 s in the phone's line alone:** the friend's text was on the phone 5.8, 6.9 and 4.2 s after the line was back; every text exactly once, both ways.
- **The four doors** (gallery, camera, video, file): each arrived. A photo and a file saved on the phone are byte for byte the ones sent.
- **The twelve words:** as a picture in the gallery, behind its warning; on the clipboard marked as sensitive, and gone after a minute: with the app in front, in the background, and closed by Android.
- **The passcode:** a wrong code is refused, the right one opens, a start after more than a minute asks. A start within the minute does not: by design a cold start counts like coming back (`PasscodeProvider.initialize`).

## Not shown

- The signed file on a real phone before it was offered; the Samsung has the same code for the test server.
- The message box on a real phone with Android 11, the one it was seen on; by which step that phone got there.
- An update from anything older than 0.2.137, and over a month of history.
- Landscape, split screen, a floating keyboard.

## Recipes

- **A break in the phone's line only:** `adb reconnect` closes every tunnel of `adb reverse` at once, `adb reverse tcp:3100 tcp:3100` brings the line back. Server and browsers go on. `adb root` does the same by accident: put the tunnel back after it.
- **Two chats share the test server's six browser addresses:** Chrome's `--host-resolver-rules="MAP 127.0.0.1:8311 127.0.0.1:8321"` keeps the allowed address and takes the files from a server of your own.
- **Android 11's file picker ignores `input tap`** (the touch names no tool type). A touch it takes: `adb emu event mouse <x> <y> 0 1`, then the same with `0 0`. A file pushed by `adb` is offered only after `content call --uri content://media --method scan_volume --arg external_primary`.
- **What is on the clipboard,** Android 11, a rooted image: `su 2000 service call clipboard 3 s16 com.android.shell i32 0`. Look once right after the copy: a paste that does nothing looks like an empty clipboard.
- **A video's row changes its name** once its length is loaded ("Wideo 09:44", then "Wideo 0:08 09:44"): a counter takes it for a new message.

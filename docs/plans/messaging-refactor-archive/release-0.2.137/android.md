# Android 0.2.137 over the published 0.2.132: the rehearsals, 2026-12-23 and 24

The Android version is built from the web version's commit, `f37ad5fd` (`265d862c` is the same code without the version line). 0.2.132 is `b902ad52`. The build record with both hashes: `docs/runbooks/android-release.md`. How a phone could get back to older code: `way-back.md` beside this page. What a person may see after an update: `docs/runbooks/android-update-signs.md`.

## Where it ran

| Android | On | Build | Server | Rows of the chats before → after the update |
|---|---|---|---|---|
| 16 | emulator | `a233cb42` (the head of #406), signed like a release | live | 30 and 10 → the same ones, and the 3 sent while the app was closed |
| 16 | emulator | 0.2.137 from `d2aefb6f`, signed like a release | live | 8 and 8 → 9 and 9, the new ones sent while the app was closed |
| 16 | emulator | 0.2.137 from `265d862c`, built for the test server | staging | A phone that is ALREADY linked, once as the second device and once as the first: every row, the same devices, still linked |
| 15 | a Samsung (arm64) | release build of `f37ad5fd` (22181), the way back (22182), a debug build (22183), each over the one before | staging | 57, 1 and 10: none missing at any step |
| 16 | emulator | **the very file:** GitHub's build of the tag, signed | live | 14 → 15; 18 after a text and a photo from the phone, a text back and a new start |
| 11 | emulator with Google's image | 0.2.137 from `265d862c`, built for the test server | staging | 14 → 15 → 18, the same steps |

The signed file can only speak to the live server (the address is built in). So a try on the test server is always the same source with another address, never the file itself.

## What else was seen

- Signed in as before, the first install time kept. An unsent message stays unsent, "Ponów" sends it once. An edit, a reaction, a quote and a pin are kept.
- Old photos open, old voice notes sound to their end; new ones both ways, also after a new start.
- A deletion and an edit hold after Home, a minute and a new start. On Android 11: one message deleted, 40 seconds in the background, closed by Android, a second start: exactly that one is gone.
- Android 11: signed out, signed in again with name and password: the same 19 rows.
- Linking a second device on Android, both ways round: the same six digits on both screens, a friend's text reaches both, a text from either one stands on the other.
- A disappearing text (one minute) that arrives while the app is locked in the background: its minute begins with the unlock. Unlocked after 109 s it was there with 53 s left, and gone when they were over.
- A history copy saved on 0.2.132 is read by 0.2.137. With everything still there: "0 wiadomości, 0 kontaktów", nothing twice. After a total loss: nine rows, both photos and both voice notes; they stand in the list only after a new start (program §10, row 56).
- A push reached the closed app after 3 and after 5 seconds (emulator, live server; the builds of #406 and `d2aefb6f`).
- Started without a network the app shows the names, no messages, and only the unsent one; everything is back about 8 seconds after the network. The published 0.2.132 does the same.
- The server's container replaced with the deploy's own step, three times: no answer for about 2 seconds, every client connected again at most 2 seconds later. A text written in that gap turns red; "Ponów" sends it once. After 46 seconds without a server a browser and a phone nobody touched came back by themselves, the phone half a minute after the server.
- The app's own log had none of the lines that `android-update-signs.md` calls a loss.

## Not shown

- The very file on a real phone. Its arm64 part has run only as the same source, on the Samsung.
- A push with 0.2.137 on a real phone; MIUI's gallery and its rules for apps in the background.
- An update over a full month of history.
- A damaged page of the store under the way-back file; two notifications for one waiting message after the way back (the test server has no push key).
- The runbook's item 7 (an account that never turned linking on, used on two devices at once).

## Recipe: an update rehearsed in ten minutes

1. **First ask which Android the phone that decides has, and who is signed in on it.** Run the build on that Android too. A new AVD takes a minute: copy `config.ini` of a good one, change `image.sysdir.1`, `avd.name` and `avd.id`, write an `.ini` with `path` and `target`. It boots in 35 s.
2. Two throwaway accounts, one sign-up each: A on the phone in the published version, B in a new Chrome profile. They become friends.
3. **The history:** five texts, a photo and a voice note from each side. B's media in a later minute than A's: then no two rows look alike, and a lost one cannot hide behind its twin. That is 14 rows.
4. **Count** every row (class and text from `uiautomator`, scrolling to the top). Leave out what changes by itself: "Dziś"/"Wczoraj", and the length of a voice note, which is known only once it is loaded.
5. Close it as Android does: Home, `am kill`, never `force-stop`. B writes one text. `adb install -r`. Then `versionName`, `versionCode`, and the SAME `firstInstallTime`.
6. **Compare row by row:** none gone, new exactly the one text.
7. A text and a photo from the phone, a text back. Home for 40 s, `am kill`, start, compare again. **Lost message keys show only at this second start.**
8. One old photo open, one old voice note played. Delete one text for both, 40 s in the background, a new start: exactly that one is gone.
9. Sign out, sign in again with the password: the same rows. Read the app's log.
10. Look at the picture of both screens yourself: rows in the accessibility tree say nothing about a screen that draws nothing.
11. Delete both accounts in the app; `POST /auth/login` answers 401 for both.

Every check has to THROW: a script that prints "1 row gone" and goes on proves nothing. Make each stop happen once before you trust it. The deletion of the accounts is a call of its own: after a fault they are what can be looked at.

- **A picture of a release app:** `screencap` is black (`FLAG_SECURE`). `adb -s <emulator> emu screenrecord screenshot C:\…\x.png` is the emulator's own picture. On a phone nobody gets one.
- **Did a voice note sound?** `dumpsys audio`: a player whose `uid` is the app's, from `started` to `stopped`, as long as the note. The tap sounds of the phone stand in the same log. The time on the screen proves nothing: `uiautomator` waits until nothing moves any more.
- **The scripts as they ran** (the driver is `../tools/gate-driver.mjs`): the private diary repository, `designs/android-update-kit/`.

## Android 11 beside 16, for whoever drives it

- There is no photo picker: "Galeria" opens the phone's gallery (Google Photos, one tap more: the folder).
- `uiautomator` leaves out hints, so an empty field has no name. It gives text and description of a node, so a button reads "Done ~ Done".
- `dumpsys audio` writes `state:started` where 16 writes `event:started`.
- A pushed photo is listed after `content call --uri content://media --method scan_volume --arg external_primary`.
- `pm grant … POST_NOTIFICATIONS` fails: the permission does not exist there.
- The bottom line of the chat stands elsewhere: take the height from the text field, not from a number.

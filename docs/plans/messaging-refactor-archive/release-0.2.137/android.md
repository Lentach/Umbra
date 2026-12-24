# Android 0.2.137 over the published 0.2.132 and 0.2.120, 2026-12-23 and 24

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
| 11 | **a real phone**, a Xiaomi (MIUI) | **the very file** | live | 17 → 18 with one sent while the app was closed; 27 after the evening's messages, the same at the second start |
| 11 | emulator with Google's image | the published **0.2.120**, then **the very file**, taken by the app's own offer | live | 14 → 16, the two sent meanwhile → 20 at the second start |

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

## The real phone, 24 December, 02:49 to 03:39

- A new account for this test, its history 40 minutes old, not a month. The published 0.2.132 first, one friend in a browser on the live site. The file was put on over the cable, because the phone's Wi-Fi was too slow just then. The way everybody else goes (the line, "Pobierz", browser, install) was walked on this very phone in September with 0.2.51.
- Before the update the push to the closed app came after 4 seconds; after it, at the second start, 27 rows, and the push after 5 to 6 seconds on the locked phone. The card opens the list, as designed.
- Texts, photos from MIUI's gallery, voice notes, a YouTube link that became a card on the phone, an edit, a deletion for both: right on both sides. An edit is possible for 15 minutes only.
- Three things came up, none new since 0.2.132:
  - A voice note turned red on a nearly dead line: the file was up after 42 seconds, the message behind it found no connection. One "Ponów" sent it once; decrypted at the friend's it is 5.53 seconds, the whole recording.
  - A photo of the friend did not appear on the same dead line; it was there after leaving the chat and coming back. The app loads a missed file again by itself after 30 seconds, 2 and 10 minutes, then every hour; the picture on the screen asks only once.
  - The typing field hung in the middle of the screen until the next keyboard: program §10, row 60.
- Both accounts deleted the same night.

## As somebody who is offered it, 24 December, 04:46 to 05:12

After the announcement. The published 0.2.120, offered itself until 20 December, on the emulator with Android 11: a new account, a friend in a browser on the live site, seven minutes of history.

- **The line** stood above the list right after the sign-up and again at a cold start: "Nowa wersja aplikacji", "0.2.137", "Pobierz", a small arrow. Behind the arrow "… Nie odinstalowuj aplikacji." and "Później".
- **The way,** two minutes and taps only: `android-update-signs.md`, page by page. The loaded file has the right SHA-256, and the first install date was kept.
- 2.1 seconds after "Open" the list was there, still signed in, with no question about keys or words.
- 14 rows before, 16 after, 20 at the second start (40 s in the background, closed by Android), compared row by row: none gone, and new only what was written meanwhile. The two old photos open, the two old voice notes sound to their end. A text and a photo out, a text in.
- **Push to the closed app** after 3 seconds, three of three: 0.2.120; 0.2.137 installed and not opened yet; 0.2.137 after use.
- The app's own log had no line of a loss, and its identity was made once, at the sign-up.
- Found beside it: the card stays in the shade after reading (program §10, row 61).
- Both accounts deleted at 05:12; the server answers 401 for both.

## Not shown

- MIUI's rules for an app that was not opened for days.
- The way by the app's own line with this file on a real phone.
- An update from anything older than 0.2.120: the offer goes to every app since 0.2.51. By reading: the message store and the login in the phone's key store exist since 0.0.137, and the store's layout number has never changed. One jump over ten versions, 0.2.61 to 0.2.71, was driven in October and kept everything.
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

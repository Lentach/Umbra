# Android 0.2.155: one account, one phone, moved with the 12 words

Against the published 0.2.153: #535 alone, and in it pages, words and the app lock during a move. Nothing under `frontend/android`, no new package, no change in the encryption files, the box or what is stored. The server stays as it is; that it refuses new links is #536, a step of its own.

## What people get

| When | 0.2.153 | 0.2.155 |
|---|---|---|
| Signing in on a new phone | "Link this device" with a code; the words behind a button | "Bring your account here", the field for the 12 words open at once |
| The same on an old phone that still has its messages | The same page | It says first that they go; the field opens after a tap |
| No words work for the account, for example after a start over | Said only while a reset ran | Said by itself, with the place to make new ones |
| Settings, Devices | A button to link a phone | No button; whether the account is locked with working words, and the way to lock it when it is not |
| A link code of an older app is scanned with the phone's camera | The page for it opens | Umbra opens and does nothing |

## What it does not change

- A second phone that is linked already stays. Once it signs out, only the 12 words or a reset bring it back, and both sign out the main phone.
- A phone with 0.2.153 or the web version can still show a link code; a phone with 0.2.155 can no longer accept one.
- An account that was never locked: a friend's texts do not arrive on a new phone (#522).
- Without new words and without a history file saved before the move, a friend made in the last six hours can be missing (#518, point 2).
- What a friend writes after a start over and before accepting the new key does not arrive (#452).

Tried and released on 2026-12-28. The way back: `way-back.md` beside this page. Both hashes: `docs/runbooks/android-release.md`.

## The tries

GitHub's own build of pull request #535, signed on the PC, against a test server with the live server's code. Its tree is the tree of the tagged commit; after the tag GitHub's real file was compared with it (503 entries, 500 the same; in the three `libapp.so` not one byte of machine code and no text differs but commit and time).

| Round, release file on Android emulators | Result |
|---|---|
| Update over the published 0.2.153 (Android 11): two friends, one just removed, a photo from each side, a voice note, a red text, one whose answer was lost, an edit, a heart and a pin that waited, a text that waited for a friend's new key | 15 rows before, 16 at the first start (one came while it was closed), 16 at the second; none gone, none moved, the removed friend not back; what had not gone went once |
| The way back 0.2.156 over it | 18 rows before and after, texts both ways, also after a restart |
| An account with a linked second device (linked with 0.2.153), then the update of the phone | the texts of all three reach all three, before, after and at a second start; the page Devices lists both and has no button to link |
| The app's own offer, by taps alone, over 0.2.153 | the line, "Pobierz", Chrome, "Install", "Open"; 7 rows before and after; the line gone, also at the second start |
| A move with the app lock "at once", a line with 3 s, the app left in the middle (Android 11 to Android 10, both 0.2.155) | not locked in the middle, open after 37 s, texts both ways; the code is asked for as soon as the app is left afterwards |
| The same, the server away in the middle | "Restore failed"; the same words finish it after 0.6 s, and the text written meanwhile is there |
| The real file, over 0.2.153 | taken by the app's own offer: 7 rows before and after, texts both ways, the line gone, also at the second start |

With test builds of the same app code, on emulators and on a Samsung (Android 15) and a Huawei (Android 10): the comment with the table in #535.

## Not shown

- A real iPhone (the same Dart code; GitHub's simulator tests are green), TalkBack.
- This very file on a real phone: there a test copy of the same code ran.
- An update from a version older than 0.2.153.
- Throwaway accounts on the live server (runbook, "Rehearse the update", steps 4 and 8).

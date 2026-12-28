# Android 0.2.153: moving to a new phone

Against the published 0.2.151: #520, #521, #523, #524, #525, and the message box of #529. Nothing under `frontend/android`, no new package. The server half (#519) is live since 2026-12-27 and works with 0.2.151 too. With an older server the page with the words says "yes" for any words.

Tried and released on 2026-12-28. The way back: `way-back.md` beside this page. Both hashes: `docs/runbooks/android-release.md`.

## What people get

| When | 0.2.151 | 0.2.153 |
|---|---|---|
| The app is closed or the connection breaks while the 12 words bring the account onto a new phone | The app opens and nothing written there ever goes out | The page "Link this device" again; "I have my recovery phrase" and the same words finish the move |
| New words on a phone that lacks the key the account is locked with | Words are shown that open nothing | A sentence says why there are none now, no words |
| Words from before a start over | "Restore failed. Try again", for ever, and this phone's old texts are gone first | "You have no working words for this account", no field |
| A friend made, or removed, in the last hours before the move | Missing on the new phone, and the removed one is back | Right, when the old phone has 0.2.153 too and new words were made there first, or the history file was saved there and the person went back to Umbra |
| A friend who comes only from the history file | Shows after a restart; no text passes | There at once, texts pass |
| Before the words are typed | Nothing about what they cost | "First save your message history" on the old phone, and what is erased or signed out |
| A reset runs and the words turn up | Both go on | The words end the reset, and the page says so |

## What it does not change

- Without new words and without the history file saved before the move, changes of the contacts from the last six hours can still be missing on the new phone. The same when the person hands the file to another app and never goes back to Umbra: the contacts go up when Umbra is in front again.
- A start over within the first hours after a friend was made, without new words in between: that friend is missing, for the same reason.
- "Forgot the code" within the first hours after a friend was made: that friend does not come back, for the same reason. 0.2.151 does the same (played on both).
- An account that was never locked: a friend's texts do not arrive on a new phone (#522).
- A text a friend writes after a start over and before accepting the new key does not arrive, and nobody is told (#452).
- The button on the page after a storage loss: #526. The way through Settings works.
- Chrome can still hold the tab of an older offer and then asks "Download file again?" about the OLD file. Seen once, on an emulator; what follows after "Cancel" was not played.

## The file of the tries

GitHub's own build of pull request #533, signed for tries on the PC. Its tree is the tree of the tagged commit.

**A build on the PC is not GitHub's build.** Measured on the same commit with the same commit time (0.2.151): 16 of 503 entries differ, among them `libwebcrypto.so` and `libdartjni.so` for all three processors. GitHub's builds of 0.2.151 and 0.2.153 differ only in `libapp.so` and the version in the manifest: 499 of 503 entries are the same. So what a PC build shows is not shown for the file that people get.

**After the tag** GitHub's real file was compared with the tried one: 503 entries, 500 the same; in the three `libapp.so` the same size, 0 bytes of machine code and no text differ but commit and build time. The data table is in another order (778,371, 983,398 and 778,219 bytes); why that is harmless, and the control: `docs/runbooks/android-release.md`, "Rehearse the update".

**The real file** (`6b2f1b89304fddd1…`) was then started once: over the published 0.2.151, taken by the app's own offer on a test server; none gone, texts both ways. Offered to everybody since 2026-12-28 01:59 UTC.

## The update over the published 0.2.151

Android 11, both files as people have them, a test server with the live server's code: two friends, texts, a reply, an edit, a reaction, a pin, a photo and a voice note from each side, the app lock, a red text, a text that waited for a friend's new key.

| Rows | Before | First start | Second | Third |
|---|---|---|---|---|
| | 23 | 24, one came while it was closed | 28 | 28 |

None gone. Signed in as before, the first install date kept, the lock asks after more than a minute and refuses a wrong code. The red and the waiting text went once each. Signed out and in again: the same rows. The app's log has no line of a loss.

**By the app's own offer,** before anything was public: the test server offered 0.2.153 the way the live one does and handed out the same file. By taps alone: the line above the chats, "Pobierz", Chrome, "This type of file can harm your device", "Open", Android's installer, "Install", "Open": 13 s from Chrome's first page to the open app. The same rows after it, the line gone, texts both ways. Not seen: Android's switch "Allow from this source"; the emulator had allowed Chrome before.

**From the published 0.2.145 straight to 0.2.153** (people who left 0.2.151 out): two friends, one just removed, a red text, one whose answer was lost, one that waited for new keys. 15 rows, 16 at the first start (one came while it was closed), 16 at the second: none gone, the removed friend not back, the red and the waiting one went once each.

## Moving to a new phone

Android 10 (old phone) to Android 11 (new phone), GitHub's file itself on both, the live server's code, one or more friends in browsers. After each but the ninth: texts both ways and no unreadable row. Played again after a restart in all but rows two, three, eight and nine.

| Move | What the new phone does |
|---|---|
| Clean, with the 12 words | Open after 1.1 s, the friend is there |
| A friend made and one removed just before, no new words | The known six hours: the new one missing, the removed one back |
| The same, new words made after it | The new one there, the removed one not |
| The app killed at the last step, the old phone signed out already | "Link this device" again; "I have my recovery phrase" and the same words finish it after 1.4 s; a text written meanwhile is there |
| A minute without a network in the middle | "Failed"; the old phone stays signed in; the same words finish it |
| A friend who is only in the history file | Comes with the file, with the old texts and the photo; texts pass |
| Clean, the friend still on 0.2.137 | The same as with a friend on 0.2.151 |
| A minute without a network, the friend still on 0.2.137 | The same as with a friend on 0.2.151 |
| Words from before a start over, the old phone with its texts still on it | No field, the sentence; its message store is as big as before |
| New words made after a start over whose answer from the server was lost | They open the other phone at once; the friend is there; the same words work once more |
| A reset counts down, then the words turn up | They open it, the reset is cancelled; still in after its time ran out |
| Cut off at the last step, then the way-back file 0.2.154 over it | `way-back.md` |

## Everyday things

Android 16, the same code built for the test server, friends in browsers on 0.2.151: 47 checks. One is wrong, and old: two texts over a line that dies in silence can stand the wrong way round at the friend (#479). Two more were called wrong by the script and are right when looked at: the friend's window showed fewer rows than the phone, and the keyboard had made a first letter a capital.

The message box (#529) at the phone's own size, with the file itself on Android 11 and with test builds on a Samsung (Android 15), a Huawei (Android 10) and the Android 16 emulator: one tap opens the keyboard and the box goes above it; so it does after a send, back from the gallery, after the timer page, back from the friend's card; a half typed text stays.

## Real phones

A test copy under a package name of its own, Samsung (Android 15) to Huawei (Android 10): a clean move, open after 1.6 s; the app killed after the old phone was signed out, the same words finish it after 1.7 s, and what the friend wrote meanwhile is there; a minute without a network in the middle, the page says that it failed, the same words finish it. The history file, read in through the Huawei's own file window: the friend who is only in it is there at once, texts pass, also after a restart.

| Also there | Result |
|---|---|
| Start over on one phone, the server's answer about the new lock key is lost, the app killed; new words made there, used on the other phone | They open it after 0.2 s; the friend is there, texts pass, after a restart too; the same words work once more on a phone out of the box |
| Words from before a start over, on the old phone with its texts and on one out of the box | No field, the sentence, "Sprawdź ponownie" asks again; the phone in use stays in |
| The reset counts down on the new phone, then the words turn up | They open it, the reset is cancelled, no countdown is left; still in after its time ran out |
| Another phone with the password alone | Only the page with the words |

The release files themselves on the Huawei, signed out: 0.2.151, then the new one over it, starts in 0.7 s, the phone's own check finds nothing.

## Recipe: the release file on a test server

The release file has the live address built in. On a rooted emulator it still reaches a test server: a certificate of one's own among the system's (`tmpfs` over `/system/etc/security/cacerts`), the name on 127.0.0.1 (`mount --bind` over `/system/etc/hosts`), `adb reverse tcp:443`, and the live server's address closed with `iptables`. A read-only emulator forgets all of it. With it the app's own offer can be taken before anything is public. Scripts: private diary repository, `designs/android-update-kit/0.2.153/`.

## Not shown

- The iPhone: the same Dart code, not driven.
- An update from 0.2.140 or older.
- A move with this very file on real phones: there a test copy of the same code ran.
- A phone that was away while its waiting messages ran out (#421); not touched since 0.2.151.
- That an old voice note still sounds after the update: its row is there, the sound was not measured.
- Pushes from the live server, and a history of thousands of rows.

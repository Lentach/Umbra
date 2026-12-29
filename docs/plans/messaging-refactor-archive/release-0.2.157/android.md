# Android 0.2.157: the app lock measures time that has passed

Against the published 0.2.155: #545 alone. In it the app lock and one more question to the phone (`MainActivity.kt`, channel `fireplace/clock`: how often it was started). No new package, no change in the encryption files, the box, or how messages, friends and accounts are stored. The server stays as it is. How it works: `frontend/docs/passcode-lock.md`, "The lock's clock".

## What people get

Only those who have set a code.

| When | 0.2.157 |
|---|---|
| The phone was started anew | Umbra asks for the code, whatever time is chosen |
| The first start after the update | It asks once |
| A pause after wrong codes, the app closed or the phone asleep | It goes on |
| The same, the phone started anew in it, or the first start after the update | The step can begin again; never more than one step lies before anybody, one hour at most |
| An iPhone (not published) | Every new start of the app asks: an iPhone does not number its starts |

## The tries

GitHub's own build of pull request #545, signed on the PC, against a test server with the live server's code. Its tree is the tree of the tagged commit; after the tag GitHub's real file was compared with it (503 entries, 500 the same; in the three `libapp.so` not one byte of machine code and no text differs but commit and time).

| Round, release files on an Android 11 emulator | Result |
|---|---|
| The file of #545 over the published 0.2.155, in a pause after five wrong codes | the pause went on; 7 texts before, 8 after, 1 friend; away for longer than the chosen minute: it asked |
| The real file, by the app's own offer and by taps alone, over the published 0.2.155 with a lock | the line, "Pobierz", Chrome, "Install", "Open"; the code asked; 5 texts before, 7 after, both ways, 1 friend; the line gone |
| The way back 0.2.158 over the real file, in a pause | `way-back.md` |

| Round, test builds of the same app code | Result |
|---|---|
| Absence shorter and longer than the chosen minute (emulators with Android 11 and 16) | open; it asks |
| A pause over closing the app (Android 11), and to its end (11 and 16) | it goes on; the right code opens |
| The phone started anew after a pause had ended | no pause |
| 0.2.155 put back over it, and forward again, in an absence and in a pause | both show the pause under way; the code asked once after the way forward |
| A Samsung (Android 15) and, after the offer, a Huawei (Android 10): under 30 s and over 60 s with the screen off, a pause with the app closed in it, the right code | open; asks; it goes on; opens |
| The phone switched off in a running pause of 60 s and started again (Android 11) | the 60 s counted from its start: 15 left at 46 s; the right code opened |
| One hour chosen, the phone started anew in the absence (Android 11) | it asks; without a restart open after 65 s |

With a build before the last change (how the two moments are stored, and from where the lock takes the time): the phone asleep (Doze) for 15 s and 62 s. "At once" as the chosen time and "I forgot the code" (it erases only after the typed word; the 12 words bring the account back) were played with that build as well, and once more after the release on a build of the tagged code (Android 11): the same. The iPhone simulator on GitHub reads the clock.

## Not shown

- A real iPhone, above all its clock while it sleeps.
- This very file on a real phone: there a test copy of the same code ran.
- 32-bit phones; Android 7 to 9 and 12 to 14.
- An update from a version older than 0.2.155.
- The change to summer time and back.
- Throwaway accounts on the live server (runbook, "Rehearse the update", steps 4 and 8).

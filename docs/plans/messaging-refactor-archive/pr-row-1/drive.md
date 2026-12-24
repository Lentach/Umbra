# Row 1 (a phone that was closed never asked our other devices): device drive, 2026-12-24

An Android emulator (Android 16, a Pixel 7 image) as an account's second device, two browsers, and a server of its own: two containers from the staging image with an empty database in memory, reached by `adb reverse` from the emulator and by Chrome's `--host-resolver-rules` from the browsers. Nothing ran on staging.

- **The fault** was driven on the debug APK of `1dc04a49`, the catch-up move before this cure. Its stamp code is master's.
- **The cure** was driven on the debug APK and the web bundle of `c5dd9d9d`. The merged head differs from it by master's commits only; none of them touches a file of the cure under `frontend/lib`.

## Who is who

| Device | What it is | Build |
|---|---|---|
| The phone | device 2 of the account, linked through device 1 | the APK before the cure, then the cured one installed over it |
| Device 1 | a browser, the account's first device | the web bundle of the move before the cure (`ebfcb4c3`); in step 4 the cured one |
| The friend | a browser, another account | the bundle of 0.2.139 |

## How each thing was seen

- **Asked or not.** The phone's own diagnostic log, read off its screen, says `BOX_SYNC_ASKED {device, since}` and `BOX_SYNC_IMPORTED {device, offered, stored}`. Device 1 was closed whenever the phone started, so a request waited on the server as one quiet frame in device 1's queue for its own devices, and device 1's log said `BOX_SYNC_ANSWERED` when it came back.
- **The stamp.** Before the cure it is a row of the app's SharedPreferences file (`run-as <package> cat shared_prefs/FlutterSharedPreferences.xml`). After it that file holds no such row. The stamp is in the encrypted store then, and it shows in the `since` of a request, which is the stamp less ten minutes.
- **Texts only a catch-up can bring.** With the phone away, the frames that waited for it were deleted in the server's database before its start (the recipe of `../pr-2.5-1/drive.md`).
- **Away** is 670 seconds or more: a device stamps every 2 minutes and an absence counts from 10.

## Steps

All times are of 24 December, local.

| Step | What was done | What was seen |
|---|---|---|
| The fault, on the build before the cure | The app was swiped out of the recents at 11:21:47. The friend wrote two texts, device 1 one. After 670 s their frames were deleted and the app was started | The stamp in the file said 11:19:39 before the start and 11:33:06 forty seconds after it. The log of that start, all 16 lines of it, has no `BOX_SYNC` line. The three texts never came to the phone |
| 1. The cured build over it | `adb install -r` at 11:34:56, then the first start. The store held the stamp of the first session, 11:19:39, fifteen minutes old | The log, all 13 lines: no `BOX_SYNC` line. No request waited for device 1. The file holds no stamp row any more. A cure that only read the store would have asked here, from 11:09:39 |
| 2. Closed for eleven minutes | Swiped away at 11:38:07. The friend wrote three texts and a photo, device 1 one text. After 670 s their frames were deleted and the app was started, device 1 closed | `BOX_SYNC_ASKED {since: 11:25:02}` three seconds after the start: the stamp of 11:35:02 less ten minutes. One quiet frame waited for device 1. Device 1, opened at 11:50:07: `BOX_SYNC_ANSWERED {count: 5, outcome: taken}`. The phone: `BOX_SYNC_IMPORTED {offered: 5, stored: 5}`. Its list row: 4 unread (the fifth is the account's own). Its chat: the three texts, the photo and the own text, each once and in order. The photo is shown, and a tap opens it |
| 3. Eleven minutes in the background | With the chat open, Home at 12:16:19; the log counted 13 events. The friend wrote two texts at 12:17. After 671 s the app was brought back | The same process, the chat on screen at once, the log at 33 events with its first line still there. Both texts had come while the app was in the background, each once. `BOX_SYNC_ASKED {since: 12:07:17}` one second after the return: the last stamp was 12:17:17, a minute after Home, and none came after it. One quiet frame waited for device 1 |
| 4. The web, a row from before the cure | Device 1 was closed at 11:53 on the bundle before the cure, its last stamp 11:52:09. It was opened at 12:06:41 on the cured bundle | `BOX_SYNC_ASKED {since: 11:42:09}` two seconds later: the old row counted. The phone: `BOX_SYNC_ANSWERED {count: 2, outcome: taken}`. Device 1: `BOX_SYNC_IMPORTED {offered: 2, stored: 0}`, as it had read both from its own queue by then |

- **The three texts of the fault step are still missing on the phone.** Its first cured start asked nothing, and its next request reached back to 11:25 only. That is the first cost named in the pull request.
- **The web asked before the cure too.** In step 2 device 1, on the bundle before the cure, had itself been closed for eleven and a half minutes; it asked the phone, which had nothing to hand over (`BOX_SYNC_NOTHING`).
- **In the background the app went on for about a minute.** It read the friend's two texts and stamped once more; after that the system held it still. Had it been left alone for less than ten minutes after its last stamp, it would not have asked, and would not have needed to.

## A first run of step 3 that does not count

From 11:53 to 12:04 the driver's way back to the chat list pressed the BACK key on the list itself. That ends the app's screen: the process stays, its Dart side goes. So Home was pressed on the launcher, and after eleven minutes the app was started anew in a living process: its log began again and it came back on the list. It asked then too (`since: 11:41:26`), which shows a third case, an app left by BACK. The run above was made after that, with the chat seen on screen before Home.

## Three lines of the drive's log that are the driver's, not the app's

- **"photo sent by Q2: false".** The kit's `attach1` sends a picked photo itself. The line only says that no second send button was found. Four frames went to the phone's queue, not three, and the photo is shown on the phone.
- **"P2: no way back to a root page" at 12:05.** The cured web bundle lay one folder too deep, the origin answered 404, and the page was the browser's error page. It was moved at 12:06, and device 1 opened on the cured bundle at 12:06:41.
- **A queue with three quiet frames at 12:07.** It is the friend's: receipts from the phone and from device 1 for what they read while the friend's browser was closed. It was empty once that browser had opened at 12:16.

## Seen, and not looked into

- After the cold start of the build before the cure one quiet frame lay in device 1's queue, although the phone's log shows no request. Device 1 read it at its next start and no second one came at the starts that followed. An inference: the `alive` word to an own device (decision 103), which goes out once a day.

## Not driven

- A real phone, and an iPhone (the same store).
- A store that does not open, or that does not take the stamp: tests only (SM09 and the module's tests).
- The start of a new device life, which forgets the stamp: tests only (SM07, SM08, SM11).
- An older Android build installed again after the cured one, and the web under a passcode lock: the second and third cost named in the pull request.

## Recipes and traps

- **A second device that logs in to an account without device linking takes the account over.** The first device then shows "new encryption keys on your account". Turn linking on at the first device first (`enableLinking` of the kit); the second login then shows the code to link.
- **The phone's log is read off its screen.** Settings, the privacy page, a 1.7 s press on the shield, "E2E Diagnostic Log": the lines under "Live log" are text nodes of `uiautomator dump`, newest first, and a swipe inside that list brings the older ones. "Current session: N events" on the same panel goes on counting across a return from the background and starts at 0 with a new start.
- **Never the BACK key on a root page of the phone's app.** It ends the app's screen. Tap "Wstecz" or the tab "Czaty".
- **The kit's driver answers only when a block ends,** and a request that is silent for 255 s is dropped; the block still runs. Keep a block under four minutes and sleep the eleven minutes outside it.
- **The kit's `emuRows` keeps wide rows only.** A short text falls out of it. Read every text node between the bar and the text box.
- **Whose a queue is, by counting.** On a server that holds only the drive's accounts, the queues that hold frames while one device is away are that device's. On staging compare with a list taken before the device was closed (`../pr-2.5-1/drive.md`).

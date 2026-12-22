# Release 4a: review and device drive (the gate), 2026-12-22

The gate of release 4a (program §2.1 items 53 and 59): everything between the live web `ca30e7a9` (0.2.134) and `a70228ce`. That is #388 (row 15), #389 (rows 16, 17), #391 (`DeviceLists`, `DeviceSeals`), #392 (`ChatRows`), #393 (`ReadChains`, `ArrivalAlerts`, `ForeignHolds`, `SiblingRelay`, `SiblingAlive`), #394 (rows 23, 24, 27), and outside the app #387 (smoke dependencies) and #390 (tests only). No change to the backend, `frontend/web/`, `frontend/android/` or the pubspec. **No phone was touched.** Released afterwards, on the owner's word, as web 0.2.135 (program §2.1 item 62).

## Code review (three Opus 5.6 `reviewer` agents, diff `ca30e7a9..a70228ce`)

| Axis | Verdict |
|---|---|
| Behaviour | "No HARD findings." No difference besides rows 15, 16, 17, 23, 24 and 27. `74e45142..da4ff985` read line by line |
| Spec and compatibility | Compatible both ways with web 0.2.134 and the published APK 0.2.132; no stored key and no wire literal changed; metrics as recorded (L 6,012, S 10, W 7, M 21, P 120), direction check passed. One HARD, in the fault ledger only: RW07 is killed, but by the tests of a held id, not by one for the sign-in half of its line |
| Standards | No finding in shipped code. One HARD, documents only: stale counts in `docs/architecture/messaging.md`, corrected with this record |

- **RW07, checked by planting it:** 52 tests passed, 2 failed ("a held message under an id that is not local is no target", "a held message is held no more once it is deleted here, whatever still has it"); the sign-in group stays green. The code is right, one test is missing. It goes with the next PR that touches `chat_rows_test.dart`.
- **Two gaps of an import over an account switch** (`messaging_provider.box_sync.dart:414` and `:389`): there in 0.2.134 too, wider. Program §10 row 33.

## Setup

| Item | Value |
|---|---|
| Backend | Staging `:3100`, `/version` 0.2.128 / `059d5786`; its `backend/` equals production's and master's |
| Old web | `web-rel134-e96caa5a` (equals `ca30e7a9` but for the version line) |
| New web | `web-fix4a-da4ff985` (equals `a70228ce` in `lib`, `web`, `assets`, `android`, pubspec, `third_party`) |
| APKs (debug, `build --split-per-abi`, x86_64) | old `b902ad52` (0.2.132, what is published) 24140; new `a70228ce` 24141; old again 24142 for the way back |
| Where the builds are | Both web bundles in the gitignored `.planning/messaging-refactor/`, the APKs in `.planning/release-4a/apk/` (this PC only) |
| Emulator | A new AVD, `umbra_gate4a` (Android 16, Play image): `ANDROID_AVD_HOME='F:\Android\avd' emulator.exe -avd umbra_gate4a -port 5562 -no-snapshot -memory 4096`, serial `emulator-5562`. It ends on 24141 (4a, the account of A, installed over 24142 with `adb install -r -d`), so the next APK there needs a higher code. Not `umbra_drive`: that one holds debug data of master builds, and this gate starts from the PUBLISHED version |
| Web clients | One Chrome profile each, 420×921, standalone window, fake microphone. New pair A (`g4aa`) and B (`g4ab`), with the emulator as A's second device; old pair D (`g4ad`) and F (`g4af`), on 0.2.134 throughout; E and N for the account switch, one on each build |
| Accounts | Eight throwaway staging accounts, password in the gitignored work folder |

**Steps 1 to 10, 15, 16 and 19 ran on the new and the old pair side by side, minutes apart.** Step 11 ran on both builds at different times. Steps 12 to 14 and 17 need the emulator, which holds one build at a time: the card and the sound were driven on 0.2.132 too (after the way back); steps 13, 14 and 17 on that version were not, their oracle is release 3. What would differ on purpose (rows 15 to 17, 23, 24, 27) was written down before the new build was started.

## Upgrade in place (script step 18)

| Step | Web A, 0.2.134 to 4a | Emulator, 0.2.132 to 4a |
|---|---|---|
| Before | 48 numbered texts plus photo, video, file, pin, reaction, reply, edit; 10 unread; a red row; a friend's new key waiting for a tap | the same account, linked; its own red row |
| After | no login; 48 of 48 once each; list, badges and the waiting key as on the sibling still on 0.2.132 | no login, `firstInstallTime` kept; history, pin, reactions, badge right |
| The red row | stays red, not sent by itself; "Ponów" sends it once | the same |
| The waiting key, tapped | "klucze zaktualizowane", both held texts there, an answer arrives | the same, done on 0.2.132 |

B went the same way later: 48 of 48.

## One account on two versions

Web A on 4a, the emulator on 0.2.132, later a third device on 0.2.134 linked to the 4a one. Both ways: text, edit, delete for everyone, reaction, pin, timer; a friend accepted on the old side shows on the new one; a device closed for a while catches up; the third device linked (equal codes) and revoked (back at its login, `devices.revokedAt` set, the friend's next text goes through). **No difference.** Reversed, web on 0.2.134 and the emulator on 4a: see "The way back".

## Device script (`docs/architecture/messaging.md` §10)

| # | New pair (4a) | Against the old pair |
|---|---|---|
| 1 | Both ways; ticks sent, delivered, read | none (see "Looked like a difference") |
| 2 | Link card on both sides, once | none |
| 3 | Photo, video, file, voice 0:11, GIF: each once on the friend and the sibling | none |
| 4 | Reply, edit, reaction, pin, unpin: the same on both sides | none |
| 5 | For me: gone on that device only. For everyone: gone everywhere | none |
| 6 | "pisze…" and "Nagrywanie głosu…" show and end (switch on, on both sides) | none |
| 7 | 1-minute timer: 58 and 59 s, gone on both sides | none |
| 8 | Connection really cut (server paused 52 s): three rows red at once, not sent by themselves; "Ponów" each: once, in order | none |
| 9 | Two sent, tab closed at once, reopened: both there, once | none |
| 10 | 5 MB video, network cut 150 ms after the pick: red, one "Ponów", one copy | none |
| 11 | Invite, accept, first texts, both sides on 4a (N and A) | none (D and F on 0.2.134) |
| 12 | Emulator at home: one card "Umbra / You have a new message" within 2.5 s; reopened: five texts, badge 5; web A opened cold: all, in order | none: 0.2.132 shows the same card |
| 13 | Sent on the web, shows on the emulator, and the reverse | as release 3 |
| 14 | Emulator closed at 21:10:09. First cold start, 21:20:12: nothing in 48 s (row 26, see "Looked like a difference"). Closed again, staging server restarted, cold start: all 22 frames there after 8 s, in order | as release 3 |
| 15 | Red row, logout, another account: nothing of the first; back: history intact, the red row gone | none |
| 16 | "Usuń trwale wszystkie lokalne wiadomości": chats empty, contacts kept, the next text shows | none |
| 17 | Muted chat, emulator at home: no new card (`when=` unchanged; the control just before made one) | as release 3 |
| 18 | See above | none |
| 19 | Six logs: `SEND_DUPLICATE_BLOCKED`, `BOX_UNKNOWN_TYPE`, `DECRYPT_REFUSED_REVOKED_ORIGIN`, `BOX_RETRY_NO_ROUTE`, `BOX_HELD`, `BOX_DECRYPT_FAILED`: 0 | none |
| 20 | After the deploy of web 0.2.135 (`f355feae`, 2026-12-22 21:06:30Z): 0 lines with "error" or "exception" in ten minutes, health ok. A quiet time with no client connected: weak proof | – |

Arrival sound (Android, chat on screen): the system's audio log shows a player started in the second the text came, on 4a (21:08:36) and on 0.2.132 (21:28:21).

## Account switch while messages arrive

| | 4a | 0.2.134 |
|---|---|---|
| 12 waiting, the first hangs in its decrypt, another account signs in, the decrypt FAILS | one line `BOX_READ_OUTLIVED`; the friend hears nothing | `DECRYPT_IDENTITY_RESET`, `BOX_DECRYPT_FAILED`, `IDENTITY_RESET_REBUILD_REQUESTED`; the friend gets `SESSION_REBUILD_RECEIVED` from an account it never met |
| 4 waiting, the decrypt ANSWERS after the switch | one line `BOX_READ_OUTLIVED` | not run (driven for #394) |
| No lock: 48 texts in 87 s while the device signs out, into another account, out and back | 24 of 24 | 24 of 24 |
| Under the other account | no chat, none of the first account's rows changed | the same |
| Back in the first account | all, once each, in order | the same |

That a read was under way: the page's lock list showed the decrypt waiting, and 12 (4) journal rows were stored.

## Issue #176 (a text sent while the app was away does not show in the open chat)

**Not reproduced: web on 4a and on 0.2.134, emulator on 4a and on 0.2.132.**

**Web.** Chat open, window minimised (`visibilityState` hidden), both pages cut off and the server paused until it had dropped them (sockets 12 to 8), then three texts sent: three frames waited in each queue. Window back: all three stood in the open chat after 0.3 s (4a) and 0.4 s (0.2.134), and a marker on the page showed that it had not reloaded.

**Emulator:** chat open, Home, the server paused 50 s, then three texts. When the app was opened again Android had frozen it (`isFrozen=true`; it happened during the pause, not before it), the server had dropped it (sockets 14 to 12; the other clients had come back; on the 0.2.132 run the count fell only as the texts went out) and three frames waited in its queue. App back, same process: all three in the open chat, once, in order, after 3.8 s (4a) and 2.9 s (0.2.132). One run each; a reading of the emulator's screen takes about a second, so the two times are not a difference.

Proposed to the owner for closing.

## Row 23 on the published version

Two 1-minute texts as the only unread ones, app restarted, chat opened: 4a counts both; 0.2.132 leaves the older one without a countdown. After the upgrade that leftover starts to count when the chat is opened next.

## Looked like a difference, is none

- **Grey ticks on the new pair, red on the old one:** A's window had no focus, D's had. The app reports "read" only from the focused window. Focus swapped, ticks swapped, on both builds.
- **`BOX_SIGNAL_DROPPED` for a receipt during the switch, on 4a only:** that device still owed one "delivered" receipt from before it was closed, the other one owed none. Kept, and sent later. `signal_sender.dart` differs from the live one in comments only.
- **Texts that did not come after a start, twice:** about 21:01 on both builds, and 21:20 on the emulator with 4a alone. Row 26: my many connects from one address used up the server's subscribes. That the second one is no hang in the new read code shows on the server, not in the repeat: it printed `[box] refusals subscribe=1` at 21:20:00 (a ten-minute counter), a refused address stays blocked for 15 minutes (`BOX_THROTTLE_TTL_MS`), all clients reach it under one address, and the emulator started inside that block. No line with "subscrib" changed in the range. Both times the frames waited on the server and came at once after `docker restart fireplace-staging-backend-1`.
- **No card on the emulator, first try:** the app was left with BACK and had been frozen by Android when the texts came.

## Old bugs seen, the same on both builds

- **New (§10 row 34):** the badge of a chat whose friend has a new key: 5 for four texts, and 2 after a restart. Live, every held frame counts, one of them no text; after a restart only stored rows do.
- Row 32: the badge counted a text deleted for everyone (17 for 16).

## The way back (rollback in place)

| Step | Result |
|---|---|
| Web N, closed on 4a in the middle of a read, 3 unfinished journal rows stored; 0.2.134 started over them | all three once each, in order; no journal row left |
| Web A, 4a to 0.2.134 | no login; history, reactions, replies, two unread right |
| Web B, 4a to 0.2.134 with a red text | the row there, "Ponów" sends it once |
| A red VIDEO row | gone after the restart. Not the rollback: 0.2.134 restarted over itself drops it too (checked on F); only texts are kept |
| Emulator, 4a to 0.2.132 (24141 to 24142, installed over) with a red text and two unread | no login, `firstInstallTime` kept, history, mute, badge 2; the red row stays, "Ponów" sends it once |
| Reversed mixed pair: web on 0.2.134, emulator on 4a | text, edit, delete for everyone, reactions both ways: the same on both devices and the friend |

No down script is needed: the way back is the web bundle of `ca30e7a9`. With it rows 15, 16, 17, 23, 24 and 27 come back.

## Not driven

- **Waking a closed Android app by push (FCM).** Staging has no Firebase key (`FIREBASE_SERVICE_ACCOUNT` is empty), so no build registers there (`box_notifiers`: 0 android rows, on 4a and on 0.2.132). No push file changed since the published APK (`git diff b902ad52..a70228ce`: only comments in the sound service). What the published APK does not have is `services/messaging/arrival_alerts.dart` (#393), the alert while the app RUNS: steps 12 and 17 and the sound drove it on the emulator.
- **The account switch while messages arrive on Android.** Driven on web only. No platform branch changed in that code; it belongs to the APK's gate.
- **Any real phone, the test Samsung included.** The script asks for the Samsung before every release (`docs/architecture/messaging.md` §10); it was not attached, and the owner had said to ask before a phone is used. They were told that no phone and no iPhone was tested and released the web (program §2.1 item 62).
- **The iPhone.** Not verified, as in every release so far.
- Restore from the 12 words, account deletion, the reset ceremony: not in the range.

## Recipes

- **Tools for a drive outside OMP:** `../tools/gate-driver.mjs` (driver, launcher, `run`) with `web-drive-lib.js` and `gate-drive-lib.js`; how to start them is in its head. Checked on this drive's clients.
- **A real cut** is `docker pause fireplace-staging-backend-1` for 50 s: the server then drops every client. `setOfflineMode` leaves an open websocket alive; the first run of step 8 was not valid for that reason. To cut ONE web page for good: pause plus `net(name, false)` on that page, so it cannot come back.
- **Count what the server sees:** `serverSockets()` reads `/proc/net/tcp` in its container, two connections per client; the unread frames are rows of the box queue (`queued()`).
- **Focus decides "read".** Give every page focus emulation, or its ticks stay grey and look like a regression. Leave it off for a test of a page in the background.
- **Android card:** leave the app with Home (`keyevent 3`), not Back, or Android freezes it before the text comes. A new card is a new `when=`, not a new record.
- **Row 26 on a drive:** after about 20 starts a new one is deaf for up to 15 minutes. Restart the staging backend BEFORE a cold-start step, never after its failure only.
- **Pages may draw 1 or 2 frames a second** late in an unattended drive (measured; [INFERENCE] the monitor sleeps). A helper with fixed waits then presses too early: wait for the row or the button, as `openChat` and `burst` do.

# Web 0.2.151: the release build, and the live version, 2026-12-26

What changes for a person on the web:

- **Messages on a bad line (#479, first part: #495, #499).** Three sent one after the other keep their order for the friend, except over a line that died silently (`android.md`, "Two things"). A message whose answer was lost says "Znajomy mógł ją już dostać." One deleted before it has left the device does not go.
- **An edit, a pin and a reaction made without a connection wait and go by themselves (#368, #498),** also after the app was closed.
- **"Usuń" and then "Zablokuj" holds on every device (#468, #489).**
- **The iPhone's browser (#485, #486, #487):** one tap on the message box opens the keyboard, the keyboard no longer covers the box, the file menu opens at the paperclip.
- **A message that did not go out stands as straight as every other one (#494).**

## Before: the finished build, 16:49 to 18:12

The one build of `ef14677e` (#505). The old page is the finished 0.2.150, `b1b5830f`. Server and devices as at 0.2.147 (`../release-0.2.147/`); the server's code is the live one's. Each play ran on the finished files, with the server's address changed.

| Step | Seen on 0.2.151 |
|---|---|
| `scripts/situations`, all five | 65 of 65 |
| Three devices with a history of 0.2.150, the new version over it, back, forward | 19, 22, 25 rows on each, none gone, none new; everybody hears everybody within 0.1 s |
| Two breaks of 20 s, each red text tapped once; a friendship from invitation to invitation, the timer on and off | Right; at the end 32 rows on each device, none twice, none unsent, nothing left on the server |
| Over what 0.2.150 had not sent: a red text, a photo that was uploaded but not sent, a text under the clock, a text that waits for a friend's new key | Each stands where it was, goes with one tap, and is with the friend once |
| Back to 0.2.150 with what the new version had not sent, a kept edit, a heart and a pin among it, then forward | 0.2.150 shows and sends the messages and passes over the other three; after the way forward they go by themselves |
| The two versions side by side: reactions, replies, edits, deletes, both ways; an old tab beside a new one | 33 of 33 with friends on 0.2.150, 33 of 33 with friends on 0.2.144. Neither is what the phones had that evening: see "After" |
| A photo deleted while it is being uploaded | 6 of 6. On 0.2.150 the friend gets it, and it comes back in the own chat |
| An edit, a heart and a pin without a line: app closed, closed at once, opened without a line, chat opened without a line | Right, all four |
| "Usuń" then "Zablokuj" and the other way round, a second phone on either side | Right, all four |
| Lock at once, after 1 min, after 1 h; two tabs | 57 of 57; 30 of 30 |
| Safari's engine (WebKit 26.5), 0.2.151 over 0.2.150 | 22 of 22 |
| Two own devices with a friend: replies to deleted messages, deleted for everyone while an answer is lost | 27 of 27 |
| The phone's Chrome (Android 16, emulator) | The picker open for 70 s and a file sent just before leaving: right. A file still on its way when the person leaves is lost, as on 0.2.150 (#455) |

**The slow line** (80 kbit/s, 600 ms), nine rounds: three texts, the line off, the line silent, each with one device on each side and with two; pasted and "Read receipts and typing" on with two; a link with one. The friend's order was right each time, nothing missing, nothing double, nothing red at the end; with the link the friend gets the text first (second part of #479).

**One thing is not as it should be, and it is new with #495 (#511).** After a silent break the third message stood above the red second one until both had their ticks: for 19 s with one device on each side, for 5 s with two. Only on the own screen; the friend's order was right. A red row stands at the moment it turned red (`standsAt`), one that a receipt makes a sent one at the moment of its first try (`createdAt`), and `promote` puts the second kind above the first. Until 0.2.150 the sent row kept the place of the red one.

## After: the live version

Live since 19:18:12 on 2026-12-26, a swap of the folder. The backend was not touched.

| When | Seen |
|---|---|
| 19:18:43 and 19:48:00 | 66 of 66 files as served are the build's, by hash; the sign-in page stands and names `ef14677e`; health right; the same backend container, no error in its log |
| 19:28 to 19:38, **a friend with the phones' code**, on the same finished files against a test server | The Android app 0.2.145 is the code of `v0.2.140` plus the app lock, so its nearest web version is **0.2.139** (4 files of `frontend/lib` apart), not 0.2.144 (61 files). With such a friend: 36 of 36, everything both ways, each scene of its own; and 33 of 33 over what was not sent, back and forward |
| Evening | The owner on an iPhone: the keyboard, the message box and its button as they should be |

**A stand-in for the app is looked up by the app's TAG, not by its merge commit:** `git diff --stat v0.2.145 <web commit> -- frontend/lib`. The merge commit had everything in it that was on master by then, and pointed at the wrong web version.

## Not driven

Anything else of these files on an iPhone than the owner's look above. The three repairs for it were tried on one with iOS 27.3.1 before they were merged (#485, #486, #487), the finished files in Safari's engine at a phone's size. On these files also not: a text deleted under the clock (its first byte is out within milliseconds), an edit taken back before the line returns, the app left open and the line that dies silently for #368 (played on `307663dd`), the GIF search. A real push card, a computer that was asleep.

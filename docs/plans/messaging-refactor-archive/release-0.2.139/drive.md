# Web 0.2.139: the release build as a whole, and the live version, 2026-12-24

What changes for a person came with #411 and was driven there (`../pr-row-54/drive.md`). #410 is the iPhone app, not published; on the web it touches files both share. This is the version as it went out, the two together for the first time. 0.2.138 is not used on the web.

## Before: the release build on the test server

The finished build of `af3c97fe` (merge `94478a4a` and the version line), 06:50 to 07:13, staging `:3100` (server 0.2.136 `838e1fca`). Driven was a copy that differs from the published files in one string, the server's address. The old page is 0.2.137 `f37ad5fd`, built for the test server.

| Step | Seen |
|---|---|
| A profile on 0.2.137, passcode on: twelve texts, two photos, two voice notes | 16 rows |
| Its page stays open while the new version is put in its place | It goes on: gets and sends in 0.3 s |
| Closed, two texts wait for it, its next start is 0.2.139 | Signed in; the passcode asks, a wrong code is refused, the right one opens; "2" unread; 20 rows, none gone, the four more are the new ones |
| A text each way, on the friend's second device too | There at once |
| An old photo, an old voice note | The photo opens and is saved, with the note, byte for byte the one sent; the voice note plays and stops |
| A second start; the passcode turned off; a third start | 34 of 34 rows each time; no lock once it is off |
| A break of 20 s on a line of 50 ms: the first text after the line is back | 0.2.139: 4.2, 2.9, 5.6 and 2.6 s. 0.2.137 on the same device and line: 12.6 and 12.5 s |
| A text written during the break | Red, "Ponów", on both versions (decision 104); with 0.2.139 two of two went out exactly once |
| Accept with two devices of one account: at a slow start (600 ms), and in a break of 20 s | Two of two: the second device has the friend at once; all three write to each other, three rows on each |
| "Erase everything" from Settings | 58 entries and two databases down to the app's own one-line note; the next start holds what a fresh browser holds; a new sign-in works, and brings the friend back when the server's copy was written before |
| The same from the lock screen | The same one line is left, the same next start; a new sign-in works |
| The way back: 0.2.137 over a profile 0.2.139 has used, and forward again | 30 of 30 and 34 of 34 rows; the old version gets what is written to it |

The commit text says "almost at once, before it took up to 22 seconds". Measured on this build: 3 to 6 seconds after a break of 20, before 12 to 13.

## After: the live version, published 07:17

- The smoke script passed: `af3c97fe` in the app that is sent, headers there. The served `main.dart.js` is byte for byte the finished one. Four files differ from the version before: that one, `flutter_bootstrap.js`, `version.json` and the build's own number.
- The server was not touched (0.2.137 `d006c259`, the same containers).
- The checks of `af3c97fe`: 14 of 14 green. Twelve minutes later GitHub's own CodeQL put a red `Analyze (ruby)` beside them: it tried the language because of `frontend/ios/Podfile` and found no source. Its log was read, and the GO was given with it in view.
- The sign-in page in a new, empty profile, two starts: `af3c97fe` under it, no failed request. Nobody signed in: the owner's yes held no account on the live server.

## Not driven

A phone's browser, an iPhone, the app on a home screen, a hidden window, push (the build carries the live key, the test server has another), and anything signed in on the live server.

## Recipes

- **Drive the very bundle you publish.** Build once (`deploy-web.ps1 -SkipPublish -SkipVerify`) and keep the SHA-256 of every file. In a copy, change only the string the app takes its server from: `(){return"https://…"}` in `main.dart.js`. The live address stands there five times more, for the check of a note link and the welcome page: leave those, a staging build has them too. Put the string back and compare: equal. Publish with `-SkipBuild`, the hashes compared once more right before: any build in the main folder overwrites `frontend/build/web`.
- **Old and new on one device:** `serve-map.json` says which build an origin serves and is read at every request. Change it under the open page; the next start is the other version. That is the update, and the way back.
- **Counting rows:** scroll to the top, take class and text, leave out what changes by itself (the day, the length of a voice note). The topmost row's name begins with the day ("Dziś …") and its middle lies under the header: a counter that starts below the header loses exactly that row, and it looks like a lost message.
- **A voice note on the web:** Chrome with `--use-fake-device-for-media-stream --use-fake-ui-for-media-stream` hears a beep. Letting go of the microphone does not send: tap "Wyślij wiadomość głosową", or it goes by itself after 120 s.
- **A saved photo** would land in the Downloads of whoever owns the PC: `Browser.setDownloadBehavior` with a folder of your own, in a CDP session that stays open.
- **Erase, and the friends come back** only if the server's copy was written before: `../release-0.2.137/drive.md`, Recipes.

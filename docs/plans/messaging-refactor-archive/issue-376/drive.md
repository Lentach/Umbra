# #376 on phones: the box's key work off the thread that draws, 2026-12-24

Pull request #433. Release builds against staging, the same friend (web 0.2.142) for both. "Before" is the code of `9bcb23a1`, "after" the branch at `6f38f76c`; both went over an app with history, nothing was uninstalled or erased.

## Measured: Samsung, Android 15, 60 Hz, 6 slow cores (1.8 GHz) and 2 fast ones (2.0 GHz)

Three rounds each. Twenty texts come in within 36 s while the chat scrolls without a pause. The frames are the display's own (`dumpsys SurfaceFlinger --latency`, asked every 0.5 s; it remembers 128).

| | Before | After |
|---|---|---|
| Hangs over 100 ms | 17 / 6 / 9 | 4 / 5 / 0 |
| Longest | 213 / 180 / 197 ms | 147 / 131 / 98 ms |
| Over 50 ms | 83 / 43 / 41 | 57 / 56 / 52 |
| Over 33 ms | 127 / 92 / 84 | 85 / 85 / 76 |
| Over 33 ms with no message at all, 25 s | 11 / 11 / 7 | 4 / 4 / 10 |
| Tap on "send" until the friend's page shows the text, median of 15 | 220 / 205 / 221 ms | 226 / 266 / 269 ms |

- **Fewer long hangs.** One round before was unusually bad, so the first row says "fewer", not "gone". The middle ones stay: Signal's own decrypt, storage and the list still run on that thread.
- **A sent text stands at the friend later,** by 40 ms here and 90 ms below. The helper seals on a slow core, the thread that draws would have had a fast one. One's own row is there at once, as before. Seals go one after the other, so the delay counts for each device: a friend with two phones and a second device of our own make three. No kept helper and no prepared keys for it.
- Sealing cannot stay where it was to save that: each incoming text sends a receipt, and its sealing is part of what stops the screen.
- Twenty texts out, each followed by scrolling: no difference to be seen (145 / 143 / 142 against 145 / 132 / 144 over 33 ms). The closing keyboard makes most of those.

### From the kernel: who ran, how long, on which core

`atrace sched` on the same phone, the chat open and still, 12 texts in and 10 out, one round each through the same line. A stretch = from the moment a thread gets the processor until it goes to sleep by itself.

| | Before | After |
|---|---|---|
| Work of the thread that draws, for one text in | 217 ms | 194 ms |
| Its stretches over 16 / 33 / 50 ms, 12 texts | 58 / 19 / 3 | 42 / 12 / 3 |
| Work of the helpers, all of Dart's, for one text in | 84 ms | 148 ms |
| Tap on "send" until the friend's page shows the text, median of 10 | 264 ms | 351 ms |

- **On this phone the outer encryption is about a tenth of what the thread that draws does for a text.** The larger part of a hang is elsewhere: whoever wants to go on looks at Signal's decrypt, the writes and the list first.
- The same work costs a helper about three times as long: 23 ms less there, 64 ms more here. One text, on a line of time: tap 0, sealing 41 to 89 ms on a slow core, signing 108 to 117.
- On the phone the fault was first measured on (Xiaomi, 23 to 58 ms for one opening) the share is larger. How much has not been measured.

## Driven: the same Samsung, "after"

| Step | Result |
|---|---|
| 35 texts out in each of three rounds (the three rounds of "before" gave the same on the old code) | 35 at the friend each time, none twice |
| Five texts while the app is closed, then a start, three back | 5 and 3, none twice |
| The line silent for 33 s, three texts each way | 3 and 3, the last one 1 s after the line is back |
| The line cut hard for 32 s, three texts each way | The friend's three arrive. The phone's three say "Ponów" at once and go over once each with a tap on it. Not new: the log of that phone has the same line from 21 December (`SEND_FAIL`, device list not looked up this connect) |
| A photo and a voice note from the friend | Both there |
| Four texts while the app is in the background | 4, none twice |
| The app's log | **Not read for this.** A fallback writes `BOX_CRYPTO_HERE` into the live log of the running app only, and only the lasting log was read. That the helper does the work is seen from the kernel (above); whether it ever fell back is not known |

## Not verified

- **From the phone, with this change: a photo, a voice note, linking a device, a break of minutes.** The gate of the next Android update has to play them.
- An iPhone, and any phone but this Samsung. The numbers are from one slow phone; a faster one gains less.
- **Whether the helper ever failed on that phone** and the thread that draws did the work instead: the live log was not read. What happens then is held by tests only.
- The web part (the inbox asks again after the open, the retry, the order of sealing): by test only, until the next web release is driven.

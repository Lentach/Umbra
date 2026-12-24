# Row 54, our second device is not told of a new friend: drive and faults, 2026-12-23 and 24

Release builds on staging `:3100` (backend 0.2.136): the new one of `3b712c2a` (its `lib` is that of `0d49e892`, the PR's first commit; five files of it changed after the reviews, +32 −27), and 0.2.137's (`f37ad5fd`) beside it. Clients, all accounts new: A and N are two devices of one account, B is the one who asks. Each is a Chrome with its own profile. An Android emulator (Android 16) is the third device of that account.

The line of ONE device goes through `../tools/slow-line.mjs`: slow (`rtt` for one round trip, two of them for a new connection) or gone. Nothing in the app is changed or hooked. The steps are a person's: "Kontakty", the invitation, "Zaakceptuj".

**Lost** = the accepting device says "accepted" and the other one still shows the invitation.

## A connection that comes back, a good line of 50 ms

| Gone for | 0.2.137, lost: web / Android | New build, lost: web / Android |
|---|---|---|
| 5 s | 1 of 1 / not tried | 0 of 1 / not tried |
| 10 s | 0 of 2 / 0 of 1 | not tried |
| 20 s | 4 of 4 / 2 of 2 | 0 of 3 / 0 of 2 |
| 40 s | 3 of 3 / 1 of 1 | 0 of 2 / 0 of 2 |
| 60 s | 0 of 2 / not tried | not tried |
| a silent tunnel, 20 and 60 s | 0 of 2 / not tried | not tried |
| the app in the background, 40 s | not tried | not tried / 0 of 1 |

- Every tap on the new build came while the line was gone or before the account was back.
- Tapped inside a silent tunnel of 20 s: neither connection breaks (the server pings every 25 s and waits 20 more), the accept and the word come through when it ends, on 0.2.137 too.
- The box is back 3.3, 12.3 and 22.3 s after the line on 0.2.137 (gone for 5, 20, 40 s), and 0.2 to 0.3 s after the ACCOUNT on the new build, on Android too.

## The start of the app

| Line | Hand | 0.2.137, lost | New build, lost |
|---|---|---|---|
| 300 ms | 0.45 s per screen | 3 of 3 | 0 of 2 |
| 400, 450 ms | 1 s | 0 of 2 | not tried |
| 500 ms | 1 s | 2 of 2 | 0 of 1 |
| 600 ms | 1 s | 2 of 2 | 0 of 2 |
| 700, 800 ms | 1 s | 2 of 2 | 0 of 1 (800), on Android 0 of 1 |
| 1000 ms | 1 s | not tried | 0 of 1 |
| 600 ms, the app closed 0.15 s after the friend was there, the box not yet | 1 s | not tried | 1 of 1, as before |

- The friend stands on the own screen 0.5 s (300 ms) to 1.0 s (800 ms) after the tap; the box was there 0.8 to 3.1 s after it. The accept does not wait for it.
- Two more cold starts on Android (300 and 600 ms) say nothing: `uiautomator` is slow, the taps came after the box.

## The order on the wire

A, gone for 20 s, tapped 1.2 s before the line was back (ms on the browser's clock):

| At | What |
|---|---|
| 23946 | the account socket is back, `socketReady` |
| 24178 | the box is connected, `subscribe` |
| 24289 | `send`, quiet, into our second device's queue: **the word** |
| 24453 to 25022 | four `send`, quiet, into his queue, our handoff among them |

In all 13 tries on the web the word was the first `send` of the new connection, 36 to 129 ms after it.

## The 60 `subscribe` of an address

A on the new build and N on 0.2.137, each behind its own line, both lines breaking in step for 3, 4 and 4 minutes; the counts times up to 15 minutes:

| Line | `subscribe`, 0.2.137 | New build | Box on, of the good time, 0.2.137 | New build |
|---|---|---|---|---|
| up 7 s, down 2 s | 100, over the limit | 100, the same | 87% | 88% |
| up 3 s, down 5 s | 0 | 26 | 0% | 9% |
| up 20 s, down 40 s | 0 | 15 | 0% | 82% |

- A sum in plain node from the rules in the code gave 100, 25 and 15 to 16. The same sum without the floor of 30 s: up 3 s and down 5 s would cost 68, over the limit, where it costs none today.
- The floor's price: on such a line the word waits for the next connection that lives long enough. How long that is stands in the next part.

## Once more, on a build of the code after the reviews

`row54-e1`, a web build of `f1e9d634`, the same devices and the same steps. Nothing lost in 9 tries, every one watched on both screens.

| What | Tapped | What happened |
|---|---|---|
| a start on 600 ms, hand 1 s | 1.7 s before the box was there | the friend on the own screen after 0.8 s; the word is the first `send`, 36 ms after the box |
| gone for 20 s | 2.2 s before the line was back | the account back after 3.6 s, the box 0.3 s later |
| gone for 40 s | 7.4 s before the line was back | the account back after 1.5 s, the box 0.2 s later |

How long our second device waits for the word while the line KEEPS breaking, counted from the moment the first one shows "accepted":

| Line | Tapped after it had been breaking for | The word waited |
|---|---|---|
| up 3 s, down 5 s | 5 s, twice | 0.8 s, 0.5 s |
| up 3 s, down 5 s | 21 s | **9.6 s** |
| up 3 s, down 5 s | 32 s | 0.5 s |
| up 20 s, down 40 s | 40 s | 0.5 s |
| up 20 s, down 40 s | 62 s | 0.8 s |

- The 9.6 s are the floor of 30 s, by the times and the code: the box had come at 7.8 s, he was accepted at 29.7 s, so the account was back then and asked the box to come, 22 s after its last `subscribe`: too early. It came at 38.9 s. So the wait on such a line is up to the rest of those 30 s and then the next time the line is up; 9.6 s is the longest one seen, not the longest possible.
- The accept itself needs the line too: on 20/40 the last tap was the fourth.
- A first round of these tries does not count and is not in the tables: the window of the accepting device was minimized, and a minimized page draws about once a second, so its taps came 4 to 7 s late. Nothing was lost in it either.

## The other way, driven and dropped

First version: the second device KEEPS what the first one passes on while the invitation still waits there, and shows it when the person accepts there too. With the box woken as now.

- It did what it said: word lost on purpose, B writes two texts, we one; accepted on the second device, all three stand there at once, also after a restart. Declined there, or removed on the first device: nothing of him.
- But the word itself stayed lost in 4 of 6 tries with a line that came back: every time the tap came before the account was back.
- And the kept texts came up in a LATER friendship (1 of 1): they wait, he is removed on the first device, asks again, is accepted; the second device shows the old texts in the new chat.

## Row 21, its first half, on 0.2.137

A removes B, and the app ends before the removal is through. That takes about three round trips and 0.3 s: measured 0.5 s on a line of 50 ms, 1.2 s on 300, 1.9 s on 500.

| How it ended | Line | After the tap on "Usuń" | He is back at the next start |
|---|---|---|---|
| tab closed | 50 ms | 0.25 s / 0.4 s | yes / no |
| tab closed | 100 ms | 0.3 s / 0.5 s / 0.7 s | yes / no / no |
| tab closed | 300 ms | 0.5, 0.7, 1.0 s | yes, 3 of 3 |
| tab closed | 500 ms | 1.0, 1.5 s | yes, 2 of 2 |
| signed out, a quick hand | 1000 ms / 500 ms | 2.7 s | yes / no |
| swiped away on Android | 300 ms | about 1.5 s | no, all was finished |

Our second device and he have ended it. A message to him shows one tick, for good, and reaches nobody. Removing him once more helps, each time. The card stays open without a sign that something still runs.

## Row 59, our own texts in a new chat, on 0.2.137

2 of 2: the second device still shows the invitation (row 54). On the first we write two texts, remove him, he asks again and is accepted. After its next start the second device shows the two OLD texts in the new chat; the first device and B show an empty one.

## Seen once, not looked for

The Android device was linked about two minutes after A, N and B had become friends, and showed the invitation as still waiting. A new device takes its contacts from the stored copy, which was older than the accept.

## Not driven: tests only

- Two people accepted while the box is away, one removed or blocked since, the next account, a box that refuses the word, a box that goes before it answered (away at the accept, or there): `messaging_provider_box_first_contact_test.dart`, on real Signal and two box sessions. Each lasts a moment and cannot be hit by hand.
- Row 21 with the app swiped away on a slower line.

## The faults and the reviews

- SD01 to SD20 (`--pr "row 54"`): 20 KILLED. SD15 to SD17 come from the overseer's question what happens when the word is asked for too early: at two of the three places no test had watched it.
- Two reviews after the drive, one for bugs, one for the rules. No blocker. SD18 and SD19 are the first one's: a box that was THERE at the accept and went before it answered (the code was right, no test said so), and a wake whose connection fails and that then started the box's waits from anew, a burst of tries at every return of the account if the box is out of order. Now `wake` only opens; the sum of the 60 `subscribe` stays the same to the digit.
- The second one found a test that could not fail (deleted), four comments the change had made false, and wrong sentences here and in the PR.
- SD20 comes from the overseer's own seven faults, planted on the final code: a box that is only being opened counts as there. That is the accept in the first seconds of the app, driven by hand on the 600 ms line; the code was right, and no test accepted in that state. One does now.
- The 81 older faults of the files this touches, each run once on the final code: 80 KILLED. BO66 lives, as its entry says since row 26: no test can place a hold in the few microtasks it needs.
- What the first review found and what is left: §10 of the program, "Row 54's mechanism".

## Recipes

- **A slow or breaking line for one device:** `node slow-line.mjs 3191 3192`, and that Chrome with `--host-resolver-rules="MAP 127.0.0.1:3100 127.0.0.1:3191"` (Android: `adb reverse tcp:3100 tcp:3191`). `curl 'http://127.0.0.1:3192/set?rtt=300&hand=2'`, `/cut?how=off` (flight mode), `silent` (a tunnel), `no`. After `no` the `rtt` stays: `/set?rtt=0` makes the line good. `/notes` tells when the account and the box were back, for an app whose wire nobody can watch.
- **Look at the frames before and after every try** (`requestAnimationFrame` counted for a second, on every page you read or tap): a minimized window says it is visible and draws once a second.
- Each start costs three `subscribe`, all devices of this PC share one address: `docker restart fireplace-staging-backend-1` between tries. It also ends a device link that is under way ("unknown_stage"): take a new code.
- An emulator that finds the crash report of another one asks about it in a window and waits. `-crash-report-mode never` starts at once and throws that report away.
- Android's `uiautomator` needs 1 to 2 s for one look at the screen: a tap it finds comes later than a person's.

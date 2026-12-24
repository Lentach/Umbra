# PR 2.5-3 (`FriendshipStart`, `FriendRequests`: how a friendship begins): device drive, 2026-12-24

Two builds beside each other: the new one is this PR's code (`63b6bfc5`, tree `79f79224` of `frontend/`), the other one the code before both halves of the move, `b269adfa` (tree `c40ff23b`), the oracle: so this drive compares what 2.5-2 and 2.5-3 changed together. A small server of their own, as in `pr-2.5-2/drive.md`; nothing ran on staging. Accounts new for this drive.

**How the two were compared:** as in `pr-2.5-2/drive.md`. After each step the script reads every device of a build (contact, chat list, timer line, rows of the chat, what the invitation page says) and the new lines of the diagnostic log; names, tags and times are taken out, and every line of one build must equal the same line of the other.

## On the web: per build one account with two linked devices (A1, A2) and a friend with one (B)

| # | Step | Seen, on both builds |
|---|---|---|
| 1 | Both ask at once: each has the other's search answer on the screen, A1 sits on a line of 1.5 s, both tap "Wyślij zaproszenie". B's request arrives while A1's is still going out | Friends on all three without another tap, the chat empty; then three texts, each once on each. `BOX_REQUEST_SENT` and `BOX_FRIENDSHIP_MADE` on A1 and on B |
| 2 | B asks, both devices of A show it, A1 declines. Then A1 asks B, whose own request still stands | After the decline neither device of A shows the invitation, and B is told nothing. A1 asks: friends on all three without another tap |
| 3 | B asks. A1's line is broken, A1 accepts; the line comes back, A1 accepts again | Without a line nothing happens: the invitation still stands on both devices of A. With the line back the same tap makes them friends on all three; three texts |
| 4 | A2 closed. B asks, A1 accepts, a text from each; A2 starts | A2 has the friend and both texts, without a tap; then a text from each. The order in the log is a race, see below |
| 5 | A2 closed. A1 blocks B. A2 starts | The page closed after 472 ms (old: 473). Contact and chat gone on all three, B in the block list of A1 and of A2 |
| 6 | Unblocked on both devices of A. B asks, A1 accepts, a text from each | The new chat is empty: nothing old in it, on none of the three. Three texts |
| 7 | B starts over: browser data gone, the same account under new keys, a text. A taps the grey line on both | "Writes from a new device" on A1 and A2. One tap takes it on each (278 to 292 ms), the text that waited is there, then a text from each on all three |
| 8 | Across the builds: B of the new one invites the friend of the old one; timer, texts, removed by the other | The line "Znikające · 1 godzina" and the texts with `59m` at both ends; off from the other side; gone at both ends (471 ms) |
| 9 | A1 deletes the account | `BOX_ACCOUNT_GOODBYE {told: 1, missed: 0}`. Contact and chat gone on B, also after a start; A1 and A2 stand at the sign-in page |

## With a phone: the second device of the account is an emulator (Android 16), A1 and B on the web

New: the debug APK of `63b6bfc5`. Old: that of `c5dd9d9d`, which has the app code before both halves and differs from `b269adfa` by the Android keyboard fix, comments and the version number only. One emulator, first the new build, then the old one; step 11 of the new build came last, in a round of its own.

| # | Step | Seen, on both builds |
|---|---|---|
| 10 | The phone asks (search, "Wyślij zaproszenie"), B accepts, a text from each; then B removes A | Friends on all three, the chat empty; three texts, each once on each. The log of A1 is a race, see below |
| 11 | A1 asks, B accepts, a text from each; then B removes A | The phone has the friend without a tap; three texts, each once on each |
| 12 | B asks, A1 and the phone show the invitation, A1 declines. Then A1 asks B | The invitation goes from the phone too, B is told nothing. A1 asks: friends on all three without another tap |
| 13 | The app on the phone closed. B asks, A1 accepts, a text from B and one from A1; the app starts | The phone has the friend and both texts without a tap; then a text from each |
| 14 | The timer, one hour: on from A1, off from the phone, on from B with a text from each, off from B | The line "Znikające · 1 godzina" stands on all three or on none; the texts sent under it keep their minutes, also when it is off |
| 15 | B removes A | 477 ms (old: 470). Contact and chat gone on all three |
| 16 | B asks, the phone accepts, a text from each | Friends on all three, nothing old in the chat; three texts |
| 17 | The app closed. A1 blocks B. The app starts | 468 ms (old: 470). Contact and chat gone on all three |
| 18 | Unblocked on A1 only. A1 asks, B accepts | Friends on A1 and B. The phone keeps its block and shows nobody (program §10 row 64) |
| 19 | A1 deletes the account | `BOX_ACCOUNT_GOODBYE {told: 1, missed: 0}`. Contact and chat gone on B, also after a start; A1 and the phone stand at the sign-in page |

## Not as planned

- **Step 4, a race of two queues, not of the builds.** A second device that starts finds B's invitation in its request queue and A1's word "we accepted" in its own, and reads whichever comes first: the log of the new build had the word first, that of the old one the invitation. Repeated five times on each build, side by side: invitation first 2, word first 3, on the new build and on the old one alike. The friend was there every time.
- **Steps 7 and 9 printed "not the same" for lines that belong to others:** the last of those five starts still stood in the log at step 7, and step 8, where one B asks and the other is asked, at step 9. The lines of the steps themselves are equal.
- **Steps 10 and 11, the same kind of race.** When one device of A asks and B accepts, the other one hears it twice: by B's own answer in its request queue and by our word in its own queue. The one that comes first makes the friendship and says so in the log (`outgoing: true` or `false`). Counted on the web for "the second device asks", five times on each build side by side: our word first four times on the new build and twice on the old one, B's answer once and three times; with the phone each build showed both orders (steps 10 and 11). The friend was there every time.

## Not driven

- An iPhone.
- **A friend with several devices:** tests only (FS05 to FS09, FS18, FS19, FS25, FS28, FS34, FS43). B had one.
- Tests only as well: a forged request (FS16, FS17, FS48), a request from a removed device (FS49), a store or a box that takes nothing (FS02 to FS04, FS14, FS15, FS41, FS52), an account switched while a word is read (Z05 to Z14).

## Recipes

- **What may be a race is counted, not explained:** the same start several times on both builds, side by side, one word per start.
- **A debug build prints the diagnostic log to logcat** (`adb logcat -d -v time -s flutter:V`, lines with `[E2E-FLOW]`), and it lives over a start of the app: nothing has to be read off the phone's screen.
- **The phone as one of the devices:** a second set of the kit's helpers under the same names (`invite`, `takeInvite`, `shows`), over `uiautomator` and `input`, picked by the device's name: a web step plays on the phone unchanged. One emulator, first one build with all steps, then the other, the lines compared afterwards; about two minutes a step.

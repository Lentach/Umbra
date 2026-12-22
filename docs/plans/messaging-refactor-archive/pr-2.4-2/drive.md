# PR 2.4-2 (`ChatRows`): device drive, 2026-12-22

Two release web builds on staging `:3100` (backend 0.2.128, `059d5786`): the new one of `fee1d9db` (label `pr242-fee1d9db`) and the old one of master's app code `774f8659` (label `old-774f8659`). After `fee1d9db` only comments changed in app code. Four clients, each its own Chrome profile in standalone mode, accounts new for this drive: A (device 1 of account A), N (linked to A), B (friend), D (a second friend, always on the OLD build, the oracle). Later A, N and B ran the old build on the same data, then the new one again. No phone and no emulator: the moved code has no platform branch.

## Steps on the new build

| # | Step | Seen |
|---|---|---|
| 1 | N is linked to A; A, N and B send one text each | All three on every device, once, in order; A's text gets its second grey tick |
| 2 | B reacts 👍 to A's text, then ❤️ | A and N show the heart alone: one reaction per person |
| 3 | B replies to it; A edits it | The new words on A, N and B, in the message AND in B's quote of it |
| 4 | B pins N's text; A unpins it; B pins it again | Banner on all three, gone on all three, back on all three |
| 5 | N deletes its own text for everyone | Gone on A, N and B, with its pin; the reply to it keeps no word of it (it reads "Wiadomość zaszyfrowana", on the old build too) |
| 6 | B deletes its own answer for itself | Gone on B, still on A and N |
| 7 | All three restart | Edit, reaction, quotes and deletes as before |
| 8 | A 1-minute message to B's open chat; B restarts 15 s later | 57 s before, 35 s after 22 s; gone when looked at after 64 s |
| 9 | Receipts on. A writes while B is in its chat list; B opens the chat | A and N: grey ticks, then red. What B read while the switch was off stays grey |
| 10 | B's window hidden with the chat open; A writes; the window comes back | Grey while hidden, red after |
| 11 | Two unread on B, restart; open; restart | Badge 2, 2, none |
| 12 | A away; N writes; B reacts and pins; A comes back | A gets the message with the reaction and the pin |
| 13 | A photo from A to B, restart of B; A deletes it for everyone | Shown before and after the restart; then gone on all three, on B also after a restart |
| 14 | Server frozen (`docker pause`); A sends two texts; A restarts; server back | Both rows red, then both on A, N and B, once each |
| 15 | N clears the chat on this device; B writes | N holds the new text alone, also after a restart; A and B keep all |

- Diagnostic logs of A, N and B (each covers the time since that client's last start, plus the durable part): no purge that threw, no parked action that failed, nothing unreadable or refused.
- The old build read what the new one had stored, and the new one read what the old one had stored after it: the rows on screen were the same.

## Row 23 (a disappearing message without its countdown), both builds

Receipts off (the default). A sends two 1-minute messages to a chat that is not open; the receiver restarts, then opens it.

| | B, new build | D, old build `774f8659` |
|---|---|---|
| Chat opened | older: no countdown; newer: 59 s | older: no countdown; newer: 58 s |
| 66 s later | older still there, newer gone | older still there, newer gone |
| Chat shown again | older counts from 59 s | older counts from 58 s |

## Two more old bugs, both builds or old build (program §10)

- **Row 25:** A deletes for everyone the newest message of a chat that is not open on the receiver. B (new) and D (old) alike: the chat list loses the preview and the time, though older messages are stored. Opening the chat does not bring it back; the next start does.
- **Row 26:** the old build on A, about 20 starts of four clients in 15 minutes: A shows itself connected and gets nothing for minutes. Its three `subscribe` frames were answered `rate_limited` and never sent again. After `docker restart` of the backend everything that had waited came within seconds.
- Seen on both and left as they are: in step 12 the tick on A depends on which queue A reads first (a receipt for a message not held yet is dropped, by rule); in step 14 the two copies stood on N in the order they came until the chat was opened again (`putRow`, not in this PR).

## Not driven

- An action whose message arrives while the action is being parked (CR34), a reply deleted while its quote is cleared (CR50): unit tests only.
- More than a hundred unread messages in one report (CR65), a refused read report.
- An attachment whose download the app closed on; an account switch.
- Android and iPhone. The 4a release script drives Android.

## The tests on the old code

- Commit 2's ledger, on commit 2's tree: 104 faults (97 new, 7 older), 100 KILLED, 4 survived (CR30, CR35, CR54, CR65). The tests were too weak; the reviews found the same four by reading, and CR51, which commit 3's anchor had disarmed.
- The final test bodies with commit 2's `setUp` (the old code behind the adapter): 41 of 41 green. CR17, CR30, CR35, CR38, CR51, CR54, CR56, CR65 and CR100-CR106, with their old anchors: all KILLED there.
- On `066ab04e`: 125 faults (106 new, 19 older ones on this code), 124 KILLED, CR99 survives as recorded; none by a timeout (the longest run took 10 s, a test times out at 30 s). The overseer ran 118 of them in clones of his own: the same result.

- The first run of those bodies on the old code had one red test ("is dated no later than it came"): not a difference in the code, the test took both times from the clock, and Windows steps it by up to 15 ms. It gives both times itself now.

## What the older tests noticed (on commit 1, one fault at a time)

48 of 118 planned faults were run against `test/providers`, `test/services/messaging` and `main_shell_unlock_marks_read_test.dart`, 1,656 tests; then the PC ran out of memory and the run was ended.
- **Noticed by none (24):** a row under a server's id, one of any sender or one deleted here is found (CR01, CR03-CR05); a found row without its sender's name (CR08); quotes, chat list and cache after an edit (CR10, CR11, CR13); an unreadable action offered again (CR16); a clock ahead (CR17); a blank edit, two edits of one time (CR21, CR25); another person's reaction taken off, a repeated one written (CR26, CR27); early actions on a known or deleted message, one parked while its message lands, one on the row as it was, a damaged one (CR30, CR31, CR33, CR34, CR37, CR106); the pin found again at each open, or not over a server's id (CR39, no fault recorded for the second); the tombstone last, an unsaved row kept (CR41, CR42).
- **Noticed (24):** the other chat's row, a server's record (CR02, CR06, CR07); a change not shown, not stored, or over a delete (CR09, CR14, CR15); delete and edit by the wrong person (CR18, CR19); the edit rules (CR20, CR22-CR24); one reaction per person (CR28); a stranger's target, another chat's record (CR29, CR32); order and end of the park (CR35, CR36); the newest pin (CR38); no tombstone, quotes kept (CR40, CR43); and four with no fault of their own here: an unpin that needs its target, a label in an edit, the actor taken for the peer, a pin that shows nothing.

## Recipes

- Text into the composer: click it, `page.keyboard.sendCharacter(<whole text>)`, click the button named "Wyślij". Typed key by key only the first letter arrives: the field is rebuilt after it.
- The message menu: hold 700 ms, move the pointer away, release. On a photo hold 1.3 s and do not move: sideways is "reply".
- A row with a reaction has the role `button`, one without has none: look for both.
- A file: `page.waitForFileChooser()` and the click in ONE `tab.run`, or Chrome opens its own window on the PC.
- **A page OMP drives stays `visible` when its window is minimised.** Release the tab (`browser.close({name})`), minimise over a raw connection to Chrome's debugging port (`Browser.setWindowBounds`), read `document.visibilityState` there, attach again afterwards.
- **Count the starts: about 20 in 15 minutes from one address, then every new start is deaf (row 26).** `docker logs` says `[box] refusals subscribe=N` on the half hour. `docker restart fireplace-staging-backend-1` clears the limit.
- `goto('about:blank')` keeps the old page and its box socket alive (traps.md): good enough for "away", since the next start takes the queues over.

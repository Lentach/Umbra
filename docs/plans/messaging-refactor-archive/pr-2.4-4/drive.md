# PR 2.4-4 (what happens to a frame that comes in: `ArrivedMessages`, `FailedReads`, `SiblingReader`, `InboundReader`): device drive, 2026-12-24

The new build is this PR's app code (`a63f0847`; the commits after it change tests and papers only), the old one master right before it (`fc18342b`). A small server of their own, as in `pr-2.5-2/drive.md`; nothing ran on staging. Accounts new for every run. **On the web only, and the play of part 2 on the new build only:** by the owner's word of the day nobody runs for hours. The old build played the first eleven steps in a rehearsal, with the same hands: its three screens are equal to the new build's, line for line, in all eleven.

## Part 1: the kit's five situations, on the new build

`node scripts/situations/run.mjs <build>`: 65 checks, all right.

| Situation | Right |
|---|---|
| A second device is linked | 19 of 19 |
| A device is removed | 12 of 12 |
| The web with a code | 11 of 11 |
| A new phone, the twelve words, thirty friends | 10 of 10 |
| All keys are lost: new ones after the waiting time | 13 of 13 |

They reach what the play below does not: a message one of our devices relays from a friend, and a friend's new key with a message that waits for the person's word.

## Part 2: every kind of frame this code reads, once

One account with two linked devices (A1, A2), a friend with one (B), two more people for the requests (C, D). 34 steps by a script over the kit's devices (`scripts/situations/kit/`). After each step the script reads everything every device shows (names, tags and clock times taken out) and judges it against the lines the step has to show; at seven points it keeps the app's own diagnostic log of each device. A tick has no words on the screen, so what is said of receipts comes from the log.

**31 steps right; at three the script's own hand did not do what the step says** (20, 24, 25: see "Not driven").

| # | Step | Seen |
|---|---|---|
| 1 | B writes | On A1 in the open chat; on A2 the chat's row with a badge 1 and the text as its last line |
| 2 | A2 opens the chat | The badge is gone, the row stands once |
| 3 | A1 answers B's row | B has the answer under its own words; A2 has it as ours |
| 4 | B answers its own row from before A2 was linked | A2, which never held that row, shows the quote with the sender's words |
| 5 | A1 writes | A2's list has it as the last line, without a badge |
| 6 | B sends a text with a link | The words and the preview the sender made, on A1 and A2 |
| 7 | A ping each way | "PING!" twice on all three, each once |
| 8 | B edits its text | The new words and "edytowano" on A1 and A2, also inside the quote of step 3 |
| 9 | A1 reacts to it | B is offered the same reaction; A1 and A2 may take it back: it is ours on both |
| 10 | B pins it | The pin line on all three |
| 11 | B deletes its link text for everyone | Gone on A1 and A2 |
| 12 | A1 sets the chat's timer to ten seconds | "Znikające · 10 sekund" on A1, B and A2 |
| 13 | B writes under the timer | Shown, and gone on both sides within thirteen seconds |
| 14 | A1 turns the timer off | The line is gone on all three |
| 15 | The switch "receipts and typing" on at both ends; B types | "pisze…" on A1 |
| 16 | A1 reads a new text | Nothing dropped in either log |
| 17 | The switch off on A1; B writes and types | The text is there; no typing line on A1, whose log says `BOX_SIGNAL_DROPPED {t: typ, why: switch_off}` |
| 18 | On again on A1, off on B; A1 reads and types | No typing line on B, whose log drops the read receipt and the typing, both `switch_off` |
| 19 | A picture from B | On A1 and A2 without a tap |
| 21 | A voice note from B, the browser's own test tone | "Nagrywanie głosu…" on A1 while it is recorded; the player with its three seconds on all three |
| 22 | B sets a profile photo | B's face in the chat's head on A1 and A2 |
| 23 | A1 sets one | Ours on A2, and on B |
| 26 | A2 deletes the chat on this device | Gone from A2's list; B's next text brings it back with a badge 1 |
| 27 | A text comes, then A1's page is loaded anew, twice | One row |
| 28 | A2 closed; three texts, both ways; A2 opens a day later | Its list has the last text and a badge 4 |
| 29 | A2 opens the chat | Every text once and in order |
| 34 | A1 is locked with a code while a text comes | Nothing of it at the lock; after the code the row once |
| 30 | C asks A; A1 accepts | C is a friend on A1 and A2, and writes |
| 31 | D asks A; A1 declines | The invitation is gone on A1 and A2 |
| 32 | C writes, then removes A | The chat is gone on A1 and A2; C has no chats |
| 33 | A1 blocks B | No chats on A1, A2 and B; B's next text is shown nowhere |

## Not as planned

- **Program §10 row 72, on both builds, seen by its two signs.** An account that is minutes old may be left without the copy of its contacts. Then the first device's log has `LINK_BACKUP_FLUSH_FAILED {error: refused}` and a device linked right after has no chats, or after a lock with a code the sheet "Chroń swoje kontakty" lies over the list. A run with one of the two signs says nothing about this PR and was thrown away: "a device is removed" once and "the web with a code" twice on the new build, "a device is removed" once on the old one, one start of the play. Each was played again by itself. **Not a matter of a busy PC alone:** three of the five went beside other runs of this drive; two had nothing of this drive beside them ("the web with a code" as the second situation of a kit run, and the start of the play, a minute after its sign-up). Of seven starts with new accounts and nothing beside them, two showed a sign.
- **The kit and the play first ran side by side,** on grounds of their own, to save time. Of what counts above, "a device is removed", "the web with a code" and the play ran with nothing beside them. "A second device is linked", "a new phone" and "all keys are lost" are of the kit's first run, which went wholly or partly beside the play's rehearsal on the old build; all three were right.
- **Two rehearsals of the play found hands that held on to nothing** (the recipes below). Nothing of a rehearsal is counted, but for the eleven equal steps named at the top.

## Not driven

- **Owed to the tries of the next web version, not forgotten:** a document both ways (`.txt` or `.pdf`); a text into a page that is really hidden (`tools/hide-window.js`, a window of its own, not a tab behind another) with its card; and the same into a muted chat. These are the three steps below. **All three were driven on the finished web 0.2.144 and are right: `../release-0.2.144/drive.md`.**
- **Step 20, a document.** The script picked a `.json` file, and the app takes pdf, doc, docx, xls, xlsx, txt and csv: nothing was sent. A document differs from the picture of step 19 by its type alone; `messaging_provider_box_media_test.dart` holds it.
- **Steps 24 and 25, a hidden page.** In the kit's headless browser a page behind another tab of its window stays visible to itself (`TAB_VIS` never says `visible: false`), so it never asks for its card. The two texts came, each once, the second into a muted chat. The card is held by tests: RD185 and RD186 in `arrived_messages_test.dart`, CU51 and CU52, the "hidden native app" tests of `messaging_provider_box_test.dart`.
- **The old build beyond step 11.**
- **A phone.** For the gate of the next Android update, one line: a text each way, a photo, a voice note, both ticks, the app closed and woken by a push, the message read after the wake.
- **Tests only:** a frame of a type this build does not know (`messaging_provider_box_test.dart`, `messaging_provider_box_sibling_test.dart`); a frame that cannot be read, with its request to re-key (`failed_reads_test.dart`, RD150, RD210 to RD217); a read that outlives its account (RO04 to RO09, `messaging_shell_outlived_reads_test.dart`); a frame offered again while its record did not commit (RD91, RD226).
- A relayed message and a new key with a waiting message: through the kit's situations only.

## Recipes

- **The tiles of a chat (timer, ping, attachment, deleting the chat here) are behind an arrow that has no name:** it stands 48 px left of the emoji button. A tile carries its name as a tooltip, with no role.
- **The timer is four wheels, no field:** the wheel of the seconds turns under the mouse wheel, 32 px a place, 117 px under the wheel's name.
- **The microphone has no name either:** it stands where the send button stands while something is typed. A browser started with `--use-fake-device-for-media-stream --use-fake-ui-for-media-stream` and the `microphone` permission records its own test tone.
- **A chat is deleted on a device by holding its tile for 1.5 s,** then the confirmation.
- **The switch "receipts and typing" is off on a new device:** typing and "read" need it on at both ends.
- **The first row of a day stands in one piece with the day's line,** and a finger held on that piece opens no menu: let an unnumbered text come first.
- **A text with a link stands in two pieces in its row:** wait for the words before the link.
- **In the browser a picked file goes at once,** without the send button, and only of a type the app takes.
- **An invitation that waits beside others is closed:** put away the card of an accepted one, open the one meant, then decline.
- **Look at a linked device before the first step:** no chats on it is row 72, and the run ends there. A minute after the sign-up does not keep it away.
- **Two plays at once need grounds of their own** (a copy of `scripts/situations/kit/` with other container names and ports), and one after the other keeps a run easy to read. It does not keep row 72 away.

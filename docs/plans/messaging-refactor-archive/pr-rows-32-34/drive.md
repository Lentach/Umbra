# Rows 32, 34 and 51, the number of unread messages: drive and faults, 2026-12-23

Release web builds on staging `:3100` (backend 0.2.136), master's `787de5bf` in one client and this branch in the other, each with its own account, the same friends, side by side; every step was done to both. The branch stood on #408 for rows 32 and 34, on #407 for row 51 and the sign-out. "Icon" is the number the app gives to its icon, noted at every write.

## Row 32: a text deleted for everyone before it was read

| Step | Master's build | This build |
|---|---|---|
| Three texts of the first friend | 3, icon 3 | 3, icon 3 |
| The friend deletes the third for everyone | **3**, icon 3; the row shows the second text | 2, icon 2 |
| And the second | **3**, icon 3 | 1, icon 1 |
| A new start | 1, icon 1 | 1, icon 1 |
| Two texts of a second friend, one more of the first | 2 and 2, icon 4 | The same |
| The first friend deletes that one | **2** and 2, icon 4 | 1 and 2, icon 3 |
| The first chat is opened | None and 2, icon 2 | The same |

## Row 34: a friend with a new key, not confirmed yet

The friend had lost its storage and signed in again; its texts wait behind the line "writes from a new device".

| Step | Master's build | This build |
|---|---|---|
| Four texts wait | 5: one waiting frame is no text (decision 161 accepts it) | The same |
| A new start | **None** | 5 |
| The chat is opened, the key is not confirmed | None | None |
| A new start | None | None |
| A fifth text | 1 | 1 |
| A new start | **None** | 1 |
| The key is confirmed in the chat | The five texts are there, no number | The same |
| A new start | None | None |
| One more text, then a new start | 1, then 1 | The same |

## Row 51: list and chat side by side (a page 1130 wide)

| Step | Master's build | This build |
|---|---|---|
| The open chat is deleted in the list; the friend writes a text that disappears two minutes after it was read; nobody opens the chat for 140 s | The clock runs at once, though nobody saw the text. After 140 s the row is empty with a 1; the chat is opened, and **nothing is there** | The clock stands. After 140 s the text is there, and its clock begins with the look at it |
| Another chat is open, the friend's is deleted in the list | The open chat stays, its next text shows, without a number | The same |
| The chat is open at the sign-out. Somebody else signs in on the same page, has the same friend and opens no chat; the friend writes a text that disappears after a minute | The same loss: after 130 s **nothing is there** | The text is there when the chat is opened |

## The app looked at again

With the chat open both windows were really minimised (the driver detached first, or the page stays "visible": `traps.md`), the release build 0.2.137 beside 0.2.136. Both pages said `hidden`. Two disappearing texts came and waited 40 seconds; their clocks began with the look (54 of 60 seconds left a moment later), and after a new start there was no number. 0.2.136 did the same: the race that could leave a number there did not show (tests only).

## Not driven: tests only

- A disappearing text that nobody read within a day: it leaves the number when it goes.
- A held receipt that is finished; "delete all"; the store that could not be read; two tabs.
- A phone. The code is the same on both platforms.

## Faults

- UN01-UN42: all KILLED.
- The 320 older ones of the files it touches: 319 KILLED; RC27 survives as recorded since PR 2.4-0 (a ping offered again within the session is never shown twice, so nothing can tell). CR99 was noted as one no test can see; the new test of the app looked at again sees it, and the note is gone.
- The overseer's own twenty-one: twenty caught, the last by the new test of UN42.

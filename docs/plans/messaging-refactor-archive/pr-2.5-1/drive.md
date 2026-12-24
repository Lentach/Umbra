# PR 2.5-1 (`SiblingCatchUp`: catch-up between an account's own devices): device drive, 2026-12-24

Two release web builds on staging `:3100` (backend 0.2.136, `838e1fca`), both 0.2.139: the new one (label `moves-new-ebfcb4c3`) and master's `af3c97fe` (label `moves-master-af3c97fe`, the oracle). Six clients, each its own Chrome profile in standalone mode, accounts new for this drive: A (device 1) and N (its linked device 2) on the new build with the friend B; D and E, the two devices of a second account, with the friend F, all three on master's build, and B too. Every step ran on both triples at the same time with the same script. No phone.

- **The driven bundle is not the PR's head.** It is the first draft of commit 3 with master merged in. Against the head its `frontend/lib` differs in `sibling_catch_up.dart` only, by line breaks and trailing commas (compared with both stripped: equal). Nothing under `frontend/lib` changed after it.

## How each instant was made

- **A device that is away:** its Chrome process ended, for at least 11 minutes 10 seconds. A device stamps that it is on the box every 2 minutes, and an absence counts from 10 minutes (`kCatchUpAbsence`).
- **Texts only an import can bring:** with the device closed, every frame that waits in its queues is deleted in the staging database, as the expiry would do (the way of #394's drive). Details under Recipes.
- **A read held over an account switch:** as in #394's drive. The page holds the Web Lock `fireplace-e2e-raw-replay-<own id>` before the app starts; `decrypt` saves the opened text under that lock, so the first read waits there. The person signs out, an account that never signed in before signs in, the lock is let go.
- **Master's build over this build's data:** the device's origin serves the other bundle and the device starts again, on the same profile. The Settings page names the bundle it runs.

## Steps

| # | Step | New build | Master's build |
|---|---|---|---|
| 1 | The second device closed 11 minutes; the first device and the friend write three texts each. It starts again | List: the newest text, badge 5. Chat: every text once, in order. Its log: `BOX_SYNC_ASKED {device: 1}`, `BOX_SYNC_IMPORTED {offered: 11, stored: 0}`. The first device: `BOX_SYNC_ANSWERED {device: 2, count: 11, outcome: taken}` | The same, line for line |
| 2 | The same device away a second time, three texts each way | 12 texts once each, in order, badge 3; asked, `offered: 6, stored: 0`; answered `count: 6` | The same, but for the list's preview line: the second-newest text (below) |
| 3 | The FIRST device closed instead; the second device and the friend write | 18 texts once each, in order, badge 3, the preview the newest. It asks device 2: `offered: 6, stored: 0`; the second device answers `count: 6` | The same |
| 4 | The first device closed. The friend writes a text; our second device one; the friend an answer to that first text, an answer to an older text the closed device holds, and two more; our second device one more. Every frame waiting for the closed device is deleted. Then the friend edits one text and deletes another for everyone. After 11 minutes the device starts with its first read held | A decrypt waits (one lock held, one pending); `BOX_SYNC_ASKED`; the list shows nothing new. The second device answers once, `count: 6, outcome: taken` | The same |
| 4a | Sign-out while the read is held; the other account signs in; the lock is let go | The other account's list is empty before and after. `BOX_READ_OUTLIVED`. No import line | The same |
| 4b | That account signs out, the own one signs in again | `DECRYPT_RAW_REPLAY`, then **`BOX_SYNC_IMPORTED {device: 2, offered: 6, stored: 6}`**, with no second request. List: badge 4 (the friend's four; not our own two, not the deleted one), the newest text. Chat: all six once, in order; both answers show the author and the words of the text they answer; the edited text with its new words and its mark; the deleted text is not there | The same, line for line |
| 5 | The first and the second device on master's build over this build's data; one text from each of the three. Then back on the new build, one text from each | On master's build: every row read (`WEB_SEAL_OPEN {unreadable: 0, lostRows: 0}`), the imported rows as before, the three texts on all three devices. Back on the new build: the same | - |

- **`stored: 0` in steps 1 to 3 is the rule, not a fault:** the box had handed every waiting frame to the device before its sibling's answer came, so the import found each record held. Only step 4 shows the storing half on a device.
- **Step 4's frames:** 18 rows went, per account 5 texts and 2 quiet frames from the friend and our own 2 from the second device. The friend's edit and deletion came after it: their 2 quiet frames stayed and were read before the import.

## What was not the same

- **Step 2, master's build only:** after the return the chat list's preview line named the second-newest text (our own first device's last), while the chat itself had all rows in order. The new build showed the newest. No catch-up code drew that line: the import stored nothing, so `_showCatchUp` did not run; the reader of the two queues did. It did not come again in steps 3 and 4, on either build. Seen once, not looked for.
- `DEVICE_LIST_VERIFIED` stood once or three times per start in the logs, on both builds.

## Not driven

- **Where a tap on a quote leads.** The two imported answers name the right author and words on both builds; a tap left no mark that a still picture shows, on either.
- **An import that stores without a switch before it.** Step 4's import stored on the own account's next sign-in, from the answer that had waited.
- Tests only: the heartbeat that asks a sibling whose queue comes later (CU46), a full queue and a paused sibling (CU02, CU05 to CU09), a sibling that answers a second request (CU19 to CU23), an answer that cannot be opened or is too large (CU27 to CU31), an import whose session ends during each of its awaits (RO12, RO13, CU60 to CU65), a record that cannot be proven or is twice in one answer (CU71, CU73).
- **Android and iPhone.** An emulator as a linked device, against master's APK, is the last part of this drive and is written here when it has run.

## The faults and the reviews

- 72 new faults (CU01 to CU74 without CU67 and CU68) and 8 re-pointed, all KILLED: program §7. Before any new test the older tests noticed 8 of 55 faults put into the old part.
- Two reviews by reading (the repo's standards; the spec, function by function against the old part) found nothing in app code. Their findings on tests and documents are the PR's fourth commit: the eight shell tests in a file of their own, a duplicate test gone, two line references.
- The overseer read the module line by line against the old part and put 16 faults of its own into it: five were not caught although a person would see them, and are CU70 to CU74 with a test each.

## Recipes

- **Deleting a closed device's waiting frames.** The server cannot say whose a queue is, and `box_msgs.createdAt` is cut to the day, so the queues are told by counting: note which queues hold frames, close the device, write, and see which queues appear and grow with exactly those texts. One more text of our own per account tells two accounts' sibling queues apart. Look at the rows, then delete with the server's own counts, as `BoxService.ack` keeps them:
  ```sql
  WITH gone AS (DELETE FROM box_msgs WHERE rid IN (<the device's queues>) RETURNING rid),
       per AS (SELECT rid, count(*) AS n FROM gone GROUP BY rid),
       queue AS (UPDATE box_queues q SET "msgCount" = q."msgCount" - per.n FROM per WHERE q.rid = per.rid RETURNING q.rid)
  UPDATE box_totals SET "msgCount" = "msgCount" - (SELECT count(*) FROM gone) WHERE id = 1 AND EXISTS (SELECT 1 FROM gone);
  ```
  A friend's texts are plain frames in the friend's queue to the device; the friend's receipts, edits and deletions are quiet ones; our own texts from another device are quiet frames in the sibling's queue. Nothing relays a friend's text when the friend knows both devices.
- **The kit's `backTo` clicks 'Wstecz' without looking.** On the chat list the button of the own profile sits on the same spot, so one click too many opens the page "MÓJ PROFIL", whose own 'Wstecz' takes no click: a click, a second and a half, then Escape closes it. Look before every click; a root page is one that shows the bottom bar.
- **Typing.** `burst` for a plain text. Ctrl+A and Backspace in an EMPTY message box leave it deaf: nothing is typed, and a click on the send spot then starts a voice recording. An answer: `act(n, row, true, 'Odpowiedz')`, a second of rest, then the text. An edit: `act(n, row, true, 'Edytuj')`, Ctrl+A, the new words, Enter.
- **The Settings page names the bundle** ("Wersja aplikacji", with the build's label): read it after every swap.
- **Twelve restarts in a few minutes** spent the box's `subscribe` allowance of the address (`BOX_SUBSCRIBE_OWED {code: rate_limited, waitS: 900}`, the limit of row 26's cure). A restart of the staging backend cleared it. At most 15 starts in 15 minutes, never all devices at once.
- **`dart format` in a fresh worktree before `pub get`** formats in another style: it joined six statements of the moved file that the old part has on several lines.
- 36 app starts between 07:14 and 08:35.

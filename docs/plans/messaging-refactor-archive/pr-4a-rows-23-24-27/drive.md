# The fix PR of release 4a (program §10 rows 23, 24 and 27): device drive and fault run, 2026-12-22

Two release web builds on staging `:3100` (backend 0.2.128): the new one of `da4ff985`, and one of PR 2.4-3's app code (`610ab162`, what master has; the oracle). Only row 23's first step ran on `ed1e1637`: after it six conditions that could not fire any more were removed, nothing else. Clients, each its own Chrome profile in standalone mode, all accounts new: A and E on master's build, D on the new one, K with its linked device L, and M (E's second device), all three on the new one. No phone and no emulator: the changed code has no platform branch.

## How each instant was made

- **A decrypt that fails after the switch:** as in PR 2.4-3, the page holds the Web Lock of that Signal session, `fireplace-e2e-session-<own id>-<peer id>`, over the sign-out and the next sign-in.
- **A decrypt that ANSWERS after the switch:** the page holds `fireplace-e2e-raw-replay-<own id>` instead. `decrypt` saves the opened text under that lock, after the ratchet step and before it answers.
- **A purge that fails:** for the length of one delete, `navigator.locks.request` on the page rejects every name with `purge-backlog` in it.
- **Texts only an import can bring:** L is closed, the frames of four texts are deleted from its queues in the staging database, as the 30-day expiry would do, and L stays away for 12 minutes.

## Row 23: two 1-minute texts wait in a closed chat, the app restarts, the chat is opened

| Read receipts | New build | Master's build |
|---|---|---|
| Off (the default) | Both count from 59 s; both gone 66 s later | The older one has no countdown, the newer one counts. 66 s later the older one still stands, and counts from 59 s the next time the chat is shown |
| On | Both count from 59 s; both gone 66 s later; A's ticks red for these two, grey for those read before the switch went on | Both count |

L, away the whole time, got the same two later and both counted there as well.

## Row 27: messages wait, the first one hangs in its decrypt, another account signs in, the decrypt is let go

| | New build, D (15 waiting) | Master's build, E (15 waiting) |
|---|---|---|
| The device's log | One line: `BOX_READ_OUTLIVED` | `DECRYPT_IDENTITY_RESET`, `BOX_DECRYPT_FAILED`, `IDENTITY_RESET_REBUILD_REQUESTED` |
| The friend's log (A) | Nothing | `SESSION_REBUILD_RECEIVED`, in the name of an account A never met |
| At A's next start | Nothing | The server hands that request over once more (`sessionRebuildNeeded`, seen in the socket frames) |
| Under the other account | Nothing shown, none of its rows changed, the 15 journal rows stay | The same |
| Back in the first account | 15 of 15, in order, once each | The same |

- The second ending, on the new build with 4 waiting texts: the decrypt opened the first one after the switch. `BOX_READ_OUTLIVED`, its text saved under its own account, the 4 journal rows stay, all four there after signing in again, the first one from the saved text (its ratchet key was spent).

## Row 24: a purge that fails

"Delete for me" with the purge's lock refused: both builds take the row away and note `PLAINTEXT_PURGE_THREW` once, and **neither page shows a second error**. So the drive proves only that the new code notes the failure and goes on. What escaped on the old one shows in the unit test on the VM (RW01); in a release web build the check that raises it is not there (inference: the compiler's default level leaves such checks out).

## The rest of the changed code, on the new build

| # | Step | Result |
|---|---|---|
| 1 | K turns linking on and links L; L is closed. A fresh friend (E), who has no address for L, writes three texts, reacts, edits one, deletes one, pins, writes one more; K reacts and edits its own text | K shows each at once. L's self-queue grows by exactly one frame each time, 2 → 12, all quiet |
| 2 | L starts cold after 12 minutes | All of E's through K: the edited text, both reactions, the pin with the edited words, the deleted text not there. The four texts whose frames were gone: `BOX_SYNC_IMPORTED {offered: 12, stored: 4}`, in order |
| 3 | E links M | K and L read M's queue on their request queues (`BOX_FRIEND_HANDOFF {device: 2, acked, handedBack}`); texts go both ways between the four devices |
| 4 | K answers a text of E, E deletes that text for everyone | The text is gone and the quote is emptied on all four |
| 5 | K takes its reaction back, E unpins | Both gone on all four |
| 6 | K writes to A, who has the chat open, receipts on | The tick of K's text goes red |

- No line of a refused or failed read on K, L and M, but one: L refused A's second handoff as `would_replace`. The two had handed over to each other at once; that is the rule (decisions 49 and 68).
- Before step 1, A's first texts to K went red ("older version of the app", "Ponów"): L had been linked and closed before its first `alive` frame, so K did not vouch for it yet (decision 101). Sent with a tap once L had been online.
- **Seen, not touched:** the badge of a chat counts a text that was deleted for everyone before it was read, until the chat is opened (L showed 4 for 3 texts). Old, program §10 row 32.

## Not driven: tests only

- An action, an import, a crossed request, a sibling's copy or a friend's handoff whose read outlives its session; a relay found stale; an action that waits for its message over a switch. Each has a shell or module test that holds that await over a sign-in (RO05 to RO13, RW08, RW09; RW07's sign-in half has none yet: program §7).
- Android and iPhone: the drive of the 4a release.

## The fault run

On `da4ff985`, every fault on a file this PR touched, not only the new ones: **195 faults, 190 KILLED, 5 survive, each with its reason in `scripts/messaging-mutants.mjs`:**
- Z01, Z02, Z15: the entry checks of a relayed message, a sibling's copy and a goodbye. Nothing awaits between the decrypt, which answers first now, and them. PR 2.4-4 puts an await exactly there and must turn all three into kills (its design, §3).
- RO10: the relay's check at its entry. The one before each seal (RO11) stops the same relay after its first lookup.
- CR99, as recorded in PR 2.4-2.

An earlier run, on `ed1e1637`, had six more survivors: Z03, Z04, Z06, Z07, CR05 and CR06. Row 27's rule had made those six conditions not observable (`_endRead` gives the same answer, `held` asks the same of the row); they are gone from the code and from the ledger. M04 survived there too: a text with a wire id is stopped earlier now, one without it (an older app) is not, and that case has a test of its own.

M15 is killed by a hang the fault itself causes, as in PR 2.4-3. The first-contact faults take 28 to 35 s because each runs several files.

Full suite on the same app code and tests: 5,203 passed, 14 skipped, none red. Analyze ratchet at its floor (2,454), metrics (S 10, W 7, M 21, P 120) and the direction check green.

## Recipes

- **Turn linking on BEFORE a second device signs in.** On an account without it the second login starts a new device life and ends the first one's keys.
- A new-document script of a tab stays for its whole life: a device used for a held lock takes the lock again at every restart. Its sends then hang (`ENCRYPT_OVERLAP`) and look like a bug. Close that Chrome, or let the lock go.
- An answer to a text carries its words in the quote: a helper that looks for a row by its words finds the answer. Look for a row that STARTS with them.
- A new shared guard makes older faults survive. Run every fault of the files touched, not only the changed ones.
- 17 starts in 40 minutes, never more than 10 in 15; no device went deaf (row 26).
- The steps above are functions of `../tools/web-drive-lib.js` now: `openBusy`, `openAnswering`, `enableLinking`, `linkDevice`, `minuteTimer`, `tapReceipts`, `deleteWithRefusedPurge`.

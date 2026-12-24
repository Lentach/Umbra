# Row 65 (somebody who started the account over is told to their friends, #431): drive, 2026-12-24

One headless Chrome with a context per device, and a small server of its own from the staging image (0.2.136, an empty database for each run): the kit of `scripts/situations/`. Nothing ran on staging, on a phone or against the live server.

## The builds

| Build | What it is | `main.dart.js` |
|---|---|---|
| the fault | web 0.2.139's and 0.2.142's code | `fee17240c61c`, `0349a9380c7c` |
| the cure | the branch at `9ab56715` | `db5965bb5c88` |
| old friends | the same commit with ONE line of the wiring changed: `isBoxOnlyPeer` answers "no" for everybody, so every friend counts as one from before the box | `36ccb672606e` |

The page server of the kit puts its small server's address into the bundle. For this drive it also put one line into the app's own log function, so that every line of every start of every device was heard, not only what the log keeps.

## The fault

`reset` on both builds of the fault: WRONG at "the old friend" (the kit's mark "known"), everything else right.

## The cure

| Drive | Result | What the friend goes through |
|---|---|---|
| `reset` | 13 of 13, 153 s | Knew one phone. The calm line before anybody has written; the tap; the red bar; the page with the numbers; accepted. Then every text of both sides, once |
| `reset`, old friends | 13 of 13, 153 s | The same. The tap on the calm line takes no key: it leads to the red bar |
| Two new starts in a row before the friend has looked; the friend knew two phones | 8 of 8, 288 s | The red bar at once. Accepted: the red bar again, for the key of the newest phone. Accepted: the chat works, and still does after a new start of both. What the phone in between wrote is not shown |
| Two new starts in a row, each new phone closed at once and opened again; the friend knew one phone, and looks in between | 7 of 7, 262 s | After the first one, though nobody has written: "Nowe urządzenie — dotknij, aby odebrać" in the list, the calm line in the chat; the friend leaves it. After the second one the red bar, for the newest key (a calm line pins no candidate, so the second key takes the place). Asked once, accepted, the chat works |

**Nobody else is asked anything.** On the build of the cure, heard on every device: `BOX_FRIEND_RUNG` (the second copy), `BOX_FOREIGN_IDENTITY_CALM` and `_HELD` (a message held), `PEER_IDENTITY_CHANGED` (a warning).

| Situation | Result | Heard |
|---|---|---|
| `second-device` (linked, an invitation, an edit, long away) | 19 of 19, 151 s | none of the four; 5 handoffs, all to request queues |
| `removed` (removed open and closed, linked again) | 12 of 12, 72 s | none; 4 handoffs, the linked phone's 2 to request queues |
| `new-phone` (the twelve words, thirty friends) | 10 of 10, 235 s | none, in 1,647 lines of 32 devices; 32 handoffs, the restored phone's 30 all to request queues |
| `passcode` | 7 of 11, 95 s; with #419 in it 11 of 11: "Not as planned" | none; no handoff |

## Two ways to the friend, both seen

- **Open when the waiting time ends, its contacts given back before that** (every run but three, below): the phone asks for its own list at once, the server does not answer because it still owes the new one, the phone gives up after ten seconds, and the handoff goes straight to the address the backup gave back (`BOX_FRIEND_HANDOFF_SENT {viaRequest: false}`). The reader's rule alone asks the friend.
- **Closed within those ten seconds:** at the next start the list is known, the handoff goes to the request queue (`viaRequest: true`), and the second copy to the friend's own queue asks (`BOX_FRIEND_RUNG {ok: true}`, heard from both new phones of the last drive). On the friend's side in the same second: the handoff on the request queue refused (`foreign_identity`), the copy held (`BOX_FOREIGN_IDENTITY_CALM`).

## Not as planned

- **The first run of "two new starts, the friend knew two phones" ended after 215 s, 1 of 2 right.** Its new phone STAYED OPEN on the waiting page until the time was over; every other run closes it there and opens it again, the kit's `reset` too. The chat list said "Brak czatów" until a tap on "Czaty", and no handoff went out in that session. The script then waited for a newer copy of the contacts on the server; none could come, nothing had changed. That step is gone.
- **So the phone that stays open was played to the end three times, never closed** (the waiting time ended by the clock in the database, as in every run):
  - Its contacts given back at the sign-in (once, 146 s): 7 of 7. The friend is in the list without a touch, the handoff goes out after ten seconds, and the friend is asked before anybody writes.
  - Its contacts NOT given back at the sign-in (twice, 195 s and 232 s; program row 70, older than this branch): "Brak czatów" until a tap, and no handoff in that session, so the friend is asked by the first text and not before. That text arrives, everything else arrives with the answer, both write on, also after a new start. 6 of 7 each: the seventh line asks that nothing waits on the server, and one frame does (looked up in the second run: it lies in the queue of the phone that is gone, and that phone, opened once more, takes it).
- **`passcode`, 7 of 11.** Three starts ended with "Brak czatów", the fourth line follows from the third. It is the mistake that #419 mends and this branch does not have: the code typed before the server has answered. Shown twice:
  - The same bundle with #419's change in it (one byte: `s=1` becomes `s=4`): 11 of 11, 69 s, two of its starts with the code first.
  - The padlock, the code typed at once, on a line so slow (1.5 s there and back) that the code came first in all eight tries: without the change "Brak czatów" in 3 of 4, with it in none of 4.

## Driven that morning, on the finished 0.2.139 (and #419) with the first half of the cure (the reader's rule) put into it

- A friend with two phones: each of them asks and needs its own acceptance; after the first one's, the second still shows its line and has what the first one writes, not what the new phone writes. After its own it has all of it.
- A friend whose app was still the old one: it waits without a word. Updated, it asks at its first start, and the texts of the new phone are there.

## Not driven

- An iPhone and Android. The change is Dart only, the same code on each.

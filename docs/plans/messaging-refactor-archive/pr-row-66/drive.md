# Row 66 (our second device and somebody who has new keys since the last friendship): device drive, 2026-12-24

Two release web builds beside each other, the same script on both. **Before:** the code this change stands on (tree `79f79224` of `frontend/`, the head of #434). **After:** this change (tree `279478a6`). A small server of their own, as in `../pr-2.5-2/drive.md`; nothing ran on staging. Per build one account with two linked devices (A1, A2) and a friend with one (B); all accounts new for this drive, another friend in the second round.

## What was done

1. A1 and B become friends, a text from each of the three devices: A2 holds B's key and sessions with B both ways.
2. B removes A, then starts over: the browser's data is gone, the same account signs in again, linked to nothing: new keys.
3. A2 is closed. Friends again: in round 1 A1 asks and B accepts, in round 2 B asks and A1 accepts.
4. A2 starts. A text from each; in round 1 A2 writes first, in round 2 B does.
5. A1 is closed, so nobody passes anything on: a text from B and one from A2. A2 starts once more.

## What A2 showed

| | Before | After |
|---|---|---|
| Round 1, we ask: A2 started | No contact, no chat, no invitation: nothing to tap | The contact, an empty chat |
| A text from each | None came, and there was nobody to write to | All three on all three devices, A2's own first |
| A1 closed, then one more start of A2 | Nobody | B's text on A2, A2's on B; the same after the start |
| Round 2, they ask: A2 started | "1 zaproszenie oczekuje", the invitation that A1 had accepted | The contact, an empty chat, no invitation |
| A text from each | None came | All three on all three devices, B's first |
| A1 closed, then one more start of A2 | Still the invitation | As in round 1 |

A1 and B showed the same on both builds, but for A2's texts.

**The log of A2.** Before: `BOX_SIBLING_COPY_REFUSED {why: served_list, reason: served_identity_mismatch}`. After, within a second of its start: `ACCOUNT_ANCHOR_REPLACED`, `SESSION_BUILT_SERVED`, `BOX_FRIENDSHIP_MADE`.

**The way out that round 2 had before the change:** a tap on "Zaakceptuj" on the leftover invitation. The friend was there then, and texts went both ways. What B had written until that tap never came to A2; only A1's text did.

## Not driven

- **The second device opened after the first one's copy of the contacts went up**, which it does within six hours of the new friendship. Here A2 was opened minutes later. By reading, the copy makes the friend first then, and the old key stays (program §10, row 71).
- Android: no line of the change depends on the platform.
- Tests only: an invitation that waits under another key (NK04), somebody blocked (NK03), somebody asked under the old key (NK07), a new session that cannot be built at the first try (NK08).

## Recipe

- **Somebody with new keys, in a script:** clear the origin's storage of that Chrome profile (`Storage.clearDataForOrigin`), start the app, sign in with the same account.

# Row 36, a send belongs to the account that began it: drive and faults, 2026-12-23

Two release web builds on staging `:3100` (backend 0.2.135): the new one of `547c8661` (its `lib` is the PR's), and master's of `cf615e5b`. Three clients, each its own Chrome profile, all accounts new: A on the new build with the accounts A1 and A2, N on master's with N1 and N2, B on master's, a friend of all four. No phone and no emulator.

The answer to a web request of the send was held back in the page, the account signed out, the other one signed in and opened its chat with B (3.5 to 5 s for both), then the answer was let go.

## A send over a switch

| What the first account was sending | Master's build: B gets it from | New build: B gets |
|---|---|---|
| A text with a link | **N2**, the account signed in next | nothing |
| A GIF | **N2** | nothing |
| A secret note | **N2**; N2's own chat shows it as written there | nothing |

- On the new build A2's chat with B stayed as it was, and the log holds the start of each stopped send and nothing after it: no failed row, no error.
- The answer let go while nobody was signed in, then A2 signed in: B gets nothing, A2 sees nothing.

## What must still go out, on the new build

| Step | Result |
|---|---|
| The same three, each answer 5 s late, no switch | All three at B, from A1, once each |
| A text with a link, A1 signs out and A1 signs in again before the answer | At B once, from A1 |
| A2 and B write to each other afterwards | Both arrive |

## Not driven: tests only

- A recording being stopped, the caption after a staged picture, a photo being read, a file being encrypted or uploaded, a recording being deleted, a send that waits in line: each lasts a moment and cannot be hit by hand. Each has a test that holds that wait over a sign-in.
- Android: the changed code has one branch of its own there, the plaintext recording that goes with a stopped voice note. Tests on real files.
- The secret note's test needs the native webcrypto library. It ran in a Linux container: green, and red without the fix. CI's services leg runs it.

## The faults

- Every fault of the files the PR touches, 130, on `2f9e044f`: 126 KILLED, SO13 as recorded (skipped without the library), three survivors. SO03: a question that could not change anything any more, removed. SO07 and Y06: tests too weak; Y06 is an old fault, and an edit of this PR had weakened its test.
- The 57 that the cure could change, again on `262109fa`: 56 KILLED, SO13 as recorded. SO24 (nobody signed in, found by the overseer's own faults) with its four neighbours on `bdc6151c`: 5 KILLED.
- Full suite on `a6823e16`: 5,247 passed, 16 skipped, none red.

## Recipes

- A page "Secure your account" can cover the first screen after a sign-in: a helper that waits for a button behind it loses 15 s, and a GIF gives up after 20.
- 30 sign-ins in 15 minutes per address, then the server answers "too many attempts"; restarting the staging backend clears it.
- The kit's `accept` knows one waiting invitation and does not scroll: with friends in the list the button lies below the window, `wheel(n, 600)` first.
- Two drive commands sent side by side meet on one client: one after the other.

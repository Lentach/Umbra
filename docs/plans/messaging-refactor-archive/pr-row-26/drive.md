# Row 26, a connected device that gets no messages: drive and faults, 2026-12-23

Two release web builds on staging `:3100` (backend 0.2.136): the new one of `ff9b1b85`, and master's of `06584875`. Four clients, each its own Chrome profile, all accounts new: A and D on the new build, N and B on master's. B is a friend of all and writes. No phone and no emulator. Every `subscribe` and its answer was noted in the page.

A start sends three `subscribe` frames, one queue each. In every step below the connection stayed up: one socket from the refusal to the end.

## The three ways in, both builds beside each other

| What the box did with the three questions | New build (A) | Master's build (N) |
|---|---|---|
| **The limit**, used up for real: all refused at 05:37:03, `retryAfterMs` 893000; B writes at 05:37 | Silent during the block. One question for all three queues at 05:51:56, ok; the text shows at 05:51:57, once, without a restart | Asks nothing more. Silent until the watch ended at 05:56:58. The text shows after a restart |
| **`internal`** (database killed, then started again) | One question 30 s after the first refusal, ok; the text shows at once, once | Asks nothing more, silent until the watch ended 40 s later |
| **No answer within the app's 15 s**, and the question then failed | The same as `internal` | The same as `internal` |
| No answer within 15 s, but the database came back and the server took the late question | The text shows, once; the app asks once more, which changes nothing | The text shows: not deaf in this case |

- The limit's time was not shortened.
- A's log after a restart holds one `BOX_SUBSCRIBE_OWED` line per outage, with the right reason: `rate_limited` and 893 s, `internal` and `timeout` and 30 s.

## Inside the block of the limit

| Step | Result |
|---|---|
| D's account signs out, another one signs in | The old account's socket closes and nothing of it is asked again. The new account's first question meets the same limit |
| That new account becomes B's friend | The new queue joins the wait. At 05:51:56 one question names all three queues, and B's text of 05:38 is there |
| The new account answers B, who is on master's build | B does not get it: its question for this friend's queue fell into the block too. It shows after B restarts |

- On the first connection of a session the friend handoff's pass now runs once more, after the contact queues are followed.

## Not driven: tests only

- A hold (#206) that begins or ends around a question, a revoked device, a queue that is gone, a queue past the cap, a question of more than 256 queues: `box_client_test.dart`, `box_session_test.dart`, `box_session_friends_test.dart`.
- Android: the changed code has no branch of its own there.

## The faults

- BO01-BO66 and the six older faults of the files the PR touches, 72, on `ff9b1b85`: 71 KILLED, BO66 as recorded.
- Full suite on `ff9b1b85`: 5,295 passed, 16 skipped, none red.

## Recipes

- `docker stop` of the database takes up to 10 s. A question held in the page longer than 15 s runs out in the app first, and the step proves "no answer", not `internal`: use `docker kill`.
- Two agents can drive side by side: Chrome's `--host-resolver-rules="MAP 127.0.0.1:8301 127.0.0.1:8401"` keeps the origin the server allows and fetches the page from another port.

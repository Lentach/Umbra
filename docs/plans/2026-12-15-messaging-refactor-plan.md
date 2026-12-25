# Messaging refactor: the plan (Phase 1)

**A record since 2026-12-24: the owner ended the program after phase 2 (program doc §2.1 item 75).** Steps 2.0 to 2.4 were built, and of step 2.5 catch-up and friendships (2.5-1 to 2.5-3). The rest of 2.5 (the chat timer, history and stored rows, the wrappers that send an action), phases 3 to 6 and the storage move were not built, and are dropped.

**Date:** 2026-12-15 · **Status:** version 3 (after two rounds of two reviewers' stress test; §7). **Owner, 2026-12-15: step 2.0 APPROVED; release 1 is decided after its result.** His answers to §6 are recorded in the program doc §2.1. **Step 2.0 (no app code changed): its five PRs are MERGED (2026-12-16; #349, #350, #354, #352, #353);** the numbers of §4 are measured, not estimated. The device baseline is done (`docs/architecture/messaging-baseline-0.2.128.md`), its bugs F1/F2 are fixed (PR #355, `999be57d`), and release 1 has the owner's GO (program doc §2.1 items 15, 16). · **Rules:** `2026-12-15-messaging-refactor-program.md` · **Evidence:** `2026-12-15-messaging-refactor-research.md`, `docs/architecture/messaging.md`

The plan is exact for step 2.0 and release 1, by module for releases 2 and 3, and by area after that. Every later step has a DESIGN GATE: its interfaces are designed twice by independent agents, stress-tested, and shown to the owner together with the release that precedes it. Nothing below licenses a behaviour change; each one is its own PR with its own owner decision.

## 1. What the program will and will not deliver

Will:
- `MessagingProvider` stops being one 11,808-line class. Its state moves into modules that are built and tested without it. What remains is a shell: lifecycle, the entry points the UI calls, one notifier, UI state.
- State resets stop being three hand-written lists. Each module has one reset table and one test per cell. Today 6 of 7 sampled faults in that state go unnoticed by 4,645 tests.
- The box stops being wired by 17 callbacks assigned into public fields (15 of them `MessagingProvider` methods) and 7 nullable fields set from outside.
- A device regression script, run on three surfaces before every release.

Will not:
- No new feature, no changed wire name, no changed stored name, no changed notification, in phases 2 and 3.
- No automatic resend (decision 104 stands). Phase 4 brings each reliability change to the owner as a question.
- No edit to the encryption layer. Message rows stay stored there, reached through one interface. One exception, only before a fix that needs it and after its own gate: the storage move (§3, program §2.1 item 60).
- No second box socket.

The honest limit, found by the reviewers: the class is one knot. The first modules out have few dependencies; the middle of the knot (sending a message: attempt, hold, pump, retry, media, sharing four guards) cannot be cut small and moves as ONE large PR. If its proof is not strong enough when its turn comes, the program stops before it, and that is a valid end.

## 2. Target shape

```mermaid
flowchart TD
  UI["screens, widgets"] --> F["MessagingProvider: shell (lifecycle, entry points, the one notifier, UI state)"]
  F --> TL["OpenChatTimeline: rows of the open chat, cache, deleted ids"]
  F --> OUT["MessageOutbox: guards, pump, retries, kept copy"]
  F --> INB["InboundReader: dispatch, decrypt chains, stale-session guard, holds"]
  OUT --> TL
  INB --> TL
  OUT --> FS["FrameSender: route, seal, deliver, device pause"]
  SIG["SignalSender: receipts, typing"] --> FS
  ACT["ActionSender: edit, delete, react, pin"] --> FS
  PRO["ProfileSync"] --> FS
  OUT --> ACT
  OUT --> SIG
  INB --> SIG
  FS --> P1["SignalPort, MessageRows, ChatDirectory: adapters over EncryptionProvider and the chat list"]
  FS --> LEAF["leaf holders: AccountScope, CalmHolds, BoxLinkSlot"]
  BOXS["BoxSession (services/box)"] -- "constructor ports" --> INB
  BOXS --> AD["AccountDirectory"]
  CP["ConnectionProvider: account socket"] --> BOXS
```

Rules of the shape:
1. **Direction.** A module never imports `messaging_provider.dart`. The shell imports modules. `services/box` never imports `providers/`. A CI check enforces both from step 2.0, with one listed exception until step 3.2 (`box_client.dart:13`). Decided in PR 2.0-1: modules live in `frontend/lib/services/messaging/`; `scripts/verify-messaging-direction.mjs` fails when a file there is a `part of` anything or reaches the provider or one of its parts even through other imports, and prints the chain.
2. **State.** A field lives in exactly one module. The four per-message send guards stay in one object: the claim step reads three of them and writes two in one synchronous step (`messaging_provider.box_pump.dart:351-365`), and the other readers must see the same sets.
3. **Reset.** Every stateful module has `reset(kind)`: one exhaustive switch that reproduces today's lines, with the kinds `freshConnect`, `reconnect`, `signOut`, `disconnect`, `dispose` plus any kind only that module has (the timeline: `chatClosed`, `historyWiped`). `_boxInFlight` is reset by nothing, as today. For each module one SHELL test proves that `clearAll` leaves it exactly as its reset table says (for example: the timeline keeps the open chat id; the box slot is not touched by `clearAll` at all).
4. **Notifications do not move in phases 2 and 3.** All 63 `notifyListeners()` calls keep their place relative to the state writes around them. Where a call sits in code that leaves the shell (profile sync, the outbox, the reader), the module raises a signal and the shell's listener calls `notifyListeners()` at once, in the same stack. The signal is hand-written and has no `try`: `ChangeNotifier` swallows a listener's exception, and one composer test relies on that exception reaching the send path. This needs the owner's reading of his rule (question 3).
5. **No new hop.** Every adapter is a plain method that returns the old function's `Future`; never `async` around it.
6. **Ports over the encryption layer.** `SignalPort` (encrypt, decrypt, session and device-list queries) and `MessageRows` (records, unsent copies, tombstones, seen marks, owed receipts). One adapter wraps `EncryptionProvider`. In step 3 of a move the tests build that REAL adapter over the same fakes they use today, so test bodies do not change; in-memory fakes of the ports are used only in additional tests.
7. **The shell's fixed entry points.** The members the UI and the shell safety tests call stay on the shell through phase 3, by name: `sendMessage` and the media send methods, `retryFailedMessage`, `deleteMessage`, `editMessage`, `getMessages`, `messages`, `cachedMessagesFor`, `messageById`, `consumeBoxEntry`, `kickSendPumps`, `kickSendPump`, `onConnect`, `clearAll`, `onDisconnect`, `setCurrentUserId`, `clearMessages`, `onLocalHistoryWiped`, and the listener methods. Every other public member is deleted as its callers move. Composer-facing members (`sendTypingIndicator`, `sendRecordingVoiceIndicator`, `loadedMessagesForTest`): `frontend/docs/composer-media.md` first, and a repro for every behaviour change (program §2.1 item 61).

### 2.1 The three hardest seams, each designed three times

Nine independent designs were written against the code, three per seam, each under a different constraint (kept in `messaging-refactor-archive/designs/`; the chosen interfaces are in the appendix).

**A. The open-chat message list** (5 fields; about 60 write statements and 56 reads in 17 files).
- Chosen: the "minimal" design as written. A RAM store with two mutation calls (`apply(change)` with 13 change types, `reset(scope)`) and one read surface. It has no dependencies and never notifies, so it passes the module rule on the day it merges. The shell keeps every notification where it is; cache writes stay separate changes, so the four places that notify BEFORE the cache is updated keep that order.
- Rejected: one named operation per use case with the module deciding notifications (30 operations; freezes today's accidents as interface). Rejected: events and a reducer (26 event types, 15 diff types and an interpreter to reproduce about 53 statements).
- Not unanimous: each designer would, without his constraint, prefer a store with named operations; two of them want the store to notify by itself. That is a possible later behaviour-neutral step, not part of release 1.

**B. Sending** (route → seal → deliver; four guards; three retry mechanisms).
- Chosen: layers. `FrameSender` below (devices and frames, no knowledge of messages). On it `SignalSender`, `ActionSender`, `ProfileSync`. On top one deep `MessageOutbox` that owns all four guards, the pump, the retries and the kept copy.
- Rejected: one module for everything (four rowless protocols become flags on one call; 13 constructor ports). Rejected: a pure state machine plus a shell (about 30 input types that transcribe today's interleaving; the shell stays as large as today's code).
- Open for the step 2.2 design gate: where the retry ladder for frames a device did not take lives (inside `ActionSender`, or as its own small module, which its designer prefers).
- All three designers say the message part cannot be cut small: about 2,400 to 2,900 moved lines in one PR (step 2.3). An earlier draft of this plan moved its 18 guard fields ahead into a "ledger"; the reviewers showed that is a bag of fields with the functions left behind, so it was removed.

**C. Box, messaging and account wiring** (phases 3 and 5 together).
- Chosen: constructor ports. `BoxSession` receives small interfaces (`BoxReader`, `BoxPeerCrypto`, `BoxPeerLists`, `BoxWriteHolds`, `BoxSessionListener`) and `AccountDirectory`; no public callback field remains.
- Rejected: event streams (12 of the 17 callbacks are questions with an answer, which a stream cannot carry; a `Stream` adds a microtask at five named sites).
- An alternative the owner decides at the phase 3 gate: a per-account "runtime" object that owns every messaging module, so that logging out throws the whole object away. Two of three designers prefer it. It CHANGES behaviour in two edge cases (the old account's box dies earlier on an account switch; 29 test files rely on a fresh connect that keeps some state), so it cannot be a structural PR.

**Phase 5 finding.** Making the box independent of the account system is NOT "swap one adapter":
- `AccountDirectory` covers the calls the box and messaging code make themselves: 4 from the box (publish the request queue, ask for the own request queues, look up a friend's addresses, confirm the session) and 2 from messaging (look up a handle, ask for a session rebuild);
- three more calls (`fetchPreKeyBundle`, the device list, one rebuild request) are sent from inside `EncryptionProvider` (`encryption_provider.dart:733,1741,3215,4520`) and stay there;
- the server files a request queue under the login token's device: a wire and backend change that no client interface hides;
- something other than the account socket would have to confirm that a device is not revoked before it subscribes (issue #206).
The owner decides on phase 5 BEFORE phase 3 is built (program doc §4): a one-page check, not a full design (program §2.1 item 56), and that decision are part of the phase 3 design gate.

## 3. Steps, PRs and releases

Every structural PR is the three commits of the program doc §2 and is driven on a device before merge. Every PR description carries four lists: the members it deletes and creates; the existing test files it edits beyond imports (each with its mutant-ledger row); the mutants its new tests are red under; and **the dependencies of its module that still reach the shell at merge, with the PR that removes each**. A module is called done only when that last list is empty.

### Step 2.0: safety net. Tests and tooling only; no app code; nothing changes for users.

| PR | Content | Proof |
|---|---|---|
| 2.0-1 | `scripts/messaging-metrics.mjs` prints the numbers of §4 (with a committed list of which fields are wiring and which are state); CI check for the two direction rules | script output committed as the baseline |
| 2.0-2 | Shell safety tests, resets and account switch: `clearAll`, `onConnect` fresh and reconnect, a read that finishes after an account switch | red under M04, M05, M11, M15, M17 and "a reset clears `_boxInFlight`" |
| 2.0-3 | Shell safety tests, concurrency and order: two kicks of one pump; a send during a reconnect; decrypt order per sender. Two BOX tests (in `test/services/box`, not shell tests): journal → ack → read, and a refused self-queue on reconnect | red under M13, M14 and three new mutants |
| 2.0-4 | Shell safety tests, notifications: count and order per flow (text, media, inbound to an open and a closed chat, edit, delete, receipt, chat open), including what `cachedMessagesFor` answers inside each notification | one mutant per flow (a notification removed; one moved across a cache write) |
| 2.0-5 | Tests for code no test runs today: the 4-second retry; the device-list lookup branch. And two tests marked "pins a suspected defect": a reconnect clearing the duplicate-send latch under a running send (M09), and the link-preview calls before the kept copy | red under one mutant each |

- All 2.0 tests build the provider through ONE helper in `test/support/`, and use only the fixed entry points of rule 7. When wiring changes in a later step, the helper changes; the test files stay byte-identical through phases 2 and 3 (program doc §3.3). The two "suspected defect" tests are outside that set: the behavioural PR that fixes the defect changes them.
- The device regression script is run once on 0.2.128 on the web, the Samsung and the emulator, and what each step shows is committed as the baseline.
- Exit: the 8 surviving mutants of the sample are killed, or one is shown to be equivalent, in writing.

### Step 2.1: Release 1 (4 PRs)

| PR | Content | Leaves the class | Still reaching the shell at merge |
|---|---|---|---|
| 2.1-0 | Prerequisites, NOT a module move: types that modules must name move to their own files (`BoxActionFailure`, `CalmHold`, `CalmHoldState`, `SendWaitReason`, the flow log); `AccountScope` (user id, "still live") and `CalmHolds` become small objects the shell holds and later modules receive. Built (branch `refactor/2.1-0-prerequisites`): "still live" is the `userId == own` re-check after an await; `_isDisposed` stays on the shell, as this row moves only the two fields named. Both holders are still writable by anyone (`AccountScope.userId` setter, `CalmHolds` `[]=` / `clear`); owner 2026-12-16: accepted for 2.1-0, fixed in 2.1-3 | `_currentUserId`, `_calmHolds` | nothing (two holders the shell writes) |
| 2.1-1 | `OpenChatTimeline` (appendix A). Merged as #357 (`5c455c95`): one named method per write rule instead of `apply(TimelineChange)` (the same rules, no allocation per call: `removeExpiredMessages` runs every second); only `box_store.dart` keeps a captured index (`replaceAt`); the send paths' old `_messages[index] = …` writes became `replaceFirst` by temp id, which searches again (the same row: no await sits between the find and the write); `hasCachedMessages`, `seedCacheForTest` and `cacheMessageForTest` stay as forwards to the timeline (no test edit, no ledger row); `timelineForTest` existed in commits 1-2 only | `_messages`, `_openConversationId`, `_conversationCache`, `_deletedMessageIds`, `_boxUnsaved`; the row lines of 4 reset places become one table | nothing |
| 2.1-2 | `BoxLinkSlot` (appendix B). Merged as #359 (`88b7c0dc`): read interface `BoxLinkSource`, write interface `BoxLinkSlot`, the handover value `BoxLinks`, the holder `BoxLinkHolder` (one `BoxLinks` plus the clock); `attach(links, {required alive})` with `alive` nullable; `ConnectionProvider._unwireBox` replaced by `boxLinks.reset()`; the public getter `boxLinks` hands the write interface out (ConnectionProvider, tests; the privacy screen only reads) | the 7 box fields set from outside (`messaging_provider.dart:497-551`) | nothing |
| 2.1-3 | `FrameSender` with `SignalPort` and `ChatDirectory` (appendix C). The first module handed `AccountScope` (owner 2026-12-16): it receives a READ-ONLY view of the account with a "still live" check that also sees the shell's dispose (today `_pumpLive`: `!_isDisposed && userId == own`); only the shell can write the user id or the calm holds (since 2.4-3 one module, `ForeignHolds`, writes the calm holds, and nobody else) | `_boxPaused`; `_boxRoute`, `_sealBoxFrames`, `_deliverBoxFrames`, the friend permit, the pause notes (about 400 lines) | ONE: the device-list object `_boxLists` is passed in but is still built by the shell with callbacks into it. FrameSender itself only waits on a future it stores. Removed in 2.4, or already here if its design step moves the three small list functions with it (that needs question 3) |

What each PR costs in existing tests and UI, stated now so nothing is a surprise:
- 2.1-0: imports only (UI and tests that name the moved types). A rename at 106 read sites of the user id. Not risk-free: `clearAll` must still delete the kept unsent copies BEFORE it forgets the user id (`messaging_provider.dart:1161` before `:1176`), and send code re-checks "still the same account" after awaits.
- 2.1-1: as planned it deleted `hasCachedMessages` (2 test files), `seedCacheForTest` (5 test files and `tool/preview/glass_preview.dart`), `cacheMessageForTest` (1 test file), each edited test with a ledger row; as built the three stay as forwards to the timeline and no existing test is edited (row 2.1-1). Keeps `messages`, `cachedMessagesFor`, `messageById` (rule 7) and `loadedMessagesForTest` (the composer fake reads it). Commit 1 is larger than a pass-through: see question 4.
- 2.1-2: 20 test files assign the 7 fields on 51 lines (lead's count; a reviewer counted 24 with other patterns). Most are in `setUp`; the reviewer found 5 inside test bodies (ledger rows); 1 is in the composer TEST `chat_input_bar_attachment_test.dart:310` (question 7); 1 screen line reads a field (`privacy_safety_screen.dart:245`). The slot changes only through `attach` and `reset`; a test pins that `reset` keeps `alive`, as `ConnectionProvider._unwireBox` does today (`connection/connection_provider.box.dart:210-215`); that method is replaced by `slot.reset()`, so this PR also edits `ConnectionProvider`.
- 2.1-2 as built: the 20 test files and 2 support helpers wire through `test/support/box_links.dart` (`wire(...)`: the links given replace the attached ones, the others stay); 10 of the edits sit in test BODIES, each with a ledger row (E01-E09, program §7).
- 2.1-3: deletes `friendPermitForTest` (the shared send harness uses it: the harness changes, the tests do not). As built it stays, as a forward to the module (below).
- 2.1-3 as built (#360, squash-merged as `525638a5`): `FrameSender` in `services/messaging/frame_sender.dart` owns the route, the permit, the relay vouch, the seal, the delivery, the pause book (`_boxPaused` left the class) and the session check; `boxCoversLive` and `boxFrameMode` moved with it.
  - Deviations from appendix C: `route` and `deliver` keep the caller's `outbox` (callers read it before their first await); `deliverOne`, `noteAnswers` and `vouchesRelay` joined the interface (receipts, the relay and the friend seal call them); `SendReset` has only the kinds the shell calls (`freshConnect`, `signOut`, `dispose`).
  - Owner item 19: the module gets `AccountView` and `CalmHoldsView` (read-only; the view answers only "is this friend held", never the hold object); `AccountScope` now holds the disposed flag (`_isDisposed` left the class), and `isLive` replaces `_pumpLive`.
  - Ports: `EncryptionSignalPort` (`SignalPort`) and `ConversationsChatDirectory` (`ChatDirectory`) are the ONE holders of the two providers; the shell reads them through two private getters, so W falls by 2 (`_encryptionProvider`, `_conversationsProvider`) and M counts the ports.
  - `friendPermitForTest` stays, forwarding to `FrameSender.permitFor`: the send harness needs the shell's own permit (calm hold included), and handing tests the whole module instead would expose `reset`, `admit` and `noteAnswer`. No existing test body changed; the shared fakes moved to `test/support/box_send_fakes.dart`, which never imports the provider.

Mutants the step-2 tests of release 1 must be red under:
- prerequisites (2.1-0): the user id is forgotten before the kept copies are deleted; the calm holds survive a fresh connect or `clearAll`; `setCurrentUserId` does not reach the holder;
- timeline: a reset scope keeps `unsaved`, keeps deleted ids, clears the cache on a fresh connect, resets the open chat on sign-out; a cache snapshot aliases the live list; a replace reuses the list where today it makes a new one; an edit marked "first match" changes two rows;
- slot: `clearAll` nulls the route; `reset` drops `alive`;
- FrameSender: a paused device is admitted; the session pre-check is dropped; the permit is skipped; answers are not noted; the pause book survives sign-out.

**Rollback of release 1 (and of every structural release):** web only, no backend deploy, no migration, no stored-format or wire change, so the previous web build can be redeployed at any time and a device that already loaded the new build keeps working with either. Android: nothing is published unless the owner says so (question 8); a published APK only moves forward.

### Step 2.2: Release 2 (3 PRs). DESIGN GATE.

Design gate done 2026-12-19 (owner's go: program §2.1 item 25). The chosen interfaces, reset tables, mutants and the restated rows below are in `2026-12-19-messaging-refactor-release2-design.md`; each PR rewrites its row here when it merges. In short: 2.2-1 also takes the peer's typing indicator and keeps the read-report scan for 2.4; 2.2-2 is two modules (`OwedFrameLadder` + `ActionSender`), which settles the ladder question of §2.1 B; 2.2-3 moves only the sending half, with no `PeopleSink` and no signal.

| PR | Module | Leaves the class | Still reaching the shell at merge |
|---|---|---|---|
| 2.2-1 | `SignalSender` (design §2), with `ShellNotice` and the `OwedReceiptStore` port on `EncryptionSignalPort`; no `MessageRows`. Built on branch `refactor/2.2-1-signal-sender` | the 8 receipt and typing fields, the peer's typing and voice indicator (4 fields), `receiptsAndTyping`: S 66 → 54, W 10 → 9, M 7 → 8, P 119, L 11,420 → 11,040 | nothing new (inherited: `_boxLists` through `FrameSender`, 2.4). Co-owned until 2.4: the read-report dedupe, which the shell's read scan writes through `markReadReported` / `unmarkReadReported` |
| 2.2-2 | `OwedFrameLadder` (the retry ladder of actions and messages, and the one send counter) + `ActionSender` (design §3); `ChatDirectory.peerOf`. Merged as `2fb6dbda` (#364) | `_boxActionRetries`, `_boxActionSendSeq` (ladder), `_boxActionSends`, `_boxActionFailures` (ActionSender): S 54 → 50, W 9, M 8 → 10, P 119, L 11,040 → 10,700. `boxActionFailures` stays a forward: 0 screen lines. Tests +29 | nothing (inherited: `_boxLists` through `FrameSender`, 2.4). The five optimistic wrappers and their six failure reports stay in the shell until 2.4; the message send owes through the ladder until the outbox PR (2.3-2) |
| 2.2-3 | `BoxProfileSync` (design §4): the sending half; `SignalPort.isE2EReady`; no `PeopleSink`, no signal. Branch `refactor/2.2-3-profile-sync` | the seven profile fields: S 50 → 43, W 9, M 11, P 120, L 10,715 → 10,471. Forwards kept: 0 screen lines. Tests +18 | the three seals `encryptForOwnDevice`, `ownLiveDevices`, `_sealFriend` (owner item 25; 2.5 or 3.2); a copy of `_deliverFriend` (2.5); `_boxLists` (2.4) |

### Step 2.3: Release 3 (2 PRs). DESIGN GATE and the owner's go / no-go.

Design gate done 2026-12-20 (owner's go and order: program §2.1 item 35). The chosen interfaces, reset table, mutants and restated rows are in `2026-12-20-messaging-refactor-release3-design.md`; each PR rewrites its row here when it merges. In short: the stateless record code goes first, so the outbox merges with only the two allowed leftovers; withdraw, restore, ending a friend's rows and the F1 promotion move WITH the outbox, because they write the send guards (rule 2).

| PR | Module | Note |
|---|---|---|
| 2.3-1 | Merged 2026-12-20 (#374, `0e81055d`). `StoredRecords` (design §2): the stateless record writer and reader (`_persistDecryptedContent`, `_localBoxRows`, `_boxRowFrom`, `_restoreFromPersistedPayload`, `_wireKey`, `messageTypeOfWire`); `MessageRows` port; `ChatDirectory.chat`; also the sentinel labels into `models/message_labels.dart` (the record code reads them) | S 43, W 9, M 12, P 120, L 10,471 → 10,153. 31 shell sites renamed; mutants C01-C10, C11-C15 added by the tests-only follow-up after the second review. Nothing reaching the shell |
| 2.3-2 | `MessageOutbox` (design §3): the 19 send fields, `_mediaCrypto`, the chat override, `_tempIdSeq` (as a timeline instance counter); withdraw, restore, the friend end, the F1 promotion; 4 part files deleted, `send.dart` cut to its entry points. Merged as `0401310b` (#377; the move is its commit 3 `5b04e2ac`; module `services/messaging/message_outbox.dart`, 2,844 lines; mutants 72/72 and 37/37 re-pointed KILLED) | S 21, W 8, M 13, P 120, L ≈ 7,900; measured at commit 3: S 21, W 8, M 13, P 120, L 7,815. Tests first: the 4-second slot, `SEND_DUPLICATE_BLOCKED`, the in-flight window. Still reaching the shell: the chat-timer debt (2.5) and the rule-4 signal. Its own release, with steps 8 to 10 of the device script run three times each |

The gate's proof was judged strong enough (release-3 design §0); if the outbox PR's own review finds it is not, phase 2 stops before 2.3-2 with every earlier module still valid.

### Steps 2.4 and 2.5: Releases 4 and 5. DESIGN GATE each.

- 2.4 `InboundReader` and what it needs: store-and-show with the stale-session guard, incoming receipts and typing, incoming edits, deletes and reactions, the incoming profile frames (`_takeFriendProfile`, `_takeOwnProfile`, `_afterProfileChange`, left in `messaging_provider.profile.dart` by 2.2-3 with their two notifications), the decrypt chains, the device-list refresh and its callbacks. The nested chain order (own account, then friend) is pinned by a test before anything moves.
- **The order since 2026-12-23 (program §2.1 items 64 and 67):** row 54 of §10 (it happens; cured; the cure for the account-switch rows 19, 20, 21 and 33 is dropped), then catch-up and first contact, then the Android box-crypto part of #376 as its own behavioural PR, then the reader alone, then the rest of 2.5. Since 2026-12-24 (item 70) the two parts move first and the known bugs of each are fixed right after its move.
- 2.5-1 `SiblingCatchUp` (2026-12-24): catch-up left the shell. The part file `messaging_provider.box_sync.dart` (492 lines) is `services/messaging/sibling_catch_up.dart` (585 lines), handed thirteen ports and modules through its constructor; S 10 → 9, M 21 → 22, W 7, P 120, L 6,034 → 5,562. 72 faults, CU01-CU74 (program §7); record `messaging-refactor-archive/pr-2.5-1/drive.md`.
- 2.5-2 `FriendshipEnd` and `FriendshipNews` (2026-12-24): the end of a friendship and the word about one left the shell. The part files `first_contact_end`, `first_contact_relay` and `first_contact_friend` (574 lines) are `services/messaging/friendship_end.dart` (324) and `friendship_news.dart` (242). S 9, W 7 → 5, M 22 → 24, P 120, L 5,563 → 4,988.
  - Two modules, because of the order they are built in: the outbox sends the timer through the news, and the end needs `ChatRows` and `ForeignHolds`, which stand on the outbox.
  - The two lookups of a friend's list went to `DeviceLists` (`listByHandle`, `relookupFriend`), the purge of a chat to `ChatRows.purge`; the two copies of `_deliverFriend` are `FrameSender.deliverUnder`.
- 2.5-3 `FriendshipStart` and `FriendRequests` (2026-12-24): the beginning of a friendship left the shell, and with it the last of first contact. The part files `first_contact_accept` and `first_contact_receive` (559 lines) are `services/messaging/friendship_start.dart` (636), `first_contact` (256) is `friend_requests.dart` (283). S 9 → 8, W 5 → 4, M 24 → 26, P 120, L 4,988 → 4,200.
  - Two modules, because every tie between the halves points one way: asking somebody who asked us first is an accept, and a request that failed waits for the crossing one being read.
  - `FirstContactPort`: what only this code asks of the encryption layer. It stands on `FrameReadPort`, the three questions every reader of a frame asks, on which the port of 2.4-4 stands too.
- 2.5 (as re-cut by the release-4 design: the relay sending, `alive` and the three seals named below move in 2.4 already) sibling sync (relay, catch-up, alive), first contact (6 files, 1,343 lines), the chat timer, history and stored rows. With them go the three seals `ProfileSync` is handed (`encryptForOwnDevice`, `ownLiveDevices`, `_sealFriend`), and the two copies of `_deliverFriend` (the shell's and `BoxProfileSync._deliver`) become one `FrameSender` member (done in 2.5-2).

### Rows 26, 25, 32 and 34 of program §10: now, beside phase 2 (program §2.1 item 64)

- Behavioural fixes under the lock, 26 first, then 25, then the badge (32, 34), the failing test first, in a fresh session. One web release takes them together with #400. The merge word: `CLAUDE.md` §1 and program §2.1 item 63.

### The storage move: only before a fix that needs it (program §2.1 item 60). DESIGN GATE per part; the owner says yes or no before the first line.

- The message-storage half of `encryption_service.dart` (about 40%, program §9) may move into modules of its own, box state first, message records second, each with its own gate and release. Asked at the start of phase 4; if no fix needs it, it is closed as "not moved". Structural only: no stored name, format, place or write order changes; the cryptography stays.
- No line target and no PR budget yet: its gate sets them. #329 does not wait for it.

### Phase 3: wiring. Releases 6 and 7. DESIGN GATE: the owner decides on phase 5 (one-page check, program §2.1 item 56) and on the per-account runtime BEFORE release 6.

- 3.1 `AccountDirectory`; `BoxReader` and `BoxSessionListener` as constructor ports. The test that pins wiring by a regex over source text is replaced by a behaviour test, under the mutant ledger.
- 3.2 `BoxPeerCrypto`, `BoxPeerLists`, `BoxWriteHolds`; a per-account scope object that owns the session, the media fetcher and the three ways a session ends; the upward import removed.

### Phases 4, 5, 6

- **4 Reliability.** A design doc first, with evidence per item, then one owner question per behaviour change. Candidates: program doc §10. The two that can lose contact silently: the first-contact request that is never re-sent, and a friend's queue that is never replaced.
- **5 Account untangling.** Checked on one page and decided at the phase 3 gate; built last or never. Starting answer: do not build (program §2.1 items 51 and 56).
- **6 Knowledge.** The architecture doc is kept true by every PR; `traps.md` is pruned at the end with evidence per deleted line; final metrics.

**Releases:** 6 for phase 2 (release 4 is split into 4a and 4b, program §2.1 item 53), 2 for phase 3, 1 to 3 for phase 4, 0 to 2 for phase 5: 9 to 13. On top: one for rows 26, 25, 32 and 34 with #400, and one more for the reader, which goes alone (both item 64), up to 2 for the storage move if a fix needs it (item 60). Step 2.0 is not a release (question 5).

## 4. Numbers, targets and the stop rule

Measured by `node scripts/messaging-metrics.mjs` (PR 2.0-1) on every PR; CI runs it with `--check`. The first run on `33176da0` gave exactly the numbers the helper maps had estimated, so no target below changed. The Dart parser (`package:analyzer`, run once by hand) returned the same 94 fields, the same 125 names and the same library variable as the script.

| Number | What it is | Measured on `33176da0` |
|---|---|---|
| L | lines of the library (`messaging_provider.dart` + its part files) | 11,808 |
| S | STATE fields on the class (not references to modules, ports or other providers) | 74 |
| W | wiring fields: a dependency the class is handed or builds once | 20 |
| P | names the class and its public extensions declare that code outside the library can call (`@override` members and constructors not counted) | 125 |

The script also holds one number the plan did not have: the library's top-level variables that are not `const` (1 today). Without it S could fall by moving a field out of the class and changing nothing. `--check` wants S, W, P and that number EQUAL to `scripts/messaging-metrics-baseline.json`, so every PR that changes one commits the new baseline and its diff shows the change.

Since PR 2.1-0 the script also counts **M**, the references to modules and holders that the S definition above leaves out: a `final` field whose type is a class of `frontend/lib/services/messaging/`. The script checks the type, the `final` and that the field is not `static`, so a `Map` or a swappable or shared field cannot be listed as a module to hide state from S. M is held EQUAL too, so every new module reference shows in the baseline diff. The targets below assume exactly this: a field that moves into a module leaves S or W, and the module reference that replaces it counts in neither. Owner 2026-12-16: M accepted, with one rule. A PR that adds an M reference must also move logic that reads or writes the moved data into that module; wrapping a `Map` or a field in a class without its logic (as `CalmHolds` did in 2.1-0, accepted once because this row asked for exactly that) does not earn the S or W drop, and the reviewer rejects it.

Since PR 2.3-1 an M reference may also stand for moved STATELESS logic (`_records`, `BoxStoredRecords`): it takes no field, so S and W do not move, and it counts only because its logic left the class (`messaging-fields.json`, `modules`).

Proposed rule (question 2): **every phase-2 structural PR lowers at least one of L, S, W and raises none of S, W, P; every release meets its L and S targets.** (L alone may rise inside one PR: PR 2.1-1 replaces short inline writes with longer calls.) What no number can see is a bag of fields with the functions left behind; that is caught by the "still reaching the shell" list and by a reviewer agent on every PR, not by the script.

The targets below assume this classification, committed by PR 2.0-1 as `scripts/messaging-fields.json` and the authority from then on: the user id and `receiptsAndTyping` are wiring; `boxOwedRandom` and `profilePhotoScaler` are state. Expected change per PR of release 1: 2.1-0: S −1, W −1. 2.1-1: S −5. 2.1-2: W −7. 2.1-3: S −1. If the committed list differs, the targets are restated from it before step 2.1 starts, in a docs PR the owner sees.

| Step | PR budget | Target when it ends |
|---|---|---|
| 2.0 | 5 | 0 surviving mutants of the 18-sample (or 1 proven equivalent); baseline drive recorded |
| 2.1 | 4 | S ≤ 67, W ≤ 12, L ≤ 11,300; two modules with nothing reaching the shell (timeline, slot) and FrameSender with one listed dependency; each with a `clearAll` test |
| 2.2 | 3 | S ≤ 48, L ≤ 10,500 |
| 2.3 | 2 | S ≤ 30, L ≤ 8,200; the four send guards in one module |
| 2.4, release 4a | 3 | L ≤ 6,200, S ≤ 10, W ≤ 7; the stale-session guard owned by one module (owner, program §2.1 item 53) |
| 2.4, release 4b (what it holds changed: program §2.1 item 64; budget and target are set again at its gate) | 1, plus one spare | L ≤ 5,000 |
| 2.5 | 5 | L ≤ 2,000; S = UI and composer state only, listed by name (about 15 fields) |
| 3.1 + 3.2 | 5 | 0 public callback fields on `BoxSession` (17 at plan time, 18 since #367 added `onEachReady`); 0 imports from `services/box` into `providers/` |

A step that spends its budget without reaching its target stops, and the lead reports to the owner.

## 5. Risk register

| # | Risk | How it is prevented | How it would be seen |
|---|---|---|---|
| 1 | One extra `await` reorders a send (image before caption; two quick sends) | adapters return the old `Future`, never `async` | the existing image-before-caption test; a new call-order test with two interleaved sends |
| 2 | A notification is lost, added or moved | rule 4; cache writes stay separate operations | the per-flow count and order tests of 2.0-4 |
| 3 | A reset clears too little or too much after a move | one reset table per module, copied line by line | one test per table cell, each red under its mutant; one shell test per module through `clearAll` |
| 4 | A read that finishes after an account switch writes into the new account | the guard is pinned BEFORE anything on the receive side moves | the 2.0-2 test, red under M04 and M05 |
| 5 | The send guards get split and a message is sealed twice | they move together, once, in the outbox PR (2.3-2 since the release-3 gate); both claim steps move unchanged | the pump tests; "two concurrent kicks" |
| 6 | A test is weakened while it is being edited for a move | the mutant ledger: a named mutant red before and after, per edited test file | program doc §7 |
| 7 | The large outbox PR hides a regression | everything it depends on lands first; its own release; its own go / no-go; the option to stop before it | device script steps 8 to 10; the 2.0 tests |
| 8 | The order of stored writes changes (kept copy, record, proof, drop) | the real port adapter calls the same functions in the same order | a write-log test; mutant M16 |
| 9 | A module is extracted but still depends on the shell (the fake refactor) | the "still reaching the shell" list in every PR; a module is done only when it is empty | reviewer agent per PR; §4 numbers |
| 10 | Box setters that also start work lose that side effect when they become constructor arguments (phase 3) | the constructor ends with the same calls | a test that counts inbox drains from build to first ready |
| 11 | Web and Android differ | every PR driven on both | the device script |
| 12 | A bug-fix release lands on master in the middle of a step | master is releasable after every merge; structural PRs rebase onto it | CI |
| 13 | The mutant sample is small (18) | every structural PR adds mutants for each guard, reset cell and notification it moves | the PR's step-2 commit |
| 14 | Helper agents finish on a weaker model, or a usage limit freezes the work mid-PR | model set right after spawn; no PR left half-merged; work saved as it goes | `traps.md`, Agent tooling group |
| 15 | A phone on the published APK 0.2.120 meets a web build many steps ahead | no wire or stored-format change in phases 2 and 3; the upgrade drive per release | device script step 18 |

## 6. Questions for the owner (one form): ANSWERED 2026-12-15, every proposal accepted except two

Question 1: step 2.0 only. Question 9: the defect candidate is left for the reliability phase. Program doc §2.1 is the record.

1. **Approve this plan?** All of it; or step 2.0 only (tests and tooling, no app code) and decide the rest after seeing it; or changes first.
2. **What must fall in every PR.** The rule as written says "the forward count". Proposed instead: every PR lowers at least one of L, S, W and raises none of S, W, P; every release meets its targets (§4). Plainly: no number catches a bag of fields; the per-PR dependency list and a reviewer do.
3. **May the shell listen to a module?** A module that knows nothing of `MessagingProvider` raises a signal; the shell's listener runs the UI notifications in the same stack, and an exception in a UI listener travels back into the module, as it does today. If the answer is no, every module that contains a notification (profile sync, the outbox, the reader) can never count under the rule, and phase 2 ends after `SignalSender` and `ActionSender`.
4. **A departure from the three-commit rule for state-only modules.** For the timeline there is no old function to call through to: the fields are written by inline statements in 17 files. Proposed: commit 1 adds the interface and an adapter over the old fields AND switches the call sites to it; commit 2 tests it; commit 3 moves the fields and deletes the adapter. The safety net for commit 1 is the existing suite plus the 2.0 tests.
5. **Step 2.0 is not a release.** It merges 5 PRs of tests and tooling and changes nothing for users. The rule says at most 5 merged PRs per release. Proposed: test-only PRs do not count toward that cap.
6. **Encryption rule and lock list.** Proposed: keep the encryption rule as written through phases 2 and 3 and decide at the phase 4 gate whether the storage half (39.8% of `EncryptionService`) may be extracted. The lock covers `backend/src/box/**`; `connection_provider.dart` and `providers/connection/**` join it now; `contact_store` and `conversations_provider.dart` are locked but not restructured.
7. **One line in a composer test.** PR 2.1-2 must change how `chat_input_bar_attachment_test.dart:310` hands the fake box to the provider. No composer code changes. OK, or keep the 7 fields until phase 3.
8. **APK.** Phones stay on 0.2.120 while publishing is parked, so they would get every step in one jump. Proposed: publish one APK after release 2, with the smoke test on the owner's phone as the gate. Or keep it parked.
9. **Defect candidate 1 (Android catch-up after a cold start).** Proposed: reproduce it on the emulator now; if real, fix it in its own release before step 2.1. The expected fix is in `box_catch_up.dart`: read and write the stamp through the content store. The stored name stays; WHERE it is stored on Android changes. After a rollback the old build would not find the stamp, which is exactly what happens today, so the release can be rolled back. If the fix turns out to need an edit under `services/encryption/`, the work stops and comes back to the owner.

Not asked now: the go / no-go for the outbox PR (asked at its gate with the evidence of releases 1 and 2); phase 5 and the per-account runtime (asked at the phase 3 gate).

## 7. What the stress test changed

Two reviewer agents (one on the owner's rules, one on the code) found 7 blockers in version 1. Changed because of them:
- the "ledger" PR was removed (a bag of fields);
- a prerequisite PR (2.1-0) was added, and every PR now lists what still reaches the shell;
- the count was replaced by four measured numbers, after the reviewers showed the first definition rewarded moving fields alone and ignored what each move adds;
- the phase 5 decision moved to before phase 3, as the program doc requires;
- the timeline design is now one that was actually written (version 1 described a shape nobody had designed, and claimed an agreement between designers that did not exist);
- question 3 now says what a "no" costs; questions 4, 5 and 7 are new;
- M14 has a PR; the shell tests have a rule that keeps them byte-identical; composer-facing members are named and left alone;
- rollback and mutants are written for release 1.
Second round (both reviewers re-read version 2; no blocker left, 6 major points, all applied in version 3): the per-PR rule no longer demands that lines fall in the PR that introduces the timeline calls; the targets name the field classification they assume; the `clearAll` test wording no longer contradicts the reset tables; the prerequisite PR has its own mutants; the appendix interfaces list the members that code staying in the shell needs; release 1 is described as two finished modules plus one with a listed dependency.
Not done: a full design for releases 2 and later (their gates); a third reviewer pass on version 3.

## Appendix: the chosen interfaces of release 1 (design input; confirmed in commit 1 of each PR)

**A. `OpenChatTimeline`** (no dependencies, no Flutter import, never notifies)
```dart
final class OpenChatTimeline implements TimelineRead {
  int apply(TimelineChange change);   // returns rows touched; synchronous
  void reset(TimelineReset scope);    // freshConnect | signOut | chatClosed | historyWiped
}
abstract interface class TimelineRead {
  List<MessageModel> get rows;            // the LIVE list, as today
  int get openConversationId;
  MessageModel? rowById(int id);
  bool hasCache(int conversationId);
  List<MessageModel> cached(int conversationId);          // unmodifiable copy (UI)
  Iterable<MessageModel> cachedRows(int conversationId);  // no copy, for the action code
  bool isDeleted(int id);
  MessageModel? unsaved(int id);
  Iterable<MessageModel> get unsavedRows;
}
// TimelineChange: OpenChat, ShowRows, AddRow, PutRow, Edit, DropRows, CacheChat, DropCache,
// ExpireCaches, MarkDeleted, HoldUnsaved, ReleaseUnsaved, SeedCache (tests).
```
Reset table (what each scope clears): `freshConnect`: rows, deleted ids, unsaved. `signOut`: rows, cache, deleted ids, unsaved. `chatClosed`: rows, open chat id. `historyWiped`: rows, cache. A same-user reconnect touches none of the five.

**B. `BoxLinkSlot`** (the current account's box, read by modules; written by one owner)
```dart
abstract interface class BoxLinkSource {
  BoxOutbox? get outbox;  BoxSiblingLink? get siblings;  BoxFriendLink? get friends;
  BoxFirstContactLink? get firstContact;  BoxMediaFetcher? get media;
  ProfilePhotos? get profilePhotos;  BoxSiblingAlive? get alive;
}
final class BoxLinkSlot implements BoxLinkSource {
  void attach(BoxLinks links, {required BoxSiblingAlive alive});
  void reset();   // nulls the six links, KEEPS alive
}
```

**C. `FrameSender`** (no message ids, no rows, no notifier)
```dart
final class FrameSender {
  FrameSender({required AccountScope account, required SignalPort signal, required ChatDirectory chats,
      required CalmHolds holds, required BoxLinkSource box, required BoxDeviceListRefresh lists});
  Future<BoxRoute?> route(int peer, Map<int, ContactOutbound> addresses, {bool peerOnly = false});
  FriendPermit? permitFor(int friend, {Iterable<ContactOutbound> to, bool goodbye});
  Future<Sealed> seal(BoxRoute r, {required int peer, required String json, required String copyJson});
  Future<List<BoxSendOutcome>> deliver(BoxRoute r, int peer, List<(ContactOutbound, Uint8List)> frames,
      {required int peerFrames, required bool message, FriendPermit? permit});
  bool isPaused(int user, int device);  bool admit(int user, int device);  bool resume(int user, int device);
  void noteAnswer(int user, int device, BoxSendOutcome answer);   // and noteAnswers for a batch
  Future<bool> sessionUsable(int user, int device);   // today `_hasUsableBoxSession`
  void reset(SendReset kind);   // sign-out clears the pause book, as today
}
// The last five are called by code that stays in the shell until 2.4/2.5 (relay, alive, sync, profile, receipts).
```

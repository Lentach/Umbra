# Messaging and box: how the code is built, and the device regression script

**Describes:** master `20abf630` (0.2.128), read 2026-12-15, kept up by each PR since. Counted again on `17d6dda8` (2026-12-24, web 0.2.144): the sizes of §1, the lines of `CP` in §2, the lines of `MP` in §6 and §7, the calls and signals of §7, the test files and planted faults of §9. **Owner of this file:** whoever changes the code. A PR that changes a fact below changes this file too. The messaging refactor program (`docs/plans/2026-12-15-messaging-refactor-program.md`) wrote it and ended on 2026-12-24. Code wins over this file.

Marks: **[lead]** the program lead opened the code; **[map]** from a helper agent's map with its own verification pass; **[map, unchecked]** from a map without one. Evidence for the marks is in `docs/plans/2026-12-15-messaging-refactor-research.md`.

Paths below are under `frontend/lib/` unless they start with `backend/`. `MP` = `providers/messaging_provider.dart`, `M/x` = `providers/messaging/messaging_provider.x.dart`, `S/` = `services/box/`, `CP` = `providers/connection_provider.dart`.

## 1. The pieces

| Piece | Where | Size | What it is today |
|---|---|---|---|
| `MessagingProvider` | `MP` + 11 `part` files in `providers/messaging/` | 2,490 lines (11,808 at the program start) | ONE class (a `ChangeNotifier`) with no constructor. The part files are extensions on it. What is left in it: the entry points the screens call, the one notifier, sign-in and reset, and the entry part of sending (`M/send.dart`, 657 lines). It holds 40 fields: 6 of state, 4 of wiring and 30 modules (`node scripts/messaging-metrics.mjs`); at the program start 94 [map] |
| The modules | `services/messaging/` (37 files, with their ports) | 14,329 lines | Each module owns its state, gets what it needs through its constructor, and never imports `MP` (CI: `scripts/verify-messaging-direction.mjs`). The largest: `message_outbox.dart` 3,053 (sending), `chat_rows.dart` 1,155, `signal_port.dart` 777, `inbound_reader.dart` 732, `device_lists.dart` 714 |
| `ConnectionProvider` | `CP` + 7 parts in `providers/connection/` | 2,161 lines | Owns the ACCOUNT socket, decides fresh connect vs reconnect, builds `BoxSession`, and wires box, messaging, encryption, friends and chat list together [lead] |
| `BoxSession` | `S/box_session.dart` + 5 parts | 1,836 lines | One per signed-in account, kept across same-user reconnects. Owns queues, handoffs, the inbox, first contact, notifiers. Implements five interfaces: `BoxOutbox`, `BoxFriendGateOutbox`, `BoxSiblingLink`, `BoxFriendLink`, `BoxFirstContactLink` [lead] |
| `BoxClient` | `S/box_client.dart` | 1,157 lines | The ONE `/box` socket: one socket (`_socket`), one resubscribe map (`_set`), one hold flag (`_subscribesHeld`), one wait before a refused `subscribe` is asked again (`_askTimer`). After a break the account socket wakes it (`wake`), but not within 30 s of the last `subscribe`. Signs five verbs over the socket id [lead] |
| `BoxInbox` | `S/box_inbox.dart` | 440 lines | Journal, ack, then offer each frame to a consumer that answers "finished" or "not yet" [lead] |
| Other box services | `S/` (41 files in all) | 9,953 lines with the three rows above, 6,520 without them | Queue keys, friend handoff, sibling swap and rotation, first contact, notifiers, catch-up, device pause, friend gate, device-list refresh, media store and fetcher, frames and sealing |
| `ContactStore` | `services/contacts/contact_store.dart` + 7 parts | 2,576 lines | Persisted contacts, queue keys, the inbox journal (`boxin_v1`) and eight other `e2e_<uid>_box*` row families [map] |
| Encryption layer | `services/encryption_service.dart`, `providers/encryption_provider.dart`, `services/encryption/**`, `providers/encryption/**` | 18,821 lines | CLOSED: no edit without the owner's own yes (program §3.7). It was never part of the program. Also stores message records, unsent copies, tombstones, seen marks, owed receipts: 39.8% of `EncryptionService` is message storage [map] |
| Backend box | `backend/src/box/**` | | Stores and forwards opaque blobs per queue. Imports nothing from the account code [lead] |

## 2. Who builds whom

```mermaid
flowchart TD
  main["main.dart: builds the providers"] --> MP["MessagingProvider (no constructor)"]
  main --> CP["ConnectionProvider"]
  CP -- "account socket: connect / reconnect" --> ACC["backend chat gateway"]
  CP -- "builds once E2E is ready (CP:534)" --> BS["BoxSession"]
  BS --> BC["BoxClient: one /box socket"]
  BC --> BOX["backend box gateway"]
  CP -- "18 callbacks into public fields, 16 of them MessagingProvider methods (CP:567-610)" --> BS
  CP -- "one BoxLinks with 6 links, 4 of them the same BoxSession (CP:611-627)" --> MP
  BS -- "setRequestQueue, getOwnRequestQueues via the account socket" --> ACC
  MP -- "262 calls [map]" --> ENC["EncryptionProvider -> EncryptionService"]
  UI["screens and widgets"] -- "context.read x50, watch x2, select x6 [map, unchecked]" --> MP
```

Facts behind the picture:
- On a connect as a DIFFERENT user `ConnectionProvider` calls `clearAll` on encryption, friends, chat list and messaging, then `onConnect(false)` on each: two notifications and two epoch bumps in messaging [lead, `CP:366-382`]. `_releaseAccountState` calls the same `clearAll` for a sign-out and for a new device life. It keeps the id of the open chat; a sign-out closes that chat right after (`clearMessages` in `disconnect`, #409).
- The box subscribes nothing until the account socket confirmed the session (`holdSubscribes`, `CP:550`) [lead].
- Only `ConnectionProvider` calls `MessagingProvider` from provider code; it hands 20 tear-offs of its methods to other objects, 18 of them extension methods [map, unchecked].
- One upward import from a box service to a provider: `S/box_client.dart:13` → `providers/chat_reconnect_manager.dart` [lead].

## 3. Sending

Every outbound frame (message, edit, delete, reaction, receipt, typing, re-send) goes through one three-step pipeline: **route → seal → deliver** (`FrameSender.route` → `seal` → `deliver`, `services/messaging/frame_sender.dart` since PR 2.1-3), then ONE wire event `send` on the box socket; media bytes go by HTTP `POST /box/media` [map].

Order of writes for a text message [map; the marked lines lead]:
1. Row appears in the open chat (RAM).
2. For a text WITH A LINK only: link-preview network calls (`M/send.dart:827-838`; since PR 2.3-2 `BoxMessageOutbox._encryptAndSend` in `services/messaging/message_outbox.dart`) [lead].
3. Kept copy written (`boxunsent_v1_<tempId>`, `M/send.dart:879`; since PR 2.3-2 `keep()` in the same function) [lead]. From here the text survives a kill. An attachment has both, its encrypted file and then the kept copy that names it, before its upload begins (`_holdBoxMedia`, #455).
4. Duplicate latch (`_emittedSendTempIds`, `M/send.dart:786`; since PR 2.3-2 the same function) [lead]; friend-gate permit; route.
5. Seal for every target device (each seal moves that device's ratchet), the mark of the try in the kept copy (`ta`, #479: a last look whether it was deleted), wire `send`.
6. On "taken": plaintext record written, read back as proof, only then the kept copy is dropped (`M/box_send.dart:465-474`; since PR 2.3-2 `BoxMessageOutbox._sendOverBox`) [lead].

**The order on the screen** (`OpenChatTimeline`, #479): above, what went or came, each added at the end of those and sorted by time when the chat is opened, red rows by the moment they turned red; below, ours still on their way (clock or waiting) in the order the pump sends them. Every change of an unsent row goes through `MessageOutbox` (`_change`, for the shell `changeRow`) and reaches the warm caches as well (`Timeline.changeUnsent`, `removeUnsent`, `putRow`): its chat may have been left.

Three separate retry mechanisms exist [map]: the user's retry button plus one 4-second automatic retry slot for timeouts; the pump for WAITING rows (persisted, kicked by state changes only, never a timer); a timer ladder for frames some device did not take (`OwedFrameLadder`), in RAM only for a message and a delete; our own pins, edits and reactions wait on the device as well (`KeptActions`, decision 170). A retry always seals again; nothing keeps the ciphertext of a message (an attachment's file is encrypted once and kept, `UnsentFiles`). The receiver drops a repeat by `(sender, wire id)`.

Guards on one send [map; `_boxInFlight` lead]: `_emittedSendTempIds` (cleared on every connect; on a same-account reconnect a send that still runs keeps its own, #479), `_boxInFlight` (never cleared by a reset; released by each send's `finally`), `_pumpOwned` and `_userDeletedTempIds` (cleared by `clearAll` only), and the row's own `failed` status among the open chat's rows (`OpenChatTimeline` since PR 2.1-1). `_runningSends` (cleared by nothing; released by each send's end) says for which account a send began: one that outlived its sign-out stops (`_abandoned`, program §10 row 36).

## 4. Receiving

```mermaid
sequenceDiagram
  participant BX as Box (server)
  participant BC as BoxClient
  participant BI as BoxInbox
  participant CS as ContactStore journal
  participant MP as MessagingProvider
  participant ES as EncryptionService
  BX->>BC: msg (rid, id, blob)
  BC->>BI: delivery
  BI->>CS: journalDelivery (ciphertext row)
  BI->>BX: ack (server deletes the blob)
  BI->>MP: consumeBoxEntry (per-session FIFO)
  MP->>ES: decrypt (per-sender chain, then per-device session lock)
  MP->>ES: save plaintext record, read it back
  MP-->>BI: finished = true (journal row may go)
```

- Order is journal → ack → queue the read: `S/box_inbox.dart:269`, `:288`, `:291` [lead]. After the ack the journal row is the only copy.
- Three serial chains on three keys order one frame: `BoxInbox._reads` (per box session), `ReadChains` (per sender user id; `services/messaging/read_chains.dart` since PR 2.4-3), `EncryptionService._sessionTails` (per peer and device). The middle one is taken nested, own account then friend, in two places [map].
- "Decrypt once" rests on five checks [map]: the journal row keeps its local id; the timeline's unsaved rows (RAM, `OpenChatTimeline`); `recordExists` (`services/messaging/inbound_reader.dart:248`) [lead]; the raw replay row; the consumed mark. A frame that returns "not finished" does not block later frames of the same sender.
- **A read that outlived its session stops, and is never finished** (`ReadChains.stale`; program §10 rows 15 to 17 and 27; what is still open stands in the points below). A read carries the number of the session it was QUEUED in; `clearAll` and a fresh connect start another [lead].
  - The four decrypts of a delivery are each a step of its read (`ReadChains.step`: a friend's message, a friend's handoff on the request queue, our other device's frame, a crossed request), and so is the opening of a request that waited, before the friendship it waited behind ends (`FriendshipStart.dropAnswered`). Overtaken by the switch, it says so as a value the reader must handle, whatever the decrypt answered or threw. `BOX_READ_OUTLIVED` in the diagnostic log.
  - `InboundReader._endRead` is the one end of all three readers: the raw replay row goes only with a read that is finished AND whose session still runs. Local ids restart per account, so that row can be another message's only copy.
  - Later awaits ask again: `ArrivedMessages.consume` after its two lookups, `ArrivedMessages.store` (twice), the forwarding relay at entry and before each seal (`BoxSiblingRelay`), `_announce` of a held frame, `SiblingReader._takeRelayed` before it queues the friend's part (row 15), an action once its message was looked up and before it is parked (`ChatRows.held`, `_park`), an import before each record and before it is shown (`_importCatchUp`). Two awaits of the import do not ask, as in 0.2.134, where both windows were wider: `_showCatchUp` after `boxSeenMarks()` (`services/messaging/sibling_catch_up.dart:508`: RAM only, one preview line and a badge) and the media prefetch after `recordExists` (`:489`: a ciphertext kept under the wrong account) (program §10 row 33).
  - A sibling's copy of a first contact asks at entry and before each thing it would judge or write (`FriendshipStart.takeCopy`, `_openKept`, `_befriendServed`, `_dropKeptReplays`, `_dropBoxRequest`; row 16); a goodbye at entry and after the end was written, which runs after the chat's history went (`FriendshipEnd.takeGoodbye`; row 17). Below them, `BoxSession.retireFirstContact` and `_takeHandoff` stop after an await once the contact store belongs to another account; its other writes do not. `endBoxFriendship` waits for no network: what it writes is over before the box is asked (#381). `FriendshipEnd.end` does wait, for the copies to our own devices and the goodbyes. After that, and again before it clears the chat, it asks whether the same account is signed in on the same box; if not it throws, so that its caller clears nothing either.
  - Opening a kept request (`FriendshipStart._openKept`) decrypts too, in a read of our own account or in none; it asks before each frame and its caller after them (row 16).
  - Not asked, and left so (none of it can happen in normal use: program §2.1 item 67): the hold of a frame, judged before its decrypt (row 19); the later awaits of a friend's handoff and a crossed request (row 20); a box session that outlives its account (row 22: a leftover on that account's own record, no leak) [map]. Nor can an action outside a read ask: `ReadChains.stale` is false there, so `ChatRows.held` does not see a sign-in after its second look and answers a row of the account that left (one between the two looks is refused by `names`). A profile frame needs no question: its write names the account at the call, and `ContactStore` refuses it once that account is closed (`_generation`) [lead].
- Before the decrypt `InboundReader._readFriend` judges a friend's frame twice: its device number against the HELD list (named revoked: finished; not named: it waits without a word for the list that names it), then its key against the pinned one (another key: held for the person, `ForeignHolds`). Another key from a number the list does not name is held too, unless the list names a higher number: the list that names it is signed by the key that waits (E143h, program §10 row 65) [lead].
- `null` and `blocked` contacts are refused before the decrypt; a `former` contact's frame is decrypted, then dropped [map].

**Before a server has answered (#456).** On a phone the stored rows may be read ahead of the encryption (`MessageRows.recordsOpen`; it says nothing about sealing or sending, that stays `isE2EReady`). Messages with a timer stay out until it is ready (`timersWait`): only this phone's own clock would say that one is over, and it can be turned back. `ChatRows` alone leaves them out: `mergeStored`, `showable`, the pin. While the records are only being opened (`EarlyRecords.opening`) none of them shows: a delete the end of the app cut short is finished first. Where that is refused (`EarlyRecords.refused`: the encryption has begun already) a chat reads what it can, and what has a timer waits as well. A chat that shows a part says so (`timersWaitIn`), marks as seen only what was sent before the first message nobody has seen yet, and keeps its place in the list without words or a count (`ConversationsProvider.lastMessagesWait`). What waited joins like the first read of a chat: no jump, no number. The list's one pass of the session is the whole one.

**Reading stored rows.** A read takes a while, and a row may be written meanwhile (a frame, a receipt, a waiting action of ours). `StoredRecords.persist` is the only writer of a row. Whoever reads stored rows and shows them or writes them back does it inside `StoredRecords.reading` and passes each row through `latest` in that step (#368): else the older row goes over the change, and the next receipt writes it into the record. One read does not do so yet: `BoxMessageOutbox._beginTry`, for a message another tab has sent.

## 5. Queues and addresses

| Flow | What makes it happen again if it was lost |
|---|---|
| Sibling queue swap | Re-asked on every account connect until the sibling acknowledged [map] |
| Friend queue handoff | A device that answered ok: after 24 h, or when that device is heard, or its list or anchor changes. A refusal or timeout: every pass [map] |
| The copy of that handoff to the friend's own queue, from an account that was started over (E143h) | Nothing: once, at the end of the pass that handed the queue over. Lost, the friend is asked with the first message instead [lead] |
| First-contact request | Nothing. Sent once by a tap; the pending record lives 30 days shown, 60 held [map] |
| The word to our own devices that somebody is a friend now (`friend_accepted`) | With the box away it waits for it, and it goes again when the box left before it answered, both within one sign-in (`FriendshipNews.friendMade`; program §10 row 54). Not taken by a box that is there (refused, no address, no verified own list, no answer), or the app closed first: nothing [lead] |
| Request-queue publish (`setRequestQueue`, account socket) | Every app launch (the "published" mark is RAM only) [map] |
| Catch-up between own devices (`sync_req`) | Once per absence longer than 10 minutes; a lost request or answer waits for the next absence [map] |
| A queue the box refuses for good, on resubscribe or when it is asked for again | Request queue and self-queue: replaced. A friend's queue: not handled by the lost-queue listener (`S/box_session_queues.dart` `_onLost`) [lead] |
| A `subscribe` without an ok on a ready connection (limit, server fault, no answer) | Owed: `BoxClient` asks again itself, one frame for all (`_askLater`, `_askOwed`; program §10 row 26) [lead] |

The box answers `{ok:true}` for a send to a queue that does not exist (decisions 167, 168), so "taken" never proves storage [lead].

## 6. State and resets

- Three hand-written reset lists: `onConnect(false)`, `onConnect(true)` (`MP:935`) and `clearAll` (`MP:983`) [lead]. They are not derived from one another.
- `clearAll` also deletes persisted data: the kept unsent copies, and the files, of the user signing out (`_outbox.reset(OutboxReset.signOut)`, in `MessageOutbox` since PR 2.3-2; decision 104) [lead].
- Not reset by any of them: `_boxInFlight` [lead]; `_crossingsInFlight` (in `FriendshipStart` as `_crossings` since PR 2.5-3), `_announcingProfile`, `_syncingProfile` (in `BoxProfileSync` as `_announcing`, `_syncing` since PR 2.2-3), `_announcingOwnList` (in `BoxDeviceLists` as `_announcing` since PR 2.4-1), `_boxOwedFlushing` (in `SignalSender` since PR 2.2-1) (each released by its own `finally`) [map]. 41 of the 94 fields are untouched by `clearAll` [map].
- 83 guards in all: 38 in the provider, 30 in `S/`, 3 in `ContactStore`, 12 in `ConnectionProvider` [map]. Box-session guards are reset by replacing the `BoxSession` object.
- The friend write gate opens on two one-way latches in `BoxSession` (journal judged, addresses labelled) plus the provider's calm holds; none has a timeout [map].

## 7. Notifications

- One notifier. 29 `notifyListeners()` calls in the shell and its parts, and eight modules whose signal `changed` the shell passes on (`MessageOutbox`, `ChatRows`, `ForeignHolds`, `SiblingAlive`, `ArrivedMessages`, `InboundReader`: `..changed.listen(notifyListeners)`; `FriendshipEnd`: the friends lists first, then the same; `FriendshipStart`: the same, while the friends lists hear its own `contactsChanged`, as they hear that of `FriendRequests`), all synchronous. Two more notify by signals with other names: `SignalSender` (`indicatorsChanged`) and `ProfileSync` (`ownPhotoChanged`; `friendPhotoChanged` through `_afterProfileChange`).
- `messages` returns the live internal list, the timeline's own rows (`MP:668`) [lead]. `ChatDetailScreen` rebuilds on every call (one `context.watch`); `select` and `Selector` sites are insulated [map, unchecked].
- One inbound message synchronously notifies `MessagingProvider`, `ConversationsProvider` and, on a failed decrypt, `EncryptionProvider` [map].
- Two side channels bypass the notifier: `countdownTickNotifier` and the stream `boxActionFailures` [map, unchecked].

## 8. Names that can never change

Renaming any of these strands data on devices or makes old clients drop messages. Full table with `file:line`: the keys map; summary [map]:
- Per-account rows `e2e_<uid>_…`: `contact_v1_<peer>`, `contact_v1_self`, `boxreq_v1`, `boxsib_v1`, `boxlid_v1`, `boxgone_v1`, `boxntf_v1`, `boxalive_v1`, `boxlook_v1`, `boxin_v1_<rid>.<id>` (ContactStore); `decrypted_<id>`, `decrypt_raw_v1_<id>`, `boxlists_v1`, `boxdel_v1`, `boxseen_v1`, `boxowed_v1`, `boxact_v1`, `boxunsent_v1_<tempId>` (a pin, an edit or a reaction that waits: `boxunsent_v1_act_<hash>`), `retired_v1`, `ledger_v1` (EncryptionService); `boxsync_v1` (`BoxCatchUp`, `S/box_catch_up.dart`; through the same store since program §10 row 1).
- Other: `contact_backup_due_<uid>`, `wake_all_muted_v1`, `wake_check_v1`, `receipts_and_typing`; native `fp_content.db`; `box_media/<uid>/<mediaId>` and `box_media/<uid>/unsent/<tempId>.<end in ms>` (#455); web IndexedDB `umbra-box-media` and `fireplace-push` (`box-nids`, `box-wake`, `notifier-code`, `pending-deep-link`, `wake-session`); lock names `fireplace-contacts-<uid>`, `fireplace-e2e-content-keys`.
- Wire: every event and field in `docs/contracts/wire.md`; the 21 envelope kinds `t` in `utils/e2e_envelope.dart`. There is no envelope version: an old client consumes and drops a kind it does not know.

## 9. Tests

- 123 test files name the class (`git grep -lw`); all doubles are subclasses of the real class; no interface, no mock [map, unchecked].
- Line coverage (whole suite): provider library 90.3%, `S/` 96.7%, `ConnectionProvider` 88.6% [lead].
- Mutant sample: 18 hand-made mutants, 10 killed, 8 survived; 6 of 7 mutants on reset and stale-session state survived; 7 kills hang on one test each [lead]. The table is in the research doc §4.
- After step 2.0 the same 18 mutants were all killed, and the ledger held 69 hand-made faults. It holds 1,226 at the end of the program (program doc §6 and §7).
- Shell safety tests (refactor step 2.0): `frontend/test/providers/messaging_shell_*_test.dart`. They build the provider ONLY through `frontend/test/support/messaging_shell.dart` and call only the entry points the plan fixes (§2 rule 7), so they stay byte-identical while the class is split; when wiring changes, the helper changes. Their faults are in `scripts/messaging-mutants.mjs` (one command re-runs them).

## 10. Device regression script (v0)

Made for the releases of the program, which has ended. No rule asks for it before every release any more; it is the list to take when a change touches how messages are sent or read. Before a web release the everyday situations at the end of this section are played (`docs/agents/testing-and-ci.md`). It was run on three surfaces: the web build in a desktop browser, the test Samsung, and the Android emulator. The ORACLE is the previous release on the same devices: run the script once on the old build, write down what each step shows, then run it on the new build. Any difference is a regression until explained. **The baseline run on 0.2.128 (master `059d5786`, staging, 2026-12-16) is in `messaging-baseline-0.2.128.md`:** what each step showed per surface, the setup, and the pre-existing findings F1 (a red "Ponów" web text can still be delivered) and F2 (a web-recorded voice note does not play on Android).

Cast: account **A** on the web, **A2** = the same account on the emulator (a linked sibling), account **B** on the Samsung. For step 11 a third account **C** in a private browser window.

Always true, on every step: no message is shown twice; no message is missing; order in a chat is the order of sending; a tick never goes backwards.

| # | Do | Check |
|---|---|---|
| 1 | A sends B a text; B answers | Both arrive; A's ticks go sent → delivered → read when B opens the chat |
| 2 | A sends a text containing a link | Preview shows; text arrives once |
| 3 | Each way: photo, video, file, voice note, GIF | Each opens and plays on the other side; voice shows its length |
| 4 | Reply to a message; edit a sent message; react; pin and unpin | Same result on B and on A2 |
| 5 | Delete for me; delete for everyone | "For me": gone on this device only. "For everyone": gone on A, A2 and B |
| 6 | B types, then records a voice note | A sees typing, then recording; both stop |
| 7 | Set a chat timer, send, wait | Countdown runs; the message disappears on both sides |
| 8 | A offline (network off), sends 3 texts, network on | Same as baseline while offline; after reconnect the 3 arrive once each, in order |
| 9 | A offline, sends 2 texts, close the tab or kill the app, reopen, network on | The 2 rows are still there and go out, once each |
| 10 | Network off and on DURING a video send | Exactly one copy arrives, or the row fails and the retry button sends exactly one |
| 11 | C looks up B by handle and sends a first message; B accepts; both send | Request shows on B; after accept, messages flow both ways |
| 12 | B sends 5 texts while A's tab is closed and A2 is in the background | Notification as on baseline; on open: all 5, in order, unread count 5; B's ticks reach delivered |
| 13 | A sends from the web | The sent message appears on A2 |
| 14 | Close A2 for more than 10 minutes while A and B exchange 5 messages; open A2 (cold start) | Write down what A2 shows and when. (Defect candidate 1 lives here; baseline first) |
| 15 | On the web: log out A, log in C in the same tab | None of A's chats or messages visible. Log back into A: history intact; an unsent message from before the logout is gone (decision 104) |
| 16 | Clear one chat; then "delete all local messages"; open a chat | Empty where expected; new messages still arrive and show |
| 17 | Mute a chat; B sends | No sound, no card; unread count as on baseline |
| 18 | UPGRADE: a device holding the previous release with real history (50+ messages, media, one unread, one waiting row) gets the new build installed OVER it (never uninstall) | Old messages readable, old media opens, the waiting row goes out, new messages both ways, the sibling is still linked |
| 19 | Copy the diagnostic log on each device after the run | Counts of `SEND_DUPLICATE_BLOCKED`, `BOX_UNKNOWN_TYPE`, `DECRYPT_REFUSED_REVOKED_ORIGIN`, `BOX_RETRY_NO_ROUTE`, `BOX_HELD` compared with the baseline run |
| 20 | Server: 10-minute log watch after deploy | 0 lines that contain "error" or "exception" |

Not covered by v0: key-change holds, account deletion. The restore and the iPhone are situations of their own, below.

### The everyday situations beside it (since 2026-12-24)

Most of what people ran into came from situations the 20 steps leave out. Three of them play by themselves on a finished web build, before it goes live:

`node scripts/situations/run.mjs <folder of the build> [situation ...]`

It says `right` or `WRONG` for each thing it looks at, keeps a picture of what is wrong, and leaves with 1 when something is. It takes the very build that goes live: its page server hands the bundle out with the address of a small server of its own in it, so the live one is never reached. It needs Docker with the staging image, Chrome, `npm ci` in `scripts/smoke`, and 5 GB of free memory. All three take about ten minutes. Two more, linking and removing a second device, went with decision 175.

| Situation | What is played | The old mistake it notices |
|---|---|---|
| `passcode` | A wrong code, a code typed at once on a slow line, the padlock, no server, typed late with a text waiting | web 0.2.139 itself: an empty chat list |
| `new-phone` | The twelve words on a new phone, thirty friends, one of them with the phone off, a new start, the old phone found again | `0a1e23e6` (server): nothing can be sent |
| `reset` | Keys and words lost, the waiting time (its end is moved in the test database), an old friend who is asked about the new keys and takes them, a new friend | `4212d169`: the time ends and nothing happens |

- **`--old-mistake` shows that a situation can still see:** it puts that old mistake back into the finished build first, and then the situation has to say `WRONG`. Run it after a change to the kit, and when a release moves the code a situation looks at.
- The fourth, the iPhone after a restore, takes a person: `docs/runbooks/iphone-after-a-restore.md`.
- It sees and taps by what the app tells a screen reader. Something that lies over the screen without telling (a notice, a curtain) is looked through and tapped through: whether a cover covers is for a phone, or for a drive that goes by place alone.
- Not in it: Android, photos and other files, an account that is deleted.

## 11. Known doc drift (found by the reading, not yet fixed)

- `frontend/docs/e2e-invariants.md:77` names `markSendingMessagesFailed`, and `:22` names `_pendingSendContent`; neither exists in `frontend/lib` [map].
- The comment on `keep()` in `BoxMessageOutbox._encryptAndSend` (`services/messaging/message_outbox.dart`, "Decision 104") says the kept copy is written "before anything can fail or hang"; for a text with a link the preview calls come first [lead].
- `traps.md` ("A contact `former` is SILENCED") and `contact_record.dart:757-758` say a `former` contact's frames are dropped unread; they are decrypted first [map].
- `ConversationsScreen` removes a listener it never adds (`screens/conversations_screen.dart:363`) [lead].

# Messaging refactor: research (Phase 0)

**Date:** 2026-12-15 · **Code read:** master `20abf630` (0.2.128) · **Program doc:** `2026-12-15-messaging-refactor-program.md` · **Map of the code:** `docs/architecture/messaging.md`

Nothing in the code was changed to produce this file. Three kinds of statement appear below and are marked:

- **[lead]**: the lead opened the code or ran the command in this phase.
- **[map]**: from a read-only helper agent's map that carries its own verification pass; the lead did not re-open every row.
- **[map, unchecked]**: from a map with no verification pass; a lead, not a fact.

The maps are working files in gitignored `.planning/messaging-refactor/` (11 files, about 1 MB). This document carries what the plan may lean on.

## 1. The five claims

| # | Claim | Verdict | Proof |
|---|---|---|---|
| 1a | `MessagingProvider` is one class of ~11k lines cut into 27 files with `part of` | TRUE, larger: 11,808 lines = 1,227 + 26 part files (10,581). The class has no constructor; every dependency is set after construction (6 `setXxx` methods and 12 public fields, per the surface map) | [lead] `wc -l`; `rg -c "^part '"` = 26; `frontend/lib/providers/messaging_provider.dart:152`. The 6 and 12: [map, unchecked] |
| 1b | `services/box/` adds ~9.4k lines | TRUE: 38 files, 9,389 lines | [lead] `wc -l` |
| 1c | The 11-24 cleanup cut `messaging_provider.box.dart` into part files: a file split, not a module split | TRUE: 2,890 → 431 lines plus six `box_*` part files in 0.2.102; the state stayed in the one class | [lead] `docs/plans/2026-11-23-cleanup-audit.md:76,81` |
| 1d | 13 classes use the part-file pattern | TRUE: 13 libraries declare `part` (table in §5) | [lead] `rg -l "^part '" lib` |
| 2 | One global box connection; `ack`, `subscribe`, `deleteQueue` signed over the socket id | TRUE, and it is FIVE verbs: `createQueue`, `subscribe`, `ack`, `deleteQueue`, `registerNotifier` (step 2). `send` is unsigned. One socket, one resubscribe map, one hold flag per `BoxClient` | [lead] `frontend/lib/services/box/box_client.dart:222,224,237,543`; `backend/src/box/box.gateway.ts:91-101,163-175,200-209,229-236,255-280`, `send` at `:129` |
| 3 | The box sits on top of the account system | PARTLY. In the app: TRUE. Two events go over the ACCOUNT socket through box objects (`setRequestQueue`, `getOwnRequestQueues`); `ConnectionProvider` builds `BoxSession`, holds its subscribes until the account socket says ready, and wires it with 17 callbacks assigned into its public fields (15 of them `MessagingProvider` methods). On the server: FALSE. `backend/src/box` imports only `../common/client-ip` and `../common/socket-cors` | [lead] `box_session_queues.dart:98`, `box_sibling_swap.dart:131`, `backend/src/chat/chat.gateway.ts:545,561`, `connection_provider.dart:527-614` |
| 4a | A send to an unknown or deleted queue answers `{ok:true}` and drops the message | TRUE, and BY DESIGN (decisions 167, 168: the box must not tell a sender whether a queue exists). One exception: at the global ceiling the answer is `quota_exceeded` | [lead] `backend/src/box/box.service.ts` (no queue row → dropped), `box.gateway.ts` (`send` answers ok); client `box_session.dart` maps it to "taken" |
| 4b | Reliability = "re-send on next connect" (sibling swap, friend handoff, first contact) | TRUE for 1 of 3. Sibling swap: re-asked on every account connect until acknowledged. Friend handoff: a device that answered ok is NOT retried for 24 h. First contact: the request is sent once by a tap and never again | [map] `flows-topology.md` findings 2 (with `file:line` per flow) |
| 5a | `traps.md` is 728 lines | TRUE | [lead] `wc -l` |
| 5b | Two agents hit 30 violations on a smaller change | NOT PROVABLE: no tracked file records it. Nearest: the 12-14 connection-split plan was "wrong in five places" (`docs/plans/2026-12-14-box-connection-split.md:5,27`) | [lead] `rg` |

## 2. What the reading found that the brief did not name

1. **The two sides are wired by closures, not by constructors.** `ConnectionProvider` assigns 17 callbacks into public mutable fields of `BoxSession` (15 are `MessagingProvider` methods; `friendAnswered` goes to `EncryptionProvider`, `onFirstContactsChanged` to the friends and chat-list providers), and 7 nullable fields on `MessagingProvider` (four of them the SAME `BoxSession` under four interface types) [lead, `connection_provider.dart:560-614`]. 100 closures in all across box, messaging, encryption and friends [map, unchecked].
2. **Every test double is a subclass of the real class.** 94 test files name the class: 73 build it, 10 take it from `BoxSendHarness`, 4 subclass it, 6 only mention it; no interface, no mock [map, unchecked]. A module pulled out is tested only while the provider still delegates to it.
3. **Extension methods freeze the callers.** 18 of the 20 tear-offs handed out by `ConnectionProvider` are extension methods; a fake cannot intercept them, and one test pins two of them by a regex over the source text of `connection_provider.dart` [map, unchecked].
4. **State resets are three hand-written lists** (`onConnect` fresh, `onConnect` reconnect, `clearAll`), and `clearAll` also deletes persisted data (the kept unsent copies, decision 104) [lead, `messaging_provider.dart:1044-1113,1128-1180`]. 41 of 94 fields are not reset by `clearAll` [map].
5. **One inbound frame is ordered by three serial chains on three different keys**: per box session (`BoxInbox._reads`), per sender user (`_runDecryptSerialized`), per peer device (`EncryptionService._sessionTails`). The middle one is taken nested, own account first then the friend, in two places; a boundary that reverses that order can deadlock [map, `locks.md`].
6. **One send sits under four per-message guards with different reset rules** (`_emittedSendTempIds`, `_boxInFlight`, `_pumpOwned`, `_userDeletedTempIds`), read together in one function (`messaging_provider.box_pump.dart:351-364`) [map]. `_boxInFlight` is never cleared by any reset [lead].
7. **"Decrypt once" rests on five separate app-level checks**, each for a different crash window [map, `flows-inbound.md`]. The first of them (`recordExists`) is pinned by exactly one test (mutant M07, §4).
8. **A retry always encrypts again**; no ciphertext is kept for a retry. Safety is the receiver dropping by `(sender, wire id)` [map, `flows-outbound.md`].
9. **Most box STATE is stored by the encryption layer.** Six `e2e_<uid>_box*` row families and the message records are defined and written inside `EncryptionService` [map, `keys-wire.md`]; 39.8% of that class (2,765 of 6,955 lines, 140 members) is message storage that names no Signal type [map, `encryption-map.md`]. A messaging module that "owns its state" cannot own its persisted state without touching the no-edit area. This is the owner question in the program doc §9.
10. **Six defect candidates**, none driven on a device: program doc §10.

## 3. Constraints the design must respect

From the required docs (`frontend/docs/e2e-invariants.md`, `docs/contracts/wire.md`, `docs/plans/metadata-privacy-decisions.md`, `docs/agents/traps.md`) and the code:

1. One extra `await` or microtask hop on a send path is a behaviour change (a test pins "image emits before caption").
2. Receive order is journal → ack → read; the journal row holds the ciphertext; the plaintext record is proven on disk before the journal row is consumed [lead, `box_inbox.dart:269,288,291`].
3. Signal must never be given the same ciphertext twice; a permit from the friend gate comes before the seal.
4. The send pump is kicked only by state changes, never by a timer.
5. A box send never looks up a device list or fetches a key bundle; a frame never times a lookup (one named leftover: `messaging_provider.decrypt.dart:87-93`).
6. No automatic resend beyond what decisions 19, 25, 58, 104, 156 allow; the silent drop at the box stays (167, 168).
7. Persisted names and envelope kinds can never be renamed: 34 persisted name families and 21 envelope kinds [map, `keys-wire.md`]. The wire has no version field; an unknown kind is consumed and dropped by an old client.
8. No app version is sent to the server (decisions 108, 122); a release cannot assume the other side updated.
9. Extension members dispatch statically: a member a fake overrides, or that is torn off as a listener, must stay a class member until its callers are migrated.
10. `notifyListeners` is synchronous and in registration order (Flutter 3.44.6, `change_notifier.dart:413-487` [lead]); `ChatDetailScreen` rebuilds on every one of the 63 calls. Splitting the notifier changes how many times and in what order listeners run unless the facade keeps one notification per change.
11. Web and Android share names but not stores (localStorage vs SQLCipher); every shared-path change is driven on both.
12. One `/box` socket per device (decision D2), unless the owner lifts the hold in writing.
13. The encryption layer files are not edited (program doc §3.7); calls into them may move.

## 4. Test reality

**Line coverage** [lead]. Whole suite, throwaway worktree, `flutter test --coverage`: 4,645 passed, 14 skipped locally (crypto tests that need the native library), 3 min 05 s.

| Group | Lines hit / instrumented | % |
|---|---|---|
| `MessagingProvider` library (27 files) | 3,888 / 4,308 | 90.3 |
| `services/box` (32 files loaded; 3 web-only and 3 interface files never load) | 2,846 / 2,943 | 96.7 |
| `ConnectionProvider` library | 671 / 757 | 88.6 |
| `services/contacts` | 1,636 / 1,730 | 94.6 |
| `conversations_provider.dart` | 456 / 463 | 98.5 |
| Encryption layer | 4,969 / 5,852 | 84.9 |
| All of `lib` | 35,401 / 40,893 | 86.6 |

Lowest files: `messaging_provider.first_contact_receive.dart` 49.5%, `box_session_wiring.dart` 62.3%, `connection_provider.events.dart` 63.0%, `messaging_provider.profile.dart` 65.8%, `messaging_provider.send.dart` 79.8%, `messaging_provider.decrypt.dart` 80.1%. Never executed by any test: the link-preview block that runs before the kept copy is written (`messaging_provider.send.dart:820-841`), the 4-second automatic retry (`:1033-1092`), the device-list lookup branch (`messaging_provider.decrypt.dart:95-99`).

**Mutant sample** [lead]. 18 hand-made mutants, one at a time, whole suite each: **10 killed, 8 survived.**

| Id | The line made wrong | Result |
|---|---|---|
| M01 | the duplicate-send latch never blocks | killed by 1 test |
| M02 | a failed send does not release the latch | killed by 65 tests |
| M03 | a box send does not enter `_boxInFlight` | killed by 1 test |
| M04 | `_storeBoxMessage`: first stale-session exit removed | **survived** |
| M05 | `_storeBoxMessage`: second stale-session exit removed | **survived** |
| M06 | a new send may overtake a waiting message | killed by 2 tests |
| M07 | a stored frame offered again is read again | killed by 1 test |
| M08 | `clearAll` keeps the unsent copies (decision 104) | killed by 1 test |
| M09 | a reconnect keeps `_emittedSendTempIds` | **survived** |
| M10 | a reconnect drops every wire id (a retry gets a new one) | killed by 1 test |
| M11 | `clearAll` does not move the session epoch | **survived** |
| M12 | a fresh connect does not move the session epoch | killed by 1 test |
| M13 | the read is queued before the ack | **survived** |
| M14 | a refused self-queue is ignored on reconnect | **survived** |
| M15 | `clearAll` keeps the per-sender decrypt chains | **survived** |
| M16 | the kept copy is dropped without the proof read | killed by 1 test |
| M17 | `clearAll` does not clear the pump state | **survived** |
| M18 | a delivery is never acked | killed by 12 tests |

Reading:
- 90% line coverage did not predict this. Of 7 mutants on the in-memory state of `clearAll`, `onConnect` and the stale-session guard, 6 survived. That is exactly the state a module split redistributes.
- 7 of the 10 kills hang on ONE test each. Those tests are load-bearing and must not be edited during a move without the mutant ledger (program doc §7).
- The sample did not touch notification counts, media, first contact or sibling flows. It is a sample, not a score.
- Consequence for the plan: the facade safety tests (program doc §3.3) are not a formality. The reset and account-switch tests must exist, and be red under M04, M05, M09, M11, M15, M17, before any state moves.

## 5. Size across the app, and who joins the program

Files over 800 lines in `frontend/lib`: 28 [lead]. Libraries that use `part` (lines = parent + parts) [lead]:

| Library | Parts | Lines | Proposal |
|---|---|---|---|
| `providers/messaging_provider.dart` | 26 | 11,808 | IN: phase 2 |
| `providers/encryption_provider.dart` | 1 | 5,010 | OUT (rule) |
| `services/contacts/contact_store.dart` | 6 | 2,358 | LOCK ONLY: depended on, not restructured |
| `providers/connection_provider.dart` | 7 | 2,090 | IN: phase 3 (it holds the 100 closures; they cannot fall without it) |
| `widgets/contact_network_view.dart` | 4 | 1,809 | OUT |
| `services/box/box_session.dart` | 5 | 1,793 | IN: phase 3 |
| `services/device_link/link_ceremony_controller.dart` | 6 | 1,782 | OUT |
| `widgets/input/chat_input_bar.dart` | 5 | 1,771 | OUT (composer rule) |
| `screens/chat_detail_screen.dart` | 2 | 1,334 | OUT; edited only where it reads the provider |
| `providers/auth_provider.dart` | 2 | 1,205 | OUT |
| `services/encryption/content_db.dart` | 1 | 1,126 | OUT (generated part) |
| `screens/user_card_screen.dart` | 2 | 1,031 | OUT |
| `widgets/chat_action_tiles.dart` | 2 | 982 | OUT (composer rule) |

`providers/conversations_provider.dart` (1,088 lines, no parts, 98.5% covered): LOCK ONLY. It is called by the messaging library at 78 sites [map]; it changes only where a phase-2 module needs an interface to it.

## 6. How others build this (sources at pinned commits)

The lead fetched 9 cited source files and compared the cited lines: 9 of 9 hold. Everything else in the external map is checked by its author only.

1. **Persist, then send; the work item is the row.** Signal-Android's send job serializes only the message row id, re-reads the row on each attempt and returns success if it is already sent: [IndividualSendJobV2.kt L134, L174-L176](https://github.com/signalapp/Signal-Android/blob/a012ce59ad3838d4fa90c0e899cf4c59774abb6f/app/src/main/java/org/thoughtcrime/securesms/jobs/IndividualSendJobV2.kt#L134) [lead].
2. **One serial lane per conversation.** Signal: "All jobs within the same queue are run in a serialized fashion -- one after the other, in order of insertion", queue key per recipient: [Job.java L501-L504](https://github.com/signalapp/Signal-Android/blob/a012ce59ad3838d4fa90c0e899cf4c59774abb6f/app/src/main/java/org/thoughtcrime/securesms/jobmanager/Job.java#L501-L504) [lead]. Matrix: one send queue per room; a request that fails for good is "wedged" and blocks the ones behind it so order never breaks: [send_queue/mod.rs L15-L31](https://github.com/matrix-org/matrix-rust-sdk/blob/de37014a3e875abd6b018146be77eef131dd74e3/crates/matrix-sdk/src/send_queue/mod.rs#L15-L31) [lead].
3. **The id is fixed before the first attempt.** Matrix sends with the transaction id created at enqueue: [send_queue/mod.rs L1223-L1225](https://github.com/matrix-org/matrix-rust-sdk/blob/de37014a3e875abd6b018146be77eef131dd74e3/crates/matrix-sdk/src/send_queue/mod.rs#L1223-L1225) [lead]. Umbra already does this (the wire id survives a reconnect; mutant M10).
4. **Ack after the durable commit.**
   - Signal reads envelopes in batches of 30, processes a batch in one DB transaction, then acks: [IncomingMessageObserver.kt L552, L634-L641](https://github.com/signalapp/Signal-Android/blob/a012ce59ad3838d4fa90c0e899cf4c59774abb6f/app/src/main/java/org/thoughtcrime/securesms/messages/IncomingMessageObserver.kt#L552) [lead].
   - SimpleX chat acks after its handler ran, and does not ack a message whose store failed on a busy database: [Subscriber.hs L1849-L1867](https://github.com/simplex-chat/simplex-chat/blob/8ffd10cff6eafc0250d72a20c04ea4ef1b059312/src/Simplex/Chat/Library/Subscriber.hs#L1849-L1867) [lead].
   - Umbra's variant: the durable commit before the ack is the CIPHERTEXT journal row, not the plaintext.
5. **Redelivery is expected and detected by id.** SimpleX router `msgId`: [simplex-messaging.md L1303](https://github.com/simplex-chat/simplexmq/blob/81da81c90c2c6889937968bcce7d90b324b7d2f8/protocol/simplex-messaging.md#L1303) [lead].
6. **A core without IO.** `matrix-sdk-crypto` is a state machine with no network: inputs are pushed in, requests to send are pulled out [map, unchecked: `crates/matrix-sdk-crypto/README.md`]. SimpleX splits "agent" (queues, ratchet, ids, retries) from "chat" (message meaning); the lower layer never acks by itself [map, unchecked].
7. **Splitting a `ChangeNotifier`.** `notifyListeners` is synchronous, in registration order, survives a listener that throws or removes itself [lead, local SDK 3.44.6]. `provider` coalesces several notifications before a frame into one rebuild per dependent widget [map, unchecked]. On Flutter's main branch `ChangeNotifier` now comes from `package:listen` ([foundation.dart L14](https://github.com/flutter/flutter/blob/master/packages/flutter/lib/foundation.dart#L14)) [lead]: a Flutter upgrade during the program needs its own check.

What transfers, in the lead's judgement:
- "The row is the work item" fits Umbra's kept unsent copy (`boxunsent`) and waiting rows: a send module can be a worker over persisted rows. It does NOT license automatic resend (decision 104); the worker still acts only on the triggers the decisions allow.
- "One serial lane per relationship" is what the pump does for waiting rows only; two ordinary sends to one friend have no ordering guard today [map, `locks.md` Q2].
- "Upper layer acks after its own commit" is the seam SimpleX chose; Umbra's `BoxInbox` already has that shape (journal, ack, then offer to a consumer that answers finished or not).
- An IO-free core is the cheapest way to get modules "built and tested without `MessagingProvider`": inputs in, decisions out, a thin shell does socket and storage.

## 7. Not verified

- Every interleaving marked [INFERENCE] in the flow maps: none was run.
- The six defect candidates: none driven on a device; none has a failing test yet.
- Maps without a verification pass: `wiring.md`, `notify.md`, `surface.md`, most of `external-research.md`.
- Mutants: 18 only; no mutant in media send, first contact, sibling flows, notification counts.
- Coverage on the web build: the 3 `*_web.dart` files in `services/box` (378 lines) are loaded by no VM test.
- Android and iOS behaviour of anything above.

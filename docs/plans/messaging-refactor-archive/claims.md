# Claim verdicts (lead, session 1, 2026-12-15, master `20abf630`, 0.2.128)

Every row below was checked by the LEAD with a command or a read in this session. "Scout" rows the lead did not open are listed at the end as NOT verified by the lead. Paths are relative to the repo root; `MP` = `frontend/lib/providers/messaging_provider.dart`, `M/` = `frontend/lib/providers/messaging/`, `S/` = `frontend/lib/services/box/`, `B/` = `backend/src/box/`, `CP` = `frontend/lib/providers/connection_provider.dart`.

## The owner's five claims

| # | Claim | Verdict | Proof |
|---|---|---|---|
| 1a | `MessagingProvider` is ~11,000 lines in 27 files, one class cut into pieces with `part of` | TRUE, and larger: 11,808 lines = `MP` 1,227 + 26 part files 10,581 | `wc -l`; `rg -c "^part '" MP` = 26; class has no constructor (`MP:152` is the only declaration line, `rg "MessagingProvider\("` = 0 hits in the file) |
| 1b | `services/box/` has 38 files / ~9,400 lines | TRUE: 38 files, 9,389 lines | `wc -l` (lead-notes, measured this session) |
| 1c | The 11-24 cleanup cut `messaging_provider.box.dart` (2,852) into part files | TRUE. 2,852 at the audit (`docs/plans/2026-11-23-cleanup-audit.md:76,197`); 2,890 → 431 + six `box_*` part files in batch 4b, release 0.2.102 (`:81`) | read of the audit |
| 2 | One global box connection; `ack`, `subscribe`, `deleteQueue` are signed over the socket id | TRUE, and it is FIVE verbs, not three: `createQueue`, `subscribe`, `ack`, `deleteQueue`, `registerNotifier` (step 2). `send` is unsigned | client: one resubscribe map `S/box_client.dart:222`, one socket `:224`, one hold flag `:237`, the signature is over `(verb, sockId, fields)` `:543`. Backend `B/box.gateway.ts`: `createQueue` `:91/:101`, `subscribe` `:163/:175`, `ack` `:200/:209`, `deleteQueue` `:229/:236`, `registerNotifier` `:255/:280`, `send` `:129` (no signature) |
| 3 | The box sits on top of the account system (`setRequestQueue` goes over the account socket) | PARTLY. TRUE for orchestration: the request-queue publish and the sibling-queue lookup go over the ACCOUNT socket (`S/box_session_queues.dart:98`, `S/box_sibling_swap.dart:131` → `backend/src/chat/chat.gateway.ts:545,561` → `chat-search.service.ts:249`), and `ConnectionProvider` builds and wires the box (`CP:527-614`). FALSE for the server side: `backend/src/box` imports nothing from the account code (only `../common/client-ip`, `../common/socket-cors`; `rg "^import .* from '\.\./" backend/src/box`) | reads + `rg` |
| 4 | A send to a dead queue answers `{ok:true}` and drops silently; reliability = re-send on next connect | FIRST HALF TRUE (and BY DESIGN: decisions 167/168, no oracle). `B/box.service.ts` ~245-254: no queue row → `dropped` (or `over_ceiling` at the global ceiling); `B/box.gateway.ts` ~139-149 answers `{ok:true}`; the client maps it to `BoxSendOutcome.taken` (`S/box_session.dart` ~489). SECOND HALF: true for ONE of the three flows named (sibling swap); partly for the friend handoff (a device that answered ok waits 24 h); NOT true for first contact (sent once by a tap, never re-sent) | backend + client read by the lead; the three-flow split is TopologyFlows' (file `flows-topology.md`, with a verification pass), lead did not re-open those three flows |
| 5a | `traps.md` has 728 lines | TRUE | `wc -l docs/agents/traps.md` = 728 |
| 5b | Two other agents hit 30 violations on a much smaller change | NOT PROVABLE from the repo: no tracked file records that number (`rg -i violation` over `docs/plans`, `docs/agents`, the December summaries = 0 relevant hits). Nearest tracked evidence: the 12-14 connection-split plan's first draft "was written without reading the client and is wrong in five places" (`docs/plans/2026-12-14-box-connection-split.md:5,27`) | `rg` |

## Scout claims the lead re-opened in code (all hold unless marked)

| Claim | Source | Lead verdict | Where |
|---|---|---|---|
| `messages` hands out the live internal list | NotifyMap | TRUE | `MP:692` `List<MessageModel> get messages => _messages;` |
| The provider reaches the box through 7 public nullable fields | WiringMap | TRUE | `MP:497,502,508,514,519,545,551`; four of them are the SAME `BoxSession` object under four interface types (`CP:601-605`) |
| `ConnectionProvider` wires box → messaging with closures on public mutable fields | WiringMap, SurfaceMap | TRUE: 17 assignments into `BoxSession` | `CP:560-600` (read whole) |
| Three hand-written reset lists (`onConnect` fresh, `onConnect` reconnect, `clearAll`) | FieldsMap | TRUE | `MP:1044-1113`, `MP:1128-1180` (read whole) |
| `clearAll` deletes persisted data (`clearBoxUnsent`) | FieldsMap | TRUE, by decision 104, and only when a user id is set (a cold start has none) | `MP:1161-1164`; callers `CP:364` (connect as a different user) and `connection/connection_provider.box.dart:160` (`_releaseAccountState`) |
| A fresh connect runs `clearAll` then `onConnect(false)`: two notifies, the box session epoch moves twice | FieldsMap, NotifyMap | TRUE | `CP:361-365`, `CP:375`; `MP:1082`, `MP:1148`, `MP:1115`, `MP:1179` |
| `onConnect(true)` clears `_emittedSendTempIds` while a send may be running | OutboundFlows | TRUE (the line exists; the race is not reproduced) | `MP:1103` |
| `_boxInFlight` is never cleared, by any reset | OutboundFlows | TRUE: 3 `add` + 3 `remove`, no `clear` in the library | `M/box_media_send.dart:55,147`, `M/box_pump.dart:311,358`, `M/box_send.dart:305,495`; `_clearPumpState` `MP:284-294` does not name it |
| Receive order is journal → ack → queue the read | InboundFlows | TRUE | `S/box_inbox.dart:269` (`journalDelivery`), `:288` (`_ack`), `:291` (`_queueRead`) |
| A frame whose record already exists is finished at once, with no post-store work | InboundFlows | TRUE for the early return; the consequence (no delivered receipt, no unread count) is the scout's inference | `M/box.dart:140` |
| The kept copy of a TEXT WITH A LINK is written after the link-preview network calls | OutboundFlows | TRUE | `M/send.dart:827,835,838` (awaits) then `:879` (`_keepBoxUnsent`) |
| A normal-queue frame can trigger a device-list lookup | InboundFlows | TRUE, and the code names it as a known leftover ("a named residual of E50f") | `M/decrypt.dart:87-93` |
| A dead FRIEND queue is not handled by the lost-queue listener | TopologyFlows | TRUE for the listener (it clears only the request queue and the self-queue; it is the only listener). Whether another path replaces a dead friend queue: NOT checked by the lead | `S/box_session_queues.dart:85-89`, `S/box_session_connection.dart:162` |
| `ConversationsScreen` removes a listener it never adds | NotifyMap | TRUE: 2 hits only (the method and the `removeListener`) | `frontend/lib/screens/conversations_screen.dart:224,362` |
| A box service imports a provider file | WiringMap | TRUE (one edge) | `S/box_client.dart:13` → `providers/chat_reconnect_manager.dart` |
| The catch-up stamp `e2e_<uid>_boxsync_v1` is taken out of SharedPreferences on Android | lead + KeysWireMap, independently | TRUE in code, NOT driven on a device. Timing is an inference | `S/box_catch_up.dart:354-385`; `frontend/lib/services/encryption/native_content_store.dart` ~252-272, ~488-507 |

## Not verified by the lead (do not build a plan step on these before re-opening them)

- `wiring.md`, `notify.md`, `external-research.md`: written by a low-tier model (sonnet-5-5:low) with NO verification pass. The rows above are the only ones re-opened. `external-research.md` (other projects' code) is wholly unverified: no source was re-opened.
- `surface.md` (fable, medium, no verification pass): the per-member caller table (125 members) was not re-checked; only the wiring facts above.
- `fields.md`: the 94-field table and its categories; only the reset lists were re-read.
- `flows-outbound.md`, `flows-inbound.md`, `flows-topology.md`: each has its own verification pass and its own `## Not verified` list; the lead re-opened only the rows above.
- `keys-wire.md`: the 34 persisted names and 71 wire rows; the lead re-opened only the catch-up stamp.
- Every interleaving marked [INFERENCE] in the flow files: none was run.
- Test reality (coverage per file, mutation sampling): NOT started. No number about test strength exists yet.

## External research spot check (lead, session 2, 2026-12-15)

`external-research.md` was written by a low-tier model with no verification pass, so the lead fetched the cited files at the pinned commits (`raw.githubusercontent.com`) and compared the cited lines. 9 claims checked, 9 hold exactly at the cited lines:

| Claim | Source checked | Result |
|---|---|---|
| A1.2 Signal's send job serializes only the message row id | `IndividualSendJobV2.kt` L134 at `a012ce59` | holds |
| A1.3 a retry of an already-sent row returns success ("Message was already sent. Ignoring.") | same file L174-L176 | holds |
| A1.4 one queue key per recipient, unlimited attempts, 1 day lifespan | same file L123-L130 | holds |
| A1.5 "All jobs within the same queue are run in a serialized fashion -- one after the other, in order of insertion." | `jobmanager/Job.java` L501-L504 | holds (the next sentence adds: an earlier job's failure does not block later jobs in the queue) |
| A1.6 envelopes are read in batches of 30 and processed in one DB transaction, ack after | `IncomingMessageObserver.kt` L552, L634-L641, L680, L737-L739 | holds |
| A3.2 Matrix: per-room send queue, a "wedged" request blocks the ones after it | `crates/matrix-sdk/src/send_queue/mod.rs` L15-L31 at `de37014a` | holds |
| A3.3 the queue sends with the transaction id fixed at enqueue | same file L1223-L1225 | holds |
| A2.3 SimpleX router `msgId` is for detecting redelivery | `protocol/simplex-messaging.md` L1303 at `81da81c9` | holds |
| A2.6 SimpleX chat acks after its handler; a DB-busy error with `showCritical` does NOT ack | `Subscriber.hs` L1849-L1867 at `8ffd10cf` | holds |
| B.10 on Flutter HEAD `ChangeNotifier` is re-exported from `package:listen` | `packages/flutter/lib/foundation.dart` L14 (master) | holds |
| B.1-B.4 `notifyListeners` is synchronous, in registration order, survives a listener that throws or removes itself | LOCAL SDK (3.44.6 = the pinned tag) `change_notifier.dart:413-487` | holds; note `:414` asserts not-disposed in debug builds only |

Verdict: the external research can be used; anything not in this table is still "checked by its author only".

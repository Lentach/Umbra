# Seam B (sending), IO-free core: `SendCore` + `OutboundSender` shell

Final design, replacing my two earlier replies; nothing was written or run. Every `file:line` was opened unless marked [map]. `send`/`pump`/`bsend`/`bmedia`/`bact`/`rows`/`act`/`rcpt`/`resend` = part files under `providers/messaging/`.

## 1. Interface
```dart
// lib/messaging/send/send_core.dart — no Future, Timer, DateTime.now, Flutter import, or `part of`.
final class SendCore {
  SendCore();                                   // no dependencies: time and facts arrive inside inputs
  SendStep handle(SendInput input);             // push: mutate the ledger, return ordered effects + a verdict
  int nextSendNumber();                         // ++_boxSendSeq (send:855)
  String wireIdFor(String tempId, int nowMicros);          // send:729-738
  bool refusedForIdentity(String? tempId);      // MP:218
  bool isInFlight(String t); bool isKept(String t); bool isPumpOwned(String t); // rows:225, pump:418, send:902
  bool lineBusyInRam(int own, int friend, int conv);       // sync half of pump:394-398
  Map<String, int> get sentSeq;                 // read-only view for the re-send pick (resend:165)
  SendStep reset(SendReset kind, {int? signedInUser});     // the ONE reset table
}
enum SendReset { freshConnect, reconnect, signOut, disconnect, dispose }
enum SendVerdict { proceed, stop, hold, never, startPump }
typedef SendStep = ({List<SendEffect> effects, SendVerdict verdict});
// lib/messaging/send/outbound_sender.dart — the shell: owns every await.
final class OutboundSender {
  OutboundSender({required SendCore core, required UnsentStore unsent, required SendRows rows,
      required SendTransport transport, required SendSession session, required SendNeighbours neighbours,
      required SendTimers timers, required LinkPreviews previews, required SendLog log});
  Future<bool> send(SendRequest r);             // _encryptAndSend (send:745)
  Future<bool> sendMedia(MediaSendRequest r);   // _sendMediaOverBox (bmedia:40)
  Future<void> retry(String tempId);            // retryFailedMessage (send:561)
  void kick(int friend, {int? addressChangedDevice}); void kickAll();   // pump:75, pump:94
  bool deleteUnsent(String tempId);             // the guard half of act:44-50
  void reset(SendReset kind);                   // core.reset, then runs its effects inline
}
```

Ports, all constructor-injected; none may be backed by `MessagingProvider` in the finished module:
- **`UnsentStore`**: adapter wraps `EncryptionProvider` (`saveBoxUnsent`, `setBoxUnsentWaiting`, `boxUnsentWaiting`, `dropBoxUnsent`, `clearBoxUnsent`, `recordExists`, `localMessageRecords`, record write).
- **`SendRows`** (timeline seam): `rowOf`, `showSent`, `removeUnsent`, `isDeleted(id)` (`resend:172`), `notifyChanged`; `markFailed` always notifies (`send:1005`); `setRow` and `setMedia` notify only when the row exists (`pump:484-492`, `bmedia:240-252`).
- **`SendTransport`**: `route`, `seal`, `deliver`, `nextLocalId`, `addressesFor`, `permit`, `uploadMedia`. A `FramePipeline` class that owns `_boxPaused`.
- **`SendSession`**: `currentUserId`, `isE2EReady`, `isDisposed`, `friendOf(conv)`, `conversationOf(friend)`, `contactStateOf(friend)` (`pump:233`).
- **`SendNeighbours`**: `attemptOwedDelivered(peer)` (`rcpt:184`), `flushOwedDelivered(peer)` (`rcpt:129`), `sendChatTimer(friend)` (`pump:191`). These reach code that stays on the facade until receipts and the chat timer move.
- **`SendTimers`**: arm and cancel by key.
Neither class exposes anything to listeners: every UI notification goes out through `SendRows`, so the facade's notifier stays the only one.

**Inputs** (sealed `SendInput`; each is one synchronous segment between two of today's awaits):

| Input | Today's code |
|---|---|
| `AttemptRequested(tempId, e2eReady)` | `send:773-796` |
| `CopyKept(tempId, owner, current)` | `rows:145-146` |
| `HoldRequested(tempId)`, `HoldMarked(tempId, friend, toEnd, rowConv, now)`, `HoldSettled(tempId, own, current)` | `pump:413-415`, `:417-440`, `:442-444` |
| `NoRoute(tempId, quoteUnnameable)`, `AttemptThrew(tempId, identityMismatch, timeout)` | `send:943-947`, `:949-967` |
| `BoxSendEntered` / `BoxSendLeft(tempId)` | `bsend:305/495`, `bmedia:55/147` |
| `PeersAllPaused(tempId)`, `SealFailed(tempId, kind)`, `NoLocalId(tempId)`, `FramesHanded(tempId)` | `bsend:670-675`, `:340-358`, `:368-373` |
| `Delivered(tempId, wire, seq, peerTaken, owedPeers, owedSiblings, sameAccount)` | `bsend:399-424` |
| `RecordProven(tempId, proven)` | `bsend:470-479` |
| `UserRetried(tempId, rowFacts, gateClosed, hasBody)` | `send:561-582`, `pump:452-471` |
| `RetrySlotFired(rowFacts)` | `send:1032-1038` |
| `RowDeleted(tempId, rowFailed)` | `act:44-50` |
| `Kicked(own, friend, device?)` | `pump:75-88` |
| `PumpPassStarting` / `PumpPassEnded` / `PumpExited(own, friend)` | `pump:117-132` |
| `WaitersRead(own, friend, records, friendOf)`, `ResendTaken(friend)`, `ResendNotNow(friend, since)` | `pump:196-229`, `:165`, `resend:181` |
| `WaiterClaimRequested(tempId)`, `WaiterEnded(tempId, ok, live)` | `pump:351-364`, `:296-311` |
| `RestoredFromCopy(tempId, wire)`, `CopySuperseded(tempId)` | `rows:212-214`, `rows:46-53` |
| `FriendshipEnded(friend, convs)`, `TimerRefused(own, friend)` | `pump:512-534`, `first_contact_friend.dart:32-35` |
| `Owed(key, seq, …)`, `LadderFired(key, now, current)`, `LadderPassEnded(key, seq, taken)`, `BoxReady` | `bact:392-433`, `bact:303-331` |

**Effects** (sealed `SendEffect`):
- Synchronous, run inline by a plain `for` loop: `MarkRowFailed`, `SetRow(status, waiting)`, `Notify`, `RemoveRow`, `StartPump(own, friend)`, `KickPump(friend)`, `AttemptOwedDelivered(peer)`, `FlushOwedReceipts(peer)`, `ArmRetrySlot(tempId, 4s)`, `CancelRetrySlot`, `ArmLadder(key, delay)`, `CancelLadder(key)`, `Log`, `Diag`.
- Asynchronous, awaited by the shell at today's source positions: `PersistUnsent`, `PersistWaiting(waiting, queuedAt)`, `DropUnsent`, `ClearUnsentCopies(uid)`, `SealAndSend(plan)`.

**Can the shell keep today's exact await order? Yes, under four rules.**
1. No generic effect interpreter: awaiting a synchronous effect adds a microtask hop. The shell keeps today's `async` skeleton; only guard logic moves.
2. Awaits that happen today when nothing is done stay: `await _keepBoxUnsent` on the owner early-return (`send:878-879`, `rows:145`); `await enc?.setBoxUnsentWaiting` on a null provider (`pump:299`, `:419`).
3. Short-circuits stay: `_pumpOwned.contains` skips the `_friendQueueBusy` await (`send:902-903`, `bmedia:80-81`); `_retryJoinsLine` stays synchronous (`pump:452`); the sync prefix of `_runPump` runs inside `kick` (`pump:88`).
4. No ledger write follows a notify effect inside one `handle` call. A hold is therefore three inputs: today two notifications fire before `_ramWaiting` is written (`pump:414-434`).

## 2. Usage
- **Facade.** `sendMessage` and `sendPing` keep building the optimistic row and notifying (`send:65-69`, `:103-105`), then call `_sender.send`. `kickSendPumps` stays as a forward: the facade safety tests need it, and a source-regex test pins the text `messaging.kickSendPumps` (`test/providers/connection_provider_labelled_wiring_test.dart:18,26`). `onConnect` and `clearAll` call `_sender.reset(kind)` where the send fields are cleared today (`MP:1058`, `:1103`, `:1153`).
- **Rest of the library.** Seven `kickSendPump` sites outside the send files (`box.dart:211,464,489,514,527`, `box_friend_read.dart:353`, `first_contact_accept.dart:264`) call `_sender.kick`. The actions code calls `core.handle(Owed(...))` instead of `_oweBoxFrames` (`bact:392`). Row restore reads `core.isInFlight` (`rows:225`).
- **UI.** `failed_send_retry.dart:59` and `:153` read `SendCore` and `OutboundSender` from `provider`. `sendWaitReason` (`pump:51`) reads only calm holds and goes with their owner.
- **Test without `MessagingProvider`:**
```dart
test('a reconnect clears the latch but never the in-flight mark', () {
  final core = SendCore();
  core.handle(const AttemptRequested('t1', e2eReady: true));
  core.handle(const BoxSendEntered('t1'));
  core.reset(SendReset.reconnect);
  expect(core.handle(const AttemptRequested('t1', e2eReady: true)).verdict, SendVerdict.proceed);
  expect(core.handle(const WaiterClaimRequested('t1')).verdict, SendVerdict.stop); // still in flight
});
```
Shell tests build `OutboundSender` with recording fakes of the ports and assert the order of the port-call log.

## 3. State it owns
**Into `SendCore`, from `messaging_provider.dart`:**
- `_emittedSendTempIds` `:203`, `_identityRefusedSendTempIds` `:214`
- `_pumping` `:244`, `_pumpAgain` `:245`, `_pumpOwned` `:248`
- `_ramWaiting` `:253`, `_sendNeverGoes` `:257`, `_timerOwed` `:261`, `_userDeletedTempIds` `:266`
- `_boxResendDue` `:275`, `_boxSendSeq` `:281`, `_boxSentSeq` `:282`
- `_sendTokenByTempId` `:302`, `_boxTempIds` `:308`, `_boxInFlight` `:312`, `_boxUnsentTempIds` `:317`, `_delayedRetryTempId` `:188`
- `_boxActionRetries` `:593` (minus `Timer` and JSON), `_boxActionSends` `:597`, `_boxActionSendSeq` `:598`; `_clearPumpState` `:284-294` is deleted.

**Into the shell:** `_delayedRetryTimer` `:187`, the ladder's `Timer` handles and payloads (`bact:106-112`), `_boxMediaBodies` `:583`. **Into `FramePipeline`:** `_boxPaused` `:602`.
**Stays, and why:**
- `_messages`: the row's `failed` status is the fifth guard (`send:565`, `:586`, `:1048`) and belongs to the timeline. The core gets it as `rowFacts`, read by the shell in the same synchronous step.
- `_calmHolds` (`box_friend_read.dart:460`), `_boxLists` `:338`, `_deletedMessageIds` (`resend:172`): reached through ports; all have non-send users.
- `_boxOwedDue` and its timer: receipts.

**Reset table** (replaces three hand-written lists for this state):
- `freshConnect`: latch, identity verdicts, `_ramWaiting`, `_sendNeverGoes`, tokens, `_boxTempIds`, `_boxUnsentTempIds`, held bodies, retry slot (`MP:1058-1067`, `:1086`).
- `reconnect`: latch, identity verdicts, tokens not in `_boxTempIds`, retry slot (`MP:1103-1111`).
- `signOut`: all of `freshConnect`, the nine pump fields, `ClearUnsentCopies` (`MP:1161-1164`), the ladder (`MP:1153-1173`).
- `disconnect`: retry slot (`MP:1119`). `dispose`: retry slot and ladder (`MP:1216`, `:1219`).
- No kind clears `_boxInFlight`, `_boxSendSeq` or `_boxActionSendSeq`, as today.

## 4. What it hides
- Which of the five guards is read where, and that each has a different reset rule.
- The single-flight pump flags and the "kicked while running" rerun.
- Waiting order (`qa ?? at`, then the tempId counter, `pump:222-229`) and the re-send mark per device (`resend:127-132`).
- Wire-id minting and which ids survive a reconnect (`MP:1107-1109`).
- The ladder delays and the 30-day give-up (`bact:67-76`); the latch release inside each of the 25 `_markMessageFailed` calls (`send:998`).
- `_boxInFlight` is a set, not a count: a pump-claimed row leaves it at `bsend:495`, before the pump's own `finally` (`pump:310-311`). The core keeps that.

## 5. Migration
**Prerequisites.** The facade safety tests do not exist yet (no such test file found) and must land first. `SendRows`, `permit` and `SendNeighbours` need non-facade owners; until then the shell does not count as a module. `SendCore` counts from B1: it has no ports.

| PR | Content | Public members that stop forwarding |
|---|---|---|
| B1 | Core: all ledger fields and `reset` | `sendRefusedForIdentity` (`MP:218`), `markSendRefusedForIdentityForTest` (`MP:231`) |
| B2 | `FramePipeline` (route, seal, deliver, `_boxPaused`) | none: see the conflict below |
| B3 | The whole shell: attempt, pump, retry, media, re-send, ladder timers | `retryFailedMessage` (`send:561`), `kickSendPump` (`CP:515`, `:673`), `encryptAndSendForTest` (`send:972`), `retrySendInPlaceForTest` (`send:1042`) |
| B4 | Tests only: core table tests, including resets | none (not a structural PR) |

**Two conflicts with the contract.**
- B3 cannot be cut smaller. The async code is one call cycle: attempt → hold (`send:904`); pump → attempt and retry (`pump:273`, `:335`); retry → media (`send:603`); media → hold and attempt (`bmedia:83`, `:264`). A piece moved alone needs a port back to the facade.
- B2 moves no public member, so it breaks "the count falls in every PR". Fold it into B3 or get an owner exception.
**The three steps of B1, and where they strain the rule.**
1. Add the `SendCore` interface and a `_LegacySendCore` part file whose `handle` works on the facade's old fields; call sites become `_run(_core.handle(x))`. This is an extraction, not a pass-through adapter: the fields are used inline in nine part files with no callable boundary. Its safety net is the existing suite plus the facade safety tests.
2. Table tests on `handle` through the legacy adapter, each red under a recorded mutant. Reset mutants M09 and M17 (survivors today, research §4) get a killing test here.
3. `SendCore` owns the fields; the adapter is deleted; `setUp` changes to `SendCore()`.
**Tests and fakes.**
- `_Messaging` overrides `clearAll` and `onConnect` (`connection_provider_lifecycle_test.dart:147,153`): `reset` stays inside those facade methods, never called by `ConnectionProvider`.
- `_ThrowingVideoMessaging` overrides `notifyListeners` (`chat_input_bar_attachment_test.dart:226`, a composer test): the `SendRows` adapter must call the facade's virtual `notifyListeners`.
- The other two fakes override no send member (`connection_provider_box_test.dart:116`, `chat_detail_header_status_test.dart:35-39`).
- `BoxSendHarness` fakes (`test/support/box_send_harness.dart:46,244`) are wrapped by the port adapters in `setUp`, so call logs stay identical.
- Six test files use the three `ForTest` seams (11 uses); they are edited under the mutant ledger.

## 6. Risks

| Risk on a device | Test that catches it |
|---|---|
| **Re-entrancy.** A core that finishes all writes before the shell runs the notifies shows a re-entrant listener a different ledger than today (rule 4). | A listener that calls `retry` and snapshots the core at each notification of hold, fail and claim |
| **Extra hop.** A helper that awaits a sync effect, or drops an `await null` (rule 2), reorders image and caption. | The existing "image emits before caption" test; a port-log test with two interleaved sends |
| **Leaked single-flight.** The shell misses `BoxSendLeft` or `PumpExited` on a throw. No reset clears `_boxInFlight`: the row is never claimed again and is restored as `sending` (`rows:225`). | Each port throws in turn; afterwards `isInFlight` is false and a second kick starts the pump |
| **"Fixing" the set.** Counting `_boxInFlight` entries changes what a chat reopen shows during `pump:299` (lock map S1). No test pins this window today [map]. | A pump-sent row, chat reopened while `setBoxUnsentWaiting` is pending |
| **Notify count.** `MarkRowFailed` notifies with no row (`send:1005`); `SetRow` does not (`pump:485`); the slot timer notifies unconditionally (`send:1037`). | Facade notification-count tests per flow, including a row that left `_messages` |
| **Crash window.** `DropUnsent` before the proof read (`bsend:470-474`), or `PersistUnsent` after the route. | Port-log order test; mutant M16 |
| **Reset order.** `signOut` moves two timer cancels about 15 lines earlier in `clearAll`. Not observable: `MP:1153-1173` is synchronous with no notify, and `_boxLists.reset()` only clears maps and a timer (`services/box/box_device_list_refresh.dart:79-85`). | A `clearAll` port-log test written in step 2 against the old code |
| **Ladder identity.** `identical(retry)` (`bact:322`) becomes a `seq` comparison; a superseded pass must still not reschedule. No new deadlock: the core takes no lock. | A supersede that lands during a pass leaves no timer armed |

## 7. Trade-offs
**Gains.** Guards and resets become table-testable in microseconds and the surviving reset mutants die; one reset table replaces three lists; reconnect-under-a-running-send (`MP:1103`) becomes a visible table row.
**Costs.**
- The shell is not thin: it keeps about the same `async` functions, because the await positions are the behaviour.
- About 30 input types mirror today's control flow one-to-one: a transcription of the interleaving, not a cleaner model of a send.
- "Check the row, then flip it" spans core and timeline and is atomic only by convention; the queue's truth is the persisted `q` records, so the pump core decides on data it is handed.
- Step 1 of B1 is larger than the rule intends, B3 is one large PR, and the shell has seven ports.

**Do not choose this design if:**
- the timeline, calm-hold and receipt seams will not provide their ports early (the shell then depends on the facade for most of the program);
- the owner wants small first steps and a falling count in every PR;
- the aim is a durable outbox with one persisted per-message state: this design freezes the five-guard shape.
**What I would prefer.** A deep `OutboundSender` with a private `SendLedger`: the same fields and single `reset`, but ordinary methods and no effect algebra, so guard and action stay adjacent in one `async` function. Only the reset table and the waiting order are worth a pure function. The effect algebra earns its cost later, in a behavioural phase that replaces the guards with a persisted per-message state machine.
# Seam B (sending), LAYERED: `FrameSender` under `ActionSender`, `SignalSender`, `MessageSendQueue`

All four per-message guards live in `MessageSendQueue`; the lower layer holds device-level state only, and `_claimWaiter` stays one synchronous function. The queue cannot count as a module until three things outside this seam exist (section 5, PR4). Shorthand for the `M/…` parts: `bsend`, `pump`, `send`, `bact`, `rcpt`, `resend`, `bmedia`, `rows` (`box_local_rows`), `act` (`actions`), `bfr` (`box_friend_read`). I opened every cited line unless it is marked [map].

## 1. Interface

```dart
// services/send/send_ports.dart: imports no module.
enum SendReset { freshConnect, reconnect, disconnect, signOut, dispose }
abstract interface class OwedFrames {    // implemented by ActionSender (the ladder); mints ++seq inside (bsend:416)
  void oweMessage(String key, {required int peer, required String json, required String copyJson,
      required Set<int> peerDevices, required Set<int> siblings});
}
abstract interface class OwedReceipts {  // implemented by SignalSender
  Future<void> flushOwed({int? onlyPeer, bool includeWaiting = false});   // rcpt:129
  void forgetPeer(int friend);                                            // pump:520-522
}
abstract interface class OwedChatTimer { // NOT mine: the chat-timer owner implements it (section 5)
  Iterable<int> owedFriends(int own); Future<void> sendOwed(int own, int friend);  // pump:108, 185-192
}
// services/send/frame_sender.dart: LOWER. No tempId, no MessageModel, no rows, no notifier.
typedef BoxRoute = ({BoxOutbox outbox, List<ContactOutbound> targets, List<ContactOutbound> siblings,
    int conversationId, SenderListInfo senderListInfo, List<int>? addressed});      // bsend:146-165
enum SealFailure { noSession, tooLong, calmHeld }                                    // bsend:35
typedef Sealed = ({List<(ContactOutbound, Uint8List)> frames, SealFailure? failure,
    Map<String, Object> detail, FriendPermit? permit});
final class FrameSender {
  FrameSender({required AccountScope account, required SealingPort sealing, required ChatDirectory chats,
      required FriendHolds holds, required RelayVouch relay, BoxDevicePause? pause});
  BoxOutbox? outbox;                               // slot, set by whoever builds BoxSession (CP:602)
  Future<BoxRoute?> route(int peer, Map<int, ContactOutbound> addresses, {bool peerOnly = false});
  FriendPermit? permitFor(int friend, {Iterable<ContactOutbound> to, bool goodbye});  // bfr:453-469, sync
  Future<Sealed> seal(BoxRoute r, {required int peer, required String json, required String copyJson});
  Future<List<BoxSendOutcome>> deliver(BoxRoute r, int peer, List<(ContactOutbound, Uint8List)> frames,
      {required int peerFrames, required bool message, FriendPermit? permit});
  Future<BoxSendOutcome> deliverOne(BoxOutbox o, (ContactOutbound, Uint8List) f, {BoxSendMode? mode, FriendPermit? permit});
  void noteAnswers(...); void noteAnswer(int user, int device, BoxSendOutcome a);     // bsend:630-663
  Future<bool> sessionUsable(int user, int device);                                   // bsend:223-229
  bool isPaused(int user, int device); bool admit(int user, int device); bool resume(int user, int device);
  Future<void>? listReadyFor(int user); void refreshLists(); void invalidateList(int user);
  void onListsReady(void Function(int user) l); void onOwnListVerified(void Function() l); // run in registration order
  void reset(SendReset kind);
}
// services/send/action_sender.dart: UPPER. Depends on FrameSender only.
final class ActionSender implements OwedFrames {
  ActionSender({required FrameSender frames, required AccountScope account, required ChatDirectory chats});
  Future<bool> send(int conversationId, String type, WireKey target, {required DateTime sentAt,
      String? emoji, bool? on, String content = ''});                                 // bact:173-299
  void retryOwedNow(); Stream<BoxActionFailure> get failures; void reportFailure(BoxActionFailure f); void reset(SendReset kind);
}
// services/send/signal_sender.dart: UPPER. Depends on FrameSender only.
final class SignalSender implements OwedReceipts {
  SignalSender({required FrameSender frames, required AccountScope account, required OwedReceiptStore store, Random? random});
  Future<bool> send(int peer, Map<String, dynamic> envelope, BoxSendMode mode);       // rcpt:362
  void owe(int peer, String wire); void onReadsIdle(); Future<void> dropOwed(int peer, List<String> wires); // rcpt:109, 51
  bool markReadReported(int peer, String wire); void unmarkReadReported(int peer, String wire);
  void typing(int peer, int conversationId); void recordingVoice(int peer, int conversationId, {required bool on}); // rcpt:304, 322
  void reset(SendReset kind);
}
// services/send/message_send_queue.dart: TOP. Depends on FrameSender and the three interfaces above.
final class MessageSendQueue {
  MessageSendQueue({required FrameSender frames, required OwedFrames owed, required OwedReceipts receipts,
      required OwedChatTimer chatTimer, required AccountScope account, required UnsentStore unsent,
      required SentRecords records, required OutboundRows rows, required ChatDirectory chats,
      required FriendStates friends, required LinkPreviews previews, required MediaUploads media});
  Future<bool> send(SendRequest r);                 // IS today's _encryptAndSend body (send:745)
  Future<bool> sendMedia(MediaSendRequest r); Future<void> retry(String tempId);      // bmedia:40, send:561
  void kick(int friend, {int? addressChangedDevice}); void kickAll();                 // pump:75, 94
  bool deleteUnsent(int messageId);                 // act:41-58, sync
  MessageModel? unsentRowOf(String tempId, Map<String, dynamic> kept, int conversationId);  // rows:198-248
  bool settleIfStored(String tempId, Set<String> sentWires);                          // rows:46-56, sync
  Future<void> endWaitingOfFriend(int friend, Iterable<int> conversationIds);         // pump:512
  bool refusedForIdentity(String? tempId); void reset(SendReset kind);                // MP:218
}
```

- **Ports over `EncryptionProvider`** are plain classes holding a nullable provider slot, so today's `enc == null` branches (`bsend:79`, `pump:98`, `send:773`) stay. They are `SealingPort` (lists, sessions, `encrypt`, `ensureSession`), `UnsentStore` (`boxunsent_v1`), `SentRecords` (save `bsend:465`, proof `bsend:470`, own-copy lookup `pump:367-370`), `OwedReceiptStore` (`boxowed_v1`).
- **`OutboundRows`** comes from the timeline seam; every method is synchronous. `rowOf(tempId)`; `setRow(tempId, status, waiting)` notifies only if the row exists (`pump:481-493`); `markFailed(tempId)` always notifies (`send:996-1006`); `showSent(model)` (`bsend:483-492`); `removeTemp(tempId, conversationId)` (`pump:380-387`); `notifyChanged()` (`send:1037`).
- **Listeners.** No module is a `ChangeNotifier`: every UI-visible change goes through `OutboundRows` into the one existing notifier. `ActionSender.failures` is today's side stream (`MP:587,606`).

## 2. Usage

- **Facade** holds `frames`, `actions`, `signals`, `sendQueue` as public final members (four accessors, no forwards). `sendMessage` builds the row, notifies (`send:69` [map]) and calls `sendQueue.send(...)` unawaited as today. `kickSendPumps` calls `sendQueue.kickAll()`.
- **Resets.** `clearAll` and `onConnect` call the four `reset(kind)` at the positions of today's lines, then the one `notifyListeners()` (`MP:1114`, `MP:1178`). `refreshBoxDeviceLists` stays a class member because a fake overrides it (`connection_provider_box_test.dart:116`): `frames.refreshLists(); actions.retryOwedNow();` then alive and catch-up (`MP:399-405`).
- **Lists-ready order.** The composition registers `onListsReady` listeners in the order of `MP:371-377`: read-receipt report and photo sync (facade), then `signals.flushOwed`, then `sendQueue.kickAll`.
- **Other parts** call `frames.sessionUsable / isPaused / admit / noteAnswer / deliver` where they use the private names today (`box_relay:136-166`, `box_alive:106-138`, `box_sync:60-91`, `profile:245-271`). `_mergeLocalBoxRows` (`rows:26`) stays timeline code and calls `settleIfStored` and `unsentRowOf`.
- **UI.** `failed_send_retry.dart:153` calls `messaging.sendQueue.retry(tempId)`, `:59` calls `sendQueue.refusedForIdentity`, `chat_detail_screen.dart:208` listens to `messaging.actions.failures`. `sendWaitReason` (`pump:51-58`) reads only the calm hold and does not move.
- **CP.** `CP:595` becomes `messaging.signals.onReadsIdle`; `CP:515,673` become `messaging.sendQueue.kick(peer)`. `CP:590,593` stay `messaging.kickSendPumps`: a regex pins them (`connection_provider_labelled_wiring_test.dart:18,26`).

```dart
test('pump claim: a row deleted after the pump read its record is never sealed', () async {
  final account = AccountScope()..userId = 1;
  final sealing = FakeSealing(devices: {2: [7]});                  // counts encrypt() calls
  final frames = FrameSender(account: account, sealing: sealing, chats: FakeChats({2: 10}),
      holds: FakeHolds(), relay: const NoRelay())..outbox = FakeOutbox(addresses: {2: {7: addr}});
  final unsent = FakeUnsentStore()..waiting['t1'] = waitingRecord(c: 10, w: 'w1');
  final rows = FakeRows()..add(failedWaitingRow('t1', conversationId: 10, id: -1));
  final q = MessageSendQueue(frames: frames, owed: NoOwed(), receipts: NoReceipts(), chatTimer: NoTimer(),
      account: account, unsent: unsent, records: FakeRecords(), rows: rows, chats: FakeChats({2: 10}),
      friends: AllFriends(), previews: NoPreviews(), media: NoMedia());
  unsent.onRead = () => q.deleteUnsent(-1);                         // delete lands between read and claim
  q.kick(2); await pumpEventQueue();
  expect(sealing.encrypts, 0); expect(unsent.dropped, contains('t1')); expect(rows.notifies, 1);
});
```

## 3. State it owns (fields leaving `messaging_provider.dart`)

| Module | Fields (`MP` line) | Guard kind |
|---|---|---|
| `FrameSender` | `_boxLists` (338), `_boxPaused` (602) | Device-level: pause and probe, list verified this connect |
| `ActionSender` | `_boxActionFailures` (587), `_boxActionRetries` (593), `_boxActionSends` (597), `_boxActionSendSeq` (598) | Per-key ladder: `retry.running` (`bact:303-322`), newest send wins (`bact:273-277`) |
| `SignalSender` | `boxOwedRandom`, `_boxOwedTimer` (623), `_boxOwedDue` (629), `_boxOwedFlushing` (632), `_boxOwedRerun` (636), `_boxReadReported` (642), `_boxTypingSentAt` (649), `_boxVoiceResends` (653) | Per-peer flush single-flight (`rcpt:144-145`), typing throttle (`rcpt:307-309`) |
| `MessageSendQueue` | `_delayedRetryTimer`, `_delayedRetryTempId` (187-188), `_emittedSendTempIds` (203), `_identityRefusedSendTempIds` (214), `_pumping`, `_pumpAgain` (244-245), `_pumpOwned` (248), `_ramWaiting` (253), `_sendNeverGoes` (257), `_userDeletedTempIds` (266), `_boxResendDue` (275), `_boxSendSeq`, `_boxSentSeq` (281-282), `_sendTokenByTempId` (302), `_boxTempIds` (308), `_boxInFlight` (312), `_boxUnsentTempIds` (317), `_boxMediaBodies` (583) | All four per-message guards, both pump flags, wire-id pin |

**How the one check in `_claimWaiter` survives.** The four sets sit in one private object, `_SendClaims`, inside `MessageSendQueue`. `_claimWaiter` (`pump:351-365`) moves verbatim: it reads `userDeleted`, `inFlight`, `emitted`, adds `pumpOwned` and `inFlight`, then calls `rows.setRow(sending, waiting: false)`. That port method is synchronous, so check, claim and status flip stay one step with no `await`. Every other reader of a guard is inside the same module: `send:786,902`, `bmedia:55,80`, `bsend:305,495`, `rows:46,225,229`, and `act:50` through `deleteUnsent`. `rg` finds no use of the four in `box_actions`, `box_receipts` or `box_resend`.

| `reset(kind)` | freshConnect | reconnect | signOut | disconnect / dispose |
|---|---|---|---|---|
| `FrameSender` | lists (1068) | lists (1110) | lists (1166), pause (1174) | dispose: both (1218, 1220) |
| `ActionSender` | nothing | nothing | drop ladder (1173) | dispose: drop ladder, close stream (1219, 1224) |
| `SignalSender` | voice resends (1053), owed timer, read-reported, typing (1070-1073) | voice resends (1098) | as fresh (1137, 1168-1171) | voice resends (1124); dispose also owed timer (1217) |
| `MessageSendQueue` | 1058-1067, 1087 | 1103-1104, `removeWhere` 1107-1109, 1111 | 1153-1165 with `clearBoxUnsent` (1161-1164), 1172 | delayed retry only (1119) |

`_boxInFlight` and `_boxSendSeq` are reset by nothing, as today; `_clearPumpState` (`MP:284-294`) is deleted. **Stays, and why:** `_messages` and the row status lock (timeline seam); `_calmHolds` and `_currentUserId` (read through `FriendHolds` and `AccountScope`); `_timerOwed` (261, written by `first_contact_friend.dart:34`, leaves with the chat-timer owner); `_boxVoiceTimers`, `_typingTimers`, `_boxSeenMarked` (inbound display); the read-receipt row scan (`rcpt:199-294`) and the optimistic action edits (`bact:820-1014`), which become timeline code calling `signals` and `actions`.

**Dependency direction and proof of no cycle.** Constructor edges only: `FrameSender` takes ports and no module; `ActionSender` and `SignalSender` take `FrameSender`; `MessageSendQueue` takes `FrameSender`, `OwedFrames` (the `ActionSender`), `OwedReceipts` (the `SignalSender`) and `OwedChatTimer`. The order `FrameSender` < {`ActionSender`, `SignalSender`} < `MessageSendQueue` is topological; every module field is `final` and set in the constructor, so a cycle would need a setter, and none takes a module. Today's code already has no reverse call: `box_actions`, `box_receipts` and `box_resend` contain no `kickSendPump`, `_holdForGate`, `_markMessageFailed`, `_encryptAndSend` or `_retryNow`. The forward edges are `bsend:411` and `pump:82` (receipts), `bsend:414` (ladder), `pump:191` (timer). The only upward runtime edge is the `onListsReady` event, where `FrameSender` holds `void Function(int)` values and no module type.

## 4. What it hides

- **`FrameSender`:** "verified this connect or throw" (`bsend:96-117`); coverage and `addressed` (`bsend:119-137`); probe spending versus `peerOnly` (`bsend:139-157`); permit before seal (`bsend:528`); all sessions checked before any encrypt (`bsend:546-554`); the `tooLong` discard (`bsend:566`); quiet/wake mode (`bact:84-85`); pause bookkeeping (`bsend:646-663`); session pre-build (`bsend:189-218`) and lookup policy (`MP:346-366`).
- **`ActionSender`:** key format (`bact:62`), delays and 30-day life (`bact:67-76`), supersede rule, owner check, re-seal of the same JSON.
- **`SignalSender`:** owed-delay batching, per-peer flush with rerun, typing and voice cadence.
- **`MessageSendQueue`:** the four guards and their reset rules; wire-id minting and reuse (`send:729`); kept-copy write and drop order (`send:879`, `bsend:465-474`); line order `qa ?? at` (`pump:222-229`); `_pumpOwned` exempting the pump's own send (`send:902`); the 4 s single slot; held media bodies.

## 5. Migration (each PR is the three commits)

Every step-1 adapter is a non-`async` method that returns the old function's `Future` (`route(...) => _mp._boxRoute(...)`), never `async => await`. The four fakes need no change: their overrides are `refreshBoxDeviceLists`, `clearAll`, `onConnect`, `isPartnerTyping`, `isPartnerRecordingVoice` and `notifyListeners`, and none of those moves.

| PR | Moves | Forward count falls by | Mutants for step 2 |
|---|---|---|---|
| 0 leaf objects (skip if the wiring seam delivers them) | `AccountScope` (user id, disposed), `CalmHolds` implementing `FriendHolds`, public `e2eFlowLog` (private at `MP:95`) | 0 (prerequisite, not a module move) | none |
| 1 `FrameSender` | `bsend:28-229`, `bsend:515-663`, `bfr:453-469`, closures `MP:338-378`; rewrites 6× `_boxRoute`, 5× `_sealBoxFrames`, 5× `_deliverBoxFrames` and the pause/list sites in relay, alive, sync, profile, `box.dart:32`, `bfr:191` | `friendPermitForTest` (`bfr:473`; 1 test use) | admit a paused device (`bsend:143`); drop session pre-check (`bsend:547`); skip permit (`bsend:528`); skip `noteAnswers` (`bsend:607`); no list reset on reconnect (`MP:1110`); no pause clear on sign-out (`MP:1174`) |
| 2 `SignalSender` | `rcpt:44-185`, `rcpt:300-430` | `onBoxReadsIdle` (`CP:595`; 22 uses in 1 test file). `sendTypingIndicator` and `sendRecordingVoiceIndicator` (`send:530,535`) go only with the owner's OK: the caller `recording_controller.dart:384` is composer code | flush single-flight off (`rcpt:144`); typing throttle off (`rcpt:308`); owed timer not cancelled on sign-out (`MP:1168`) |
| 3 `ActionSender` | `bact:59-122`, `bact:173-447` | `boxActionFailures` (`MP:606`; `chat_detail_screen.dart:208`, 1 test use) | supersede off (`bact:273`); `running` guard off (`bact:305`); owner check off (`bact:308`); ladder kept on sign-out (`MP:1173`) |
| 4 `MessageSendQueue` (after `OutboundRows`, `OwedChatTimer` and PRs 1-3 exist outside the facade) | `send.dart` from `:555`, `bsend:231-497`, `bmedia`, `pump`, `resend`, `rows:44-56,125-248`, `act:41-58`; about 2,400 lines in one PR, because a half-moved guard set leaves fields on the facade | `retryFailedMessage` (33 uses, 7 test files), `kickSendPump` (22 uses, 5 files), `sendRefusedForIdentity`, `markSendRefusedForIdentityForTest`, `encryptAndSendForTest` (7 uses), `retrySendInPlaceForTest` | M01, M02, M03, M06, M08, M09, M10, M16, M17; each read in `pump:352-354` removed; `pump:358` removed; `act:50` removed; "reset clears `_boxInFlight`" |

The test edits in PR4 go beyond imports (`provider.retryFailedMessage` becomes `provider.sendQueue.retry`), so each edited test needs its mutant recorded before and after (program §2). `BoxSendHarness` (`test/support/box_send_harness.dart:456`) keeps building the facade; step 2 adds a second harness that builds the four modules bare.

## 6. Risks

| # | How this design could change behaviour on a device | Test that catches it |
|---|---|---|
| 1 | An adapter or port wrapper written `async` adds a microtask on the send path: image/caption order, two quick sends sealed in another order | The existing "image emits before caption" test (research §3.1); new: `deliver` call order for two interleaved sends, red under an `async`-adapter mutant |
| 2 | `OutboundRows.setRow` becomes async, or a guard read lands behind an await: the claim is no longer atomic and a row is sealed twice | `messaging_provider_box_pump_test.dart:611,653,356`; facade test "two concurrent kicks"; the sketch in section 2 |
| 3 | `onListsReady` listeners registered in another order: owed receipts and the pump kick swap | New `FrameSender` test on listener order; facade notification-order test for "lists ready" |
| 4 | Sign-out reset runs after `AccountScope.userId = null`: `clearBoxUnsent` gets no id and unsent copies survive (decision 104) | M08's test, plus the queue reset-table test |
| 5 | A tidy-minded `reset` clears `_boxInFlight`: a reconnect mid-send shows the row failed and Retry seals it again | New: send held at `deliver`, `reset(reconnect)`, `retry`, expect 1 encrypt. No test pins this window today [map, locks MP04] |
| 6 | `_boxInFlight` turned into a counter to "fix" the nested owners (`bsend:495` inside `pump:310-311`): a restored row shows a different status during the pump's last write | New: restored row status while `setBoxUnsentWaiting` is pending |
| 7 | The ladder timer survives dispose or an account switch in the new object: a frame goes out for the wrong session | New, `fakeAsync`: owe, `reset(dispose)`, advance 30 s, expect 0 deliveries; owner mismatch is dropped (`bact:308`) |
| 8 | `markFailed` and `setRow` merged into one port method: the notification count changes (`send:1005` always notifies, `pump:487` does not when the row is gone) | Facade test "count and order of notifications per flow", with the row absent |
| 9 | A store adapter batches or reorders persisted writes (kept copy, local id, wire, record, proof, drop) | M16's test; new write-log test over `UnsentStore` and `SentRecords` |
| 10 | Deadlock | None is added: no module awaits an upward call and there is no new lock. The pump awaiting `OwedChatTimer.sendOwed` is today's `pump:158`; the facade test "send during reconnect" guards the path |

## 7. Trade-offs, and when not to choose this

- **For.** `FrameSender` serves five flows outside the seam (relay, alive, sync, profile, first contact) and lands first with a small blast radius; pause and list rules get one home and one test file; resets become one table per module instead of three lists.
- **Against.** No per-message guard fits the lower layer, so the hard part (four guards, pump, retry, kept copy) still moves in one large PR4, late and behind three prerequisites. The ladder sits in `ActionSender` although it also carries messages (`bsend:414`), which forces the `OwedFrames` interface. `MessageSendQueue` has 12 constructor parameters. `onListsReady` is a callback list: by a strict reading of the contract it is an edge onto the facade until the read-receipt and photo code leave it.
- **Do not choose it if** the timeline seam lands late (the queue cannot count before `OutboundRows` exists) or the release budget cannot take one 2,400-line structural PR. In that case stop after PRs 1-3 and report.
- **What I would prefer.** `FrameSender` as here; the owed-frame ladder as its own small module directly on `FrameSender`, since it knows frames and not actions; and one deeper `Outbound` module for messages that owns the queue and calls the ladder. `ActionSender` then shrinks to "build envelope, send, owe" with only the supersede map, and the `OwedFrames` indirection disappears.
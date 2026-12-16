# Seam B (sending), design "OutboundDeep": one deep module `Outbound`

This is the final version; it replaces the earlier replies. Every cite below is a line I opened; the last spot-check confirmed `bact:273-275`, `pump:259-264`, `rcpt:394-415` and `bmedia:191-204`. `pump`, `bsend`, `send`, `bact`, `rcpt`, `rows`, `bmedia`, `bfr` = `M/box_pump`, `box_send`, `send`, `box_actions`, `box_receipts`, `box_local_rows`, `box_media_send`, `box_friend_read`.

## 1. Interface
```dart
// lib/messaging/outbound/outbound.dart: plain class, NOT a ChangeNotifier, no `part of`.
final class Outbound implements OutboundRestore {
  Outbound({
    required AccountScope account,       // int? get userId; bool get live   (MP:173, pump:115)
    required OutboundRows rows,          // unsent rows of the open chat (timeline seam); all sync
    required UnsentStore store,          // kept copies + records; adapter wraps EncryptionProvider
    required SealPort seal,              // isE2EReady, encrypt, hasSessionWith, needsSessionRebuild,
                                         // accountAnchorSync, cachedDeviceList, clearPendingPreKeyFetch
    required BoxLink box,                // BoxOutbox? get outbox; ContactState? stateOf(int friend)
    required FriendGatePort gate,        // FriendPermit? permit(int friend, {Iterable to}); bool calmHeld(int)
    required BoxDeviceListRefresh lists, // shared object, MP:338
    required BoxDevicePause paused,      // shared object, MP:602
    required ChatDirectory chats,        // friendOf(convId), chatWith(friend), timerOf(convId)
    required MediaPort media, required LinkPreviewPort previews,
    required ChatTimerPort timers,       // send(peer, seconds, at, {onGateRefused}): today's sendBoxChatTimer
    required OutboundListener listener,  // sync: kicked(friend), peerTook(peer), friendEnded(friend)
    DateTime Function() now = DateTime.now,
    Timer Function(Duration, void Function()) timer = Timer.new,
  });
  Future<bool> submit(Outgoing message);     // has a row: text, ping, media bytes, uploaded media
  Future<bool> post(SideFrame frame);        // rowless: action | signal | sealed(frames) | chatTimer
  Future<void> retry(String tempId);         // the user's retry button
  void kick([Kick what = const Kick.all()]); // Kick.all | Kick.friend(id, addressChangedDevice:) | Kick.owedFrames
  void reset(OutboundReset scope);           // sealed: FreshConnect | Reconnect | Disconnect | SignOut(int? user) | Dispose
  bool withdraw(String tempId);              // the user deleted an unsent row
  Future<void> withdrawFriend(int friend, Iterable<int> conversationIds);
  bool refusedForIdentity(String? tempId);   // read-only, for the failed bubble
}
abstract interface class OutboundRestore {   // the timeline's narrow view, for opening a chat
  Future<List<UnsentCopy>> unsentOf(int conversationId); // record + inFlight; pins the wire id
  bool forgetIfSent(String tempId, Set<String> sentWires); // sync; false = still unsent
}
abstract interface class OutboundRows {      // one method per site that exists today, all synchronous
  SendRow? find(String tempId);              // send:803
  void markFailed(String tempId);            // send:996-1005: notifies ALWAYS, row found or not
  void setStatus(String tempId, MessageDeliveryStatus s, {bool? waiting}); // notifies only if found
  void attachUpload(String tempId, UploadedMedia m); // bmedia:238-250
  void showSent(MessageModel sent);          // bsend:483-492
  void remove(String tempId, int conversationId); // pump:382-389
  bool anyWaiting(int conversationId);       // pump:465-467
  void changed();                            // send:1037, the timer's unconditional notify
}
```
- The target was 3-5 methods; this is 5 commands plus 2 withdrawals, 1 query and 2 restore calls. I could not go lower without hiding breadth in a union.
- `setStatus(waiting: null)` leaves the waiting flag alone, as the five retry flips do (`send:603-607,623-627,644-648,671-675,706-710`); `_setRow` sets both (`pump:480-493`).
- `Kick.owedFrames` is separate because `refreshBoxDeviceLists` retries owed frames and does NOT kick pumps (`MP:399-405`), while `_boxLists.onReady` kicks pumps (`MP:371-378`). Merging them adds seals.
- The module has no listeners of its own. Every UI notification goes through `OutboundRows` at today's sites.

## 2. Usage
- **Facade.**
  - `sendMessage` keeps row creation and the first notify (`send:22-69`), then calls `outbound.submit(Outgoing.text(...))` un-awaited where `_encryptAndSend` is called today (`send:72`).
  - `submit` is an `async` method whose body is today's `_encryptAndSend`, so the synchronous prefix is unchanged: E2E check `send:773`, latch `send:786`, row read `send:803`.
  - `kickSendPumps` stays on the facade as `outbound.kick()`. `CP:590,593` are not touched, because `connection_provider_labelled_wiring_test.dart:17-30` pins that source text by regex.
  - `onConnect` and `clearAll` call `outbound.reset(...)` at the positions of today's lines.
- **Callers.**
  - Actions: `post(SideFrame.action(key, build: (SenderListInfo) => json))`. The envelope needs `route.senderListInfo` (`bact:219-231`), so the frame carries a builder.
  - Receipts and typing: `post(SideFrame.signal(peer, envelope, mode))`. It keeps their own rules: `live` frames skip pause notes, and a throwing delivery drops the whole signal (`rcpt:394-415`).
  - Relay: `post(SideFrame.sealed(frames))`, because it seals on its own and only delivers (`box_relay.dart:150-171`).
  - Chat timer: `post(SideFrame.chatTimer(peer, seconds, at))` from `CP:704`. The module calls `timers.send` and records the debt in the `onGateRefused` callback, at the same moment as today (`first_contact_friend.dart:32-35`).
  - Receipts implement `OutboundListener`: `kicked` is `pump:82`, `peerTook` is `bsend:410-412`, `friendEnded` is `pump:520-522`.
  - Timeline: `unsentOf` replaces `_unsentBoxRows` (`rows:185-197`); `forgetIfSent` replaces the loop at `rows:44-56`. The timeline still builds the `MessageModel` and its temp id (`rows:219`).
- **UI.** `failed_send_retry.dart:153` calls `context.read<Outbound>().retry(tempId)`; `:59` reads `refusedForIdentity` inside the existing `select` on `MessagingProvider`.
- **Test sketch (no `MessagingProvider`):**
```dart
test('a row deleted after the pump read its record is never sealed', () async {
  final rows = FakeRows()..add(failedWaiting('t1', conv: 7));
  final store = FakeUnsentStore()..waiting('t1', conv: 7, wire: 'w1');
  final seal = FakeSeal();
  final out = Outbound(account: FakeAccount(1), rows: rows, store: store, seal: seal,
      box: FakeBox(), gate: OpenGate(), lists: readyLists(), paused: BoxDevicePause(),
      chats: OneChat(conv: 7, friend: 2), media: NoMedia(), previews: NoPreviews(),
      timers: NoTimers(), listener: RecordingListener(), timer: fakeTimers.create);
  out.kick(const Kick.friend(2));
  await store.waitingRead;                    // the pump holds the record now
  expect(out.withdraw('t1'), isTrue);
  await pumpEventQueue();
  expect(seal.encrypts, isEmpty);             // pump:259-264
  expect(store.dropped, contains('t1'));
});
```

## 3. State it owns (leaves `messaging_provider.dart`)
- Guards: `_emittedSendTempIds` (`MP:203`), `_identityRefusedSendTempIds` (`:214`), `_pumpOwned` (`:248`), `_userDeletedTempIds` (`:266`), `_boxInFlight` (`:312`).
- Pump: `_pumping`, `_pumpAgain` (`:244-245`), `_ramWaiting` (`:253`), `_sendNeverGoes` (`:257`), `_timerOwed` (`:261`), `_boxResendDue` (`:275`), `_boxSendSeq`, `_boxSentSeq` (`:281-282`), `_clearPumpState` (`:284-294`).
- Identity and the kept copy: `_sendTokenByTempId` (`:302`), `_boxTempIds` (`:308`), `_boxUnsentTempIds` (`:317`), `_boxMediaBodies` (`:583`).
- Retries: `_delayedRetryTimer`, `_delayedRetryTempId` (`:187-188`), `_boxActionRetries` (`:593`), `_boxActionSends`, `_boxActionSendSeq` (`:597-598`), class `_BoxActionRetry` (`bact:93`).

**How the four guards keep their reset rules.** `reset` is one exhaustive `switch` over the sealed scope; each arm is today's list in today's order.

| State | FreshConnect | Reconnect | Disconnect | SignOut | Dispose |
|---|---|---|---|---|---|
| `_emittedSendTempIds`, `_identityRefused…` | clear (`MP:1058-1059`) | clear (`:1103-1104`) | no | clear (`:1153-1154`) | no |
| `_boxInFlight` | no | no | no | no | no |
| `_pumpOwned`, `_userDeletedTempIds`, `_pumping`, `_pumpAgain`, `_timerOwed`, `_boxResendDue`, `_boxSentSeq` | no | no | no | clear (`:1155`) | no |
| `_ramWaiting`, `_sendNeverGoes` | clear (`:1062-1063`) | no | no | clear (`:1155`) | no |
| `_sendTokenByTempId` | clear (`:1064`) | keep those in `_boxTempIds` (`:1107-1109`) | no | clear (`:1156`) | no |
| `_boxTempIds`, `_boxUnsentTempIds` | clear (`:1065-1066`) | no | no | clear (`:1157-1158`) | no |
| `_boxMediaBodies` | clear (`:1067`) | no | no | clear (`:1165`) | no |
| 4 s timer | cancel (`:1087`) | cancel (`:1111`) | cancel (`:1119`) | cancel (`:1172`) | cancel (`:1216` → `:1119`) |
| owed ladder | no | no | no | drop (`:1173`) | drop (`:1219`) |
| kept copies on disk | no | no | no | `clearBoxUnsent(user).ignore()` (`:1163`) | no |

- `_boxInFlight` sits in a private holder with `enter`, `leave`, `contains` and no `clear`. It stays a `Set`, not a counter.
- `_boxSendSeq` and `_boxActionSendSeq` are in no arm, as today.
- `_claimWaiter` (`pump:351-364`) moves whole: three reads, two adds and `rows.setStatus` stay one synchronous step.
- `SignOut` carries the user id, because `clearAll` reads `_currentUserId` at `MP:1161` before nulling it at `:1176`.

**What stays outside, and why.**
- `_messages`, `_conversationCache` and temp row ids (`MP:422`) stay with the timeline; the `failed → sending` flip goes through the synchronous `OutboundRows`.
- `_calmHolds` stays with the gate (`bfr:453`, `MP:236`). `sendWaitReason` (`pump:51-58`) reads no send state, so it goes to the gate seam, not to `Outbound`.
- `_boxPaused` and `_boxLists` are injected shared objects: `box.dart:32`, `box_alive.dart:124`, `box_relay.dart:140`, `box_sync.dart:85` and `profile.dart:249` also use the pause book. The facade still clears and resets them.
- `_boxOwed*` and `_boxReadReported` stay with receipts; `_boxActionFailures` stays with actions.
- The chat timer's own seal and delivery (`_sealFriend`, `_deliverFriend`, `bfr:477,492`) stay behind `ChatTimerPort`; only the debt moves.
- Persisted rows stay in the encryption layer behind `UnsentStore`; key names are untouched.

## 4. What it hides
- Route → seal → deliver and its three failure kinds (`bsend:341-358`).
- The write order: kept copy `send:879`; on "taken" the record, the proof read, then the drop (`bsend:465-474`).
- Wire-id minting and reuse (`send:729-738`, `rows:164`).
- The line rule (`send:900-905`, `pump:394-401`) and the synchronous retry decision (`pump:452-471`).
- The five retry branches, the single-flight pump with its rerun flag (`pump:83-87,117-133`), and the one 4 s slot (`send:1029-1039`).
- The owed ladder with "newer action wins" (`bact:273-275`), the re-send after an address change (`box_resend.dart:143`), and the pause notes (`bsend:630-663`).
- The media upload under its own permit (`bmedia:191-204`) and the held ciphertext for a retry (`MP:583`).
- All five reset rules above.

## 5. Migration (each PR: interface+adapter, tests red under mutants, move)
**Prerequisite.** `OutboundRows`, `AccountScope`, `FriendGatePort` and `ChatTimerPort` need implementers that are not `MessagingProvider`. Until the timeline and wiring seams give them, temporary adapters in a `part` file stand in, and by the contract the module does not count yet.

1. **B1: guard ledger and resets.**
   - Moves the fields of §3 rows 1 and 3 plus `reset`; old part files reach them through a temporary `outbound.ledger` handle.
   - New test: the §3 matrix as a table. It must go red under M09 and M17 (both survive today, research §4) and under a new mutant "a reset clears `_boxInFlight`".
   - Forward count: `sendRefusedForIdentity` and `markSendRefusedForIdentityForTest` (`MP:218,231`) go. 2 lib files and 3 test files change; the tests need mutant-ledger entries.
2. **B2: pipeline, `post`, owed ladder.**
   - Moves `_boxRoute`, `_sealBoxFrames`, `_deliverBoxFrames`, `_noteBoxAnswers`, `_hasUsableBoxSession` (`bsend:223`), `_sendBoxSignal` (`rcpt:362`), the transport half of `_sendBoxAction` (`bact:205-298`) and the retries (`bact:303-447`).
   - `send`, media and re-send use a temporary `outbound.pipeline` handle.
   - Forward count: nothing public is removed. If the stop rule is per PR, merge B2 into B3.
3. **B3: `submit`, `retry`, `kick`, pump, 4 s retry, media send, re-send, `_keepBoxUnsent`, the timer debt.**
   - One move of about 2,900 lines (`send` 1,095, `bsend` 676, `pump` 557, `bmedia` 281, `box_resend` 303). `_claimWaiter`, `_encryptAndSend` and `_retryNow` call each other and share the guards, so it cannot be cut.
   - Tests to write first: the 4 s timer and the link-preview block run in no test today (research §4); only the timer's callee is driven, through a seam (`pump_test:312-324`). `SEND_DUPLICATE_BLOCKED` is asserted nowhere (0 hits in `test/`).
   - Removed from the facade: `retryFailedMessage` (7 test files), `kickSendPump` (5), `sendWaitReason` (2, to the gate), `encryptAndSendForTest` (2), `retrySendInPlaceForTest` (1). Each test file needs a ledger entry. `test/support/box_send_harness.dart:456` gains an `outbound` handle.
   - The four fakes override only `refreshBoxDeviceLists`, `clearAll`, `onConnect`, the typing getters and `notifyListeners`; none overrides a send member. `_ThrowingVideoMessaging` counts on `notifyListeners` firing for row changes, which `OutboundRows` keeps.
4. **B4: `withdraw`, `withdrawFriend`, `OutboundRestore`.**
   - Moves the unsent branch of `deleteMessage` (`actions.dart:44-56`), `_endWaitingOfFriend` (`pump:512-556`, called at `box.dart:618,632`) and the state half of `_mergeLocalBoxRows` and `_unsentRow` (`rows:44-56,212-229`).
   - Deletes the `ledger` and `pipeline` handles.

Step-2 tests use a fixture with two builders (adapter over a real provider, then the real module with fakes) and one row-probe interface, so the step-3 diff is `setUp` only.

## 6. Risks
| Risk | Test that catches it |
|---|---|
| The facade wraps `submit` in `async`/`await`: one extra hop | `chat_input_bar_attachment_test.dart:419` ("image emits before caption"); facade notification-order test |
| `markFailed` is tidied to notify only when the row exists | `FakeRows.notifyCount` on a failed send whose chat was closed |
| `SignOut` runs after `_currentUserId = null`: kept copies survive sign-out | M08 (killed by 1 test today) |
| A reset clears `_boxInFlight`, or it becomes a counter. The window at `pump:299-311` changes: the inner `finally` (`bsend:495`) frees the id while the pump still awaits | New test: `unsentOf` during `setBoxUnsentWaiting` answers `inFlight` as today |
| `AccountScope` flips at another moment than `MP:1176`: the pump stops one await off | `pump_test:561` (ACCOUNT SWITCH); `box_send_test:2050` (send finishing after a sign-out) |
| Listener order: `kicked` before `_pumping.add` (`pump:82-84`); `peerTook` after `_boxSentSeq`, before the owed frames (`bsend:407-414`) | Order log in `RecordingListener` |
| The timer debt is recorded after `timers.send` returns instead of inside the callback: a pump pass in between misses it | New test: gate refuses, a kick lands before the send returns, timer is sent once |
| `unsentOf` / `forgetIfSent` add or reorder an await in chat open (`rows:27-28`) | Facade test: notify order on opening a chat with one unsent row |
| The 4 s slot: a second timeout must cancel the first (`send:1030`) | New fake-timer test, mutant "no cancel" |
| Two writers during B1 to B3 (old parts through `ledger`, new code) | Facade safety tests "two concurrent kicks", "send during reconnect" |
| Deadlock: none added. The module takes no lock; every port between a check and a flip is synchronous | `pump_test:356` (P424), `:312` (P3-2) |

## 7. Trade-offs, and when not to choose this
- **For.** The four guards and the row flip stay in one file. The reset matrix becomes one exhaustive switch with one table test. Callers see 5 verbs.
- **Against.**
  - B3 is one very large move and edits about 15 test files under the mutant ledger.
  - `post` has four variants, each with its own delivery rule. The deep module learns four rowless protocols as flags.
  - There are 13 constructor ports plus a clock and a timer factory.
  - `kickSendPumps` remains a forward on the facade because of the regex test.
- **Do not choose it if** the timeline seam lands late (no `OutboundRows`, so the module cannot count), or if PRs must stay under about 1,000 moved lines.
- **What I would prefer.** Two layers: a stateless `BoxPipeline` (route, seal, deliver, pause notes) that actions, receipts, relay, re-send and profile call directly, and above it a `MessageOutbox` that owns guards, pump, retries and the kept copy with `submit / retry / kick / reset / withdraw`. The guards stay together, `post` disappears, and B2 becomes an independent small PR.
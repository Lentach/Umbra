# PR 2.2-1 `SignalSender`: NARROW design (SigNarrow, master `777188e7`)

Abbreviations: `MP` = `frontend/lib/providers/messaging_provider.dart`; `rcpt` = `frontend/lib/providers/messaging/messaging_provider.box_receipts.dart`; `pump`, `bsend`, `store`, `send` = the `box_pump`, `box_send`, `box_store`, `send` parts. I re-opened every cited line on `777188e7`.

**Verdict first:** the module owns all 8 state fields and the `receiptsAndTyping` switch. It needs no `MessageRows` port. The only storage it touches is `e2e_<uid>_boxowed_v1`, through three `EncryptionProvider` methods (`encryption_provider.dart:2001-2013`). Those methods go into a 4-member `OwedReceiptStore` interface. The existing `EncryptionSignalPort` implements it, so the provider keeps ONE holder (plan §2 rule 6). Nothing reaches the shell at merge beyond what `FrameSender` already carries. No existing test body is edited. ΔS −8, ΔW −1, ΔM +1, ΔP 0, ΔL ≈ −307.

## 1. Interface

New file `frontend/lib/services/messaging/signal_sender.dart`:

```dart
/// What a reset of the shell asks of the signal sender (plan §2 rule 3).
enum SignalReset { freshConnect, reconnect, disconnect, signOut, dispose }

/// The account's owed arrival confirmations (`boxowed_v1`), as the module reads them.
abstract interface class OwedReceiptStore {
  bool get isWired;                                                     // today `enc == null` (rcpt:135)
  Future<Map<int, Map<String, int>>> owedDelivered(int own);            // rcpt:140
  Future<void> oweDelivered(int own, int peer, String wire);            // rcpt:115
  Future<void> dropOwedDelivered(int own, int peer, List<String> wires); // rcpt:162,170
}

/// [wireIds] in frames of at most E2eEnvelope.maxReceiptWireIds (today rcpt:297-303).
Iterable<List<String>> receiptChunks(List<String> wireIds);

final class SignalSender {
  SignalSender({required AccountView account, required FrameSender frames,
      required BoxLinkSource box, required OwedReceiptStore owed, Random? random});

  bool Function() receiptsAndTyping = () => false;     // MP:592, read live at every check
  @visibleForTesting Random random;                    // MP:597 (`Random.secure()` default)

  void onReadsIdle();                                  // rcpt:51-66
  void owe(MessageModel msg);                          // rcpt:109-116
  Future<void> flushOwed({int? onlyPeer, bool includeWaiting = false}); // rcpt:129-181
  void retryOwed({int? peer});                         // rcpt:186-187
  void forgetPeer(int friend);                         // pump:506-507
  bool markReadReported(int peer, String wire);        // rcpt:226 (`Set.add`)
  void unmarkReadReported(int peer, String wire);      // rcpt:261
  void typing(int peer, int conversationId);           // rcpt:307-320
  void recordingVoice(int peer, int conversationId, {required bool isRecording}); // rcpt:325-349
  Future<bool> send(int peer, Map<String, dynamic> envelope, BoxSendMode mode);   // rcpt:365-434
  void reset(SignalReset kind);
}
```

- **Ports.**
  - `AccountView` (existing) gains `bool get disposed;`. `AccountScope` already has it (`account_scope.dart:26-27`, needs `@override`). `rcpt:73` checks `disposed` with no user id, so `isLive(own)` cannot express it. The other four checks (`rcpt:135,142,169,175-176`) are exactly `!isLive(own)` / `isLive(own)`.
  - `FrameSender` (concrete, as appendix C puts SIG above FS): `route`, `seal`, `deliverOne`, `noteAnswers`.
  - `BoxLinkSource` (`rcpt:373`).
  - `OwedReceiptStore`.
  - `e2eFlowLog` comes from `flow_log.dart`.
- **Who builds it.** The shell builds it, next to `_frames` (`MP:506-513`):
  `late final SignalSender _signals = SignalSender(account: _account, frames: _frames, box: _boxLinks, owed: _signal);`
  `EncryptionSignalPort` (`signal_port.dart:41`) becomes `implements SignalPort, OwedReceiptStore`. Its `isWired` (`:46`) serves both. It gains three `provider!.x(...)` forwards, no `async`. That file is in `services/messaging/`, not the encryption layer (rule 3).
  - `late` is safe here: the `BoxDeviceListRefresh` constructor only stores its closures (`box_device_list_refresh.dart:32-42`), so building `_frames` earlier has no side effect.

## 2. State it owns

| Field | Today | Notes |
|---|---|---|
| `receiptsAndTyping` (wiring) | `MP:592` | The shell keeps a getter+setter of the same name forwarding to `_signals`. P counts a get/set pair once (`messaging-metrics.mjs:23`), so P does not move and no caller changes. Readers: the shell `rcpt:204,449,467`; the module `rcpt:308,331,342`. Writers: `conversations_screen.dart:290`, `test/support/messaging_shell.dart:545-546`, and 7 test files (8 lines, grep in Facts). |
| `boxOwedRandom` | `MP:596-597` | Becomes module `random`. The shell keeps `@visibleForTesting` get+set `boxOwedRandom` forwarding to it, because tests swap it between two calls in one body (`messaging_provider_box_receipts_test.dart:906-912`). |
| `_boxOwedTimer` | `MP:601` | |
| `_boxOwedDue` | `MP:607` | Also written at `pump:506`, which becomes `forgetPeer` |
| `_boxOwedFlushing` | `MP:610` | Reset by NOTHING today (only `rcpt:144,173` touch it). Stays so. |
| `_boxOwedRerun` | `MP:614` | |
| `_boxReadReported` | `MP:620` | See below for what the move forces |
| `_boxTypingSentAt` | `MP:627` | |
| `_boxVoiceResends` | `MP:631` | |

Moved code: `rcpt:6-9,14-16,21-22,24-28` (constants, `_boxWireKey`), `rcpt:51-187`, `rcpt:296-349`, `rcpt:353-359` (the resends half) and `rcpt:361-434`.

**What a moved field forces, exactly:**
- **`_boxReadReported`.**
  - It is written by `_sendBoxReadReceipt` (`rcpt:226`, add) and `_reportBoxRead` (`rcpt:261`, remove), both of which stay. The moved flush reads it (`rcpt:156`).
  - That forces two module members, `markReadReported` and `unmarkReadReported`. `_boxWireKey` then never leaves the module.
  - It forces no function to move.
- **`_sendBoxSignal`** moves, so `_reportBoxRead` (it stays) calls `_signals.send` at `rcpt:254`. Its owed drop at `rcpt:268` stays a direct `_encryptionProvider?.dropBoxOwedDelivered` call: no field forces that line.
- **`_receiptChunks`** is used by the moved flush (`rcpt:163`) and by `_reportBoxRead` (`rcpt:253`, stays). It becomes the public top-level `receiptChunks` in the module file. It is a function, not a variable, so `libraryVars` does not move.
- **`_boxVoiceResends`** shares `_cancelBoxVoiceTimers` (`rcpt:353-359`) with `_boxVoiceTimers` (`MP:634`, the peer's inbound indicator).
  - The function splits: the resends half goes into `reset`.
  - The shell keeps `_cancelPeerVoiceTimers()`, which cancels and clears `_boxVoiceTimers` only.
  - The order inside the old function (cancel all, then clear) is not observable.
- **`_boxOwedDue` / `_armBoxOwedTimer`** are used in `_endWaitingOfFriend` (`pump:506-507`). Those 2 lines become `_signals.forgetPeer(friend)`. `pump:508` (`dropBoxOwedOfPeer`) stays: nothing forces it, so `OwedReceiptStore` has no 4th method.
- **Nothing forces the inbound side.**
  - `_takeBoxSignal` (`rcpt:440-473`) reads only the switch, through the shell getter.
  - `_takeBoxReceipt` (`rcpt:481-515`) touches rows.
  - `_showBoxTyping` (`rcpt:521-547`) writes `_typingStatus`, `_typingTimers`, `_boxVoiceTimers` and `_partnerRecordingVoice`, and notifies 3 times.
  - All three stay until 2.4.
- **The read-receipt row scan stays:** `_sendBoxReadReceipt` (`rcpt:201-235`), `_reportShownBoxChatRead` (`:239-243`), `_reportBoxRead` (`:248-272`) and `_markBoxRead` (`:276-294`).
- **Also staying:** `_boxSeenMarked` (`MP:624`) and the inbound constants `_boxTypingShown` and `_boxVoiceShown` (`rcpt:12,19`).

**`MessageRows`: not needed.**
- The plan's rule 6 bag (records, unsent copies, tombstones, seen marks, owed receipts) has ONE member this PR uses.
- A 4-member `OwedReceiptStore` is what this module reads. Naming it `MessageRows` would ship an interface whose other four members have no caller until 2.3/2.4 (a bare wrapper by the owner's M rule).
- When 2.3 needs records or unsent copies, `EncryptionSignalPort` implements a further narrow interface. The plan's `MessageRows` line should be restated as "narrow store ports on the one adapter".

**`receiptsAndTyping` placement.**
- It goes in the module, because two of its three logic readers move (typing, voice).
- The settings screen only reads `SettingsProvider.receiptsAndTyping` (`privacy_safety_screen.dart:254,258`) and never touches messaging. `ConversationsScreen` is the one wiring writer (`:290`).
- It is not passed as a constructor closure: `() => receiptsAndTyping()` would reach the shell (rule 1). The module holds the function; the shell forwards set and get.

## 3. Reset table (`SignalSender.reset`)

| What | freshConnect | reconnect | disconnect | signOut (`clearAll`) | dispose |
|---|---|---|---|---|---|
| voice resends: cancel + clear | `MP:1017` | `MP:1063` | `MP:1089` | `MP:1100` | through `onDisconnect()` `MP:1175`→`1089` |
| owed timer cancel, `_boxOwedDue` and `_boxOwedRerun` clear (`rcpt:98-103`) | `MP:1035` | — | — | `MP:1130` | `MP:1176` |
| `_boxReadReported.clear()` | `MP:1036` | — | — | `MP:1131` | — |
| `_boxTypingSentAt.clear()` | `MP:1038` | — | — | `MP:1133` | — |
| `_boxOwedFlushing`, `random`, `receiptsAndTyping` | — | — | — | — | — |

- So `dispose` = the owed-timer cancel only. The voice resends are cancelled by the `onDisconnect()` the shell's `dispose` already calls, which keeps the exact sequence: `_account.dispose()` (`MP:1169`), then `onDisconnect` (`MP:1175`), then owed (`MP:1176`).
- **Shell call sites:**
  - fresh: `_signals.reset(SignalReset.freshConnect)` at `MP:1035`, replacing 1035, 1036 and 1038 (1037 `_boxSeenMarked.clear()` stays); `MP:1017` becomes `_cancelPeerVoiceTimers()`.
  - reconnect: `MP:1063` becomes `_signals.reset(SignalReset.reconnect); _cancelPeerVoiceTimers();`.
  - disconnect: the same at `MP:1089`.
  - signOut: `_signals.reset(SignalReset.signOut)` at `MP:1130`, replacing 1130, 1131 and 1133; `MP:1100` becomes `_cancelPeerVoiceTimers()`.
  - dispose: `MP:1176` becomes `_signals.reset(SignalReset.dispose)`.
- **Moved position.** The voice-resend cancel moves from 1017 to 1035 and from 1100 to 1130. Every line in between is synchronous (no `await`, no callback that sends a typing frame). A cancelled `Timer.periodic` cannot fire inside one synchronous block. Not observable.
- **Shell test** (`frontend/test/providers/messaging_shell_signals_test.dart`, through `MessagingShell`). Frames cannot show `clearAll`'s part: `MessagingShell.signIn` runs `clearAll` and then `onConnect(false)` (handbook §4), and the fresh reset clears the same three things. A timer firing with `userId == null` returns early (`rcpt:135`). So the test reads timers:
  - in `fakeAsync`: sign in, take one of Bob's messages, drain end (`onBoxReadsIdle`; harness helper `drainEnded()`);
  - expect one pending timer of 2-45 s; `signOut()`; expect no pending timer of that span;
  - plus a fresh-connect test: typing frame, `signIn` again within 5 s, typing again, expect 2 typing frames. This needs harness helper `typing(peer, conv)`, which calls `sendTypingIndicator`; that is a harness change only, and the composer member is not touched.

## 4. Call sites changed (commit 3 state)

| File | Lines | Count |
|---|---|---|
| `MP` | fields `588-621` and `626-632` out; get/set `receiptsAndTyping` and `boxOwedRandom`; `_signals` built; `384` → `_signals.retryOwed()`; resets 1017, 1035-1038, 1063, 1089, 1100, 1130-1133, 1176; `+import signal_sender.dart` | 11 sites |
| `rcpt` | moved code deleted; `onBoxReadsIdle` → `=> _signals.onReadsIdle()` (public, kept: `connection_provider.dart:596` and 22 test lines call it); 226 `_signals.markReadReported(peer, wire)`; 253 `receiptChunks`; 254 `_signals.send`; 261 `_signals.unmarkReadReported`; `_cancelPeerVoiceTimers` | 6 |
| `pump` | 71 `_signals.retryOwed(peer: friend)`; 506-507 → `_signals.forgetPeer(friend)` | 2 |
| `bsend` | 237 `_signals.flushOwed(onlyPeer: recipientId, includeWaiting: true)` | 1 |
| `store` | 261, 271, 338 `_signals.owe(...)` | 3 |
| `send` | 535 `_signals.typing(...)`, 542 `_signals.recordingVoice(...)`: bodies only; names and signatures untouched (rule 8) | 2 |
| `signal_port.dart` / `account_scope.dart` | `implements OwedReceiptStore` + 3 forwards / `disposed` in `AccountView` | 2 |
| `ConnectionProvider`, screens | none (`onBoxReadsIdle` and `receiptsAndTyping` keep their names) | 0 |
| tests | **0 existing test bodies edited, so no §7 ledger row.** `provider.boxOwedRandom = …` and `….receiptsAndTyping = …` compile through the forwarding setters. Support: `messaging_shell.dart` gets `drainEnded`/`typing` helpers; module fakes for the owed store go in `test/support/box_send_fakes.dart` (it never imports the provider) | 0 bodies |
| scripts | `messaging-fields.json` (−8 state, −1 wiring, +`_signals` module); baseline; **mutant E05 re-pointed** (`messaging-mutants.mjs:663` anchors on `_sendBoxTyping(recipientId, conversationId);`); the new G-mutants re-pointed to `signal_sender.dart` in commit 3 | — |

- `actions.dart:29`, `box_local_rows.dart:89`, `box.dart:352` and `MP:381,908` call staying functions and do not change.
- **Commits** (FrameSender layering, handbook §2):
  1. `abstract interface class SignalSender` plus `messaging_provider.signal_adapter.dart`. The adapter is a `part` with non-`async` forwards to the old private functions; `markReadReported`/`unmarkReadReported`, the `receiptsAndTyping`/`random` get/set and `reset(kind)` work on the OLD fields. Every call site above is switched.
  2. `test/services/messaging/signal_sender_test.dart` through `@visibleForTesting signalsForTest`, with setUp closures, plus the shell test.
  3. `final class SignalSender`; the adapter and the getter are deleted; the test diff touches imports and setUp only.

## 5. Still reaching the shell at merge

- **None new.**
  - Module → shell edges: 0. The switch closure reaches `SettingsProvider` (`conversations_screen.dart:290`) or a test variable, not the shell.
  - The shell calls the module (allowed).
- **Inherited, not added:** `send` awaits `FrameSender.route`, which waits on `_boxLists` (`MP:346-388`). The shell builds that object with callbacks into itself. This is FrameSender's one listed dependency (plan row 2.1-3), removed in 2.4.
- **`onReady`** (`MP:380-387`) still calls the shell's `_reportShownBoxChatRead` and then `_signals.retryOwed()`. That is shell code calling the module, kept in its order.

## 6. Notifications

- **Zero `notifyListeners()` sit in the moved code** (`rcpt:6-187`, `296-434` read whole). The three in `_showBoxTyping` (`rcpt:530,540,546`) stay in the shell.
- `notifyListeners()` call sites (metrics, 777188e7): 64 before and 64 after. No signal is needed.
- The module is not a `ChangeNotifier`.

## 7. Numbers (L measured 11,420 on 777188e7, not 11,411)

| | Δ | How counted |
|---|---|---|
| S | −8 | the 8 state fields of the brief leave; none is added (66 → 58) |
| W | −1 | `receiptsAndTyping` leaves; get/set are not fields (10 → 9) |
| M | +1 | `_signals` (`late final`, a class of `services/messaging/`); the port is the existing `_signal`, so no 2nd M |
| P | 0 | `receiptsAndTyping` and `boxOwedRandom` stay as get/set pairs (counted once); `onBoxReadsIdle`, `sendTypingIndicator` and `sendRecordingVoiceIndicator` keep their names. `@visibleForTesting` stays 18. Commit 2's `signalsForTest` (+1) is gone in commit 3 |
| L | ≈ −307 | `rcpt`: −287 (removed 6-10, 14-17, 21-29, body 51-66 → 1 line, 67-188, 296-304, 305-350, 361-435; 351-360 → about 7 lines). `MP`: −41 field lines + about 21 forward/construction lines, −2 resets, +1 import (≈ −20). `pump`: −1. Result about 11,113 |
| libraryVars | 0 | `receiptChunks` is a function in the module file |

- The release gate: S ≤ 48 needs 2.2-2 (−4) and 2.2-3 (−7), giving 47 ✓.
- L ≤ 10,500 needs about −613 more from 2.2-2 and 2.2-3. This PR alone does not carry the line target.

## 8. Mutants for commit 2 (ids `G`; the anchors are old-code text, re-pointed in commit 3)

| Id | Fault (file:line, old code) | New test that goes red |
|---|---|---|
| G01 | `rcpt:59` drop `_boxOwedDelayMin +` (delay 0-43 s) | "a drain's confirmations never leave before 2 s" (`random` 0: nothing at 1.999 s, one `rcpt d` at 2 s) |
| G02 | `rcpt:76` `due.isBefore(next)` → `due.isAfter(next)` | "each batch keeps its own moment" (45 s batch, then 2 s batch: the second goes at about 2 s) |
| G03 | `rcpt:144` `if (!_boxOwedFlushing.add(peer))` → `if (!_boxOwedFlushing.add(peer) && false)` | "two flushes at once send each wire once" (store read held) |
| G04 | `rcpt:145` delete `_boxOwedRerun.add(peer);` | "an entry released during a flush goes when it ends" |
| G05 | `rcpt:156` `_boxReadReported.contains(` → `false && _boxReadReported.contains(` | "a read-reported wire leaves the record with no `rcpt d`" |
| G06 | `rcpt:137` delete the `includeWaiting` `removeWhere` | "an own message carries the waiting confirmations at once" |
| G07 | `rcpt:311` delete the throttle `return` | "typing goes at most once per 5 s per chat" |
| G08 | `rcpt:308` delete `if (!receiptsAndTyping()) return;` | "switch off: no typing frame" |
| G09 | `rcpt:342` `if (!receiptsAndTyping()) {` → `if (false) {` | "switch turned off mid-recording: no more voice `on`" |
| G10 | `rcpt:416` `mode != BoxSendMode.live` → `true` | "a live frame's answer does not end a device's pause" (`frames.isPaused` still true) |
| G11 | `rcpt:113` drop `\|\| peer == own` | "a sibling's sent copy owes nothing" (the store write log is empty) |
| G12 | adapter `reset`: signOut case without `_boxReadReported.clear()` | "after `reset(signOut)` a reported wire can be reported again" |
| G13 | adapter `reset`: reconnect case also cancels the owed timer | "a reconnect keeps the owed batch's moment" (it goes at 2 s) |
| G14 | `rcpt:73` delete `if (_account.disposed) return;` | "after dispose no owed timer is armed" (`pendingTimers` empty) |
| G15 | `pump:506` `'$friend\|'` → `'$friend'` | "forgetting friend 1 keeps friend 12's waiting entry waiting" |
| G16 | `MP:1130` `SignalReset.signOut` → `.reconnect` | shell test: "sign-out leaves no owed timer" |

## 9. Risks

| # | How behaviour could change on a device | Caught by |
|---|---|---|
| 1 | An adapter or port forward written `async` adds a turn: a `rcpt d` and the own message's frames reorder (`bsend:236-238`) | rule 5 review; existing `messaging_provider_box_receipts_test.dart` burst tests; G06 |
| 2 | The switch is captured as a `bool` at wiring time instead of called each time: turning receipts off does not stop typing or voice | G08, G09 (the switch is flipped mid-test) |
| 3 | `random` is read once in the constructor: a test's swap (`:906-912`) has no effect, and the 2-45 s spread could be lost if a caller relied on re-wiring | existing `:906-939` tests; G01 |
| 4 | `_cancelPeerVoiceTimers` forgets `_boxVoiceTimers.clear()`, or a reset site drops it: the peer's mic indicator lingers or re-fires `notifyListeners` after a reconnect | existing receipts test of the voice indicator across a reconnect, plus a mutant on the helper |
| 5 | The dispose kind does not cancel the owed timer, or runs before `_account.dispose()`: a flush after dispose | G14; the order `MP:1169` < `1176` is kept |
| 6 | The flush re-reads the provider at each store call (today `enc` is captured once, `rcpt:134`) | not observable: `setEncryptionProvider` (`MP:876-880`) has one caller (`conversations_screen.dart:282`) and never sets null |
| 7 | `late final _signals` constructs `_frames`/`_boxLists` earlier than today (first `receiptsAndTyping` set) | `BoxDeviceListRefresh` constructor is assignment-only (`:32-42`); full suite same count |
| 8 | `forgetPeer` takes `pump:508` with it, or reorders 505-508 | G15; existing end-of-friend tests in the pump file |

## 10. Verdict on the NARROW constraint

- **I would choose this design without the constraint too.** The constraint keeps the shell's row writes (`_markBoxRead` → `_replaceBoxRow`, which notifies) out of the module. Moving `_reportBoxRead`'s send half would need either:
  - a per-chunk callback into the shell (rule 1), or
  - returning the taken wires at the end, which moves the row marks after ALL sends instead of interleaving them per chunk (`rcpt:253-271`) and changes notification order.
- The read scan belongs with the inbound reader (2.4), which the plan already wires to SIG.
- **What I would change:**
  1. Drop `MessageRows` from the plan in favour of narrow store interfaces on the one encryption adapter.
  2. Leave `onBoxReadsIdle` as a forward until phase 3 reshapes `ConnectionProvider`: deleting it now costs 22 test-body edits (ledger rows) plus a public `signals` getter, so P is net 0.
  3. In 2.4, let `InboundReader` read the switch from `SignalSender`, and delete the shell's `receiptsAndTyping` getter then.
- The cost of narrow is small and named: two dedupe members (`mark`/`unmarkReadReported`) and one public `receiptChunks`.

## Facts (re-opened on 777188e7)

- `node scripts/messaging-metrics.mjs`: L 11,420, S 66, W 10, M 7, P 119, libraryVars 1, notify sites 64, `@visibleForTesting` 18. The brief's 11,411 is stale.
- `boxowed_v1` key: `encryption_service.dart:5492`. Provider forwards: `encryption_provider.dart:2001-2017`, including `dropBoxOwedOfPeer` at `:2016`, used only at `pump:508`.
- `_boxOwedFlushing` is touched only at `rcpt:144,173`: no reset clears it.
- Owed-timer cancel is absent on reconnect and disconnect (`MP:1063`, `1089` call only `_cancelBoxVoiceTimers`). Dispose reaches the voice cancel through `onDisconnect()` at `MP:1175`.
- `receiptsAndTyping` writers in tests: `messaging_provider_box_calm_send_test.dart:32`; `messaging_provider_box_friend_crossing_test.dart:1772,2130,2629`; `messaging_provider_box_receipts_test.dart:294`; `messaging_provider_events_test.dart:184`; `main_shell_unlock_marks_read_test.dart:311,344`; `recording_controller_chat_switch_test.dart:47`; `support/messaging_shell.dart:545-546`.
- Only one mutant anchors in code this PR moves: E05 (`messaging-mutants.mjs:663`). N13 and F101 anchor in `_takeBoxReceipt`, which stays.
- `messaging-metrics.mjs:23`: "a getter and a setter of one name count once" toward P.
- `FrameSender.route` takes the caller's `outbox` (`rcpt:380-385`), as the 2.1-3 deviation says.

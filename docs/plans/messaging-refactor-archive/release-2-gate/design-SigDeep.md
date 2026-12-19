# PR 2.2-1 `SignalSender`: DEEP design (SigDeep), master `777188e7`

Constraint: the module owns every receipt and typing policy of `messaging_provider.box_receipts.dart` that can leave in this PR, in both directions. Verdict up front: all 548 lines of `box_receipts.dart` leave, and so do the inbound typing indicator state (4 more fields) and the test override of the active chat (1 field). **ΔS −13, ΔW −1, ΔM +1, ΔP 0, ΔL ≈ −605.** At merge, two shell-backed ports with 3 members still reach the shell. None of them can honestly be removed before 2.3-1 or 2.4.

Shorthand: `MP` = `frontend/lib/providers/messaging_provider.dart`, `rcpt` = `…/messaging/messaging_provider.box_receipts.dart`, other parts by suffix (`box_actions`, `box_pump`, …). I opened every cited line on `777188e7`.

## 1. Interface, ports, construction

```dart
// services/messaging/module_signal.dart  (new; ProfileSync 2.2-3 reuses it)
final class ModuleSignal {                    // plan §2 rule 4: hand-written, no try, same stack
  final List<void Function()> _listeners = [];
  void listen(void Function() listener) => _listeners.add(listener);
  void raise() { for (final l in _listeners) { l(); } }
}

// services/messaging/signal_sender.dart  (new)
enum SignalReset { freshConnect, reconnect, disconnect, signOut, dispose }

abstract interface class HeldRows {           // shell-backed until 2.4 (§5)
  Future<MessageModel?> held(WireKey wire, int conversationId);   // box_actions:443 _heldBoxTarget
  Future<void> replace(MessageModel row);                         // box_actions:482 _replaceBoxRow
}
abstract interface class UnsentPromotion {    // shell-backed until 2.3-1 (§5)
  Future<void> promote(int conversationId, int own, String wireId, MessageDeliveryStatus to,
      {required Map<String, Map<String, dynamic>> kept});           // box_local_rows:295
}

abstract interface class Signals {
  bool Function() get receiptsAndTyping;  set receiptsAndTyping(bool Function() on);   // W field MP:592
  Random get random;  set random(Random r);                                           // MP:597
  // outbound: arrival confirmations (rcpt d)
  void oweDelivered(MessageModel msg);                        // rcpt:109
  void onReadsIdle();                                         // rcpt:51
  void attemptOwed({int? peer});                              // rcpt:186
  Future<void> flushOwed({int? onlyPeer, bool includeWaiting = false});   // rcpt:129
  void forgetPeer(int own, int friend);                       // box_pump:506-508
  // outbound: read reports (rcpt r)
  void reportRead(int conversationId);                        // rcpt:201 (the row scan)
  void reportShownChatRead();                                 // rcpt:239
  // outbound: typing and voice cadence
  void typing(int peer, int conversationId);                  // rcpt:307
  void recordingVoice(int peer, int conversationId, {required bool isRecording});  // rcpt:325
  // inbound
  Future<bool> take(MessageModel msg, String type, String plaintext);   // rcpt:440
  bool isPeerTyping(int conversationId);                      // MP:861
  bool isPeerRecordingVoice(int conversationId);              // MP:864
  void peerMessageArrived(int conversationId);                // history:117-123
  ModuleSignal get indicatorsChanged;                         // rcpt:530,540,546
  void reset(SignalReset kind);
}

final class SignalSender implements Signals {
  SignalSender({required AccountView account, required FrameSender frames, required BoxLinkSource box,
      required MessageRows store, required ChatDirectory chats, required TimelineRead timeline,
      required HeldRows rows, required UnsentPromotion unsent, Random? random});
}
```

**Ports.**
- **`MessageRows` is needed, but only as the plan's storage port (plan §2 rule 6), not as a row writer.** It has 5 members, each returning the provider's own nullable `Future` with no `async`. `EncryptionSignalPort` implements it, so the provider keeps ONE holder (handbook §2: "A port is the ONE holder"):
  - `isWired`
  - `oweDelivered(own, peer, wire)` → `oweBoxDelivered`
  - `owedDelivered(own)` → `boxOwedDelivered`
  - `dropOwedDelivered(own, peer, wires)` → `dropBoxOwedDelivered`
  - `dropOwedOfPeer(own, peer)` → `dropBoxOwedOfPeer`
  - `keptSends(own, conversationId)` → `boxUnsent`

  These are `encryption_provider.dart:2001-2017,2050`. That file is called, never edited. Everything else the plan puts on `MessageRows` (records, tombstones, seen marks) joins it in 2.3/2.4, with the code that uses it.
- **The row scan reads `TimelineRead` (`services/messaging/timeline.dart:23`), the timeline's existing read-only interface; no new port.** The scan needs `rows` and `openConversationId`. A third, narrower interface would be code for nothing: `TimelineRead` already cannot write.
- **`ChatDirectory` gains three members:**
  - `int? get shownConversationId` — the test override, else `provider?.activeConversationId`
  - `bool get clientHidden` — `provider?.isClientVisible == false`
  - `int? peerIn(int conversationId, {required int own})` — `getConversationById` plus `getOtherUserId`

  `ConversationsChatDirectory` gains `int? activeOverride`, which takes the field `_activeConversationIdOverrideForTest` (MP:189). Without this the scan needs a closure into the shell for "which chat is shown" (`rcpt:207`, `MP:184-186`).
- **`AccountView` gains `bool get disposed`.** `rcpt:73` and `rcpt:135` test disposal without an account id, which `isLive(own)` cannot express. `AccountScope` already has the getter (`account_scope.dart:27`).
- **`FrameSender` is passed as the concrete module** (module → module); the module calls `route`, `seal`, `deliverOne` and `noteAnswers` (`rcpt:380,391,407,417`).

**Who constructs it.** The shell does, in a field initializer next to `_frames` (MP:476-483):
```dart
late final SignalSender _signals = SignalSender(account: _account, frames: _frames, box: _boxLinks,
    store: _signal, chats: _chats, timeline: _timeline,
    rows: _ShellHeldRows(this), unsent: _ShellUnsentPromotion(this))
  ..indicatorsChanged.listen(notifyListeners);
```
- `_ShellHeldRows` is a private class of about 10 lines placed in `box_actions`, next to `_heldBoxTarget`. `_ShellUnsentPromotion` is about 10 lines placed in `box_local_rows`, next to `_promoteConfirmedUnsent`. Each forwards with no `async`, and each is deleted by the PR that moves the code it forwards to.
- Neither adapter is a field of the shell, so neither counts in S, W or M.

**Where `receiptsAndTyping` goes.** Into the module, as a mutable `bool Function()` with the default `() => false`, as today (MP:592). It is a closure into `SettingsProvider`, not into the shell.
- The shell keeps a get/set pair that forwards to it. A pair, because a setter alone trips `avoid_setters_without_getters`, which `very_good_analysis` enables; the lint ratchet must not rise.
- `conversations_screen.dart:290` and all 18 test uses only assign (`rg`), so nothing outside the shell changes.
- `boxOwedRandom` gets the same get/set pair (17 assignments in test bodies, `messaging_provider_box_receipts_test.dart:532-965`).

## 2. State it owns

| Field | Today | Note |
|---|---|---|
| `receiptsAndTyping` (wiring) | MP:592 | shell keeps a forwarding get/set |
| `boxOwedRandom` | MP:597 | shell keeps a `@visibleForTesting` forwarding get/set |
| `_boxOwedTimer` | MP:601 | |
| `_boxOwedDue` | MP:607 | also written at box_pump:506 → `forgetPeer` |
| `_boxOwedFlushing` | MP:610 | no reset clears it, as today (only `rcpt:173`) |
| `_boxOwedRerun` | MP:614 | |
| `_boxReadReported` | MP:620 | |
| `_boxTypingSentAt` | MP:627 | |
| `_boxVoiceResends` | MP:631 | |
| `_boxVoiceTimers` (DEEP) | MP:634 | one reset with the field above: `_cancelBoxVoiceTimers` rcpt:353-359 |
| `_typingStatus` (DEEP) | MP:654 | written by rcpt:525,528 and history:117,120 |
| `_typingTimers` (DEEP) | MP:655 | rcpt:524-529, history:118-119 |
| `_partnerRecordingVoice` (DEEP) | MP:656 | rcpt:536-543, history:122 |
| `_activeConversationIdOverrideForTest` (DEEP) | MP:189 | moves into `ConversationsChatDirectory`, NOT into the module |

Also moving: the constants `rcpt:9-28`, `_boxWireKey` (`rcpt:22`), and `_deliveryStatusRank` (MP:106-119), whose only caller is `rcpt:509`.

**What stays on the shell, and why:**
- `_boxSeenMarked` (MP:624): the decision-73 seen mark, written by `_markBoxChatSeen` (`box_local_rows:525-526`). It is not a receipt, and it goes with the stored-rows code.
- `_heldBoxTarget`, `_replaceBoxRow` and `_showBoxRow` (`box_actions:443-492`): the action code and the reader share them; plan row 2.2-2 keeps optimistic row edits until 2.4.
- `_promoteConfirmedUnsent` (`box_local_rows:295-360`): it reads and claims the four send guards in one synchronous step (lines 318-325). That is outbox code (2.3-1).
- Each of these is reached only through the two ports in §5.

## 3. Reset table (`SignalSender.reset`)

The shell makes ONE call per site, placed at the site's first moved line. Nothing between the moved lines awaits, notifies or reaches the module (MP:1010-1079, 1093-1140), so moving them into one call leaves the order anyone can see unchanged.

| Kind (call site) | Cleared, each reproducing the shell line | Kept |
|---|---|---|
| `freshConnect` (`onConnect(false)`, MP:1012) | `_typingStatus` (1012); `_typingTimers` cancel + clear (1013-1016); voice re-sends and peer voice timers (1017 → rcpt:353-358); `_partnerRecordingVoice` (1018); owed timer cancel, `_boxOwedDue`, `_boxOwedRerun` (1035 → rcpt:98-103); `_boxReadReported` (1036); `_boxTypingSentAt` (1038) | `_boxOwedFlushing`, switch, random |
| `reconnect` (`onConnect(true)`, MP:1058) | 1058; 1059-1062; 1063; 1064 | owed timer and due, read-reported, typing-sent-at |
| `disconnect` (`onDisconnect`, MP:1085) | `_typingTimers` cancel + clear (1085-1088); voice timers both ways (1089) | **`_typingStatus` and `_partnerRecordingVoice` stay** (today's quirk: the indicator stays on until a connect) |
| `signOut` (`clearAll`, MP:1095) | 1095; 1096-1099; 1100; 1101; 1130; 1131; 1133 | flushing, switch, random |
| `dispose` (`dispose`, MP:1176) | owed timer cancel, due, rerun (1176) | the disconnect part already ran through `onDisconnect()` at MP:1175, which stays (`_account.dispose()` at MP:1169 runs first, as today) |

**Shell test** (`test/providers/messaging_shell_signals_test.dart`, through `MessagingShell`, never naming the provider):
- An inbound message is drained (`onBoxReadsIdle`) and an inbound `typ t on` is shown. Then `clearAll` and sign-in again.
  - Expected: after 45 s of fake time no `rcpt d` frame left, the owed record still holds the wire, `isPartnerTyping` is false, and a typing call right after the new sign-in sends a frame (throttle cleared).
- A second case uses `reconnect`: the typing throttle holds and the owed batch still leaves at its moment.
- Mutants: the kind at MP:1095 swapped to `reconnect` turns case 1 red; the kind at MP:1058 swapped to `freshConnect` turns case 2 red.

## 4. Call sites changed

**Shell library (each becomes `_signals.X`), 19 lines:**
- `box`:352 → `take`
- `box_store`:261, 271, 338 → `oweDelivered`
- `box_pump`:71 → `attemptOwed`; `box_pump`:506-508 → `forgetPeer(own, friend)` (`_boxResendDue.remove` at 505 stays first)
- `box_send`:237 → `flushOwed`
- `actions`:29 and `box_local_rows`:89 → `reportRead`
- `send`:534, 542 → `typing`, `recordingVoice`: bodies only; the names and signatures of the composer members stay
- `history`:117-123 → `peerMessageArrived`; the `notifyListeners()` at 124 stays in the shell
- MP:381, 384 (lists-ready) and MP:908 (`cp.onClientVisible = _signals.reportShownChatRead`)
- MP:861, 864 (`isPartnerTyping` and `isPartnerRecordingVoice` forward; the fakes at `chat_detail_header_status_test.dart:35-38` override them, so the names stay)
- the 5 reset sites of §3
- MP:184-186 and MP:850 (the override, now read and written through `_chats`)

**Added to the shell:** `void onBoxReadsIdle() => _signals.onReadsIdle();`. `connection_provider.dart:596` tears it off and 22 test uses call it, so keeping the name costs 0 ledger rows. It is deleted in phase 3, when the `BoxSession` listener replaces the wiring at CP:596.

**Not changed:** `ConnectionProvider`, every screen, and `conversations_screen.dart:290` (the setter keeps the name).

**Existing test bodies edited: NONE.**
- Every test touch-point keeps its name: `receiptsAndTyping =` (18 uses in 10 files), `boxOwedRandom =` (17), `onBoxReadsIdle` (22), `isPartnerTyping` / `isPartnerRecordingVoice`, `setActiveConversationIdForTest` (34 uses in 23 files), `sendTypingIndicator` / `sendRecordingVoiceIndicator`.
- The composer test `chat_input_bar_attachment_test.dart` overrides none of these (its `@override` list was checked).
- 0 §7 ledger rows.

**Tooling changes:**
- `scripts/messaging-mutants.mjs` re-points 4 faults whose text moves: N13 (`rcpt:513`), F101 (`rcpt:500`), N02 and N03 (anchored on `history:123-124`, which becomes `_signals.peerMessageArrived(msg.conversationId);\n    notifyListeners();`).
- `scripts/messaging-fields.json`: 13 state entries and 1 wiring entry removed, `_signals` added to `modules`.

**Three commits.**
1. The interfaces, `ModuleSignal`, `MessageRows` on `EncryptionSignalPort`, the `ChatDirectory`/`AccountView` members, a temporary adapter part `messaging_provider.signals_adapter.dart` (`_SignalsAdapter implements Signals`, no `async`, forwarding to the old privates and fields), and every call site above.
   - Commit 1 also turns `rcpt:530`, `rcpt:540` and `rcpt:546` into `_signals.indicatorsChanged.raise()`, with the shell listening. Behaviour is equal, and commit 2 can then observe the signal.
2. `test/services/messaging/signal_sender_test.dart` through a temporary `@visibleForTesting Signals get signalsForTest`.
   - setUp-level closures `seedShown(rows)`, `rowStatus(wire)` and `setViewing(id)`: commit 2 backs them with the provider, commit 3 with `OpenChatTimeline` plus `FakeHeldRows` / `FakeUnsentPromotion` from a new `test/support/signal_fakes.dart`, which never imports the provider.
   - Frames are counted on the `box_send_fakes.dart` outbox in both commits.
3. The real `SignalSender` gets the moved code, the adapter part and `signalsForTest` are deleted, and `rcpt` is deleted.

## 5. Still reaching the shell at merge

| Dependency | Reaches | Removed by |
|---|---|---|
| `HeldRows.held` | `_heldBoxTarget` (box_actions:443): timeline, record rebuild `_boxRowFrom`, chat list | 2.4 (the row reader/writer; ActionSender 2.2-2 needs the same port and reuses it) |
| `HeldRows.replace` | `_replaceBoxRow` (box_actions:482) → `_showBoxRow` (:474-480, notifies), `_persistDecryptedContent` | 2.4 |
| `UnsentPromotion.promote` | `_promoteConfirmedUnsent` (box_local_rows:295), which claims the four send guards | 2.3-1 (`MessageOutbox` implements it) |

- Inherited and not new: `FrameSender` waits on the shell-built `_boxLists` (plan row 2.1-3). It is already listed, for 2.4.
- **Not dependencies:**
  - the signal listener (owner item 3);
  - the switch closure (it reaches `SettingsProvider`);
  - the shell → module calls listed in §4.
- **Why the list cannot be empty in this PR.** Both outbound read reports (`rcpt:283-292`) and inbound receipts (`rcpt:492-513`) rewrite a shown row. That write is timeline + decryption cache + chat preview + reply re-enrich + notify + persist (box_actions:474-492): reader territory.
- **The choice that adds `UnsentPromotion`.** Moving the inbound receipt take (`rcpt:440-515`, 76 lines) adds this one port member. §10 says whether I would pay it.

## 6. Notifications

| Site in moved code | How it is kept |
|---|---|
| `rcpt:530` (the typing indicator expires in a timer) | `indicatorsChanged.raise()` at the same line, after the same two writes |
| `rcpt:540` (the voice indicator expires in a timer) | `raise()` after `remove` / `remove` |
| `rcpt:546` (end of `_showBoxTyping`, inside `take`, before its first await) | `raise()`; the shell's `notifyListeners` runs in the same stack, so the reader's caller sees it as today |

- That makes **3 raise sites and 1 signal**. The library's `notifyListeners()` sites go from 64 to 61; the shell registers 1 listener, as a tear-off.
- **Unmoved notifications reached from moved code:** `_showBoxRow` (box_actions:479), through `HeldRows.replace`, and the promote path's `_markMessageFailed` / `_showPromoted`. They stay in the shell, in the same order and the same stack.
- `history:124` stays in the shell, after `peerMessageArrived`.
- `ModuleSignal.raise` has no `try`. `ChangeNotifier.notifyListeners` still catches its own listeners' errors, exactly as today.

## 7. Numbers (baseline: `node scripts/messaging-metrics.mjs` run on `777188e7`: L 11,420, S 66, W 10, M 7, P 119, libraryVars 1, notify sites 64)

- **ΔS −13** (66 → 53): the 8 brief fields plus `_boxVoiceTimers`, `_typingStatus`, `_typingTimers`, `_partnerRecordingVoice` and `_activeConversationIdOverrideForTest`. That makes S ≤ 48 reachable: 53 − 4 (2.2-2) − 7 (2.2-3) = 42.
- **ΔW −1** (10 → 9): `receiptsAndTyping`.
- **ΔM +1** (7 → 8): `_signals`, with about 540 lines of logic behind it (owner item 18 met).
- **ΔP 0** (119):
  - `onBoxReadsIdle` moves from the extension to the class;
  - `receiptsAndTyping` and `boxOwedRandom` go from fields to get/set pairs, and a pair counts once (`messaging-metrics.mjs:23`);
  - the extension `MessagingBoxReceipts` declares no other public name.
- **libraryVars 0.**
- **ΔL ≈ −605** (11,420 → about 10,815).
  - Removed: `rcpt` 548; the field block MP:586-621 and 626-635 (46); the indicator block MP:652-658 (7); `_deliveryStatusRank` MP:106-120 (15); the override (−3); resets 10→1, 7→1, 5→1 and 10→1 (−28); history 7→1 (−6); pump 3→1 (−2). That is 655 lines.
  - Added: the `_signals` initializer (about 14), 2 get/set pairs with docs (about 10), `onBoxReadsIdle` (3), the 2 shell adapters (about 24). That is about 51 lines.
  - This is an estimate made by counting lines; the measured number is the commit-3 baseline diff.
  - About 2/3 of the release-2 L gap (−920) comes from this PR.

## 8. Mutants for commit 2 (anchors on the old code; re-pointed into `signal_sender.dart` in commit 3)

| Id | Fault | New test that goes red |
|---|---|---|
| S01 | rcpt:54 `if (value == null) key,` → `key,` | "an earlier drain keeps its own moment": drain A at 45 s, drain B at 10 s with 2 s; A's wire goes at 45 s, not 12 s |
| S02 | rcpt:144 `if (!_boxOwedFlushing.add(peer))` → `if (!_boxOwedFlushing.add(peer) && false)` | "two flushes of one peer send one frame" (the first is held at `deliverOne`) |
| S03 | rcpt:174 `_boxOwedRerun.remove(peer) &&` → `false &&` | "a wire released during a flush goes without a new trigger" |
| S04 | rcpt:137 the `removeWhere` deleted | "an own message carries the waiting confirmations at once" (`flushOwed(includeWaiting: true)`) |
| S05 | rcpt:170 `if (taken)` → `if (true)` | "a refused confirmation stays owed" (fake outbox refuses; store still names the wire) |
| S06 | rcpt:156 the `_boxReadReported` branch deleted | "a wire reported read gets no rcpt d and leaves the record" |
| S07 | rcpt:260-262 loop body deleted | "a read report no device took is named again on the next show" |
| S08 | rcpt:205 deleted | "a hidden app reports nothing" (`clientHidden` true → 0 frames, rows unchanged) |
| S09 | rcpt:208 deleted | "only the chat on screen is reported" |
| S10 | rcpt:226 `!on \|\|` deleted | "switch off: shown messages become read, no frame" |
| S11 | rcpt:311 `< _boxTypingEvery` → `< Duration.zero` | "two keystrokes within 5 s send one typing frame" |
| S12 | rcpt:330 deleted | "start, stop, start: one re-send timer" (fakeAsync, count frames over 10 s) |
| S13 | rcpt:467-470 deleted | "switch off: an inbound rcpt r moves no row" |
| S14 | rcpt:509-512 deleted | "rcpt d after read leaves the row read" |
| S15 | rcpt:546 `notifyListeners()` deleted (commit 2: the `raise()`) | "one indicatorsChanged per typing frame taken" |
| S16 | MP:1085-1089 reset adds `_typingStatus.clear()` | "disconnect keeps the peer's typing shown" (reset(disconnect) → isPeerTyping true) |
| S17 | MP:1131 deleted (signOut keeps read-reported) | "after sign-out a shown message is reported again" |
| S18 | MP:1176 deleted | "no rcpt d after dispose" (fakeAsync 45 s, 0 frames) |
| S19 | box_pump:506 deleted | "an ended friend's waiting confirmations never go" |
| S20 | rcpt:113 `\|\| peer == own` deleted | "a sibling's sent copy owes nothing" |

Plus: shell-test mutants on MP:1095 and MP:1058 (§3); N02, N03, N13 and F101 re-pointed, each still red.

## 9. Risks on a device, and the test that catches each

1. **The signal listener is not registered, or is registered after lazy construction.** The typing dots stay on or never show. Caught by S15 and the receipts test's `isPartnerTyping` expiry checks (`messaging_provider_box_receipts_test.dart:1476-1519`).
2. **An adapter or port written `async`, or a port that returns a non-null `Future` where today awaits `null`.**
   - Example: `await _encryptionProvider?.dropBoxOwedDelivered` (rcpt:268) becomes `await port.drop…()`. The turn count changes, so the order of `rcpt r` frames against the row writes moves.
   - Caught by: `messaging_shell_notifications_test.dart` "a receipt for a sent message" (lines 270-290) and the N-series; a review rule: every port member is `=>` with no `async`.
3. **The scan stops being synchronous** (an await between rcpt:215 and rcpt:226). Two shows each name the same wire. Caught by "a second show before it settles names it no second time" (new test) and S07.
4. **The reset is merged in a way that drops the disconnect quirk** (the indicator kept on). Caught by S16.
5. **Dispose order.** A timer is armed after `_account.dispose()`, so a frame goes out from a dead shell. Caught by S18 and `rcpt:73` via `AccountView.disposed`.
6. **The promote moves behind the port, and the kept sends are read twice per receipt or not lazily.** This would bring back the F1 baseline bug (a red row that went out). Caught by F101 / F102 (re-pointed, `messaging_provider_box_receipts_test.dart`).
7. **The provider is replaced in the middle of a flush.** The port reads `provider` on each call, while rcpt:134 captures it once. This is safe today: the one caller (`conversations_screen.dart:282`) passes the app-wide singleton. It is pinned in a test that wires twice with the same instance; the risk is named, not mitigated.
8. **The override moves to `ChatDirectory`, and `activeOverride ?? provider.activeConversationId` is evaluated in the wrong order.** The 34 uses of `setActiveConversationIdForTest` in 23 test files then see the provider's chat instead of the forced one. Caught by S09 and by those 23 files, which stay unedited.

## 10. Verdict on the constraint

- **Mostly yes.** The outbound half and the inbound typing indicators belong together: `_cancelBoxVoiceTimers` resets both directions in one line (rcpt:354), and so do the constants. Splitting them would leave a reset across two owners.
- **The override move I would keep:** it is what keeps "which chat is shown" off the shell.
- **One change without the constraint:** I would NOT move the inbound receipt take (`rcpt:440-515`). It decides nothing a module owns: it finds OUR row, rewrites it (2.4) and, when no row is held, claims a kept send through the four outbox guards (2.3-1).
  - Moving it costs the whole `UnsentPromotion` port, which reaches the shell, and buys only about 76 lines.
  - Instead the module would own only the switch gate and the parse (rcpt:445-470), and hand an accepted receipt back to the shell: `E2eReceipt? acceptReceipt(type, plaintext)`. That leaves `HeldRows` as the only shell dependency.
- **Owner question (rule 8):** this PR edits the BODIES of `sendTypingIndicator` / `sendRecordingVoiceIndicator` (send:533-546). The names, signatures and behaviour stay. It still needs his explicit OK, because they are composer-facing.

## Facts (re-open these)

- `rcpt` is 548 lines and has exactly one public name, `onBoxReadsIdle` (rcpt:51); the extension is `MessagingBoxReceipts` (rcpt:44).
- `_deliveryStatusRank` (MP:106) has exactly one caller, rcpt:509-510.
- `_boxOwedFlushing` (MP:610) is never cleared by any reset; only `rcpt:173` removes from it.
- `onDisconnect` (MP:1083-1090) cancels the typing timers but does NOT clear `_typingStatus` / `_partnerRecordingVoice`, so a shown indicator survives a disconnect until the next connect.
- `dispose` calls `onDisconnect()` (MP:1175) and then `_cancelBoxOwedTimer()` (MP:1176), after `_account.dispose()` (MP:1169).
- `AccountView` has no `disposed` (`account_scope.dart:1-11`); `rcpt:73` and `rcpt:135` need it.
- `ChatDirectory` has one member, `conversationWith` (`chat_directory.dart:11`); the only implementer is `ConversationsChatDirectory`; `frame_sender_test.dart:98` builds it real.
- `avoid_setters_without_getters` is on (`very_good_analysis` 10.x, `analysis_options.yaml:6`); `friends_provider.dart:141` documents working around it; `encryption_provider.dart:456` (`set keyChangeWarnings`) is an existing setter-only member.
- `receiptsAndTyping` is only ever assigned outside the shell: lib `conversations_screen.dart:290`; tests in 10 files, 18 uses.
- Mutants anchored in code this PR moves: N13 (`messaging-mutants.mjs:333`), F101 (:478), N02 and N03 (:268, :274, on `history:123-124`).
- `_promoteConfirmedUnsent` reads `_userDeletedTempIds`, `_boxInFlight`, `_emittedSendTempIds` and `_pumpOwned` in one synchronous step (box_local_rows:318-325).
- The metrics on `777188e7` give L **11,420**, not the 11,411 of the release-1 review: master moved after `525638a5`.

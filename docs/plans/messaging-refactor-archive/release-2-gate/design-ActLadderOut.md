# PR 2.2-2 design: `OwedFrameLadder` + `ActionSender` (constraint: the ladder is its own module)

Master `777188e7`. All paths are under `frontend/` unless marked otherwise. Every `file:line` was re-opened on this commit.

**Verdict.** One PR with two modules, each one a real module under plan §4's M rule. The ladder (`OwedFrameLadder`) sits directly on `FrameSender` and owns the owed retries and the send counter. `ActionSender` owns the action send, the supersede map and the failure stream. S falls by 4, M rises by 2, W and P stay equal, and L falls by about 340. No notification moves, because the moved code has none. No screen line or existing test body changes. Release 2 stays at 3 PRs.

## 1. Interface, ports, construction

```dart
// services/messaging/owed_frames.dart
/// Frames some device took and some did not (E19l; messages too since E93a):
/// resent from 30 s, 2, 10, 30 min (last repeats), given up after 30 d or an account switch.
abstract interface class OwedFrames {
  int nextSeq();                       // today `++_boxActionSendSeq` (box_actions:176, box_send:242)
  void owe(String key, {required int seq, required int peer, required bool message,
      required String json, required String copyJson,
      required Set<int> peerDevices, required Set<int> siblings});   // today _oweBoxFrames
  void drop(String key);               // today _dropBoxActionRetry
  void retryNow();                     // today _retryBoxActionsNow
  void reset(SendReset kind);          // SendReset from frame_sender.dart (freshConnect|signOut|dispose)
}
final class OwedFrameLadder implements OwedFrames {
  OwedFrameLadder({required AccountView account, required BoxLinkSource box, required FrameSender frames});
}

// services/messaging/action_sender.dart
abstract interface class BoxActions {
  /// Today _sendBoxAction, body verbatim: true when ANY device took a frame.
  Future<bool> send(int conversationId, String type, WireKey target,
      {required DateTime sentAt, String? emoji, bool? on, String content = ''});
  Stream<BoxActionFailure> get failures;            // today the shell's controller
  void reportFailure(BoxActionFailure failure);     // today _boxActionFailed
  void reset(SendReset kind);
}
final class ActionSender implements BoxActions {
  ActionSender({required AccountView account, required BoxLinkSource box, required ChatDirectory chats,
      required FrameSender frames, required OwedFrames owed});
}

// services/messaging/chat_directory.dart (one method added; no test fake implements the port today)
int? peerOf(int conversationId, {required int own});
// ConversationsChatDirectory: provider?.getConversationById(id) mapped through conv_helpers.getOtherUserId(c, own)
```

- **Ports and modules used:** `AccountView`, `BoxLinkSource`, `FrameSender`, `ChatDirectory`, plus `clock`, `Timer` and `e2eFlowLog`. All of them exist already. `WireKey` is a typedef imported from `encryption_service.dart:149`. That is an import only; the file is not edited.
- **The shell constructs both**, as it does `_frames` (`messaging_provider.dart:506-513`):
  - `late final OwedFrameLadder _owed = OwedFrameLadder(account: _account, box: _boxLinks, frames: _frames);`
  - `late final ActionSender _actions = ActionSender(account: _account, box: _boxLinks, chats: _chats, frames: _frames, owed: _owed);`
- **What moves with the ladder:**
  - `_boxActionKey` is NOT part of it. It is action-specific and goes to the action file.
  - `_boxActionRetryDelays` (`box_actions.dart:62`), `_boxActionRetryLife` (`:71`), `_BoxActionRetry` (`:79-108`) and the functions `_retryBoxAction`, `_resendBoxAction`, `_oweBoxFrames` (`:375`), `_scheduleBoxActionRetry` (`:407`), `_retryBoxActionsNow`, `_dropBoxActionRetry` and the ladder half of `_dropBoxActionRetries` (`:286-433`).
- **What moves with `ActionSender`:** `_boxActionKey` (`:54-58`), `_sendBoxAction` (`:150-284`) and `_boxActionFailed` (`:435-437`).
- **What stays in `box_actions.dart`:** the inbound half (`_takeBoxAction`, the park, `_applyBoxAction`, `_applyBoxDelete`, `_clearBoxQuotes`), which belongs to `InboundReader` in 2.4. Also the five optimistic wrappers `_reactOverBox`, `_editOverBox`, `_deleteOverBox`, `_pinOverBox` and `_unpinOverBox`.
- **The one behaviour-relevant rewrite: the chat lookup.**
  - `_sendBoxAction` reads the chat with `_conversationsProvider?.getConversationById(...)` (`box_actions.dart:177`) and `conv_helpers.getOtherUserId` (`:184`).
  - The module asks `chats.peerOf(conversationId, own: own)` AFTER the `own == null` check instead. The null cases are the same: no provider or no chat gives `failed('no_box')`.
  - `getOtherUserId` returns 0 only for a null own (`conversation_helpers.dart:6-9`), and own is non-null there.
  - The seq is still taken FIRST (`:174`), before any check, so failed sends still use up a number, as today.

## 2. State it owns

| Field | Where today | New owner | Why |
|---|---|---|---|
| `_boxActionRetries` | `messaging_provider.dart:575` | ladder (`_retries`) | the owed frames of actions and messages |
| `_boxActionSendSeq` | `messaging_provider.dart:580` | ladder (`_seq`, via `nextSeq()`) | one counter shared by the action path (`box_actions.dart:174`) and the message path (`box_send.dart:242`). Two counters would change the `seq` that `BOX_ACTION_RETRY_EXPIRED` logs (`box_actions.dart:296`) and the supersede order. The only thing that draws from both paths is the ladder. |
| `_boxActionSends` | `messaging_provider.dart:579` | ActionSender (`_newestTaken`) | the supersede rule (`box_actions.dart:259-260`). Only actions write it; messages never do (`box_send.dart:239-250`). |
| `_boxActionFailures` | `messaging_provider.dart:569-570` | ActionSender (`_failures`, a broadcast controller) | written only by `reportFailure` |

**What stays on the shell:**
- The getter `boxActionFailures` (`messaging_provider.dart:584`) becomes `=> _actions.failures`. The screen keeps reading `_messaging.boxActionFailures.listen(...)` (`screens/chat_detail_screen.dart:210`) with no edit, so P stays equal.
- The `reportFailure` calls stay with their callers. The six report sites (`box_actions.dart:853,878,888,947,966,985`) stay in the shell's optimistic wrappers. They decide WHEN to report, after a revert (`:850-853`, `:964-966`), and that is ordering the module must not take (§9 R2).
- `_pendingEdits` and every optimistic row or pin edit stay in the shell until 2.4, as the plan's row 2.2-2 says. **No cheaper honest cut exists:**
  - The wrappers call `_showBoxRow`, which notifies (`:473-478`), `_replaceBoxRow` and the persist (`:482-`), `_heldBoxTarget`, which reads the records (`:443`), `_revertPendingEdit` (`:851`), and the `ConversationsProvider` pin calls.
  - Moving them needs the `MessageRows` port AND rule-4 signals for 2 notifies. That is 2.4's work, and doing it here makes this PR the size of 2.4.

## 3. Reset table

The shell calls each module where `_dropBoxActionRetries()` stands today. It adds one fresh-connect call next to `_frames.reset(SendReset.freshConnect)` (`messaging_provider.dart:1033`) so that the shell test can kill a scope swap at the call site (handbook §2).

| Kind | Ladder | ActionSender | Shell line reproduced |
|---|---|---|---|
| freshConnect | nothing | nothing | `onConnect(false)` (`:1008-1045`) touches none of the 4 fields |
| reconnect | (not called) | (not called) | `onConnect(true)` else-branch (`:1046-1075`): none |
| disconnect | (not called) | (not called) | `onDisconnect` (`:1083`): none (grep shows the only uses are `:1135,1178,1183`) |
| signOut | cancel every timer, clear `_retries`; `_seq` KEPT | clear `_newestTaken`; failures stay OPEN | `clearAll` `:1135` → `_dropBoxActionRetries` body `box_actions.dart:427-433` (cancel loop, `clear`, then sends `clear`) |
| dispose | same as signOut | clear `_newestTaken`, then `close().ignore()` the controller | `dispose` `:1178` (drop) and `:1183` (close) |

- **Order.** In `clearAll`, `_owed.reset(signOut); _actions.reset(signOut);` replace `:1135`. That is today's order: retries first, then sends (`box_actions.dart:428-432`), between `_cancelDelayedRetryIfAny` (`:1134`) and `_frames.reset` (`:1136`).
- **Dispose.** `_owed.reset(dispose)` replaces `:1178`. `_actions.reset(dispose)` replaces the close at `:1183`, so the close keeps its exact place. Clearing the supersede map therefore moves 4 synchronous lines later (`:1179-1182`: frame reset, catch-up reset, sound and tick dispose). None of them reads or writes it.
- **The seq is never reset**, as today; no reset line names it.
- **Shell test (new):** `test/providers/messaging_shell_owed_frames_test.dart`, through `MessagingEntryPoints` and `MessagingShell` only.
  - (a) Bob's device 2 refuses (`shell.box.refuse`, `test/support/box_send_fakes.dart:232`) and `'one'` is sent. Then `onConnect(false)` + `refreshDeviceLists`: device 2 gets `'one'` again.
  - (b) Same start, then `clearAll` + `signIn(same user)` + `refreshDeviceLists`: device 2 gets nothing more.

## 4. Call sites changed

| File | Sites | Change |
|---|---|---|
| `providers/messaging/messaging_provider.box_actions.dart` | 5 (`:793,828,881,952,976`) | `_sendBoxAction(` → `_actions.send(` |
| same | 6 (`:853,878,888,947,966,985`) | `_boxActionFailed(` → `_actions.reportFailure(` |
| same | blocks `:54-108`, `:150-437` | deleted (moved) |
| `providers/messaging/messaging_provider.box_send.dart` | 1 site `:240-249` + doc `:91` | `_oweBoxFrames(` → `_owed.owe(`, `seq: ++_boxActionSendSeq` → `seq: _owed.nextSeq()` (same evaluation point: argument order is unchanged) |
| `providers/messaging_provider.dart` | `:410`, `:1033` (+2), `:1135`, `:1178`, `:1183`, fields `:567-581`, getter `:584`, +2 imports, +2 module fields | as §3 |
| `services/messaging/chat_directory.dart` | +1 interface method, +1 adapter method | the `// ignore: one_member_abstracts` (`:7`) is deleted (no longer true) |
| `ConnectionProvider` | 0 | — |
| `screens/chat_detail_screen.dart` | 0 | reads the kept getter (`:210`) |
| tests: existing bodies | **0** | `test/providers/messaging_provider_box_actions_test.dart:364` reads `p.boxActionFailures`, which is kept. The retry tests there (`:618-840`, fakeAsync `:847-895`, edit `:1027-1074`) and in `messaging_provider_box_send_test.dart` (`:255-349`) only call fixed entry points and `refreshBoxDeviceLists`. **No §7 ledger rows.** |
| tests: new | 3 files | `test/services/messaging/owed_frame_ladder_test.dart`, `.../action_sender_test.dart`, the shell test of §3 |

**Commits:**
1. The two interfaces, an adapter part `messaging_provider.box_actions_port.dart` with non-`async` forwards (`send(...) => _p._sendBoxAction(...)`, `nextSeq() => ++_p._boxActionSendSeq`), and every call site above switched to `_owed` / `_actions`, which are typed as the interfaces.
2. Tests through two `@visibleForTesting` getters. Their setUp builds the shell with `refuse` and `full` from the shared `ShellBox`.
3. The real classes. The tests build `FrameSender` over `EncryptionSignalPort` and `ConversationsChatDirectory` with the same fakes (as `test/services/messaging/frame_sender_test.dart:98` does), so only setUp changes. The adapter and getters are deleted.

## 5. Still reaching the shell at merge

- Ladder: **nothing**. Its dependencies are `AccountView`, `BoxLinkSource` and `FrameSender`, all modules.
- ActionSender: **nothing**. `ChatDirectory` is the port that holds `ConversationsProvider` (`messaging_provider.dart:500`, `:175`). It is not the shell.
- Inherited through `FrameSender`: its one listed dependency, `_boxLists`, built by the shell with callbacks (`messaging_provider.dart:346`; plan row 2.1-3), is removed in 2.4. It is listed here so that no one calls these two modules "clean" on a transitive technicality.
- Shell → module edges (allowed; listed for the reviewer):
  - the five optimistic wrappers and six `reportFailure` callers (they leave in 2.4);
  - `refreshBoxDeviceLists` → `retryNow` (`:410`);
  - the message send → `owe` (`box_send.dart:240`; leaves with `MessageOutbox` in 2.3-1).

## 6. Notifications

The moved code has **zero** `notifyListeners()`: the only two in the file are at `box_actions.dart:478` (`_showBoxRow`) and `:745` (`_clearBoxQuotes`), both outside `_sendBoxAction` (`:150-284`), the ladder (`:286-433`) and `_boxActionFailed` (`:435-437`). Every notify of the action flow stays in the shell: `_showBoxRow` (`:478`), `_clearBoxQuotes` (`:745`), and the pin and edit reverts in the providers they call. The failure stream is a broadcast `StreamController` (`messaging_provider.dart:569-570`), not a notifier. Its `add` keeps its place, AFTER each revert, because the call stays at the caller. No rule-4 signal is needed.

## 7. Numbers

Counted from the blocks above. The baseline is `scripts/messaging-metrics-baseline.json`: S 66, W 10, M 7, P 119.

| | Δ | How |
|---|---|---|
| S | **−4** (66 → 62) | the 4 fields, all in `scripts/messaging-fields.json:73-76` as state |
| W | 0 | no wiring field added or removed |
| M | **+2** (7 → 9) | `_owed`, `_actions`: `late final` of `services/messaging` types (M counts `final`; `late final` as `_frames` already, `messaging_provider.dart:506`) |
| P | 0 | `boxActionFailures` kept as a forward; nothing public added |
| libraryVars | 0 | the moved top-levels are `const` or functions |
| L | **≈ −340** | removed: `box_actions.dart:54-109` (56) + `:150-438` (289) = 345; shell fields `:567-581` −15, +10 for 2 documented module fields, +2 imports, reset lines +2 (fresh connect) +1 (signOut) +0 (dispose: 1→1, 1→1) ⇒ ≈ −345 |

**M rule.** The ladder moves the logic that reads and writes `_retries`/`_seq` (≈150 lines). `ActionSender` moves `_sendBoxAction`, the only reader and writer of the supersede map, plus the failure stream's guarded add. Neither is a bare wrapper.

**Release budget.** One PR keeps release 2 at 3 PRs (budget 3, cap 5).

**Why not two PRs.**
- Neither half is independently honest. A ladder-only PR moves `_seq`, but `_sendBoxAction` would then call `_owed.nextSeq()` from the shell. That is fine, but it leaves `_boxActionSends` and `_boxActionFailures` behind for a 4th PR, which overruns the plan's budget (stop rule, program §3.4).
- Both halves are under 300 moved lines in total, smaller than 2.1-3 (about 400).
- The ledger keeps them apart (ids L.. and A..), and each module has its own test file.

## 8. Mutants for commit 2 (each red in the named new test)

| Id | Fault | Red test |
|---|---|---|
| L01 | first delay `seconds: 30` → `seconds: 60` (`box_actions.dart:63`) | ladder: "first retry at 30 s, not before" |
| L02 | schedule clamps to index 0 instead of `length - 1` (`:409-411`) | ladder: "after 4 refusals the wait stays 30 min" |
| L03 | life `days: 30` → `days: 31` (`:71`) | ladder: "given up at 30 d, nothing sent after" |
| L04 | owner check `retry.owner != _account.userId \|\|` removed (`:294`) | ladder: "another account signed in: owed frames dropped unsent" |
| L05 | resend seals to all route targets (filter `:331-333` removed) | ladder: "a retry goes to the refusing device alone" |
| L06 | resend removes a device on `failed` too (`:365` `continue` removed) | ladder: "a device that refuses again stays owed" |
| L07 | `\|\| retry.running` dropped (`:291`) | ladder: "retryNow during a pass in flight sends once" |
| L08 | reset(signOut) clears without cancelling timers (`:428-430` loop removed) | ladder: "owe K, reset, owe K again 10 s later: no send until 30 s after the SECOND owe" (the stale timer fires at +30 s of the first, i.e. early on the new entry) |
| L09 | resend passes `message: false` (`:360`) | ladder: "a message's owed peer frame is retried NOT quiet" (`boxFrameMode`, `frame_sender.dart`) |
| L10 | reset(freshConnect) behaves as signOut | ladder: "fresh connect keeps owed frames"; shell (a) under the call-site swap at `:1033` |
| A01 | supersede check `(… ?? 0) > send` removed (`:259`) | action: "an older send settling after a newer owes nothing" |
| A02 | owed split `i < route.targets.length` → `<=` (`:267`) | action: "a refusing sibling is retried" (it would land in the peer set and be narrowed away) |
| A03 | `copyJson` built without `to: peer` (`:220`) | action: "each sibling copy names the peer" |
| A04 | `route.targets.isEmpty` branch removed (`:202`) | action: "every peer device paused: false, nothing sealed" |
| A05 | `reportFailure` without the `isClosed` guard (`:436`) | action: "a report after reset(dispose) throws nothing" |
| A06 | reset(signOut) closes the controller | action: "a failure after sign-out still reaches a listener" |
| A07 | `peerOf` returns own instead of the other party | action: "the frames go to the chat's other party" |
| R-OW | `_owed.reset(signOut)` deleted from `clearAll` | shell (b) |

**Survivor written down:** "`_newestTaken` not cleared on sign-out" is an EQUIVALENT mutant. The seq is never reset, so every stale entry is lower than any later send, and `> send` can never be true for it. It is recorded as `survives` with this reason. No test may pin it.

## 9. Risks on a device

| # | Risk | Caught by |
|---|---|---|
| R1 | An extra event-loop turn on the edit/delete/react path, if a forward is `async` | adapter forwards are expression bodies; existing order and notification tests `messaging_shell_order_test.dart`, `messaging_shell_notifications_test.dart` (edit, delete flows) |
| R2 | A failure snackbar BEFORE the revert, if the report moved inside `send` | not done (report stays at the callers); A06 + the existing `messaging_provider_box_actions_test.dart:364` flow |
| R3 | A message's owed frame retried as an action (quiet, no wake) or the other way round | L09 |
| R4 | The retry ladder dies or doubles on a fresh connect or sign-out | L10, R-OW, shell (a)/(b) |
| R5 | The seq split across modules changes the supersede order between a message owe and an action | one counter in the ladder; A01 |
| R6 | `peerOf` resolves a different chat than `getConversationById` | A07; same provider method (`conversations_provider.dart:477-478`) |
| R7 | A stale timer retries a superseding entry early | L08 |
| R8 | The 30-day give-up or the account-switch drop is lost | L03, L04; existing fakeAsync tests `messaging_provider_box_actions_test.dart:863,880` |

**Device drive:**
- React, edit, delete-for-everyone, pin and unpin with one of Bob's devices offline (airplane mode). The action shows on the online device at once, and on the offline one after it reconnects (`refreshBoxDeviceLists` → `retryNow`).
- A text message with a sibling offline: it arrives after the sibling reconnects.
- With every device offline, a pin fails: the snackbar shows and the pin is reverted.

## 10. Verdict on the constraint

**Yes, I would choose the separate ladder without the constraint.** Its keys already cover messages (`'msg|…'`, `box_send.dart:241`). If it lived in `ActionSender`, 2.3's `MessageOutbox` would depend on the action module only for a retry, and the plan's `OUT → ACT` edge (plan §2 diagram) would exist for the wrong reason. On `FrameSender`, the ladder knows frames and devices, never rows, which matches the layer below it.

What I would change:
1. **The counter belongs to the ladder, not ActionSender.** Both paths draw from it. The constraint's wording ("ActionSender … owe") would put it on the wrong side.
2. **I considered moving the supersede map into the ladder too.** That would give `settle(key, seq) → bool`, so the ladder would own the whole question of what is still owed per key. I rejected it: supersede is ACTION semantics (last writer per type and target), messages never supersede, and it would leave `ActionSender` holding only the failure stream. Kept as the constraint says.
3. **`reportFailure` stays a separate call rather than a `reportAs:` argument of `send`.** That is the price of keeping the snackbar after the revert (R2).
4. **The plan's "1 screen line" for `boxActionFailures` is unnecessary.** A kept forward on the shell is P-neutral and hands the UI no `send`/`reset` (the same argument as `friendPermitForTest`, plan row 2.1-3 as built).

## Facts (for the lead to re-open)

- `box_send.dart:240-249`: a message owes under `'msg|${route.conversationId}|$sendToken'` with `seq: ++_boxActionSendSeq`, and never writes `_boxActionSends`.
- `box_actions.dart:174`: an action takes its seq before any check, so failed sends still use up numbers.
- `box_actions.dart:259-261`: supersede, then `_dropBoxActionRetry(key)`; `_oweBoxFrames` drops again (`:402`). The double drop is harmless and keeps the order.
- `box_actions.dart:309`: after a pass, `identical(_boxActionRetries[key], retry)` guards against a reset or supersede mid-pass.
- `box_actions.dart:407-413`: the stale-timer hazard (mutant L08). `_scheduleBoxActionRetry` cancels only `retry.timer` of the same object, and the timer closure looks the entry up by key.
- `messaging_provider.dart:1135,1178,1183`: the only reset sites. Fresh connect, reconnect and disconnect keep owed frames.
- `messaging_provider.dart:410`: the only `retryNow` caller (`refreshBoxDeviceLists`).
- `chat_directory.dart:7-11`: a one-method port that no test fake implements, so adding `peerOf` breaks nothing.
- `test/support/box_send_fakes.dart:232,270`: `SendOutbox.refuse` makes a peer device answer `failed`, which is what the shell test needs. `ShellBox` (`:435`) inherits it.
- `encryption_service.dart:149`: `WireKey` is declared there, so the module imports that file for a type only.

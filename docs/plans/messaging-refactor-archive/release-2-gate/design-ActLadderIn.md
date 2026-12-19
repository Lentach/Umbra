# PR 2.2-2 `ActionSender` — design under the constraint "the owed-frame ladder lives INSIDE ActionSender" (designer ActLadderIn, master `777188e7`)

Verdict first: the constraint is the right call for 2.2-2. The ladder, the supersede map and the shared sequence number are ONE piece of state; inside one module the seq stays one counter, the message path reaches it with one shell→module call, and nothing reaches back into the shell. S −4, W 0, P 0, M +1, L ≈ −354. No screen line, no existing test body, no fake changes.

Abbreviations: `MP` = `frontend/lib/providers/messaging_provider.dart`; `bact` = `frontend/lib/providers/messaging/messaging_provider.box_actions.dart`; `bsend` = `.../messaging_provider.box_send.dart`. Every line below was opened on `777188e7`.

## 1. Interface, ports, construction

```dart
// frontend/lib/services/messaging/action_sender.dart  (no `part of`; never imports the provider)
import '../encryption_service.dart' show WireKey;   // typedef only (encryption_service.dart:149); an import, not an edit

final class ActionSender {
  ActionSender({
    required AccountView account,   // userId read at mint/owe/retry time (bact:175,294,388)
    required ChatDirectory chats,   // peer of a chat (bact:177-184), new member peerOf
    required BoxLinkSource box,     // outbox (bact:176,323)
    required FrameSender frames,    // route/seal/deliver (bact:192,222,240,324,346,355)
  });

  /// Today's `_sendBoxAction` (bact:159-284) verbatim: mints the seq first,
  /// true when ANY device took a frame; owes the rest; supersede by key.
  Future<bool> send(int conversationId, String type, WireKey target,
      {required DateTime sentAt, String? emoji, bool? on, String content = ''});

  /// The message path's entry to the ladder (today bsend:239-249): builds the
  /// key 'msg|$conversationId|$sendToken', mints ++seq, then today's
  /// `_oweBoxFrames(..., message: true, ...)` (bact:379-404).
  void oweMessage(int conversationId, String sendToken, {required int peer,
      required String json, required String copyJson,
      required Set<int> peerDevices, required Set<int> siblings});

  /// `_retryBoxActionsNow` (bact:417-421): the shell's refreshBoxDeviceLists (MP:410).
  void retryOwedNow();

  /// Pin/edit/delete NO device took (the chat screen's snackbar).
  Stream<BoxActionFailure> get failures;
  void reportFailure(BoxActionFailure failure);   // bact:435-437 verbatim (isClosed guard)

  void reset(SendReset kind);   // reuses frame_sender.dart's enum {freshConnect, signOut, dispose}
}
```

- **Port change (one member):** `ChatDirectory` gains `int? peerOf(int conversationId, {required int own})`; `ConversationsChatDirectory` implements it as `provider?.getConversationById(id)` → `conv_helpers.getOtherUserId(c, own)`, exactly today's two calls (bact:177-184; `conversations_provider.dart:477-478`). No test fake implements `ChatDirectory` (rg: only `chat_directory.dart:17`), so nothing else breaks.
- **Why `FrameSender` concrete, no new interface:** the ladder needs only `route/seal/deliver`, the module tests build the REAL `FrameSender` over `test/support/box_send_fakes.dart` exactly as `frame_sender_test.dart:91-98` does (plan §2 rule 6). An `OwedFrames` interface (OutboundLayered §1) is NOT introduced now: its only consumer is 2.3-1's `MessageOutbox`; it is extracted there, when it has a caller (no speculative seam).
- **Constructed by the shell**, next to `_frames` (MP:506-513): `late final ActionSender _actions = ActionSender(account: _account, chats: _chats, box: _boxLinks, frames: _frames);`.
- **Module private helpers move with it verbatim:** `_boxActionKey` (bact:57-58), `_boxActionRetryDelays` (bact:62-67), `_boxActionRetryLife` (bact:71), `_BoxActionRetry` (bact:79-108), `_retryBoxAction` (289-316), `_resendBoxAction` (321-372), `_oweBoxFrames` (379-404), `_scheduleBoxActionRetry` (406-414), `_dropBoxActionRetry` (423-424), `_dropBoxActionRetries` (427-433). Uses `clock.now()` (package:clock) and `Timer` exactly as bact:295,398,413.
- Moved code reads only four shell members: `_account`, `_boxLinks`, `_conversationsProvider`, `_frames` (rg over bact:150-437) — all four become constructor ports/modules above.

## 2. State it owns

| Field | Today | In `ActionSender` |
|---|---|---|
| `_boxActionFailures` `StreamController<BoxActionFailure>.broadcast()` | MP:569-570 | `_failures` (same type, same broadcast, non-sync) |
| `_boxActionRetries` `Map<String,_BoxActionRetry>` | MP:575 | `_retries` |
| `_boxActionSends` `Map<String,int>` | MP:579 | `_sends` |
| `_boxActionSendSeq` `int` | MP:580 | `_seq` — minted by `send` (bact:174) AND by `oweMessage` (today bsend:242): one counter, as today |

**Stays on the shell, and why:**
- The optimistic row edits and their failure decisions: `_reactOverBox` (bact:776), `_editOverBox` (822), `_deleteOverBox` (872), `_pinOverBox` (940), `_unpinOverBox` (972-988). They write `_timeline`, `_pendingEdits`, `_revertPendingEdit`, the pin optimism on `ConversationsProvider`, and notify through `_showBoxRow` (bact:473-479). Plan row 2.2-2: until 2.4. A cheaper honest cut does NOT exist: it needs a row port plus a rule-4 signal for `_showBoxRow`'s `notifyListeners()` — that is 2.4's row-apply seam, not a 2.2 job.
- Inbound apply (`_takeBoxAction` bact:498, `_applyBoxAction`, `_parkBoxAction` 613, pins, delete, `_clearBoxQuotes` 719; bact:443-770): receiver side, 2.4.
- `_reactorSet`, `_reactionOf` (bact:130), `_wholeMsNow` (139) (bact:112-145): used by the optimistic and inbound code only.
- **`boxActionFailures` getter stays on the shell as a one-line forward** `=> _actions.failures` (MP:584). The screen (`chat_detail_screen.dart:210`) and the existing test setUp (`messaging_provider_box_actions_test.dart:364`) read it unchanged. Why not `messaging.actions.failures` (OutboundLayered §2): a public `actions` getter hands the UI `send`, `oweMessage` and `reset` — the same reason 2.1-3 kept `friendPermitForTest` as a forward instead of exposing `FrameSender`. A separate read-only `ActionFailures` holder would be a bare-wrapper M reference (owner item 18). P is equal either way (one name out, one in).
- Deviation from plan row 2.2-2 ("1 screen line"): 0 screen lines. Stated in the PR.

## 3. Reset table (`reset(SendReset kind)`, one exhaustive switch)

| Kind | Today's shell line | `ActionSender` |
|---|---|---|
| freshConnect | none: `onConnect(false)` MP:1009-1051 has no ladder line | nothing (`case freshConnect: break;`). The shell does NOT call it (as 2.1-3 calls only the kinds it has). Ladder SURVIVES a fresh connect; the owner check (bact:294) drops another account's entries at their next retry |
| reconnect | none: MP:1052-1077 | not a kind of `SendReset`; no call |
| disconnect | none: `onDisconnect` MP:1083-1090 | no call |
| signOut | MP:1135 `_dropBoxActionRetries()` = cancel every timer, clear retries, clear sends (bact:427-433) | `case signOut:` same three statements. `_seq` is NOT reset (nothing resets it today: rg finds no write but bact:174, bsend:242). Stream stays open |
| dispose | MP:1178 `_dropBoxActionRetries()` + MP:1183 `_boxActionFailures.close().ignore()` | `case dispose:` the three statements, then `_failures.close().ignore()`. Called at MP:1178; MP:1183 deleted |

Position change at dispose: the close moves up four statements (MP:1179-1182: `_frames.reset`, `boxCatchUp.reset`, `_incomingSound.dispose`, `countdownTickNotifier.dispose`). None of them is or calls `reportFailure`, and no `await` sits between, so no event can land in that window: equivalent. (If the reviewer wants it literal: a second call `_actions.reset(...)` at :1183 is the fallback; I reject it because then reset(dispose) would not be one call.)

Shell call sites after the PR: `clearAll` MP:1135 → `_actions.reset(SendReset.signOut)`; `dispose` MP:1178 → `_actions.reset(SendReset.dispose)`.

## 4. Call sites changed

| Where | Change | Count |
|---|---|---|
| bact | `_sendBoxAction(` → `_actions.send(` at 793, 828, 881, 952, 976 | 5 |
| bact | `_boxActionFailed(` → `_actions.reportFailure(` at 853, 878, 888, 947, 966, 985 | 6 |
| bact | delete 54-109 and 150-438 (moved) | — |
| bsend | 240-249 `_oweBoxFrames('msg|…', seq: ++_boxActionSendSeq, message: true, …)` → `_actions.oweMessage(route.conversationId, sendToken, peer:…, json:…, copyJson:…, peerDevices:…, siblings:…)`; doc ref bsend:91 `[_oweBoxFrames]` → `[ActionSender.oweMessage]` | 1 + 1 doc |
| MP | fields 566-584 → `_actions` + forward getter; 410 → `_actions.retryOwedNow()`; 1135, 1178 → `reset`; 1183 deleted; +1 import | 5 |
| `chat_directory.dart` | +`peerOf` on the interface and the class | 2 |
| `ConnectionProvider`, screens, `tool/` | none (rg: no other reader) | 0 |
| Existing test BODIES | none; no setUp edit either (getter kept). The 4 `MessagingProvider` fakes override nothing that moves | 0 → no §7 ledger row |

**Commits.** (1) `action_sender.dart` declares `abstract interface class ActionSender` (the members above) and `SendReset` reuse; part `messaging_provider.action_sender_adapter.dart` holds `_ActionSenderAdapter implements ActionSender` forwarding WITHOUT `async`: `send(...) => _mp._sendBoxAction(...)`, `oweMessage(c, t, …) => _mp._oweBoxFrames('msg|$c|$t', seq: ++_mp._boxActionSendSeq, message: true, …)`, `retryOwedNow() => _mp._retryBoxActionsNow()`, `failures => _mp._boxActionFailures.stream`, `reportFailure(f) => _mp._boxActionFailed(f)`, `reset` = signOut→`_dropBoxActionRetries()`, dispose→drop+close; every call site above switched. (2) `test/services/messaging/action_sender_test.dart` through `@visibleForTesting ActionSender get actionSenderForTest` with setUp closures `signInAs(int)`, `listsReady()`, `outbox` (ShellBox/SendOutbox), all in fakeAsync; + `test/providers/messaging_shell_action_sender_test.dart`. (3) `abstract interface class` → `final class ActionSender` (same name, same members), code moved verbatim onto its own fields, adapter part and test getter deleted; test diff = imports + setUp (build `FrameSender` + `ActionSender` directly, `signInAs` writes `AccountScope.userId`).

## 5. Still reaching the shell at merge

**Empty.** All four constructor arguments are modules/ports the shell holds; none is a closure into `MessagingProvider`. Shell→module calls (allowed direction): `send` ×5, `reportFailure` ×6, `oweMessage` ×1 (bsend), `retryOwedNow` ×1, `reset` ×2.
- Inherited, not added: `FrameSender` still waits on the shell-built `_boxLists` (its own 2.1-3 listed debt, removed in 2.4 per plan §3).
- The message path: bsend is a shell part until 2.3-1. Then `MessageOutbox` receives the ladder through its constructor (plan §2 diagram already draws `OUT --> ACT`), as an `OwedFrames` interface extracted in 2.3-1 with `oweMessage` its only member.
- Optimistic row edits in the shell CALL the module; the module never calls them. They leave in 2.4.

## 6. Notifications

Moved code contains **0** `notifyListeners()` (rg over bact:54-109 and 150-438: no match). The only notifying functions near it (`_showBoxRow` bact:478, `_clearBoxQuotes` bact:719+) stay. `notifyListeners()` sites stay 64. No signal needed. The failure stream is not a notification: same broadcast, non-sync controller type, so event delivery stays one microtask after `add`, as today.

## 7. Numbers (baseline: `node scripts/messaging-metrics.mjs` run on 777188e7: L 11,420, S 66, W 10, M 7, P 119)

| | Δ | How counted |
|---|---|---|
| S | −4 → 62 (54 after 2.2-1's −8 if it lands first) | the four names in `scripts/messaging-fields.json:73-76` leave the class |
| W | 0 | no wiring field added or removed |
| M | +1 → 8 | `late final ActionSender _actions`; carries the moved logic (owner item 18 met) |
| P | 0 | `boxActionFailures` stays as forward; no new public name; `actionSenderForTest` exists in commit 2 only |
| L | ≈ −354 | −56 (bact:54-109) −289 (bact:150-438) −8 (MP:566-584's 19 lines → 8-line field + 3-line getter) −1 (bsend 10-line call → 9) −1 (MP:1183) +1 import; call-site rewrites keep their line counts |
| `@visibleForTesting` | 0 at merge (+1 in commit 2, −1 in commit 3) | |
| tests | +~16 Flutter tests (≈14 module, 2 shell); CLAUDE.md §3 count updated | |

The module file is ≈ 390 lines (345 moved + header, interface docs, reset, `oweMessage`).

## 8. Mutants for commit 2 (anchors on the commit-2 tree, old code behind the adapter)

| Id | Fault | New test that goes red |
|---|---|---|
| A01 | bact:259 `if ((_boxActionSends[key] ?? 0) > send) return true;` removed | module: "an older action settling after a newer one on the same target owes nothing" (A held at deliver, B taken with sibling refused, A released with sibling refused; after 30 s the resent frame carries B's json) |
| A02 | bact:260 `_boxActionSends[key] = send;` removed | same test |
| A03 | bact:291 `|| retry.running` removed | module: "two retryOwedNow while a resend is held deliver once" |
| A04 | bact:294 `retry.owner != _account.userId ||` removed | module: "owed under account 1, account 2 signed in: the retry sends nothing and expires" |
| A05 | bact:71 `Duration(days: 30)` → `Duration(days: 31)` | module: "30 days of refusals, then it stops" |
| A06 | bact:314 `retry.attempts++;` removed | module: "the second retry waits 2 min, not 30 s" |
| A07 | bact:267 `i < route.targets.length` → `i <= route.targets.length` | module: "a refused sibling is resent to that sibling alone" |
| A08 | bact:265 `!= BoxSendOutcome.failed` → `== BoxSendOutcome.taken` | module: "a full queue is never owed (0 frames after 30 s)" |
| A09 | bact:338 peer `retainAll` removed | module: "a device gone from the verified list is owed nothing more" |
| A10 | bact:360 `message: retry.message` → `message: false` | module: "an owed MESSAGE frame is resent wakeable to the peer" (outbox mode null, not quiet) |
| A11 | adapter `seq: ++_mp._boxActionSendSeq` → `seq: _mp._boxActionSendSeq` | module: "action and message owes take consecutive numbers of one counter" (`E2eDiagLog.entries` BOX_ACTION_RETRY_EXPIRED seq 1 and 2) |
| A12 | adapter/module reset(signOut): retries map not cleared | module: "sign-out forgets the ladder: same user back, 30 s, 0 frames" |
| A13 | reset(dispose) without close | module: "dispose ends `failures`" (stream done) |
| A14 | bact:436 `!_boxActionFailures.isClosed` guard removed | module: "a failure reported after dispose is dropped" |
| A15 | MP:1135 reset call deleted | shell: "clearAll then the same account signs in: refresh sends nothing owed" |
| A16 | `_actions.reset(SendReset.signOut)` added in `onConnect(false)` | shell: "a fresh connect keeps owed frames: refresh resends them" |

## 9. Risks (device-visible) and the test that catches each

| # | Risk | Caught by |
|---|---|---|
| 1 | Adapter or module `send` gains an `async` hop: the optimistic row and its settle interleave differently with a concurrent inbound edit/reaction | existing `messaging_provider_box_actions_test.dart` edit/react settle tests; rule 5 reviewed in commit 1 |
| 2 | Message owes get their own counter (or no mint): supersede unaffected, but diag seq changes | A11 |
| 3 | A ladder timer survives dispose/sign-out and seals for a dead session | A12, A13; shell A15 |
| 4 | Someone "tidies" reset into fresh connect: owed frames of the same account are lost after an app foreground (fresh connect keeps them today) | A16 |
| 5 | `DateTime.now()` instead of `clock.now()` in the moved code: the 30-day life ignores fake time | existing `messaging_provider_box_actions_test.dart:880` and A05 |
| 6 | `peerOf` written with another lookup than `getConversationById`: action to a chat that is gone sends to a stale peer | module: "a chat not in the list fails no_box, mints a seq, sends nothing" |
| 7 | Failure stream made `sync: true` or reported from inside `send`: snackbar fires before the edit/pin revert | existing failure tests (box_actions_test:976-1236 expect lists); `reportFailure` stays a shell call |
| 8 | dispose close moved before an add | A14 (add after close is dropped, not thrown) |

## 10. Verdict on the constraint

**Yes, I would choose it without the constraint.** The decisive fact is the shared counter: `send` mints `++_boxActionSendSeq` BEFORE routing (bact:174) and compares it at settle (bact:259), and the message path mints from the same counter at owe time (bsend:242). Split the ladder into its own module and either the counter is split (log `seq` values change, bact:296), or `ActionSender` must ask the ladder for numbers — a two-way edge for one `int`. One module keeps it one field, S −4 in one PR, M +1 not +2.
What I would change: (a) not introduce `OwedFrames` now (OutboundLayered did); 2.3-1 extracts it with its consumer; (b) the module, not the caller, builds the `msg|` key, so both key formats live next to each other and cannot collide; (c) keep `boxActionFailures` as a shell forward instead of the planned screen edit. The honest cost: `ActionSender` is two things (action envelope + frame ladder); if 2.3-1's outbox ends up the ladder's main user, moving the ladder down to its own module then is a cheap follow-up because `oweMessage` is already its seam.

## Facts (re-open these)

- L on 777188e7 is **11,420** (metrics script), not the 11,411 quoted in the brief/program §6.
- `_boxActionSendSeq` is written only at bact:174 and bsend:242; reset by nothing (MP resets 1009-1183 have no line for it).
- The ladder is NOT dropped on fresh connect or reconnect: `_dropBoxActionRetries` is called only at MP:1135 (clearAll) and MP:1178 (dispose).
- bsend:232 returns before the owe when the account changed during delivery, so `oweMessage` never sees a null user; the action path has no such check: `_sendBoxAction` owes under whatever `_account.userId` is at bact:388, i.e. an action in flight across sign-out + another sign-in is owed under the NEW account (owner = new user, so bact:294 lets it retry). Defect candidate for program §10; preserved, not fixed (structural PR).
- Moved code reads no `_timeline`, `_encryptionProvider`, `_pendingEdits` and contains no `notifyListeners()` (bact:150-438).
- `WireKey` is a typedef in `encryption_service.dart:149`; the module imports it (no edit).
- No fake or class other than `ConversationsChatDirectory` implements `ChatDirectory` (`chat_directory.dart:17`), so `peerOf` breaks nothing.
- `MessagingShell.refreshDeviceLists()` (`test/support/messaging_shell.dart:594`) and `ShellBox.refuse` (`test/support/box_send_fakes.dart:233`, `:435`) make the two shell tests writable without new helpers.
- `E2eDiagLog.entries` (`lib/utils/e2e_diag_log.dart:23`) makes the seq (A11) observable.

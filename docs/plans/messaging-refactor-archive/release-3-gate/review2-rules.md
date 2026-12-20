**Release-3 synthesis, rules axis, round 2: the cut is right, but 3 must-fixes and 3 notes stand before the owner form**

The order (`StoredRecords` first, the whole outbox second) is correct under the rules. All my round-1 findings landed. Three things the synthesis introduces must be fixed before the owner form goes out:
- the restore mint cannot stay in the shell as written;
- `StoredRecords` still calls a shell function;
- owner question 1 misstates the cost of the other PR order.

No blocker.

### (a) Round-1 findings: where each landed
- **B1** (`showSent` callback into the shell): landed. `_showSent` is inlined and listed as debt (synthesis §3, "The own sent row").
- **D1** (PR order): landed. `StoredRecords` is 2.3-1 (synthesis §0 and §2), and the outbox leaves exactly the plan's two leftovers (§3, "Still reaching the shell").
- **D2** (`_tempIdSeq` moved to a static): landed in intent, broken in mechanics. See M1.
- **D3** (one mutant per reset cell): landed. Ledger's LR table is taken (§4). See M3 for how the test can see the cells.
- **L3** (sign-out ordering): landed. KR9 covers R11 (§4).
- **L1, L2**: no longer apply, because Ledger's cut was not chosen.
- **Notes N1-N10**: all landed. `inReconnect` and the R03/O05 notes are in §4 housekeeping; the token in AccountScope (W −1) is stated (§3); K25 is rewritten; notification counts are wired in `setUp`; `withPeer` is dropped; the port is named `MessageRows`; the reset call goes at the last moved line; both doc fixes are in (§3, "Docs").

### Must-fix
**M1. "The restore's mint stays in the shell's merge" cannot be built against the §3 interface.**
- The interface still declares `Future<List<MessageModel>> unsentRows(int conversationId)` (§3 code block). That means the outbox builds whole rows, ids included (`box_local_rows.dart:212-224`).
- The shell cannot re-id a finished row: `MessageModel.copyWith` has no `id` parameter (`models/message_model.dart:322-351`, `id: id` copies the old one).
- Making it work needs one of three things:
  - a new outbox member that builds a row from a given id;
  - a copy of `_keptSendModel` (`box_local_rows.dart:232-281`) in the shell;
  - an edit to the model.
- **Fix:** take the synthesis's own fallback now, not "if needed": make the counter an instance member of `OpenChatTimeline`, prove it with K26, and set S to 21. That is behaviour-equal in the app, which builds one provider (`main.dart:197`). Commit 1 fixes the interface, so this choice cannot wait for the PR.

**M2. `StoredRecords` calls back into the shell.**
- §2 says the moved code "reads no shell state beyond `_account.userId`, the encryption provider and the chat list", and "Still reaching the shell at merge" says nothing new.
- But `_restoreFromPersistedPayload` calls the shell method `_parseMessageTypeString` (`decrypt.dart:429-431` → `MP:965-984`).
- **Fix:** move it in 2.3-1 as a top-level `messageTypeOfWire` in `services/messaging/` and rename the 7 other call sites. Otherwise it is a closure into the shell that the PR does not list.

**M3. LR table: name the test seam.**
- §4 asks for "fill every field, reset one kind, assert the table exactly". Ledger did that through `sendLedgerForTest`.
- Deep's one-class interface (§3) has no way to set or read its 19 private fields.
- **Fix:** add a `@visibleForTesting` state snapshot/fill seam on both the commit-1 adapter and `BoxMessageOutbox`, so commit 3 changes only `setUp`. This is not P: it is not on `MessagingProvider`. Otherwise each cell has to be observed through behaviour, and some cells (for example `_sendNeverGoes`, `_boxResendDue`) cannot be.

**M4. Owner question 1 states a false cost.**
- §6 says: "The other order leaves the new sending part asking the old code for two jobs until release 4."
- In Deep's own order, the two callbacks are removed by 2.3-2, inside release 3 (`design-OutboxDeep.md:205-206`). "Until release 4/5" was Ledger's cut (`design-OutboxLedger.md:172-174`).
- The real cost of the other order: for one PR, the outbox runs on the device with two callbacks the plan does not allow, and the big PR merges without its dependencies landed first (plan:208, risk row 7). The owner must decide on true evidence.

### Notes
**N1. `StoredRecords` and M.**
- It counts as a module: no state, constructor ports, no `part of` (prog:137-143). It earns its PR by lowering L (prog:162).
- M +1 with no moved data has no precedent. The M rule (plan:180) and the `modules` description in `messaging-fields.json` both say "moved state or wiring into". It earns no S or W, so it hides nothing.
- Update the `modules` description in the same PR, and say this plainly in the four lists.

**N2. `ChatDirectory` members land in two PRs, and one of them is a write.**
- `chat(id)` (and `all` if used) are needed already in 2.3-1: `_localBoxRows` looks up the chat by id (`box_local_rows.dart:105-107`). §3 introduces them only in 2.3-2.
- `updateLastMessage` is a write on a port whose contract is "as a messaging module reads it" (`chat_directory.dart:4-6`). It is legal: it writes the conversations provider, not the shell, so prog:63 is not touched.
- Update the port's doc, and keep `provider?.` (today `box_local_rows.dart:369`).
- "One of each" holds: `chat` returns the model, `peerOf` the peer id, `conversationWith` the chat id.

**N3. Reset placement and mutant anchors.**
- §3 says placing the calls at the last moved line "keeps RECONNECT_END, U03 and U04". Their shape is kept, not their text. U03 (`mut:476`, anchor `_cancelDelayedRetryIfAny();\n    _owed.reset(SendReset.signOut);`) and U04 (`mut:480`) change text, and so does `RECONNECT_END` (`mut:114`). All three must be re-pointed and listed.
- The `_showSent` debt is "until 2.4 merges the two". `_addMessageToState` also serves history, which plan §3 schedules for 2.5. State 2.4 or 2.5.

### Numbers checked against `messaging-fields.json`
| | S | W | M | P | L |
|---|---|---|---|---|---|
| After 2.3-1 | 43 | 9 | 12 | 120 | ≈ 10,230 |
| After 2.3-2 | 22 as written, **21 under M1** | 8 | 13 | 120 | ≈ 7,850-7,900 |

- 2.3-1 is consistent.
- 2.3-2: S drops the 19 send fields, `_mediaCrypto` and the test override; M1 also removes `_tempIdSeq`.
- L is consistent with Deep's counted ranges (−2,377) applied after `StoredRecords`' −240.
- Both release targets are met. W and P never rise.

### §4 test list
It is sound:
- the three tests-first are in;
- D03 replaces K04;
- the suspected-defect test of the in-flight window, and its row 12 in program §10, follow the precedent for suspected defects (hb §4);
- swap AND delete exist for every reset row;
- M16 is checked by the D09 write order;
- the raise of the own sent row has its mutant;
- the dropped D08 and W03 are justified.

The only gap is M3.
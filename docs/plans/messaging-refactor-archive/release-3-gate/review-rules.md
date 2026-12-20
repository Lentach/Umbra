# Release-3 gate (step 2.3): rules review of OutboxDeep and OutboxLedger

Reviewer: rules axis. HEAD is `0f1df481` (app code is the same as `9cc9f585`). I ran `node scripts/messaging-metrics.mjs` this session and got **L 10,471, S 43, W 9, M 11, P 120, libraryVars 1, notify sites 61**. Every `file:line` below was opened this session.

Abbreviations:
- `MP` = `frontend/lib/providers/messaging_provider.dart`
- `prog` = the program doc, `plan` = the plan doc, `hb` = the lead handbook
- `mut` = `scripts/messaging-mutants.mjs`
- `Deep` / `Ledger` = the two design files

## 0. Verdict

| | OutboxDeep | OutboxLedger |
|---|---|---|
| Module counts (prog §3.1, prog:137-143) | Yes. All 19 send fields plus `_mediaCrypto` leave the shell. No `part of`. Built from ports. | Yes. The fields leave, and the ledger is not a shell field. |
| Four guards in one object across both PRs (plan:49) | **Yes, cleanly.** Every reader and writer of the guards moves in 2.3-1. No shell code touches guard state at any merge. | **Yes by the letter only.** Between the two PRs, shell code drives guard writes through a public `ledger` getter (must-fix L2). |
| Leftovers beyond plan §3's two (plan:144) | 2 (`persist`, `storedRows`), removed by 2.3-2. Its own §10 order swap removes them before the outbox ever merges. | 3 (`showSent`, `storeSent`, `storedRows`), kept until 2.4 or 2.5. **`showSent` is a blocker.** |
| PR budget / stop rule | 2 PRs. Its 2.3-2 is re-scoped outside the plan row (plan:145). | 2 PRs. The L margin is about 40, inside its own estimate error. |
| Earned S/W/M | S −22 claimed. **`_tempIdSeq` (−1) is not earned as designed.** | S −20 is consistent with `messaging-fields.json`. |
| Mutants | Trio, M08/M09/M16/M17, swap + delete per row: yes. **Per-cell module mutants are missing.** | Everything is there except **R11 (the sign-out ordering)**. |

**Pick: OutboxDeep's module boundary, in the order Deep itself prefers in its §10 (`StoredRecords` first, then the whole outbox), with OutboxLedger's test apparatus.** That is the only arrangement under which the outbox merges with exactly the two leftovers plan §3 allows, and no shell code ever writes guard state. **Go.** Phase 2 should not stop after release 2: nothing in either design shows the proof cannot be made.

## 1. Blocker

**B1 (Ledger): the `showSent` callback asks the shell to write rows and notify. Nothing forces it.**
- **What it does.** `Ledger:76,172` hands the outbox `showSent` → `_addMessageToState` (`history.dart:92-119`). That function:
  - writes the timeline (`putRow`),
  - updates the chat list,
  - clears the typing dots (`_signalSender.messageShown`),
  - calls `notifyListeners()`.
- **Which rule.** This is prog:63, owner item 3: "a module asking the old class to do work for it stays forbidden". It is the same shape release 2 rated a blocker: SigDeep B1 (`HeldRows.replace` → `_replaceBoxRow` writes the timeline and notifies). It was a blocker there because a design without it existed.
- **A design without it exists here too.** The only own-row path is `box_send.dart:309`. Line 308 returns unless `_account.userId == ownUserId`, so the peer branch of `_addMessageToState` (`history.dart:103-113`) is dead on that path. What is left is four calls on ports the outbox already holds (Timeline, ChatDirectory, SignalSender) plus one raise. Deep inlines exactly that as `_showSent` (`Deep:228-235`).
- **Ledger's Fact 4 (`Ledger:323`) is half wrong.** Removing `showSent` needs about 10 copied lines. The other two callbacks need no copy at all (must-fix L1).
- **Fix:** inline `_showSent` as Deep does, and list the copy as debt (note N6).

## 2. Must-fix

### Ledger

**L1. `storeSent` and `storedRows` stay until 2.4 and 2.5, so the outbox is not "done" for two more releases.**
- Plan §3 allows two leftovers at 2.3-1 (plan:144). Plan:83 calls a module done only when its "still reaching the shell" list is empty. Ledger's list never empties inside step 2.3 (`Ledger:172-176`), so "closes the outbox" (plan:145) is false.
- **Both callbacks are avoidable by moving code, not copying it.**
  - `_persistDecryptedContent` (`decrypt.dart:254-336`) reads only `_account.userId`, `_encryptionProvider` and three key constants.
  - `_localBoxRows` and `_boxRowFrom` (`box_local_rows.dart:101-113, 374-430`) read only the chat list, the encryption provider and `_account.userId`.
- Deep's `StoredRecords` is that stateless module. Either take it, or this goes to the owner as a question. Release-2 precedent (prog item 25) shows an extra leftover needs his explicit OK.

**L2. Between 2.3-1 and 2.3-2, the shell drives guard state through a public `SendLedger get ledger`.**
- **Where.** `Ledger:64` exposes the whole ~48-member ledger, including `reset`, `enterFlight`, `leaveFlight` and `ownForPump`, on the outbox interface. In the window:
  - `deleteMessage` writes the guard `_userDeletedTempIds` through `ledger.withdraw` (today `actions.dart:47-50`);
  - `_unsentRow` writes the pins through `ledger.restorePin` (`box_local_rows.dart:209-211`);
  - the second claim step is cut in two. The claim (`claimKept`, the latch write) is in the module, but the release is in the shell: `_promoteConfirmedUnsent`'s `finally` calls the `_markMessageFailed` forward (`box_local_rows.dart:355-359`).
- **Which rule.** Plan rule 2 holds by the letter, because the sets live in one object. Its intent, one owner of the guard lifecycle, breaks for one PR. This is the "bag of fields with the functions left behind" shape that plan:69 and plan:237 removed.
- **A wording error.** `Ledger:154` says the getter "becomes private in commit 3". A member of an interface the shell calls across libraries cannot become private. It has to be deleted.
- **Fix:** take Deep's cut, so every guard reader and writer moves in one PR. The minimum alternative: expose only the six named decisions on the outbox, not the ledger.

**L3. R11 is not re-pointed, and nothing tests that sign-out deletes the kept copies before it forgets the account.**
- **Why it matters.** Today `clearAll` reads `_account.userId` at MP:1079-1081 and nulls it only at MP:1092. The plan called this ordering "not risk-free" at 2.1-0.
- **What breaks.** R11's anchor (`mut:285`, `final signedOut = _account.userId;\n    if (signedOut != null) {`) moves into the outbox, so the run fails NOT APPLIED. R11 is absent from Ledger's re-point list (`Ledger:235`).
- **What does not cover it.** Ledger's risk row (`Ledger:298`) names M08, which deletes the sweep. M08 does not test its order.
- **Fix:** add Deep's KR9 ("the sign-out call moves below `_account.userId = null`", `Deep:310`).

### Deep

**D1. Two leftovers at 2.3-1 that plan §3 does not allow, and a 2.3-2 outside the plan row.**
- `Deep:205-206` marks `persist` and `storedRows` as "not allowed: owner question".
- Its 2.3-2 (`Deep:167`) moves inbound record code: `decrypt.dart:250-356, 424-474` and `_wireKey`, which has call sites in `box_actions`, `box_store`, `events` and `box_local_rows:483`. That is step 2.4's "store-and-show" territory (plan §3 step 2.4), and its call-site count is not given.
- **Fix: Deep's own §10 item 2.** Ship `StoredRecords` as 2.3-1 and the whole outbox as 2.3-2. The outbox then merges with only the chat-timer debt and the rule-4 signal. This also satisfies risk row 7 ("everything it depends on lands first", plan:208).
- `StoredRecords` passes on its own: it is stateless, lowers L (prog §3.4), and gets M +1 with about 245 lines of logic.

**D2. `_tempIdSeq` → a static in `Timeline` takes S down by one without earning it.**
- `Deep:77,111` moves the process-global `static int _tempIdSeq` (MP:439) into a static of `OpenChatTimeline`.
- S falls mechanically: the field is on the S list in `messaging-fields.json`. But the state stays process-global, and statics outside the messaging library escape the `libraryVars` gate. That gate exists so that "S cannot fall by moving a field to top level" (prog §6). The M check also rejects statics (`messaging-metrics.mjs:440`).
- It also reshapes a release-1 module that has no dependencies.
- **Fix, one of two:**
  - make it an instance member of the timeline (behaviour-equal in the app: one provider at `main.dart:197`) and prove that with the full suite plus K26; or
  - count S as 22, not 21.

**D3. Only about 5 module-level reset-cell mutants.**
- The brief's §9 and risk row 3 (plan:204) require one test per table cell, each red under its mutant.
- Deep's module list covers only K05 (in-flight), K06 (M08), K07 (M09), K09 (M17) and K14 (M10) (`Deep:277-286`).
- The fresh-connect arm alone has 9 cells (MP:998-1007, 1025). The cells for `_ramWaiting`, `_sendNeverGoes`, `_boxMediaBodies` and the sign-out kept marks have no mutant.
- **Fix:** adopt Ledger's LR01-LR31 table test (fill every field, reset one kind, assert the table exactly).

## 3. Notes

**N1 (both). The `inReconnect` helper will turn seven mutants into no-ops.**
- `mut:119` hard-codes `'      _cancelDelayedRetryIfAny();'` as its insertion point.
- Both designs remove that line from the shell. Then every `inReconnect` fault (R01, R04, R08, R12, O06, P03, R-Q3) becomes a no-op and reports SURVIVED.
- Both designs mention only the `RECONNECT_END` constant (`Deep:197`; `Ledger:235`, which also omits R-Q3). The helper needs re-pointing too.

**N2 (both). Two "survives" notes go stale.**
- R03 (`mut:254-257`) and O05 (`mut:444-451`) carry `survives` notes. Module-level tests will kill both: Ledger's K06 says so outright for O05.
- A kill under a `survives` note fails the run (`mut:1375`). Delete the notes in the same PR.
- Deep never mentions R03 or O05, and it should list its "about 35" re-pointed faults by id.

**N3 (both). W −1 for moving `_tokenForReconnect` into `AccountScope`.**
- `AccountScope` gains a field with none of its logic. The readers are the outbox's link preview (`send.dart:889-895`) and the shell's anti-quantum note (`send.dart:485`).
- That is defensible only on the 2.1-0 precedent (the user id went into the same holder). By the letter of item 18 (prog:85, plan:180) it is a bare move. State it in the four lists; the targets do not depend on it.

**N4 (Deep). The test override moves into `ConversationsChatDirectory`.**
- The logic (`?? provider?.activeConversationId`, MP:187-189) moves with it, so the S −1 is earned.
- It is still a test seam inside a production port, which the release-2 rules review flagged for SigDeep (m1). Keep K25.

**N5 (Deep). Count notifications in `setUp`, not in test bodies.**
- `Deep:269` counts notifications through `addListener` in commit 2 and `changed.listen` in commit 3.
- `ShellNotice` allows one listener only (`shell_notice.dart:11`), and in commit 2 the shell holds that slot.
- The switch must live in `setUp`. Otherwise the commit-3 test diff is not "imports + setUp only" (brief rule 6).

**N6 (Deep). List `_showSent` as debt.**
- It is a copy of `history.dart:92-118`'s own-row half. List it with its removal PR (2.4/2.5), as release 2 did for the `_deliverFriend` copy.

**N7 (Ledger). `withPeer` duplicates an existing member.**
- `ChatDirectory.withPeer(peer, {int? own})` (`Ledger:90`) answers the same question as `conversationWith` (`chat_directory.dart:10`). That breaks release-2 §5's "one of each".
- Fix: widen `own` to `int?` (`getOtherUserId(c, null)` returns 0, `conversation_helpers.dart:6-8`), or keep the expressions verbatim over `all`, as Deep does.

**N8 (Ledger). `SendStore` versus the planned port name.**
- Plan rule 6 (plan:53) names the records port `MessageRows`. Phase 2.4 will add record members, and two record ports on one holder is the risk.

**N9 (both). Reset calls cross synchronous lines.**
- Ledger moves the slot cancel from MP:1025 to :998 and from :1087 to :1071 (`Ledger:117`). Deep moves the clears down to :1025, :1043 and :1087.
- Either way the call crosses only synchronous resets (`_frames`, `_owed`, `_profile`, `_boxLists`), so the change cannot be observed. It is still a deviation from "exactly" (brief rule 7).
- Deep's placement keeps the `RECONNECT_END` shape. Neither changes behaviour.

**N10 (both). A stale composer doc.**
- `frontend/docs/composer-media.md:49-50` names `MessagingProvider._sendMediaOverBox` and a synchronous `_boxMayCarryMedia` that does not exist (0 hits in `lib`).
- Fix it in the PR that moves the function (code wins over docs). Only Deep notices.

**N11 (Ledger). Wrong statement about L.**
- `Ledger:314` says the ledger costs "+200 lines, most of the L margin". L counts only the messaging library (`messaging-metrics.mjs`). Ledger lines in `services/messaging/` are not L, and its own §8 table (`Ledger:206-225`) has no such row.
- The real margin of about 40 lines (`Ledger:206`) is inside its error. The stop line at 8,385 (`Ledger:229`) is right.

**N12 (Deep). Rule 1 is overstated.**
- `Deep:140` says "Rule 1 forbids leaving a writer behind a handle". Rule 1 (prog:137-143) is about fields and closures that reach the shell; calls from the shell into a module are allowed.
- Deep's cut is right, but for rule 2 and plan:69, not rule 1.

**Checked and passing for both:**
- **Reset tables** match MP:993-1093, including `_boxInFlight`, which no reset clears, and `_boxSendSeq`, kept on sign-out. Dispose reaches the disconnect arm through MP:1129.
- **Fixed entry points** keep their names. The regex test only reads `connection_provider.dart`.
- **No fake overrides a moved member:** `refreshBoxDeviceLists`, `resendOwedFrames`, `clearAll`, `onConnect`, `isPartner*`, `notifyListeners`.
- **Null modes are safe.** The provider is set once and its setter is non-null (MP:858-859; only `conversations_screen.dart:282` calls it). `enc!` at `box_send.dart:134` throws inside the same `try` as today.
- **The four guards land in one object.**
- **Test bodies edited: 0.** The only test change is an import for `kBoxResendCap` at `messaging_provider_box_resend_test.dart:444`.
- **Notification counts match:** 11 notifications in the 2.3-1 code (`send.dart` ×8, `box_pump` ×2, `box_media_send` ×1), plus `actions.dart:54` and `box_local_rows.dart:370`.

## 4. Choice and the numbers I trust

**What to build.**
- **PR 2.3-1, `StoredRecords`.** Deep's 2.3-2 content, moved first: the stateless record writer and reader, three-commit function pattern.
- **PR 2.3-2, the whole `MessageOutbox`,** as Deep designs it:
  - all 19 fields plus `_mediaCrypto` and the chat override;
  - withdraw, ending a friend's rows, restore and the promotion;
  - `_showSent` inlined and listed as debt;
  - `_tempIdSeq` as an instance member of the timeline, or kept on the shell with S restated.

**What to take from Ledger:**
- the LR per-cell table test (fixes D3);
- H01-H11, swap and delete per reset row, including the dispose row;
- D02's `SEND_DUPLICATE_BLOCKED` log assertion;
- D09's write-log order test;
- its explicit re-point list, plus R11 (via KR9), R-Q3 and the `inReconnect` fix.

**Why this order.** It is the one arrangement where every rule holds at every merge:
- no shell code writes guard state at any merge;
- the outbox merges with exactly the two leftovers plan §3 names;
- dependencies land first (risk row 7);
- both PRs stay inside the 2-PR budget.

The cost: the outbox PR is the plan's upper bound (about 2,600 moved lines), and `StoredRecords` takes about 245 lines from 2.4's scope. The owner sees that cost as a plan-row change.

**Numbers I trust** (S, W, M and P from `messaging-fields.json`; L from line ranges, ±100):

| | S | W | M | P | L |
|---|---|---|---|---|---|
| now | 43 | 9 | 11 | 120 | 10,471 |
| **Chosen 2.3-1 (`StoredRecords`)** | 43 | 9 | 12 | 120 | ≈ 10,230 |
| **Chosen 2.3-2 (outbox)** | **21** (22 if `_tempIdSeq` is not made an instance member) | 8 | 13 | 120 | **≈ 7,850** |
| Deep as written, 2.3-1 → 2.3-2 | 21 (honest: 22) | 8 | 12 → 13 | 120 | ≈ 8,090 → ≈ 7,850 |
| Ledger as written, 2.3-1 → 2.3-2 | 23 | 8 | 12 | 120 | ≈ 8,340 → ≈ 8,160 (margin ≈ 40, at risk) |

Both targets are met by the chosen cut: S ≤ 30, and L ≤ 8,200 with about 350 lines to spare (about 100 without `StoredRecords`). W and P never rise. Each M reference arrives with its logic.

**Checks to run when built:**
- `node scripts/messaging-mutants.mjs --pr <id>`, after a find-count of every re-pointed anchor;
- `node scripts/messaging-metrics.mjs --check`;
- the four `flutter test` legs;
- steps 8-10 of the device script, three times each.
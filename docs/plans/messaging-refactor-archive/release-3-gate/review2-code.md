# Release-3 synthesis: round-2 code review (`docs/plans/2026-12-20-messaging-refactor-release3-design.md`, master `0f1df481`)

## Verdict

Go: the synthesis is sound on the code axis. All my round-1 findings landed, or were overruled on another axis for a stated reason. Nothing it introduces changes behaviour. It does have **two must-fix gaps**:
- The `_tempIdSeq` split does not fit the `unsentRows` signature it prints.
- The `StoredRecords` call-site list was written for the old PR order and is wrong for the new one.

The L numbers hold.

## (a) Round-1 findings

| Finding | Where it landed | Status |
|---|---|---|
| Deep must-fix 1 (per-cell reset table) | §4 "Per-cell reset table" (LR table, R01-R03/O06) | ✓ |
| Deep 2 (K25 cannot go red) | §4 "K25 rewritten so the override differs from the provider's active chat" | ✓ Killable now that the override lives in `ConversationsChatDirectory` |
| Deep 3 (`_showSent` copies `_addMessageToState`) | §3 "The own sent row" (kept inline on owner item 3, listed as debt) and §4 raise mutant | ✓ Overruled on the rules axis with a reason; the raise mutant I asked for is in |
| Deep 4 (StoredRecords call sites) | §2 list | Partly; see must-fix 2 |
| Deep notes K04→D03 | §4 | ✓ |
| kBoxTickKey count | §2 says 4 | ✗ wrong sites; see must-fix 2 |
| Ledger 1 (D08) and 2 (W03) | §4 "dropped" | ✓ |
| Ledger 3 (H08 pattern) | §4 | ✓ |
| Ledger 4 (`updateLastMessage`) | §3 `ChatDirectory` members | ✓ |
| Docs (`e2e-invariants.md`, `composer-media.md`) | §3 "Docs in the same PR" | ✓ |

## (b) New issues

### Blocker

None.

### Must-fix

1. **The restore mint cannot stay in the shell under §3's interface without a shell callback.**
   - §3 prints `Future<List<MessageModel>> unsentRows(int conversationId)`, which returns finished models.
   - Today the id is minted inside the model build: `_unsentRow` calls `_keptSendModel(id: -++MessagingProvider._tempIdSeq, …)` (`box_local_rows.dart:212-225`).
   - The shell cannot re-id the rows afterwards, because `MessageModel.copyWith` has no `id` parameter (`message_model.dart:322-351`; it builds `id: id` from `this`).
   - The feasible options, each with no extra hop:
     - **(i)** The shell keeps `_unsentBoxRows`, with its one await on `boxUnsent` (`box_local_rows.dart:183-194`). Per entry it calls a synchronous `_outbox.restore(tempId, entry)`, which runs the pin and the in-flight read (`:208-211`, `:218-223`). It then builds the row with a top-level `keptSendModel(…, id: -++_tempIdSeq)`. The outbox's `promoteConfirmed` shares that function.
     - **(ii)** `unsentRows(c, {required int Function() nextId})`. This works, but it is a closure into a shell static: a third leftover, which §3's "exactly plan §3's two" forbids.
     - **(iii)** The fallback: an instance counter in `OpenChatTimeline`. If you take it, it must serve all four mint sites (`send.dart:51,90`, `MP:773`, `box_local_rows.dart:217`). Two counters would collide on negative ids (K26).
   - Recommendation: pick **(i)** or **(iii)** now and print the signature. For (i), `restore` replaces `unsentRows` in the interface. S stays 22 with (i) and becomes 21 with (iii).
2. **The §2 call-site list follows the old order (outbox first). With `StoredRecords` first:**
   - **Missing `_boxRowFrom` callers that stay on the shell:** `box_actions.dart:118` and `:419`, `box_local_rows.dart:476` (`applyStoredBoxLastMessages`), `box_sync.dart:472`.
   - **Missing `_localBoxRows` callers:** `box_local_rows.dart:27` and `box_pump.dart:358`. The pump is still in the shell during 2.3-1.
   - **`_persistDecryptedContent` has 8 shell sites, not 6.** Add `box_send.dart:291` and `box_local_rows.dart:339`, because the send code is still in the shell during 2.3-1.
   - **`_wireKey`:** `decrypt.dart:333` sits inside the moved `_persistDecryptedContent`, so it is not a rename. That leaves 8 sites.
   - **The keys:** `decrypt.dart:287,294` and `box_local_rows.dart:396,413` are all inside moved functions. After 2.3-1 the only shell users of `kBoxTickKey` are `box_resend.dart:54,68`. `_boxCountdownFromKey` keeps no shell user.
   - **Shell code the moved functions read:**
     - `_restoreFromPersistedPayload` calls `_parseMessageTypeString`, a shell method (`decrypt.dart:429` → `MP:965-984`). That method has 7 other shell callers (`decrypt.dart:219,243`, `box_store.dart:58`, `box_local_rows.dart:208,247`, `box_send.dart:260`). It must become a top-level `messageTypeOfWire` in `services/messaging/` in 2.3-1. Otherwise `StoredRecords` reaches the shell, and §2's "nothing new" is false.
     - `_restoreFromPersistedPayload` also calls `_recordReactions` (`decrypt.dart:466-474`), which is not in the move list.
     - `_localBoxRows` reads the chat list (`box_local_rows.dart:105-107`), so `ChatDirectory.chat(id)` must land in 2.3-1, not 2.3-2.
     - `_persistDecryptedContent` reads `ownDeviceId` behind a null check (`decrypt.dart:275-276`). `SignalPort.ownDeviceId` is `provider!` (`signal_port.dart:73`), so keep an `isWired` guard there.

### Notes

- **The inlined `_showSent` order is correct:** `putRow` (viewing = active ?? open chat, `ownUserId` = `account.userId`), `updateLastMessage`, `messageShown`, `raise`, then the warm cache re-read (`history.dart:92-118`, `box_send.dart:308-318`).
  - The `ChatDirectory` members are sufficient. `all` plus a verbatim `getOtherUserId(c, nullableOwn)` covers the nullable-owner lookups (`send.dart:817-825`, `box_media_send.dart:72-77`) without a second peer lookup. `getConversationById` is the same `where…firstOrNull` (`conversations_provider.dart:477-478`).
- **The 13 notification sites check out:** send ×8 (`612, 635, 659, 689, 727, 1029, 1061, 1111`), pump ×2 (`372, 478`), media ×1 (`250`), `actions.dart:54`, `box_local_rows.dart:370`. 61 − 13 = 48 is correct, because `history.dart:118` stays.
- **KR6 does not need the DEFECTS pattern.** It kills its swap through the identity verdict (`_identityRefusedSendTempIds`, cleared by the reconnect arm at `MP:1036`). Only H08, which works through the latch, needs it. The pattern is harmless on KR6, but the reason given for it is wrong.
- **Mutant ledger:**
  - R01, R02, R03 and O06 insert `_boxInFlight.clear();` into `MP` (`messaging-mutants.mjs:251-256, 454-455`). Once the field leaves, that is a compile error, not a survivor. They must be re-pointed in the same commit, and §4 says so.
  - The `survives` rule is real: a kill under a `survives` note counts as a failure (`messaging-mutants.mjs:1375-1376`).
- **No mutant covers the record writer today.** No `find` string names any of the `StoredRecords` functions; only U08-U10 sit in `decrypt.dart`, on another path. C01-C06 are the first proof, so the 2.3-1 commit-2 run must show all six killed.
- **The L numbers hold.**
  - `StoredRecords` measures −260 to −280 by range: `decrypt.dart:195-199, 250-356, 415-474`; `box_local_rows.dart:6-16, 97-113, 373-430`; `box_store.dart:138-149`; plus `_parseMessageTypeString` if it moves. The synthesis's ≈ −240 is conservative.
  - The outbox after both PRs comes to ≈ 7,870-7,920, against the synthesis's 7,850-7,900. That is at least 280 under 8,200, so the stop rule will not trip.
  - S is 43 → 43 → 22 (21 with option iii). W is 8, M is 13, P is 120.
- **The `send.dart` call-site count drops from 19 to 17** now that `_tempIdSeq` stays (`send.dart:51,90` keep the static).
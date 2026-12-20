# Release-3 code review: OutboxDeep vs OutboxLedger (master `0f1df481`; app code identical to `9cc9f585`)

I checked that `git diff 9cc9f585 HEAD -- frontend/lib frontend/test scripts` is empty, and I ran `node scripts/messaging-metrics.mjs` (S 43, W 9, M 11, P 120, L 10,471). I read every `file:line` below on this tree. I edited nothing.

**Abbreviations:**
- `MP`: `frontend/lib/providers/messaging_provider.dart`
- `send`, `pump`, `bsend`, `bres`, `bmedia`, `blr`, `act`: `messaging_provider.{send,box_pump,box_send,box_resend,box_media_send,box_local_rows,actions}.dart`
- `mut`: `scripts/messaging-mutants.mjs`
- `shell`: `test/support/messaging_shell.dart`

## Verdict

**Neither design changes behaviour when it moves the code.**
- Every reset cell matches `onConnect` fresh and reconnect, `onDisconnect`, `clearAll` and `dispose`, both in what is cleared and in the order that matters.
- Every notification keeps its count rule:
  - `_markMessageFailed` notifies even with its row gone (`send:1022-1030`).
  - `_setRow` notifies only when the row is found (`pump:467-479`).
  - The 4 s slot notifies every time (`send:1056-1062`).
- No `async` hop is added. Both claim steps stay one synchronous step.

**The defects are in the test plans and in scope:**
- Deep has no per-cell reset table, one mutant (K25) whose test cannot go red, and a copy of `_addMessageToState`.
- Ledger has one mutant (D08) whose test cannot go red, one mutant (W03) that does not compile, one shell test (H08) that only kills its mutant if written the right way, and a gap in its 2.3-2 interface.

**L target:**
- Deep reaches it after 2.3-1 alone. My recount gives about 8,090 to 8,130.
- Ledger reaches about 8,155 to 8,175, and only after both PRs. That margin is smaller than its own estimate error.

**Recommendation:** go. Do not stop phase 2. Use Deep's move, with three parts taken from Ledger (§4 below).

---

## 1. Facts both designs rely on (re-opened)

**Reset lines.**
- Fresh connect: `MP:998-1007` (send clears), `1008-1024` (other resets), `1025` (slot cancel).
- Reconnect: `MP:1035-1041`, `1042` (`_boxLists.reset()`), `1043` (cancel).
- `onDisconnect`: `MP:1051`.
- `clearAll`: send clears at `MP:1071-1076`, the kept-copy sweep at `1079-1082` (reads `_account.userId`), bodies at `1083`, cancel at `1087`. `_account.userId = null` is at `1092` and the token is nulled at `1093`.
- `dispose`: `_account.dispose()` at `1123`, then `onDisconnect()` at `1129`.

**The lines either placement crosses are all synchronous and read no send state.**
- `BoxDeviceListRefresh.reset` only clears its maps and timer (`box_device_list_refresh.dart:79-85`).
- `FrameSender.reset(freshConnect)` and `OwedFrameLadder.reset(freshConnect)` do nothing (`frame_sender.dart:452-460`, `owed_frames.dart:161-172`).
- `ProfileSync.reset` clears two fields (`profile_sync.dart:400-406`).
- `CalmHolds.clear` and `_boxHeld.clear` are plain map clears (`calm_holds.dart:60`, `MP:489`).

So Deep's choice (call at the last moved line: `1025`, `1043`, `1051`, `1087`) and Ledger's choice (call at the first: `998`, `1035`, `1051`, `1071`) behave the same.

**Every reader of the 19 fields sits in the 7 part files, `MP`, or `first_contact_friend.dart:34`.** I grepped each field name: no reader in `box.dart`, `events.dart`, `box_friend_read.dart` or `decrypt.dart`.

**The two claim steps.**
- `_claimWaiter` (`pump:341-355`) reads three sets, writes `_pumpOwned` and `_boxInFlight`, then calls `_setRow` with no await.
- The F1 claim (`blr:311-319`) reads four sets plus `boxUnsentWaits`, writes the latch, then calls `_setRow`.
- Ledger splits each into a ledger method plus the caller's next statement `_setRow`. That is still synchronous, so it is safe.

**The in-flight window is real.**
- `bsend:320-322` frees the tempId while the pump still awaits `setBoxUnsentWaiting(waiting:false)` (`pump:289-293`).
- The pump frees it again in its own finally (`pump:299-302`).
- Both designs pin today's answer ("failed and waiting"). That answer is a defect candidate, not a contract. Label the test as a pinned defect.

**Today's tests on these paths:**
- The 4 s slot is pinned by `messaging_shell_unrun_test.dart:129-151` (U02) and `:193-224` (one cancel per reset).
- M01 is killed by `messaging_provider_no_route_test.dart:192-228` (the third delivery).
- `SEND_DUPLICATE_BLOCKED` is asserted nowhere in `frontend/test` (0 grep hits).

**How a latched row can be red today:** the DEFECTS test uses `afterKeepHold`, then leaves and reopens the chat (`messaging_shell_suspected_defects_test.dart:29-66`). This matters for the shell swap tests below. A row whose send is in flight is `sending`, so `retryFailedMessage` refuses it on status (`send:569`) whether or not it is latched.

**Fakes are safe.**
- The composer fake overrides only `notifyListeners` (`chat_input_bar_attachment_test.dart:223-238`). `..changed.listen(notifyListeners)` binds to that override, as `_signalSender` already does (`MP:~524`).
- The other fakes override `refreshBoxDeviceLists`/`resendOwedFrames` (`connection_provider_box_test.dart:112-123`), `clearAll`/`onConnect` calling super (`connection_provider_lifecycle_test.dart:142-156`), and the typing reads (`chat_detail_header_status_test.dart:30-45`). None touches the moved code.

**The wiring regex still matches** `connection_provider.dart:594,597` in both designs (`connection_provider_labelled_wiring_test.dart:17-30`).

---

## 2. OutboxDeep

**Reset table: correct cell by cell.**
- Calls at `1025`, `1043`, `1051` and `1087` keep the shapes of `RECONNECT_END` (`mut:114`), U03 (`mut:476`) and U04 (`mut:480`). Only the call text changes.
- `clearBoxUnsent(own)` reads the user id at `1087`, before `1092` is nulled.
- `_boxInFlight`, `_boxSendSeq` and `mediaCrypto` are reset by no arm.

**Blockers:** none.

**Must-fix**
1. **There is no per-cell reset mutant (brief rule 7, the 2.2-2 lesson).**
   - The plan has one swap and one delete per shell call (KR1–KR10), plus five cell mutants (K05, K06, K07, K09, K14).
   - The fresh arm alone has 9 cells (`MP:998-1007, 1025`) and the sign-out arm has 15 (`MP:1071-1087` plus `_clearPumpState` `MP:295-305`). Most have no mutant. For example:
     - Dropping `_boxMediaBodies.clear()` from the fresh arm (`MP:1007`) is killed by nothing listed.
     - Same for `_sendNeverGoes.clear()` (`MP:1003`).
   - Fix: add Ledger's LR table, i.e. one module test per arm that fills every field, resets, and asserts the exact set.
2. **K25 cannot go red as written.**
   - The harness `openChat` sets the conversations provider's active chat and the override to the same chat, and opens the timeline on it (`shell:481-487`).
   - So "ignore the override" gives the same `viewing` (`bsend:314-315`, and `chats.activeConversationId ?? openConversationId` in the inlined `_showSent`).
   - The test needs the override to differ from the provider's active chat, or drop the mutant together with the seam (finding 3).
3. **`_showSent` copies the own-row half of `_addMessageToState` (`history.dart:92-119`).**
   - The order is reproduced correctly: `putRow`, `updateLastMessage`, `messageShown`, `raise`, then the warm cache (`bsend:309-318`). The peer branch is really dead (`bsend:308`).
   - Three costs:
     - Two copies of one display rule, until 2.5.
     - N02 and N03 (`mut:316-325`) then guard only the inbound path. No mutant removes `_showSent`'s `raise` (K22 is the cache order only).
     - It needs the test override inside the production `ConversationsChatDirectory` and a write member (`updateLastMessage`) on a read port (`chat_directory.dart:4-15`).
   - Fix: keep a `showSent` shell callback, as Ledger does. That costs +16 L and gives up S−1 (override stays), or add the missing raise mutant if you keep the copy.
4. **The 2.3-2 re-scope (`StoredRecords`) rewrites the inbound record writer, and the call-site table leaves those sites out.** After 2.3-1 these remain on the shell:
   - `_persistDecryptedContent`: 6 sites (`act:134`, `box_actions.dart:144,421`, `box_store.dart:186,314`, `box_sync.dart:379`).
   - `_wireKey`: about 9 sites (`box_actions.dart:305,440,482,533,607`, `blr:483`, `box_store.dart:247`, `events.dart:100`, `decrypt.dart:333`).
   - `_restoreFromPersistedPayload` at `box_store.dart:119`.

   These are all locked reader paths, and M04, M05 and M07 are anchored next to them (`mut:145-170`). The L target does not need this PR (§5). Make it the owner's call. It must not ride on "closing the outbox".

**Notes**
- K04 (drop `_boxInFlight.remove` in `bsend:321`) does go red, but it also leaves every non-pump send in flight for good. Ledger's D03 is the precise form (in-flight behaving like a count), and the brief asks that the set "stays a Set". Take D03.
- The `kBoxTickKey` rename count is wrong. `_boxTickKey` has 2 shell uses (`decrypt.dart:294`, `blr:413`), while `decrypt.dart:287` and `blr:396` use `_boxCountdownFromKey`. So 6 renames, not 8.
- KR4 credits RESETS with "M10's test". M10's test is in `messaging_provider_box_send_test.dart` (`mut:187-192`).
- §5 says "four fakes" but names three. The fourth (`connection_provider_lifecycle_test.dart:142`) is harmless.
- These hold: KR1, KR2 (R10's test calls `onConnect(false)` directly, `messaging_shell_resets_test.dart:303-318`), KR3, KR5–KR11, and K01–K24 apart from K25.
  - K16 is real: with no stored body, `_retryNow` falls through to `return false` (`send:601-603`, `:686`).
  - K20 is real: `contains` leaves the debt standing (`pump:172-173`).

**Facts:** all 12 hold as written, including §9: `_boxMayCarryMedia` exists only in `frontend/docs/composer-media.md:50`, and the first await is `_friendQueueBusy` at `bmedia:81`.

---

## 3. OutboxLedger

**Reset table: correct.**
- Moving the slot cancel up from `1025` to `998`, and from `1087` to `1071`, crosses only the synchronous lines in §1.
- The sweep reads the user id before `1092`.
- In-flight and the send number survive every kind.
- Cost: `RECONNECT_END`, U04 and U03 lose their anchors and must be re-pointed. Ledger says so.

**Blockers:** none.

**Must-fix**
1. **D08 cannot go red with "one pump run".**
   - With the mutant, the pump's own refusal kicks itself, so `_pumpAgain` is set and `_runPump` runs one more pass (`pump:105-111`).
   - But `_holdForGate` is reached only when the gate is closed: `calmHeld` (`bsend:174-176`) or permit null (`bmedia:113-116`, `:191-194`). The extra pass then returns at `_gateOpenFor` (`pump:136`) before any store read or seal. Nothing is observable.
   - It dies only if counted through a spying `SendLedger` (a wiring test), or with fakes where `permitFor` says open and `seal` says `calmHeld`. Say which, or drop it.
2. **W03 is not a valid mutant.**
   - `owner` is promoted to `int` only by `owner != null &&` (`act:45-52`). Dropping it makes `dropBoxUnsent(owner, …)` a type error.
   - Through reachable state it is also equivalent: a sign-out empties the rows and both sets first (`MP:1066`, `1073-1076`).
3. **H08 (disconnect swapped to reconnect) needs the DEFECTS pattern spelled out.**
   - A send in flight is `sending`, so a Retry is refused on status (`send:569`) whether or not it is latched, and the swap survives.
   - The test must build a red row while the latch is held: `afterKeepHold`, then leave and reopen the chat (`messaging_shell_suspected_defects_test.dart:41-55`). H05 and H06 are fine as listed.
4. **The 2.3-2 interface has a gap.**
   - `_showPromoted` moves in 2.3-2 and calls `_conversationsProvider?.updateLastMessage` (`blr:367-371`).
   - `ChatDirectory` gains only `byId`, `withPeer` and `all`.
   - Fix: add `updateLastMessage`, or list a fourth shell callback.
5. **In the window between the two PRs, the shell writes guard state through `_outbox.ledger`.**
   - Affected writes: `withdraw` (`act:47-50`), `settleIfStored` (`blr:46-54`), `restorePin` (`blr:209-223`), `stored`, `pinWire` and `isUserDeleted` (`blr:325,344,348-349`).
   - It is behaviour-safe: every call is synchronous and none crosses an await.
   - But until 2.3-2, rule 2 holds by object, not by writer. It is the "bag of fields" handle that plan §2.1 B rejected, shipped for one release. Also, `pinWire(…, kept: false)` at `blr:348-349` must mean "leave the kept mark alone". Say so in the interface.

**Notes**
- Commit 1 rewrites about 150 field accesses (I count 103 in the part files and 48 lines in `MP`). In commit 1 only today's suites cover them. That risk is the largest one either design takes, and Ledger names it.
- "Order inside each arm: ledger clears, then sweep, then bodies" does not match the API: the bodies live in the ledger, and there is no bulk drop apart from `reset`. Unobservable, but write it the way it will be built.
- The reason given for keeping `_tempIdSeq` is wrong. A static on another class is still one counter per process.
- Some citations are off:
  - `_tempIdSeq` is at `send:51,90` and `blr:217`, not `:49`/`:221`.
  - `send:485` is the token read, not `_api`.
  - "Must stay an extension" (Fact 10) overstates: the regex reads only `connection_provider.dart`.
- These hold: D01–D07, D09, D10, K01–K09, LR01–LR31, H01–H07, H09–H11, W01, W02, W04–W08.
  - W06 is reachable: a chat opened during `nextLocalId` restores the claimed row as failed (`blr:218-224`), and the user can delete it.
  - H02 needs the `setBoxUnsentWaiting` recorder the design adds.

**Facts:** 1–10 hold. Fact 4 (the three extra shell callbacks) is correct and also applies to Deep's 2.3-1.

---

## Both designs

- **Docs that name moved extensions must change in the same commit:**
  - `frontend/docs/e2e-invariants.md:39` (`MessagingBoxPump.sendWaitReason`), `:78` (`MessagingBoxLocalRows._keepBoxUnsent`/`_unsentBoxRows`), `:81` (`MessagingBoxSend._prebuildBoxSessions`), `:144` (`MessagingBoxResend._pickBoxResend`).
  - `composer-media.md:50`.
  - Neither design's call-site list includes these.
- **Null mode.** Both route `bsend:136`'s `_encryptionProvider!` through per-call `provider!` port members, which moves the throw from the top of `_sendOverBox` to the first use. This is unreachable: `e2eReady` already returned false when no provider is wired (`send:777`, `:847-855`), and the provider is set once. It is a note, not a fix.

---

## 4. My choice

**Take Deep's move, with three parts from Ledger.**

**Why Deep's move:**
- The 19 fields keep their names and the code moves verbatim. Mutant anchors change file, not text, and there is no rewrite of about 150 accesses.
- The reset calls sit at the last moved line, which keeps `RECONNECT_END`, U03 and U04.
- The 2.3-1 cut puts every writer of the four guards in one class at merge. That includes `act:48-50`, `pump:498-541`, `blr:209-211` and the second claim at `blr:311-319`. On the code, that is the only cut where rule 2 holds by writer, not just by object.

**Take from Ledger:**
1. The `showSent` shell callback instead of copying `_addMessageToState`. The test override stays on the shell.
2. The test plan:
   - the LR per-cell table;
   - D03 instead of K04;
   - D02, which asserts `SEND_DUPLICATE_BLOCKED` in `E2eDiagLog`;
   - D09's write-log order `[keep, nextLocalId, cacheShown, storeSent, recordExists, drop, showSent]` for M16 (`bsend:288-299`);
   - two swap mutants for fresh connect and for reconnect (H02/H03, H05/H06).
3. Ledger's honesty about the extra shell callbacks: list `persist`, `storedRows` and `showSent` for the owner.

**2.3-2:** the plan's content is already inside 2.3-1, so 2.3-2 is the owner's call. `StoredRecords` is acceptable only with explicit OK, because it rewrites locked reader paths. The L target does not need it.

---

## 5. Numbers I trust

| | S | L after 2.3-1 | L after 2.3-2 |
|---|---|---|---|
| Deep as written | 21 | ≈ 8,090–8,130 (design: 8,094; my recount of the ranges: ΔL ≈ −2,340 to −2,380) | ≈ 7,850–7,890, only with `StoredRecords` |
| Ledger as written | 23 | ≈ 8,340–8,360 | ≈ 8,155–8,175 (design: 8,157). Margin 25–45 lines, inside its ±60: **not safe** |
| Recommended combination | 22 | ≈ 8,110–8,150 (Deep plus about 16 lines for the `showSent` helper and the kept override) | not needed for the target |

- **W:** 8 in every row (`_tokenForReconnect` moves into `AccountScope`).
- **M:** 12 in every row (+1 `_outbox`); 13 if `StoredRecords` lands.
- **P:** 120 in every row (the test getters exist only in commits 1-2).

How I counted L:
- The four part files are 1,472 lines, plus 4 `part` directives.
- From `send.dart`, lines 561-1121 (561 lines) leave and about 30 lines of forwards come back.
- From `blr`, lines 115-371 (257 lines) leave, plus the settle loop and the tick constant.
- From `MP`, about 165 lines leave: the send fields at 196-199, 209-243 (keeping the forwards) and 249-328; 590-597; the resets (−30); `_parseMessageTypeString` at 965-984. About 25-40 lines come back for construction and helpers.

**S ≤ 30 is met by every option.** For L ≤ 8,200, only Deep's cut has a margin wider than the estimate error.

**Checks to run when the PRs land:**
- the four frontend test legs;
- `node scripts/messaging-mutants.mjs --pr 2.3-1` (then `--pr 2.3-2`);
- `node scripts/messaging-metrics.mjs --check`;
- `node scripts/verify-messaging-direction.mjs`.
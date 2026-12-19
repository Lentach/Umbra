# Release-2 design gate: review of all six designs against the code (master `777188e7`)

Reviewer: code stress-test. Read-only. I opened every `file:line` cited below on `777188e7` (HEAD verified: `git rev-parse --short HEAD` = `777188e7`).
Abbreviations: `MP` = `frontend/lib/providers/messaging_provider.dart`, `rcpt` = `…/messaging/messaging_provider.box_receipts.dart`, `bact` = `.box_actions.dart`, `bsend` = `.box_send.dart`, `pump` = `.box_pump.dart`, `prof` = `.profile.dart`, `BFR` = `.box_friend_read.dart`, `FS` = `services/messaging/frame_sender.dart`, `shell` = `test/support/messaging_shell.dart`.

## Verdict up front

- **No design has a behaviour-changing blocker in its MOVE.** All six reproduce today's reset cells. Every regrouping they make inside one reset site crosses only synchronous lines: `_clearPumpState` (`MP:292-302`) clears maps, and `BoxDeviceListRefresh.reset` (`box_device_list_refresh.dart:79-85`) clears maps and cancels its retry, with no callback.
- **The defects are in the TEST plans:**
  - one infeasible shell test (SigDeep);
  - one false "equivalent mutant" (ActLadderOut);
  - ~8 mutants whose named test would NOT go red (listed per design);
  - one null-port hazard (ProfSignal).
- **Pairs:**
  - **2.2-1: SigNarrow is safer; SigDeep is bigger and still honest.** SigDeep moves the inbound side and leaves 3 port members reaching the shell (`HeldRows`, `UnsentPromotion`).
  - **2.2-2: ActLadderIn is simpler; ActLadderOut is more literal on dispose.** Both are behaviour-equivalent. Pick on structure, not on safety.
  - **2.2-3: ProfNoSignal is safer.** ProfSignal adds a bare-wrapper M reference (`AppPeopleSink`), a `provider!` port hazard, and rewires 3 first-contact delivery sites.
- **The release L target is NOT met by the three narrow picks.** SigNarrow (−307) + ActLadderIn (−354) + ProfNoSignal (−245) = −906 gives L ≈ 10,514, which is above 10,500. With ActLadderOut (−340) it is ≈ 10,528. Any combination with SigDeep or ProfSignal clears it (§8). The gate must pick knowing this.

---

## 1. Facts every design relies on (re-opened)

- **Reset lines (MP):**
  - fresh connect: `1011-1052` (owed/read/typing at `1035,1036,1038`; voice at `1017`; profile at `1050-1051`);
  - reconnect: `1058-1064`, then `1078`;
  - `onDisconnect`: `1083-1090`;
  - `clearAll`: `1093-1140` (voice `1100`, profile `1113-1114`, owed/read/typing `1130,1131,1133`, ladder `1135`, `_account.userId = null` `1138`);
  - `dispose`: `1168-1185` (`_account.dispose()` `1169`, `onDisconnect()` `1175`, owed `1176`, ladder `1178`, `_frames.reset` `1179`, stream close `1183`).
- **`_cancelBoxVoiceTimers`** (`rcpt:353-359`) cancels BOTH our re-sends and the peer's indicators. It is called at `MP:1017,1063,1089,1100`.
- **`_boxActionSendSeq`** is written only at `bact:174` and `bsend:242`, and nothing resets it. `_dropBoxActionRetries` (`bact:427-433`) is called only at `MP:1135,1178`.
- **`_deliverFriend` (`BFR:472-483`) is not `FS.deliverOne` (`FS:379-389`).** For a null permit, `deliverOne` calls `outbox.deliver` and `_deliverFriend` calls `gate.deliverFriend`. The test fake `_GatedOutbox.deliverFriend` fails a null permit (`messaging_provider_profile_photo_test.dart:55-61`), so the two differ under test.
- **Harness (`shell`):**
  - `signIn` = `clearAll` then `onConnect(false)` (`shell:393-402`);
  - `signOut` = `clearAll` alone (`shell:431-439`);
  - `reconnect` = `onConnect(true)` (`shell:419-428`).
  - **The proven way to isolate `clearAll`'s cell is 2.1-3's pattern:** `messaging.clearAll(); shell..reconnect()..refreshDeviceLists()` (`test/providers/messaging_shell_frame_sender_test.dart:47-50`). A test that goes through `signIn` is ALSO cleared by the fresh connect, so any cell that `clearAll` and the fresh connect clear alike is invisible there.
- **The pause probe wait is 1 h** (`box_device_pause.dart:7`). `e2eFlowLog` writes to the static `E2eDiagLog` (`flow_log.dart:9`), which is capped at 200 entries (`e2e_diag_log.dart:2,11`).
- **`L` is the library line count** (`scripts/messaging-metrics.mjs:7`). A getter/setter pair counts once in P (`:21-23`). W/S are fields from `scripts/messaging-fields.json`; `_activeConversationIdOverrideForTest` is listed as state.

---

## 2. SigNarrow (PR 2.2-1, outbound only)

**Reset table: correct cell by cell.**
- `freshConnect` = voice re-sends (`1017`) + owed cancel (`1035` → `rcpt:98-103`) + `_boxReadReported` (`1036`) + `_boxTypingSentAt` (`1038`);
- `reconnect` / `disconnect` = voice re-sends only (`1063`, `1089`);
- `signOut` = `1100` + `1130` + `1131` + `1133`;
- `dispose` = `1176` (voice through `onDisconnect` at `1175`).
- Moving the re-send cancel from `1017` down to `1035`, and from `1100` down to `1130`, crosses only synchronous lines. A `Timer.periodic` cannot fire inside them.

**Blockers:** none.

**Majors**
1. **Mutant G10 survives its named test.** `rcpt:416` `mode != BoxSendMode.live` → `true`; the named test is "a live frame's answer does not end a device's pause".
   - A `peerOnly` route never targets a paused device: `FS:204-207` keeps only `!_pause.isPaused`. So a live frame never reaches a paused device, and the mutant cannot end a pause.
   - What the mutant DOES change: a `full` answer to a live frame now pauses the device (`FS:421-422`).
   - Fix the test: "a `full` answer to a typing frame does not pause the device". Then a quiet `rcpt d` still goes to it.
2. **Rule 8: the composer members are touched.** `send.dart:533-534` (`sendTypingIndicator => _sendBoxTyping(...)`) and `:538-546` change body. The design calls this "bodies only", but rule 8 says not touched without the owner's OK.
   - Either get the OK, or keep two one-line private forwards (`_sendBoxTyping` / `_sendBoxRecordingVoice` → `_signals.*`) in `rcpt`. Then `send.dart` and mutant E05's anchor (`scripts/messaging-mutants.mjs:663`) stay byte-identical, at +2 L.

**Minors**
3. **"Frames cannot show `clearAll`'s part" is wrong.** `clearAll` + `reconnect` isolates it (§1). Under G16 (signOut → reconnect kind) the owed timer survives `clearAll`. After `reconnect` + `refreshDeviceLists`, the real code then sends the due `rcpt d` at once: `_boxOwedDue` was cleared, so the flush at `MP:384` → `rcpt:157` sends it. The mutant holds it to its moment. So a frame-level shell test is possible. The `pendingTimers` test also works (`signOut` = `clearAll` alone), but it is fragile against unrelated timers.
4. **`_boxReadReported` stays written from both sides** (`markReadReported` / `unmarkReadReported` for `rcpt:226,261`). The module owns the set, but its dedupe policy is split across the shell scan and the module flush. That is acceptable for a narrow PR. Name it in "still reaching" as a co-owned invariant, to be closed in 2.4.
5. G03 says "store read held". With commit 2 over `ShellEncryption`, holding `boxOwedDelivered` needs a fake hook. Holding `deliverOne` is the available lever (SigDeep S02 uses it).
6. `boxOwedRandom` as an annotated get/set pair: if both halves carry `@visibleForTesting`, the count (18) rises by one. Annotate the getter only, or record the change.

**Numbers:** ΔL ≈ −307 checks out by range count.
- `rcpt` −288: `6-10`, `14-17`, `21-29`, `51-66`→1, `67-188`, `296-304`, `305-350`, `361-435`, and `351-360`→~7.
- `MP` ≈ −20.
- With finding 2 fixed: ≈ −305.
- ΔS −8, ΔW −1, ΔM +1, ΔP 0 are correct.

**Mutants that hold** (named test does go red): G01, G02, G04, G05, G06, G07, G08, G09, G11, G12, G13, G14, G15, G16. G15 kills because the next timer flush (`rcpt:93`, no `onlyPeer`) sends friend 12's released wires early.

---

## 3. SigDeep (PR 2.2-1, all of `rcpt` + inbound indicators)

**Reset table: correct cell by cell.** It keeps the disconnect quirk: `MP:1083-1090` does not clear `_typingStatus` / `_partnerRecordingVoice`. Consolidating each site into ONE call at its first moved line (`1012`, `1058`, `1085`, `1095`, `1176`) crosses only synchronous lines (`_boxLists.reset`, `_frames.reset`, `_clearPumpState`, `clearBoxUnsent(...).ignore()`): not observable.

**Blockers:** none in the move.

**Majors**
1. **Shell test case 1 cannot kill its own mutant.** The design says "`clearAll` and sign-in again", with the mutant "the kind at `MP:1095` swapped to `reconnect`".
   - `signIn` runs `clearAll` and THEN `onConnect(false)` (`shell:395-402`). The fresh kind clears the same owed timer, read set and typing throttle (`MP:1035-1038`) that the mutant skips.
   - Meanwhile the mutant's surviving owed timer fires with `userId == null` and sends nothing (`rcpt:133-135`).
   - Result: the mutant survives. Use `clearAll` + `reconnect` (§1).
2. **S18 survives.** `MP:1176` deleted; named test "no `rcpt d` after dispose (fakeAsync 45 s, 0 frames)".
   - After dispose the timer fires, and the flush returns at once on `_account.disposed` (`rcpt:135`). It is 0 frames either way.
   - Only `pendingTimers` sees it (SigNarrow G14 does exactly that).
3. **S19 survives.** `pump:506` deleted; named test "an ended friend's waiting confirmations never go".
   - `pump:508` still drops the record (`dropBoxOwedOfPeer`), so when the stale `_boxOwedDue` entry's timer fires, the flush finds nothing to send (`rcpt:140`). The mutant is equivalent on frames.
   - SigNarrow's G15 (prefix fault) is the killable one.
4. **S10 survives.** `rcpt:226` `!on ||` deleted; named test "switch off: shown messages become read, no frame".
   - With the switch off, the first show still marks them read (`rcpt:230-234` → `_markBoxRead`) and sends no frame. Identical.
   - The mutant only pollutes `_boxReadReported`, so the drain's `rcpt d` then leaves those wires out (`rcpt:156-157`).
   - Kill it with "switch off: a shown message still gets its `rcpt d`".
5. **Two shell-reaching ports at merge** (`HeldRows`, `UnsentPromotion`). They are honestly listed, but they break the brief's "aim for empty". The design's own §10 concedes `UnsentPromotion` should not be paid. If chosen, drop the receipt take (`rcpt:481-515`) and keep `UnsentPromotion` out.

**Minors**
6. **The test-only override moves into a production port.** `_activeConversationIdOverrideForTest` (`MP:189`) goes into `ConversationsChatDirectory`.
   - It is behaviour-safe: the `_effectiveActiveConversationId` getter (`MP:184-186`) keeps 11 shell readers (`box.dart:581,586`, `box_local_rows:31,512`, `bsend:315`, `box_store:160,362`, `box_sync:427`, `history:49,64,93`).
   - But it buys S−1 by putting a test seam into lib. Flag it to the owner.
7. **Wrong claim:** "ActionSender 2.2-2 needs the same [`HeldRows`] port and reuses it". Both ActionSender designs keep the optimistic edits in the shell (`bact:776-988`) and use no row port.
8. Construction is cited at "MP:476-483"; `_frames` is at `MP:506-513`.
9. **Cross-design overlaps:**
   - `ChatDirectory.peerIn` duplicates ActLadder*'s `peerOf` (same body, `bact:177-184`). Pick one name.
   - `ModuleSignal` (a list of listeners) duplicates ProfSignal's `ShellNotice` (one listener, with an assert). Pick one class.

**Numbers:** ΔL ≈ −605 is plausible by range count.
- `rcpt` 548; MP fields `586-621`, `626-635`, `652-658`; `_deliveryStatusRank` `MP:106-120`.
- Resets: 10→1, 7→1, 5→1, 10→1, = −28. `history:117-123` 7→1.
- Adds ≈ +51.
- ±30 is honest.
- ΔS −13 is correct only because the override counts as state (§1).

**Mutants that hold:** S01, S02, S03, S04, S05, S06, S07, S08, S09, S11, S12, S13, S14, S15, S16, S17, S20, and case 2 of the shell test.

---

## 4. ActLadderIn (PR 2.2-2, ladder inside ActionSender)

**Reset table: correct.**
- `signOut` = `bact:427-433` at `MP:1135`. `_seq` is kept: there is no reset line for it.
- `dispose` = drop + close.
- The close moves from `MP:1183` up past `1179-1182` (`_frames.reset`, `boxCatchUp.reset`, `_incomingSound.dispose`, `countdownTickNotifier.dispose`). None of these reports a failure, so it is not observable. It is still a literal deviation from rule 7 ("reproducing today's reset lines exactly"); ActLadderOut keeps the close at `1183`.

**Blockers:** none.

**Majors**
1. **A08 survives.** `bact:265` `!= failed` → `== taken`; named test "a full queue is never owed (0 frames after 30 s)".
   - The mutant owes the full device. At the 30 s retry, `route` leaves it out: `_pause.admit` refuses until the 1 h probe (`FS:204-207`, `box_device_pause.dart:7`).
   - `retainAll` (`bact:338`) then drops it, the entry is removed (`bact:310-312`), and 0 frames go either way.
   - It is killable only if the device's pause ends inside the 30 s (`FS.resume` after it sends us a frame), so that the mutant resends to it. Rewrite the test that way.
2. **A12 is ambiguous.** "Retries map not cleared" with the cancel loop kept leaves only dead timers, so "30 s, 0 frames" passes under the mutant. The test must call `refreshDeviceLists` (→ `_retryBoxActionsNow`, `MP:410`, `bact:417-421`) to see the stale entries resend.

**Minors**
3. **A04** ("owner check removed"): under account 2 the mutant resends only if `route` finds a chat between account 2 and that peer (`FS:151-155`). Otherwise `route` is null and the entry just reschedules, with no frames either way. The test must give account 2 the chat, or assert the `BOX_ACTION_RETRY_EXPIRED` log.
4. **A09** (peer `retainAll` removed): a gone device is never re-targeted, so the frames are the same. Killable only if the device comes back live: the mutant then resends to it. The test must re-add it.
5. **A11** reads the seq from the global `E2eDiagLog` (200-entry cap). A 30-day run evicts the entries. Expire through the owner switch, and clear or snapshot the log.
6. **The shell test A15 goes through `signIn`.** `signIn` also clears the harness chats (`shell:396-397`), so `route` → `conversationWith` is null (`FS:151`) and the mutant sends nothing too. Re-add `shell.friend(...)` after `signIn`, and clear `shell.box.refuse`.
7. **The equivalent-mutant fact below applies here too.** An action in flight across `clearAll` + sign-in settles into an empty `_boxActionSends` and is owed under the NEW account (`bact:259`, `bact:387-389`). The design's own Facts note this. It is preserved behaviour, fine.

**Numbers:** ΔL ≈ −354 is correct: `bact:54-109` (56) + `150-438` (289) = 345, MP fields `566-584` 19→11, `bsend` −1, `MP:1183` −1, import +1. ΔS −4, ΔW 0, ΔM +1, ΔP 0 are correct.

**Mutants that hold:** A01, A02, A03, A05 (the existing test at `messaging_provider_box_actions_test.dart:880-893` already pins 30 d), A06, A07, A10, A13, A14, A16.

---

## 5. ActLadderOut (PR 2.2-2, OwedFrameLadder + ActionSender)

**Reset table: correct and more literal than ActLadderIn.**
- `clearAll` `1135` → ladder then actions, which is today's order (`bact:428-432`).
- `dispose`: ladder at `1178`, actions (`_boxActionSends.clear` + close) at `1183`. Clearing the supersede map moves 4 synchronous lines later; nothing in `1179-1182` reads it.
- A no-op `_owed.reset(freshConnect)` is added at `MP:1033`. That is +1 shell line with no behaviour: fine, if the owner accepts a call that exists only for a mutant.

**Blockers:** none.

**Majors**
1. **The "equivalent mutant" is NOT equivalent.** The claim: "`_newestTaken` not cleared on sign-out" survives because "the seq is never reset".
   - Counter-trace:
     1. action A (seq 1) is held at `deliver`;
     2. action B (seq 2) on the same key is taken, so `_boxActionSends[key] = 2` (`bact:260`);
     3. `clearAll` runs, then the same user signs in (or `setCurrentUserId`);
     4. A settles with a refused sibling.
   - Real code: `(0) > 1` is false (`bact:259`), so A is owed under the new account (`bact:387-389`) and its frames resend at 30 s.
   - Mutant: `2 > 1` → `return true`, nothing is owed, 0 frames.
   - The ledger must not record it as `survives (equivalent)`; write the killing test.

**Minors**
2. **A04 survives its named test.** "`route.targets.isEmpty` branch removed (`bact:202`)": with no siblings, `seal` builds 0 frames and `answers` is empty (`bact:255`), so the result is false either way. The test needs a live sibling.
3. **A07 timing.** The `peerOf` fault only exists from commit 3, because in commit 2 the adapter forwards to the old `_sendBoxAction`, which reads `_conversationsProvider` (`bact:177-184`). Either move the `peerOf` switch into commit 1 (`_sendBoxAction` reading `_chats.peerOf`), or run A07 on commit 3 only.
4. **L04 needs the chat** for account 2, as ActLadderIn A04.
5. **Shell tests (a)/(b):** `refuse` must be cleared before `refreshDeviceLists`, and (b) must re-add the friend after `signIn` (`shell:396-397`).
6. Cites `bact:176` for the seq; it is `bact:174`.

**Numbers:** ΔL ≈ −340 is correct (same 345 moved, plus the 2 module fields and the extra fresh-connect line). ΔS −4, ΔW 0, ΔM +2, ΔP 0.

**Mutants that hold:**
- L01, L02, L03, L05 (`bact:330-333`), L06 (`bact:365`), L07, L08, L09, L10, R-OW.
- L08 is real: a stale timer's closure looks the key up again (`bact:413`) and fires early on the new entry.
- A01, A02, A03 (`bact:220`), A05, A06.

**Pair verdict:** both are behaviour-equivalent.
- ActLadderIn: fewer modules (M+1), but a non-literal dispose order and the weaker mutants A08/A12.
- ActLadderOut: M+2, with a layering argument (`msg|` keys live in the ladder, `bsend:241`), a literal dispose order, and one false equivalence.
- On code risk alone they tie. Choose on M budget versus the 2.3-1 outbox dependency.

---

## 6. ProfSignal (PR 2.2-3, read half + `ShellNotice` + `PeopleSink` + `PeerSeal`)

**Reset table: correct.** `MP:1050-1051` and `MP:1113-1114`; nothing on reconnect, disconnect or dispose (`MP:1053-1090`, `1168-1185`).

**Blockers:** none, if the null guard below is written.

**Majors**
1. **`SignalPort.isE2EReady => provider!.isE2EReady` turns today's silent return into a throw.**
   - Today `syncOwnPhoto` returns at `enc == null` (`prof:68-69`), BEFORE its `try` (`prof:75`). It is called `unawaited` from `onReady` (`MP:382`) and `onBoxReady` (`BFR:559`).
   - With `provider!`, an unwired port throws an uncaught async error. Flutter tests fail on those, and the app's zone logs them.
   - The module must check `isWired` first, or the forward must be `provider?.isE2EReady ?? false` (as ProfNoSignal does). The same applies at `prof:165`.
2. **`AppPeopleSink` is a bare wrapper (owner M rule).** Its two members are one-liners over a field that already exists (`onBoxContactsChanged`, `MP:526`) and the existing `_chats` port. It carries no logic, and it is +1 M.
   - The W−1 it buys is cosmetic: the shell keeps a forwarding get/set with the same name, and `connection_provider.dart:704` still wires through it.
3. **Scope: 3 first-contact delivery sites are rewired** to a new `FrameSender.deliverFriend` (`first_contact_end.dart:44,202`, `first_contact_friend.dart:37`).
   - The body is verbatim (`BFR:472-483`), so there is no behaviour change. But a profile PR then edits goodbye/timer delivery, and `FS` ends up with two near-identical members (`deliverOne` `FS:379-389`, `deliverFriend`) whose only difference is the null-permit branch.

**Minors**
4. PS16 can only run in commit 3: commit 1's adapter calls the old extension, which notifies directly (`prof:320,330`), so there is no `ShellNotice` to break. The design says so; the ledger must too.
5. **The shell test "`clearAll` leaves profile sync reset"** must use `clearAll` + `reconnect`. Through `signIn`, the fresh reset (`MP:1050-1051`) clears the same two fields, and deleting the `clearAll` call survives.
6. `ShellNotice` vs SigDeep's `ModuleSignal`: one class, not two.

**What holds:**
- The notification order: `prof:328` → `329` → `330` becomes contacts → chats → `raise()` → `notifyListeners`, on the same stack and with no `try`. PS11, PS12 and PS13 kill reorders.
- The `_deliverFriend` vs `deliverOne` finding is correct, and PS14 pins it.

**Numbers:** ΔL ≈ −310 is plausible (`prof` 332 out, `MP:535-557` −23, `BFR:470-483` −14, adds ≈ +58). ΔS −7, ΔW −1 (cosmetic, see 2), ΔM +2, ΔP 0.

**Mutants that hold:** PS01, PS02, PS03, PS04, PS05, PS06, PS07, PS08, PS09, PS10, PS11, PS12, PS13, PS14, PS15.

---

## 7. ProfNoSignal (PR 2.2-3, send half only)

**Reset table: correct.** Same cells as ProfSignal. The four run latches are released only in `finally` (`prof:83,136`) and are reset by no kind, as today.

**Blockers:** none.

**Verified claims:**
- The read half (`prof:286-331`) reads no profile field. It touches only `_boxLinks.profilePhotos/friends`, `onBoxContactsChanged` and `_conversationsProvider`.
- Every `notifyListeners` in `prof` is in that half (`prof:320,330`). The send half (`prof:38-279`) has none.
- So "no signal is needed" is true.
- The `isE2EReady` forward with `?? false` preserves `prof:69`.
- The tear-offs are legal: extension members are already torn off in a field initializer (`MP:381`) and in a wiring method (`MP:908`), and `ConnectionProvider` hands the same three to `BoxSession` (`connection_provider.dart:566-569`).

**Majors:** none.

**Minors**
1. **Q10 likely survives.** "Delete `if (device == mine.self) continue;` (`prof:177`)". If the fake's `siblingAddresses()` holds no entry for this device, `to == null` → `all = false` (`prof:179-182`), and no frame is sealed either way. The only difference is that the debt is not cleared (`markAnnounced` is skipped).
   - Assert "the announce completes" (`ownPending` false), or give the fake a self address.
2. **Shell mutant R-Q2** ("delete the `signOut` call at `:1113`") needs `clearAll` + `reconnect`, not `signIn`, or it survives (§1).
3. **The module keeps a private copy of `_deliverFriend`** (`BFR:472-483`): two copies of one delivery rule until 2.5. Name it in §5's list.
4. **The 3 shell tear-offs reach the shell at merge** (`encryptForOwnDevice` `box_sibling_read.dart:382`, `ownLiveDevices` `:418`, `_sealFriend` `BFR:457`). ProfSignal's `PeerSeal` reaches the same 3 functions, so the two designs carry equal debt.

**Numbers:** ΔL ≈ −245 is plausible (`prof` 332 → ~86, MP ≈ −6). ΔS −7, ΔW 0, ΔM +1, ΔP 0.

**Mutants that hold:** Q01, Q02, Q03, Q04, Q05, Q06, Q07, Q08, Q09, Q11, Q12, Q13, Q14, R-Q1. Note: Q05 must set `uploadedAt` against REAL time, because `prof:150` uses `DateTime.now()`, not `clock`.

**Pair verdict:** ProfNoSignal is safer.
- It has no new port member that can throw.
- It has no bare-wrapper M reference.
- It does not touch first-contact delivery.
- No notification moves at all. The plan's "needs the signal of rule 4" comes only from moving the read half, which is reader territory for 2.4.
- Its cost: ~65 L less than ProfSignal, and the plan row 2.2-3's `PeopleSink` dropped. That deviation needs the gate's OK.

---

## 8. Release arithmetic (L base 11,420 measured by the designers; the brief's 11,411 is stale)

| Combination | ΔL | L after | ≤ 10,500? |
|---|---|---|---|
| SigNarrow + ActLadderIn + ProfNoSignal | −906 | ≈ 10,514 | **no** (≈ +14) |
| SigNarrow + ActLadderOut + ProfNoSignal | −892 | ≈ 10,528 | **no** |
| SigNarrow + ActLadderIn + ProfSignal | −971 | ≈ 10,449 | yes (margin ≈ 50) |
| SigDeep + either Act + either Prof | −1,190 … −1,269 | ≈ 10,150 … 10,230 | yes |

- S: any combination meets ≤ 48 (narrow 47, with SigDeep 42).
- The narrow trio misses L by less than the estimates' error. The SigNarrow rule-8 fix (2 shell forwards, +2 L) makes it worse.
- If the gate picks the narrow trio, it must either accept L ≈ 10.5k or take ~20-30 more lines. Today's candidates are `_deliveryStatusRank` (`MP:106-120`, used only by `rcpt:509-510`) and the inbound typing state, i.e. a slice of SigDeep. SigDeep's `rcpt:440-547` minus the receipt take is the cheapest honest source.

---

## 9. Checks for the lead (each a one-line fix in the design, not a redesign)

1. **SigDeep:** switch shell test case 1 to `clearAll` + `reconnect`; retarget S10, S18 and S19 (S18 to `pendingTimers`).
2. **SigNarrow:** retarget G10 to "a `full` answer to a live frame pauses nothing"; get the owner's OK for the `send.dart:533-546` bodies, or keep private forwards.
3. **ActLadderIn:** rewrite A08 (pause ended inside the 30 s), A12 (refresh), A04 (give account 2 the chat); re-add the friend in A15.
4. **ActLadderOut:** drop the "equivalent" claim and add the kill test (§5.1); give A04 a sibling; re-add the friend in shell (b).
5. **ProfSignal:** guard `isE2EReady` with `isWired`; justify or drop `AppPeopleSink`.
6. **ProfNoSignal:** retarget Q10; R-Q2 via `clearAll` + `reconnect`.

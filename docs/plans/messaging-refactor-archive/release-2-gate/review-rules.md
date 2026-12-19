# Release-2 design gate: rules review of the six designs (master `777188e7`)

Reviewer: rules axis. I re-opened every code line cited below on `777188e7` (`git rev-parse --short HEAD` = `777188e7`, tree clean). Base numbers come from `node scripts/messaging-metrics.mjs`, run this session: **L 11,420, S 66, W 10, M 7, P 119, libraryVars 1, notify sites 64**. The brief's 11,411 is stale.

Abbreviations:
- `MP` = `frontend/lib/providers/messaging_provider.dart`
- `rcpt` / `bact` / `bsend` / `prof` = the parts `messaging_provider.box_receipts.dart` / `.box_actions.dart` / `.box_send.dart` / `.profile.dart`
- `mut` = `scripts/messaging-mutants.mjs`
- `prog` = the program doc, `plan` = the plan doc, `hb` = the lead handbook

## 0. Verdict

| PR | Pick | Why, in one line |
|---|---|---|
| 2.2-1 | **SigNarrow, plus the inbound typing-indicator state from SigDeep** (4 fields + `_showBoxTyping` behind one hand-written signal). NOT SigDeep's row scan, receipt take or test override. | SigDeep as written breaks owner item 3 (a module asking the shell to rewrite rows). SigNarrow alone is clean, but the release then very likely misses L ≤ 10,500. |
| 2.2-2 | **ActLadderOut** | Both designs pass every rule. Out keeps the message ladder out of the action module, so the big outbox PR (2.3-1) does not have to cut it out later. |
| 2.2-3 | **ProfNoSignal**, with `_deliverFriend` moved into `FrameSender` in commit 3 instead of copied | ProfSignal's `AppPeopleSink` is a bare wrapper (owner item 18). It also moves code in commit 1, which breaks the three-commit rule. |

Expected after release 2: **S 43, W 9, M 11, P 119, L ≈ 10,450 (an estimate, ±50)**. Section 4 has every combination.

Two problems no design can remove:
1. Every ProfileSync design still calls 3 shell crypto functions.
2. Both SignalSender designs edit the composer-facing members. The fix in §1 avoids that, so no owner question is needed for it.

One owner question remains (§5).

## 1. PR 2.2-1 SignalSender

### SigNarrow (`local://r2-design-SigNarrow.md`)

**Passes:**
- **Module (prog §3.1 lines 101-109).**
  - All 8 state fields and `receiptsAndTyping` leave (`MP:592,597,601,607,610,614,620,627,631`).
  - The only storage it uses is the owed record, through a 4-member interface on the existing `EncryptionSignalPort` (`signal_port.dart:41`). That keeps one holder (hb §2 "A port is the ONE holder", line 53).
  - The design adds no closure into the shell. The `receiptsAndTyping` closure comes from `conversations_screen.dart:290` (`() => settings.receiptsAndTyping`), which is not the shell.
  - The "still reaching the shell" list holds only the inherited `_boxLists` (`MP:346-388`; plan row 2.1-3).
- **Bare wrapper: none.** `_signals` carries the flush, timer, typing, voice and send logic (`rcpt:51-187, 296-349, 361-434`). That satisfies owner item 18 and plan §4 line 178.
- **P stays 0.**
  - `receiptsAndTyping` and `boxOwedRandom` become get/set pairs. `messaging-metrics.mjs` header lines 21-23 say "a getter and a setter of one name count once".
  - `onBoxReadsIdle` (`rcpt:51`) stays by name, because `connection_provider.dart:596` tears it off.
- **Notifications.** The moved ranges contain zero `notifyListeners()`. The only three in `rcpt` are at `:530,540,546`, inside `_showBoxTyping`, which stays.
- **Resets.** The table matches the shell:
  - `MP:1017/1035-1038` (fresh)
  - `1063` (reconnect)
  - `1089` (disconnect)
  - `1100/1130-1133` (`clearAll`)
  - `1175-1176` (dispose)
  - `_boxOwedFlushing` is cleared by no reset (only `rcpt:144,173` touch it). The design keeps it that way.
- **§7 ledger: 0 rows.** Tests write `receiptsAndTyping =` (10 lines) and `boxOwedRandom =` (17 lines) through the kept setters. No `MessagingProvider` fake overrides anything that moves: the overrides are `refreshBoxDeviceLists`, `clearAll`, `onConnect`, `isPartnerTyping`, `isPartnerRecordingVoice` and `notifyListeners`.

**Major:**
- **M1. It edits the composer-facing members without flagging the owner's OK.** Plan §2 rule 7 (plan line 54) and brief rule 8 say `sendTypingIndicator` and `sendRecordingVoiceIndicator` "are not touched without the owner's OK".
  - SigNarrow §4 rewrites `send.dart:533-534` (`=> _sendBoxTyping(...)`) and `send.dart:538-546` (`=> _sendBoxRecordingVoice(...)`), and calls that "rule 8 satisfied".
  - It also breaks mutant E05 (`mut:663`). E05's anchor is exactly `send.dart:533-534`, and E05 is the proof behind three 2.1-2 ledger rows (prog §7).
  - **Fix, no owner question needed:** keep `_sendBoxTyping` and `_sendBoxRecordingVoice` as private one-line forwards in `rcpt` (≈ +8 L, no `async`, plan §2 rule 5). The composer members and E05 then stay byte-identical.

**Minor:**
- **m1. A null encryption provider must stay a no-op.** Today `rcpt:115` is `unawaited(_encryptionProvider?.oweBoxDelivered(...))`: with no provider it does nothing. Every existing port member is written `provider!.x` (`signal_port.dart:54-75`).
  - If `oweDelivered` is written that way, a missing provider throws synchronously into the store path (`box_store:261,271,338`).
  - The module must check `owed.isWired` first, or the forward must be `provider?.`.
- **m2. The voice reset is split across two owners.** SigNarrow splits `_cancelBoxVoiceTimers` (`rcpt:353-359`) into two halves. Each of the four reset sites (`MP:1017,1063,1089,1100`) then becomes two calls, and the shell keeps `_boxVoiceTimers` (`MP:634`). Legal under plan §2 rule 3, but it leaves one reset line spread over two owners. The extension in §4 removes it.
- **m3. L.** About −307 on its own. With ProfNoSignal the release misses L ≤ 10,500 (§4).

### SigDeep (`local://r2-design-SigDeep.md`)

**Blocker:**
- **B1. The module asks the shell to do work.** Prog §2.1 item 3 (prog line 63) says: "A module asking the old class to do work for it stays forbidden (§3.1)".
  - `HeldRows.replace` forwards to `_replaceBoxRow` (`bact:482`). That function writes the timeline, persists the record and notifies through `_showBoxRow` (`bact:473`).
  - `UnsentPromotion.promote` forwards to `_promoteConfirmedUnsent` (called at `rcpt:500`), which claims the outbox's four send guards.
  - Both are handed in as `_ShellHeldRows(this)` and `_ShellUnsentPromotion(this)`. Those are classes holding the shell, and they stay after commit 3.
  - Plan row 2.2-1 (plan line 134) promises only shell → module calls at merge.
  - SigNarrow covers the same field list with an empty list, so this cost is self-inflicted. The design admits it cannot empty the list before 2.3-1/2.4.
  - By the FrameSender precedent (owner item 22) a listed dependency CAN merge. But the owner never waived item 3 for a row writer, and nothing here forces it.

**Major:**
- **M1. Out of scope.** The inbound receipt take (`rcpt:440-515`) and the read-report scan with row writes (`rcpt:201-294`) belong to 2.4: plan line 149 lists "incoming receipts and typing" under `InboundReader`.
- **M2. Composer members.** It edits `send.dart:533-546`. To its credit it raises the owner question. But its mutant list re-points N13, F101, N02 and N03, not E05 (`mut:663`), which also breaks. The same fix as SigNarrow M1 applies.

**Minor:**
- **m1. A test seam moves into a production port.** `_activeConversationIdOverrideForTest` (`MP:189`, set at `MP:850`) moves into `ConversationsChatDirectory`. That is 1 S for a test hook unrelated to the PR's field list. The 13 readers of `_effectiveActiveConversationId` (`box.dart:581,586`; `box_local_rows:31,512`; `box_send:315`; `box_store:160,362`; `box_sync:427`; `history:49,64,93`; `rcpt:207,241`) are then backed by a test field held in a port.
- **m2. A second signal convention.** `ModuleSignal` is a listener list. ProfSignal's `ShellNotice` is a single listener with an assert. Release 2 needs one (hb: never two conventions).
- **m3. A duplicate port member.** `ChatDirectory.peerIn` duplicates the `peerOf` that both 2.2-2 designs add (`chat_directory.dart:7-11` has one member today).
- **m4. Wrong line.** It says it constructs "next to `_frames` (MP:476-483)". The real place is `MP:506-513`.
- **m5. Commit-3 fakes.** The module tests' row assertions are backed by `FakeHeldRows`, a stand-in for `_replaceBoxRow`. A lenient fake can turn a kill into a survive, so the ledger must run on commit 3 as well.

**What is sound and worth keeping:**
- `_cancelBoxVoiceTimers` (`rcpt:353-359`) resets both voice directions in one function. Moving the four inbound indicator fields keeps one owner.
- It reproduces the disconnect quirk: `onDisconnect` (`MP:1083-1090`) cancels `_typingTimers` but leaves `_typingStatus` and `_partnerRecordingVoice` set.
- This part needs no shell dependency: the shell calls in (`history:117-123`, `MP:861-865`) and listens to one signal for `rcpt:530,540,546`.

## 2. PR 2.2-2 ActionSender

Facts checked for both designs:
- The moved code is `bact:54-109` and `bact:150-437`. It reads only `_account`, `_boxLinks`, `_conversationsProvider` and `_frames`, and contains no `notifyListeners()`. The file's notifications are at `bact:478` (`_showBoxRow`) and the `_clearBoxQuotes` block, both outside the moved ranges.
- The seq is written only at `bact:174` and `bsend:242`, and no reset touches it.
- The retries are dropped only at `MP:1135` (`clearAll`) and `MP:1178` (dispose); the controller is closed at `MP:1183`.
- `boxActionFailures` (`MP:584`) has one screen reader (`chat_detail_screen.dart:210`) and one test reader (`messaging_provider_box_actions_test.dart:364`). A kept forward is P-neutral.
- No fake implements `ChatDirectory`, so adding `peerOf` breaks nothing (rg: only `chat_directory.dart:17`).

### ActLadderIn (`local://r2-design-ActLadderIn.md`)

**Passes:**
- §3.1: four fields leave, the module's dependencies are modules and ports, and nothing reaches the shell.
- M +1, carrying ≈345 lines of logic.
- W 0, P 0, 0 ledger rows, 0 notifications moved.
- The shared counter stays one counter (`bact:174`, `bsend:242`).

**Minor:**
- **m1. Dispose order.** The close moves from `MP:1183` up to the reset call at `MP:1178`, past `_frames.reset`, `boxCatchUp.reset`, `_incomingSound.dispose` and `countdownTickNotifier.dispose` (`MP:1179-1182`). It is harmless, since the block is synchronous and none of those calls reports a failure. But brief rule 7 says "exactly", and ActLadderOut keeps the close at `:1183`.
- **m2. A broken mutant anchor.** Mutant U03 is anchored on `MP:1134-1135` (`'_cancelDelayedRetryIfAny();\n    _dropBoxActionRetries();\n'`, `mut:434`). The design does not list re-pointing it, and the run fails NOT APPLIED (hb §2).
- **m3. A doc fix.** Plan row 2.2-2 (plan line 135) says "`boxActionFailures` moves, 1 screen line". The deviation (0 screen lines, a kept forward) needs a doc fix in the same PR (root CLAUDE.md: "code wins over docs").
- **Design point, not a rule break:** `oweMessage` puts message semantics into the action module: the `'msg|…'` key and `message: true` (`bsend:240-249`). The 2.3-1 outbox (plan line 142, about 2,400-2,900 lines) must then either depend on ActionSender for retries or cut `OwedFrames` out of it inside the largest PR of the program.

### ActLadderOut (`local://r2-design-ActLadderOut.md`)

**Passes:**
- §3.1 holds for both modules.
- M +2, each carrying logic: the ladder about 150 lines, ActionSender `_sendBoxAction` plus the supersede map. Owner item 18 is met.
- W 0, P 0, 0 ledger rows, 0 notifications moved.
- The close stays at `MP:1183`. The retries-then-sends order of `bact:428-432` is kept.

**Minor:**
- **m1. No shell test for ActionSender's reset.** Plan §2 rule 3 (plan line 50) and hb §2 (line 44) ask for one shell test per stateful module. The designed shell test covers only the ladder.
  - ActionSender's sign-out row is observable: the failure stream stays open after `clearAll`. A shell test can pin "a pin no device took after sign-out and sign-in still reaches the listener".
  - ActionSender's other row (the supersede map cleared) is honestly marked equivalent, because the seq never resets.
- **m2. U03 anchor (`mut:434`).** Same as ActLadderIn m2.
- **m3. L stated twice.** The header says ≈ −340 and the table ≈ −345.
- The two no-op `freshConnect` calls at `:1033` are fine: they give the call-site swap mutant that hb §2 asks for.

### Ladder placement: OUT

- **The rules allow both.**
  - Plan line 68 leaves the placement to this gate.
  - The M rule is met either way.
  - Plan §2 rule 2 ("a field lives in exactly one module") holds either way: the counter has one owner.
- **What decides it:**
  - The message path already draws from the ladder (`bsend:240-249`: `'msg|…'`, `message: true`).
  - Step 2.3-1 is the one PR the plan fears (plan line 142).
  - Ladder-in defers a structural cut into that PR. Ladder-out pays it now for +1 M and about 14 lines.
- **Ladder-in's argument does not decide it either.** Its point that one module keeps one counter is answered by Out: the counter lives in the ladder, the layer both paths draw from (`nextSeq()`).

## 3. PR 2.2-3 ProfileSync

Facts checked for both designs:
- The seven fields are at `MP:539-557`.
- They are reset only at `MP:1050-1051` (fresh) and `MP:1113-1114` (`clearAll`).
- `prof` notifies only at `:320` (`_takeOwnProfile`) and `:330` (`_afterProfileChange`). The friends and chat-list calls are only at `prof:328-329`.
- The send half (`prof:38-279`) reads all seven fields and notifies nothing.
- It seals through 3 shell functions:
  - `ownLiveDevices` (`prof:171` → `box_sibling_read:418`)
  - `encryptForOwnDevice` (`prof:257` → `box_sibling_read:382`)
  - `_sealFriend` (`prof:258` → `box_friend_read:457`, which calls the shell's `encryptForFriend`)
- `ConnectionProvider` hands the same three to `BoxSession` (`connection_provider.dart:566-569`).
- **So BOTH designs ship a 3-member dependency on the shell.** That conflicts with prog §2.1 item 3 and makes the module "not counted" under prog §3.1. It is the owner question in §5.

### ProfSignal (`local://r2-design-ProfSignal.md`)

**Blocker:**
- **B1. `AppPeopleSink` is a bare wrapper** (plan §4 line 178: "wrapping … a field in a class without its logic … does not earn the S or W drop, and the reviewer rejects it"; owner item 18).
  - The wiring field `onBoxContactsChanged` (`MP:526`) moves into `AppPeopleSink.onContactsChanged`. The only logic that moves with it is `contactsChanged() => onContactsChanged?.call()`.
  - The other 10 uses stay in the shell, reading it through a new get/set forward:
    - `first_contact.dart:158,199,207`
    - `first_contact_accept.dart:67,237,260`
    - `first_contact_end.dart:87`
    - `first_contact_receive.dart:66,174,215`
  - So the claimed W −1 is not earned, and M +1 for `_people` is the CalmHolds pattern the owner accepted only once.

**Major:**
- **M1. Commit 1 moves real code** (prog §2 "Tests", line 43: step 1 is an adapter that "calls straight through … No behaviour changes"; step 3 moves).
  - Its commit 1 already moves the wiring field into `AppPeopleSink`.
  - It also moves `_deliverFriend` (`box_friend_read:472-483`) into `FrameSender.deliverFriend`, switching `first_contact_end.dart:44,202` and `first_contact_friend.dart:37`.
  - Those moves therefore never get step 2: tests green on the old code and red under recorded mutants.
- **M2. The `PeerSeal` dependency.** 3 members reach the shell (shared with ProfNoSignal; see §5).

**Minor:**
- **m1. A null provider must stay a no-op.** It writes `SignalPort.isE2EReady => provider!.isE2EReady`, but today `prof:68-69` checks `enc == null ||` first. Unguarded, an unwired provider throws out of `syncOwnPhoto`'s guard line, before its `try`. Guard with `isWired`, or write `provider?.isE2EReady ?? false` as ProfNoSignal does.
- **m2. Broken mutant anchors.** It breaks U04 (`mut:438`, anchored on `MP:1051-1052`) and P01 (`mut:510`, anchored on `MP:1049-1050`), and does not list re-pointing them.
- **m3. Wrong lines.** It cites `connection_provider.dart:569-571`; the real lines are `566-569`.
- **m4. Signals.** Its 2 moved notifications behind `ShellNotice` (no `try`, same stack) are rule-4 compliant. Its point that "Signal" collides with `SignalPort`/`SignalSender` is sound for naming the ONE release-2 signal type.

### ProfNoSignal (`local://r2-design-ProfNoSignal.md`)

**Passes:**
- §3.1: all 7 fields leave, and no profile state stays on the shell. The read half (`prof:286-331`) reads no profile field.
- Rule 4: no notification moves, so no signal is needed (plan §2 rule 4, line 51).
- No bare wrapper: M +1 carries about 240 lines.
- W 0, P 0. The three public methods stay as non-`async` forwards in the trimmed extension, and `profilePhotoScaler` becomes a get/set pair.
- 0 ledger rows. `messaging_provider_profile_photo_test.dart:119` sets the scaler in setUp, and the 10 body calls go through the forwards.
- Its finding is correct: `deliverOne` is not `_deliverFriend`.
  - For a null permit `frame_sender.dart:385` routes to `outbox.deliver`, while `box_friend_read:479-482` routes to `gate.deliverFriend`.
  - The gated fake `messaging_provider_profile_photo_test.dart:59-61` fails a null permit.

**Major:**
- **M1. Three tear-offs reach the shell:** `encryptForOwnDevice`, `ownLiveDevices`, `_sealFriend`. They are listed with their removal PRs (2.5 / 3.2). This is the owner question.

**Minor:**
- **m1. A copy instead of a move.** It keeps a private copy of `_deliverFriend` (`box_friend_read:472-483`) inside the module while the shell's copy stays for first contact, so one delivery rule lives twice. Better: move it into `FrameSender.deliverFriend` as ProfSignal does, but in commit 3, behind a mutant like PS14. That also saves about 13 lines.
- **m2. Broken mutant anchors.** U04 (`mut:438`) and P01 (`mut:510`) break; neither is listed.
- **m3. A doc fix.** It deviates from plan row 2.2-3 (plan line 136: PeopleSink and signal). The read half, `prof:286-331`, must be written into 2.4's scope (plan line 149) in the same PR's doc fix.

### Signal or no signal: NO SIGNAL

- **What rule 4 says.** It needs a signal only when a notification sits in code that leaves the shell (plan line 51). The read half owns no state, so moving it earns no S and only about 50 lines of L.
- **Why it cannot move honestly now.** Its `onBoxContactsChanged` call (`prof:328`) would need either:
  - ProfSignal's bare wrapper (B1), or
  - a closure back into the shell, which is one more dependency.
- **Why leaving it is safe.** It keeps all 64 notification sites in place, so the 2.0-4 notification tests see the same stack.

## 4. Numbers per combination

Designer estimates, re-checked against the line ranges I opened. `rcpt` is 548 lines; `bact:54-109` + `:150-438` is 345 lines; `prof:33-279` is about 247 lines. Base L 11,420 and S 66; release targets S ≤ 48 and L ≤ 10,500 (plan line 188).

| 2.2-1 | 2.2-2 | 2.2-3 | ΔS | S | ΔL | L | L target |
|---|---|---|---|---|---|---|---|
| Narrow (−307) | In (−354) | Signal (−310) | −19 | 47 | −971 | 10,449 | ✓ (51 spare) |
| Narrow | In | NoSignal (−245) | −19 | 47 | −906 | 10,514 | ✗ +14 |
| Narrow | Out (−340) | Signal | −19 | 47 | −957 | 10,463 | ✓ (37) |
| Narrow | Out | NoSignal | −19 | 47 | −892 | 10,528 | ✗ +28 |
| Deep (−605) | In | Signal | −24 | 42 | −1,269 | 10,151 | ✓ |
| Deep | In | NoSignal | −24 | 42 | −1,204 | 10,216 | ✓ |
| Deep | Out | Signal | −24 | 42 | −1,255 | 10,165 | ✓ |
| Deep | Out | NoSignal | −24 | 42 | −1,190 | 10,230 | ✓ |
| **Narrow + indicators (≈ −380)** | **Out** | **NoSignal + `deliverFriend` move (≈ −258)** | **−23** | **43** | **≈ −978** | **≈ 10,442** | **✓ (≈ 58 spare)** |

- **Every combination meets S.** S 47 has one field of slack.
- **Every combination meets W and P.** W falls by 1 (both Sig designs; ProfSignal's second −1 is not earned, B1). P stays 119. No PR raises S, W or P (prog §2.1 item 2).
- **The two L targets the rules care about cannot both be met with the plain designs.**
  - Every rule-clean plain combination (Narrow + either Act + NoSignal) misses L by 14-28. That is within estimate noise, but it is a planned miss of a binding target (prog §2.1 item 2: "every release meets its targets").
  - Every plain combination that meets L carries a blocker: SigDeep B1 or ProfSignal B1.
- **The "indicators" extension of 2.2-1** = SigNarrow plus SigDeep's four inbound indicator fields:
  - The fields are `_boxVoiceTimers` (`MP:634`), `_typingStatus`, `_typingTimers` and `_partnerRecordingVoice` (`MP:654-656`). With them go `_showBoxTyping` (`rcpt:517-547`), the two `Shown` constants, whole `_cancelBoxVoiceTimers`, `history:117-123` as `peerMessageArrived`, `isPartnerTyping`/`isPartnerRecordingVoice` (`MP:861-865`) as forwards, and one signal for `rcpt:530,540,546`.
  - It adds S −4 and about −81 L. That is my count: 31 + 6 + 8 for the fields, about 24 from collapsing the reset lines at `MP:1012-1018`, `1058-1064`, `1085-1089` and `1095-1101`, 6 from history, and the 7-line `_cancelPeerVoiceTimers` split that is no longer needed.
  - It adds no shell dependency. It matches the plan's `INB --> SIG` edge (plan §2 diagram): in 2.4 the reader calls the module.
  - Costs:
    - notification sites fall 64 → 61;
    - N02 and N03 (`mut:267-275`, anchored on `history:123-124`) must be re-pointed;
    - it needs a mutant for the disconnect quirk (SigDeep S16).
  - The private composer forwards (SigNarrow M1 fix) add about +8, which is already in the ≈ −380.

**Recommended release-2 result: S 43, W 9, M 11 (7 + `_signals` + `_owed` + `_actions` + `_profile`), P 119, libraryVars 1, L ≈ 10,440-10,460 (an estimate, measure after each PR).**

Measuring rule for the lead: if 2.2-1 plus 2.2-2 measure above 10,760, 2.2-3 at about −258 cannot close the gap. Report it then, not at the release (prog §3.4).

## 5. Owner questions (plain words)

1. **Profile photos (needed whichever profile design is chosen).** "The new profile-photo part will still ask the old code to lock each photo message for each device: 3 calls. This stays until release 5, or the connection rework, moves that locking code out. It is the same kind of leftover you accepted for the sending part in release 1. Accept it?"
   - Recommended: **Yes**.
   - The alternative is an extra pull request before it, which moves the locking code that first contact and linked devices also use. Release 2 would have 4 PRs (the cap is 5), with more risk on the friend-request paths.
   - Why only he can decide: his rule says a new part must never ask the old code to do work (prog §2.1 item 3).
2. **Only if the lead keeps pure SigNarrow** (no indicator extension): "Release 2 would end about 15-30 lines above its 10,500-line goal, as release 1 ended 111 over. Accept it?" With the recommended combination this question is not asked.
3. **Not a question if the §1 fix is taken:** with the two private forwards, the message-box typing members stay byte-identical. If the lead rejects that fix, ask: "The two lines the message box uses to say 'typing' and 'recording a voice note' would point at the new part; what they do does not change. OK?"

The ladder placement, signal versus no signal, and keeping `boxActionFailures` as a forward are technical and allowed by the rules. They are NOT owner questions.

## 6. Cross-PR coordination (whichever PR lands first)

- `AccountView.disposed` is added by all four Sig/Prof designs. `AccountView` has no `disposed` today (`account_scope.dart:3-11`); `AccountScope` has it at `:28`. The first PR adds it.
- `SignalPort.isE2EReady` (2.2-3) must be `provider?.isE2EReady ?? false`.
- One signal type for the whole release: single listener, no `try`, not named "Signal". 2.2-1 creates it if the indicator extension is taken.
- One `ChatDirectory` member for "the peer of a chat" (`peerOf`); not both `peerIn` and `peerOf`.
- Mutant anchors to re-point:
  - E05 (`mut:663`) only if the composer bodies change;
  - N02 and N03 (indicator extension);
  - U03 (2.2-2);
  - U04 and P01 (2.2-3).
- Count each `find` before the ledger run (hb §2).
- Each PR fixes its plan row (plan lines 134-136) in the same commit: code wins over docs.

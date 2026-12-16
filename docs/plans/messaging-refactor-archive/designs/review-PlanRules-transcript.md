# PlanRules (parked) · 1 turn · 2026-12-15 21:43–22:02 · 80 records
Detail: user full, assistant full, thinking omit, call normal, result omit
#1 · 21:43 · user: Complete assignment thoroughly:
  
  # Lens: the owner's rules and the fake-refactor test
  For EVERY PR row in plan section 3 (steps 2.0 to 2.3 in detail; 2.4, 2.5 and phase 3 at module level), apply the program doc section 3.1 literally: does the module own its state, take dependencies by constructor, have no `part of`, and can it be built and tested WITHOUT `MessagingProvider`; does any port or callback it needs end up implemented by `MessagingProvider` (which the rule counts as a dependency on it) at the moment the PR merges, and if so for how long. Check `SendLedger` (2.1-3) and `OpenChatTimeline` (2.1-1) hardest: are they deep modules or bags of fields. Check: the three-commit rule (can commit 1 really be a pass-through adapter for each), the rule that the step-3 test diff is imports and setUp only, the stop rule and whether the plan's 'count' definition (question 2) weakens it, the release cut (at most 5 merged PRs per release), the facade-safety-test list of program doc 3.3 against plan step 2.0, the 'never' list (3.7), the composer rule, and whether rule 4 of plan section 2 ('the shell listens to a module') is compatible with section 3.1. Also judge the owner questions in plan section 6: is any of them an engineering question the lead should decide, or is an owner-class decision hidden in the plan without a question.
call read ×2: C:/Users/olek2/Desktop/fireplace-msg-refactor-docs/docs/plans/{2026-12-15-messaging-refactor-plan.md, 2026-12-15-messaging-refactor-program.md} · ✓41K
call bash: ls -la C:/Users/olek2/Desktop/fireplace/.planning/messaging-refactor/designs/ ; wc -l C:/Users/olek2/Desktop/fireplace/… · ✓5.7K
call read ×5: C:/Users/olek2/Desktop/fireplace/{.planning/messaging-refactor/designs/{TimelineMin.md, OutboundLayered.md, OutboundDeep.md, OutboundCore.md}, frontend/lib/providers/messaging/messaging_provider.box_pump.dart} · ✓81K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers; sed -n 1015,1060p messaging/messaging_provider.send.dart; e… · ✓4.3K
call bash: cd C:/Users/olek2/Desktop/fireplace/.planning/messaging-refactor/designs; for f in *.md; do echo "=== $f"; rg -n -i -A6… · ✓4K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers; rg -c "^\s*[^/]*notifyListeners\(\)" messaging_provider.dar… · ✓1.8K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers; sed -n 290,332p messaging/messaging_provider.profile.dart; … · ✓3.9K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend; sed -n 290,330p lib/providers/messaging/messaging_provider.send.dart; ech… · ✓2.5K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend; rg -n "loadedMessagesForTest|hasCachedMessages|cachedMessagesFor|messageB… · ✓2.5K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers; rg -n "_currentUserId|_calmHolds|_e2eFlowLog|_conversations… · ✓2.4K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers; sed -n 85,100p messaging_provider.dart; sed -n 150,240p mes… · ✓5.1K
call read ×3: C:/Users/olek2/Desktop/fireplace/{frontend/lib/providers/messaging_provider.dart, .planning/messaging-refactor/designs/WiringPorts.md} · ✓34K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib; sed -n 350,390p services/box/box_catch_up.dart; rg -n "e2e_|startsWit… · ✓1.8K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers/messaging; sed -n 300,450p messaging_provider.box_actions.da… · ✓943
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib; sed -n 1,20p services/box/box_client.dart | rg -n "import"; rg -n "im… · ✓935
call read: C:/Users/olek2/Desktop/fireplace-msg-refactor-docs/docs/plans/2026-12-15-messaging-refactor-research.md · ✓18K
call bash: cd C:/Users/olek2/Desktop/fireplace-msg-refactor-docs/docs/architecture; rg -n "^\|? ?(8|9|10|18)\b|^(8|9|10|18)\.|regr… · ✓1.1K
call read: C:/Users/olek2/Desktop/fireplace-msg-refactor-docs/docs/architecture/messaging.md:100-167 · ✓7.5K
call bash: cd C:/Users/olek2/Desktop/fireplace/.planning/messaging-refactor/designs; rg -n "95|76 |single PR|one PR" TimelineRich.… · ✓4K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend; rg -n "sendTypingIndicator|sendRecordingVoiceIndicator|retryFailedMessage… · ✓10K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers; sed -n 625,635p connection_provider.dart; rg -n "_emit\?*\.… · ✓699
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers; rg -n "^(final |sealed |abstract |base )?(class|enum|typede… · ✓1.4K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/test/support; sed -n 40,50p box_send_harness.dart; sed -n 240,248p box_sen… · ✓925
call read: C:/Users/olek2/Desktop/fireplace/frontend/lib/providers/messaging_provider.dart:1040-1200 · ✓5.6K
call bash: cd C:/Users/olek2/Desktop/fireplace-msg-refactor-docs/docs/plans; rg -n "All three designers|All three designers prefer… · ✓7.2K
assistant: # Stress test: messaging refactor plan (2026-12-15)
  
  I reviewed the plan against the program doc's binding sections 2, 3 and 4, the nine designs and the code on master.
  
  ## Findings, most severe first
  
  **1. BLOCKER: section 3, PRs 2.1-4, 2.2-1 to 2.2-3 and 2.3-1. Several modules break rule 3.1 on the day they merge, yet the plan already subtracts them from the count.**
  - **The problem.** Rule 3.1 says a closure or callback that reaches `MessagingProvider` counts as a dependency on it. These modules need such dependencies, and no PR in the plan gives them another owner:
    - **The current user id.** `_currentUserId` is read and re-checked after awaits throughout `messaging_provider.box_send.dart`, and by the action ladder (`box_actions.dart:308,402`). No PR moves it, so it stays on the shell.
    - **Calm holds.** The friend permit, which PR 2.1-4 moves, reads `_calmHolds` (`box_friend_read.dart:452-469`). That field only leaves with the receive work in step 2.4, if then.
    - **The device-list object.** `_boxLists`, also moved in 2.1-4, is built with callbacks into the shell: `onReady` calls `_reportShownBoxChatRead`, `syncOwnPhoto`, `_attemptOwedBoxDelivered` and `kickSendPumps`; `fetch` calls `_markBoxListsReady` and `_announceOwnListIfRevoked` (`messaging_provider.dart:339-378`). That is exactly what question 3 says "stays forbidden" (a callback the shell hands a module to do work for it). Those targets leave only in steps 2.2 to 2.5.
    - **ProfileSync (2.2-3)** calls `onBoxContactsChanged` and `_conversationsProvider`, both fields set on the shell later (`profile.dart:326-331`).
    - **The 4-second retry slot (2.1-3).** Its timer callback runs `_retrySendInPlace` and then `notifyListeners()` (`send.dart:1029-1039`).
    - **MessageOutbox (2.3-1)** still needs calm holds (2.4) and the chat-timer debt (`_timerOwed`, written by `first_contact_friend.dart`, moves in 2.5).
  - The designer of the chosen sending shape listed exactly these leaf objects as a prerequisite PR 0 (`OutboundLayered.md` §5: `AccountScope`, `CalmHolds`, a public `e2eFlowLog`). The plan dropped it.
  - **Fix.** Add a leaf PR at the start of 2.1 (user id and disposed flag, the calm-hold store, a public flow log). Add a column to every PR row: "dependencies that still reach `MessagingProvider` at merge, and the PR that removes each". Credit a module in the count only when that column is empty.
  
  **2. BLOCKER: PR 2.1-3 `SendLedger` (plan lines 101 and 104). It is a bag of fields by construction, and its own fallback trips the stop rule.**
  - **Too many fields for four operations.** The 18 fields appear on about 130 lines in 8 files. For example, `_ramWaiting` has 15 hits and `_boxInFlight` 13; `_pumping`/`_pumpAgain` are touched in `kickSendPump` and `_runPump` (`box_pump.dart:75-133`), and `_boxMediaBodies` holds attachment bytes. Every function that reads them stays on the shell until 2.3. Four operations (`claim`, `release`, `isInFlight`, `wireIdFor`) cannot cover that; the real interface would mirror the field accesses one for one.
  - **The claim check cannot move whole.** `_claimWaiter` ends with `_setRow`, which writes the open-chat rows and notifies (`box_pump.dart:351-365` and `480-493`). The ledger has no dependencies and cannot notify.
  - **The reset table cannot move whole.** The sign-out reset deletes the kept unsent copies on disk between in-memory clears (`messaging_provider.dart:1159-1164`). That needs an encryption port and the user id, which the ledger does not have.
  - **Stop-rule conflict.** If 2.1-3 is dropped as line 104 allows, step 2.1 ends near 111 and misses its own target of 92 (line 147). The stop rule then fires.
  - **Fix.** Remove 2.1-3 now and move the 18 fields with the outbox in 2.3-1, which is what the designer of `OutboundCore.md` prefers. Re-baseline the 2.1 target.
  
  **3. BLOCKER: the "count" (line 80, question 2, section 4). The proposed measure rewards the fake refactor, and the numbers per PR are not derived.**
  - **It rewards field moves alone.** Fields plus forwarders falls by N whenever N fields move anywhere, even into a bag while the functions stay behind. The only guard against that is prose about one PR (line 104), and the script cannot measure it.
  - **The arithmetic leaves out what each move adds.** Each module adds a field to the shell. Public members that read the moved fields become new forwarders: `messages`, `messageById`, `cachedMessagesFor`, `hasCachedMessages`, `loadedMessagesForTest`, `seedCacheForTest`, `cacheMessageForTest` for 2.1-1, and seven getters for 2.1-2. So either those members are deleted, which means UI and test edits (for 2.1-2 alone: 21 test files and 52 lines, `WiringPorts.md` §5 C2, each needing a mutant-ledger row), or the count barely moves.
  - **One PR has no count at all.** 2.3-2 shows none, and once 2.1-3 and 2.3-1 have taken the fields, it has nothing left to lower it.
  - **Fix.** Count members of the library that read or write state owned by a module through anything other than its operations. Show for each PR the members it deletes and the ones it creates, and the existing test files it edits beyond imports. Question 2 should tell the owner plainly that the proposed measure would pass a field bag.
  
  **4. BLOCKER: Phase 3 (line 132) puts the phase 5 decision after phase 3. Program §4 says "The owner decides on phase 5 before phase 3 is built."**
  - **Fix.** Put the phase 5 decision, and the per-account runtime decision, at the phase 3 design gate, before release 6. Say so in section 6. The runtime choice also decides whether `BoxLinkSlot` (2.1-2) survives: `WiringPorts.md` §7 says that with per-account modules "the slot is unnecessary". Building it in release 1 quietly settles that decision in advance.
  
  **5. MAJOR: rule 4 of the shape (line 49) and question 3 (line 179).**
  - **The listener is not passive.** Rule 4's own reason for avoiding `ChangeNotifier` is that the shell's listener can throw into the module's send path. A listener that runs every UI listener and can abort module code is a callback that does work. Under 3.1 as written, the shell's subscribed method is a callback held by the module that reaches `MessagingProvider`.
  - **Question 3 hides the stakes.** It does not say what a "no" costs. Every module that contains one of the 63 notifications (MessageOutbox: `markFailed` notifies always and `_setRow` only when the row exists; InboundReader; possibly ProfileSync, `profile.dart:320,330`) could then never count, so phase 2 would end at 2.2.
  - **Fix.** Reword question 3 to say the listener runs UI code, that exceptions travel back into the module, and that a "no" ends phase 2 after release 2. Name which PRs need the signal; 2.2-3 is unclear.
  
  **6. MAJOR: the three-commit rule (line 80).**
  - **For the state-only modules, commit 1 cannot be a pass-through adapter.** This applies to OpenChatTimeline and SendLedger. Their fields are written by inline statements across many files with no function to call through to. For example, filter, sort and new list happen inside `_installChat` together with its notification (`history.dart:96-115`). So the adapter re-implements the code, and the step-2 tests then characterize a copy, not the code that runs. `OutboundCore.md` §5 says exactly this: "an extraction, not a pass-through adapter".
  - **For SendLedger, the interface changes meaning between commits.** The adapter's `claim` would call `_claimWaiter` (flips the row and notifies), while the real one cannot.
  - **For modules with ports, the plan does not say how the step-2 and step-3 tests stay identical in their bodies.** Today's harness fakes `EncryptionProvider` (`test/support/box_send_harness.dart:46`). The step-3 fixture would fake the ports instead, so assertions would read different objects.
  - **Fix.** For the state-only modules, switch the call sites to the adapter in commit 1, and ask the owner to approve that departure from §2. For modules with ports, rule that the step-3 setUp builds the real port adapter over the same harness fakes; in-memory port fakes go only into extra tests.
  
  **7. MAJOR: step 2.0 against program §3.3.**
  - **The "byte-identical" rule is missing, and later PRs would break it.** §3.3 requires the facade tests to stay byte-identical through phases 2 and 3; the plan never states this. Meanwhile:
    - 2.0-4 reads "what the cache holds inside each notification", which needs `cachedMessagesFor`. The chosen timeline design deletes that member (`TimelineMin.md` §5 A1).
    - 2.0-3's "two kicks of one pump" needs `kickSendPump`, which every sending design removes in the outbox PR.
  - **M14 is not in any PR.** The exit at line 93 needs all 8 surviving mutants killed, but 2.0-2 and 2.0-3 name only 7. M14 is "a refused self-queue is ignored on reconnect".
  - **"Reset by clearAll, one test per module" is not met.** The plan tests `module.reset(kind)` directly, which does not prove that `clearAll` calls it.
  - **Fix.** List the public members the facade tests use and freeze them through phase 3 (never removed as forwarders). Add M14 to 2.0-2. Per module, add a facade test: after `clearAll`, that module's state is empty.
  
  **8. MAJOR: the composer rule (program §3.7) is never applied to a concrete PR.**
  - The only caller of `loadedMessagesForTest` (`messaging_provider.dart:730`) is the composer fake `_ThrowingVideoMessaging` (`chat_input_bar_attachment_test.dart:222-235`). The timeline design deletes that member (A1).
  - `sendRecordingVoiceIndicator` is called from composer code (`recording_controller.dart:384`). Its own designer says removing it needs the owner's OK (`OutboundLayered.md` §5 PR 2).
  - The plan's "1 forwarder goes" never says which member goes, so the owner cannot see a composer edit coming.
  - **Fix.** Name every forwarder each PR removes. Either keep these two on the shell through phase 3, or list each one as an owner OK item.
  
  **9. MAJOR: the release cut (line 140, "Step 2.0 ships nothing").**
  - Program §2: sub-phases of at most 5 merged PRs, and each sub-phase is a release. Step 2.0 merges 5 PRs with no release, so release 1 carries 9 merged PRs, plus the bug-fix release that question 6 proposes.
  - **Fix.** Either ship 2.0 as its own release (test-only, after the baseline drive), or add an owner question asking to exempt test-only PRs from the cap.
  
  **10. MAJOR: false consensus claims put to a non-programmer owner.**
  - **Line 60.** "All three designers named the chosen shape as what they would prefer" is false:
    - `TimelineMin.md` would prefer named methods per flow plus a signal owned by the timeline, which notifies.
    - `TimelineRich.md` prefers its own shape with the composer targets inside.
    - Only `TimelineEvents.md` describes the chosen shape, and only in one sentence. No full design of the "about ten named operations" interface exists, yet 2.1-1 has no design gate.
  - **Line 70.** "All three designers prefer [the per-account runtime]" is false: `WiringStreams.md` prefers plain constructor ports throughout.
  - **Line 63.** It picks the ladder-inside-ActionSender variant that its own designer advised against (`OutboundLayered.md` §7). The "five calls" also understate the outbox interface, which needs `sendMedia`, `withdrawFriend`, `refusedForIdentity` and the restore pair (`OutboundDeep.md` §1).
  - **Fix.** Correct both sentences. Either give 2.1-1 a design gate, or adopt `TimelineMin.md`'s written interface as the design.
  
  **11. MAJOR: Phase 1 deliverables are missing.**
  - Program §4 requires, per sub-phase, the order, proof, rollback and expected metric change. Program §3.6 requires a written rollback per release.
  - The plan has no rollback for any release, and no mutant or proof column for 2.1 or 2.2.
  - **Fix.** Add a rollback line per release (web build to redeploy; for Android, the version code only moves forward). Add the named mutants for each PR in 2.1 and 2.2.
  
  **12. MINOR: the account-interface promise is false (lines 12, 41 and 76).**
  - `fetchPreKeyBundle`, `getDeviceList` and one `requestSessionRebuild` are sent from inside `EncryptionProvider` through its emit callback (`encryption_provider.dart:733,1741,3215,4520`; wired at `connection_provider.dart:631`). They are not among `AccountDirectory`'s 6 calls.
  - The server filing the request queue under the login token's device is a wire change, so phase 3 cannot "put it behind" anything.
  - Two of the 6 calls (`lookupHandle`, `askSessionRebuild`) are made by messaging, not by the box.
  - **Fix.** Reword all three places.
  
  **13. MINOR: question 6 (line 182).** A fix for candidate 1 means either renaming `e2e_<uid>_boxsync_v1`, which the architecture doc §8 lists as never changeable (so the compatibility rule §3.5 applies), or editing `services/encryption/native_content_store.dart`, which is on the never-edit list. The question should say so, and depends on question 4.
  
  **14. MINOR: line 93 and PR 2.0-5.** M09 (a possible double ratchet step) and candidate 3 (link-preview loss window, `send.dart:820-841`) get pinned in tests that must stay byte-identical. Fixing either later means editing a safety test. Ask the owner now whether to fix first; list M09 as defect candidate 7.
  
  **15. MINOR: program §5.** The lock-list additions (`connection_provider.dart`, `contact_store.dart`, `conversations_provider.dart`) are due at plan approval but are not asked. Fold them into question 5.
  
  **16. MINOR: rule 2 of the shape (line 47).** `_claimWaiter` reads three guards and adds to two (`_pumpOwned`, `_boxInFlight`); it does not "read all four" (`box_pump.dart:351-365`).
  
  **17. MINOR: rule 3 of the shape (line 48).** The timeline's reset table has `chatClosed` and `historyWiped` (`messaging_provider.dart:1182-1196`), which are outside the five fixed reset kinds. Say how the rule extends.
  
  **18. MINOR: test counts in structural PRs.** Program §3.2's "same count" conflicts with step 2 adding tests. State that the count is equal between commit 2 and commit 3, and that `CLAUDE.md` test counts are updated in each PR (CI checks them).
  
  **19. MINOR: the CI direction check in 2.0-1.** It fails on `box_client.dart:13` from day one; allowlist that line until 3.2.
  
  ## Checked and found sound
  - OpenChatTimeline's state (5 fields) truly has no dependencies. It passes 3.1 at merge and hides real rules (list identity, cache copies, temp-row replacement, reset table).
  - The 5 facade-test topics of program §3.3 all appear in 2.0-2 to 2.0-4.
  - PR budgets of 4, 3, 2, 5 and 5 per release, and 5 across phase 3's two releases, all fit the 5-PR cap (apart from finding 9).
  - `_boxInFlight` is reset by nothing today: its only occurrence in `messaging_provider.dart` is its declaration. Rule 3 matches.
  - FrameSender, SignalSender, ActionSender, ProfileSync and MessageOutbox all have existing functions (`_boxRoute`, `_sendBoxAction`, `syncOwnPhoto`, `_encryptAndSend`, …), so their commit-1 adapters can be true pass-throughs.
  - 63 real notifications confirmed per file (`send.dart` 16, the main file 13, …).
  - The 7 nullable box fields sit at `messaging_provider.dart:497-551` as stated, and the upward import at `box_client.dart:13` is confirmed.
  - Nothing in the plan edits the encryption layer itself; the ports are new files outside it.
[irc] Main → me: Lead here. The plan was rewritten (version 2) after your findings: same path, C:/Users/olek2/Desktop/fireplace-msg-refa…
call read: C:/Users/olek2/Desktop/fireplace-msg-refactor-docs/docs/plans/2026-12-15-messaging-refactor-plan.md · ✓30K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers; rg -n "_boxPaused\.|_hasUsableBoxSession|_noteBoxAnswer|_de… · ✓3.7K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend; sed -n 300,315p test/widgets/input/chat_input_bar_attachment_test.dart; r… · ✓929
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers; rg -n "\.(boxOutbox|boxSiblings|boxAlive|boxFriends|boxFirs… · ✓1.3K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend/lib/providers; sed -n 527,600p connection_provider.dart | rg -n "=|\.\." |… · ✓1.4K
call bash: cd C:/Users/olek2/Desktop/fireplace/frontend; rg -ln "friendPermitForTest" test; rg -ln "setCurrentUserId" test | wc -l · ✓38
assistant: I re-read version 2 whole and checked the new claims against the code. Of my earlier findings, 1, 2, 4, 5, 7, 8, 10, 11, 12 and 14 are fixed; 3, 6 and 9 are fixed except for the points below.
  
  **(1) Earlier findings still open or half fixed**
  
  1. **MAJOR, half fixed (§4 rule and question 2, §3 PR 2.3-2).** The proposed rule says every structural PR lowers L and lowers S or W. PR 2.3-2 cannot meet it: 2.3-1 already moves all 18 guard and queue fields, so 2.3-2 has no state or wiring field left to move.
     - **Smallest fix:** merge 2.3-2 into 2.3-1. Or name it as a second exemption next to 2.1-0, and say so in question 2. Question 2 does not mention the 2.1-0 exemption either.
  2. **MINOR, half fixed (§3 release-1 mutants).** PR 2.1-0 is a structural PR, but no mutants are listed for it. "A mechanical rename at about 100 read sites" (106 in the code) understates the risk:
     - The order inside `clearAll` matters. `clearBoxUnsent(signedOut)` runs at `messaging_provider.dart:1161`, before `_currentUserId = null` at `:1176`. Mutant M08's test pins this.
     - The send code re-checks the account after awaits ("still live") in `box_send.dart`.
     - **Smallest fix:** add these mutants for 2.1-0:
       - the user id is cleared before the kept copies are deleted;
       - the calm holds are not cleared on a fresh connect or in `clearAll`;
       - `setCurrentUserId` does not update the holder.
  3. **MINOR, half fixed (rule 7 against the 2.0 tests).** Test 2.0-2 drives an account switch, which needs `setCurrentUserId` (`messaging_provider.dart:953`; 46 test files call it). The per-module `clearAll` tests and the timeline scopes need `clearMessages` and `onLocalHistoryWiped`. None of these three is on rule 7's list, and 2.1-0 is the PR that rewires the user id.
     - **Smallest fix:** add them to rule 7, or state that only the `test/support` helper calls them.
  
  **(2) New problems version 2 introduced**
  
  4. **MAJOR: a target that can be missed (§4, step 2.1 "W ≤ 12").** W is 20 today and 2.1-2 removes 7, which leaves 13. The target is reachable only if `_currentUserId` counts as wiring: it is set from outside through `setCurrentUserId`, `messaging_provider.dart:953`. PR 2.0-1 is what decides wiring versus state. If it classes the user id as state, release 1 misses its own target and the stop rule fires.
     - **Smallest fix:** in §4, say that `_currentUserId` is counted as wiring (or set W ≤ 13). Then S ≤ 67 holds as 74 − 7 (calm holds, the 5 timeline fields, `_boxPaused`).
  5. **MAJOR: Appendix C is not a usable interface.** `_boxPaused` leaves the class in 2.1-3, but code that stays on the shell still calls pause and session members that the appendix leaves out:
     - `admit`: `box_relay.dart:140`
     - `resume`: `box.dart:32`
     - `noteAnswer` / `noteAnswers`: `box_alive.dart:138`, `box_sync.dart:91,242`, `profile.dart:271`, `box_receipts.dart:409`
     - `sessionUsable` (today `_hasUsableBoxSession`): `box_relay.dart:136`, `box_alive.dart:126`, `box_sync.dart:89,189`, `profile.dart:245`
  
     As written, either these sites keep reaching the moved state, or FrameSender grows by five members that the owner never saw.
     - **Smallest fix:** add the five members to Appendix C.
     - The same applies to Appendix A: `cachedRows` and `unsavedRows` are missing, and `box_actions.dart:466-467` and `:652` use them.
  6. **MINOR: question 9 understates the fix for defect candidate 1.** Moving the stamp from raw SharedPreferences into the content store keeps the name but changes where it is stored. The architecture doc §8 lists `boxsync_v1` as raw SharedPreferences, so this is a stored-format change under program §3.5. A rollback to N−1 would read no stamp.
     - **Smallest fix:** say so in question 9, and state whether that release can be rolled back.
  7. **MINOR: a wrong row in the 2.1-2 table.** It says `_unwireBox` "leaves the class". It is a `ConnectionProvider` method (`connection/connection_provider.box.dart:208`), so 2.1-2 edits `ConnectionProvider`, which is allowed now that question 6 adds it to the lock. It is not a member of `MessagingProvider`.
     - **Smallest fix:** move that note to the "costs" line for 2.1-2.
  
  **Checked and correct in version 2:**
  - 20 test files assign the box fields, and the composer test line is `:310`.
  - `friendPermitForTest` is used only by the send harness.
  - "Two of three designers prefer the runtime" and the timeline "not unanimous" wording both match the designs.
  - The 8 surviving mutants are now all covered: M09 in 2.0-5, M14 in 2.0-3.
  - S ≤ 48 after release 2 and S ≤ 30 after release 3 add up, provided `receiptsAndTyping` counts as wiring.
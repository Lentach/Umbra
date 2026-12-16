# Stress test: messaging refactor plan (2026-12-15)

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
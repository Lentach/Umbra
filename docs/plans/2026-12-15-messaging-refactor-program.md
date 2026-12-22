# Messaging refactor program (owner brief, 2026-12-15)

**Status:** Phases 0 and 1 are DONE. The owner answered the plan's questions on 2026-12-15 (§2.1): step 2.0 approved (tests and tooling only), release 1 decided after its result. **Step 2.0 is MERGED (2026-12-16, on his OK): PRs #349, #350, #354, #352, #353; master `77652eec`.** **The device baseline on 0.2.128 is DONE (2026-12-16, staging, web + Samsung + emulator): `docs/architecture/messaging-baseline-0.2.128.md`.** **F1 and F2 of the baseline are FIXED (item 16): PR #355, merged on his OK as `999be57d`, two bug fixes under the lock, live since 0.2.129.** **Releases 1, 2 and 3 are LIVE (§8). The §10 row 15 fix is merged (#388), not released. Step 2.4's design gate is closed, release 4 goes out in two parts (§2.1 item 53). Its tests-only PR is merged (#390, `29bfef8c`). Next: 2.4-1.**

**Program files:**
- this file: the owner's decisions, the hard rules, the metrics table, the mutant ledger, the release log;
- `2026-12-15-messaging-refactor-plan.md`: the target shape, the steps and PRs, targets and budgets, the risk register, the questions for the owner;
- `docs/architecture/messaging.md` (written at the end of Phase 0): the map of the code and the device regression script;
- `docs/plans/2026-12-15-messaging-refactor-research.md` (end of Phase 0): the five claims proved or disproved, external patterns with sources, baseline.
- `2026-12-15-messaging-refactor-lead-handbook.md`: what the lead knows that the files above do not say (where each piece of knowledge is, how a step is run, why the tools are built as they are, what the shell tests rest on). A new lead reads it first; it is updated at the end of every step.
- `messaging-refactor-archive/`: a copy of the lead's raw working files (11 code maps, 9 designs, 2 reviews, helper notes; since 2026-12-16 also `drive-kit.md`, how the device drives are scripted, and `baseline-f1-f2/`, the research behind PR #355), kept in git so they survive a lost disk. Raw and partly unverified: its `README.md` says how far each file can be trusted.

Messages exist ONLY on devices. A lost message or an undecryptable history can never be recovered. A refactor that only cuts a giant class into more files, or one that makes things worse, is a failure even if every test is green. When in doubt: do less, prove more.

## 1. Why: five claims to prove or disprove

The brief names five problems. Each is a CLAIM until Phase 0 proves or disproves it with `file:line`; the verdicts go into the research doc.

1. `MessagingProvider` is one class of about 11.8k lines: `messaging_provider.dart` plus 26 `part` files, all sharing one state. `frontend/lib/services/box/` adds about 9.4k lines. The 2026-11-24 cleanup cut `messaging_provider.box.dart` into part files: a file split, not a module split. 13 classes use the part-file pattern.
2. Everything hangs off one global box connection: `BoxClient` has one socket, one resubscribe set, one state, and `holdSubscribes` coupled to the account socket. `ack`, `subscribe` and `deleteQueue` are signed over the current socket id.
3. The box sits on top of the account system. Example: the request queue is published with `setRequestQueue` over the ACCOUNT socket.
4. Reliability works by "re-send on next connect" (sibling swap, friend `queue_handoff`, first contact). A send to an unknown or deleted sid answers `{ok:true}` and drops the message.
5. Knowledge sprawl: `docs/agents/traps.md` is 728 lines; the 2026-12-14 connection-split plan was wrong in five places because it was written from memory.

Web-only code in messaging and box is small (3 `*_web.dart` files, 378 lines of 21,197). The PWA cannot be retired: real users are on it and iOS is on hold. So every PR that touches shared paths is driven on the web too.

### 1.1 Verdicts (lead, 2026-12-15, master `20abf630`)

Each row was checked by the lead with a command or a read of the code; the full table with every `file:line` goes into the research doc.

| Claim | Verdict | Main proof |
|---|---|---|
| 1 | TRUE, and larger than stated: 11,808 lines, 26 part files, one class with no constructor | `wc -l`; `frontend/lib/providers/messaging_provider.dart:152`; cleanup audit rows at lines 76 and 81 (2,890 → 431 lines + six part files in 0.2.102) |
| 2 | TRUE, and FIVE verbs are signed over the socket id, not three (`createQueue`, `subscribe`, `ack`, `deleteQueue`, `registerNotifier`); `send` is unsigned | `frontend/lib/services/box/box_client.dart:222,224,237,543`; `backend/src/box/box.gateway.ts:101,175,209,236,280` |
| 3 | PARTLY. True in the app: the request-queue publish and the sibling-queue lookup go over the account socket, and `ConnectionProvider` builds and wires the box. False on the server: `backend/src/box` imports nothing from the account code | `frontend/lib/services/box/box_session_queues.dart:98`, `box_sibling_swap.dart:131`; `backend/src/chat/chat.gateway.ts:545,561`; `connection_provider.dart:527-614` |
| 4 | First half TRUE and BY DESIGN (decisions 167, 168: the box gives no oracle). Second half true for one flow of three: the sibling swap is re-asked on every connect; a friend handoff that answered ok waits 24 h; a first-contact request is sent once and never again | `backend/src/box/box.service.ts` (no queue row → dropped), `box.gateway.ts` (`{ok:true}`); the three-flow split is from the topology map, not re-opened by the lead |
| 5 | First half TRUE (728 lines). "Two agents hit 30 violations" is not recorded in any tracked file, so it can be neither proved nor disproved here | `wc -l docs/agents/traps.md`; `docs/plans/2026-12-14-box-connection-split.md:5,27` |

## 2. Owner decisions (2026-12-15), binding

- **Scope.** All five problems, in the phase order of §4. Any phase may end with the recommendation "do not build". That is a valid finish, and the owner decides it.
- **O-21 is reversed.** The 2026-12-01 decision "do not split `messaging_provider.dart`" (`2026-11-23-cleanup-audit.md` O-21) no longer stands. The feature freeze ended on 2026-11-25 (O-17).
- **Tests: every structural move is three steps, each its own commit.**
  1. Introduce the new module's interface. Its first implementation is an adapter that calls straight through to the existing `MessagingProvider` code. The adapter may be a temporary `part` file of `messaging_provider.dart`, so it can reach library-private members; it is deleted in step 3. No behaviour changes.
  2. Write characterization tests against that interface. They run green on the OLD code behind the adapter. Each test is shown RED under at least one recorded mutant of the code it covers: hand-made mutants in a throwaway worktree, as in cleanup EC-6. A test that no mutant turns red does not count.
  3. Move the real code behind the interface and delete the adapter. The step-2 tests stay unchanged except for imports and how the module is built in `setUp`. Every assertion and test body stays identical; the test-file diff shows only those lines.
- **Existing tests and fakes.** Cleanup §3's "no test edits beyond imports" is overridden for this program only, as follows. A structural PR may edit an existing test or fake beyond imports only if a named mutant of the behaviour that test guards turns it red before the edit, and the same mutant still turns it red after. The mutant and both runs are recorded in §7. Four fakes subclass `MessagingProvider` today:
  - `frontend/test/providers/connection_provider_box_test.dart:112`
  - `frontend/test/providers/connection_provider_lifecycle_test.dart:142`
  - `frontend/test/screens/chat_detail_header_status_test.dart:30`
  - `frontend/test/widgets/input/chat_input_bar_attachment_test.dart:222`, a COMPOSER test: `frontend/docs/composer-media.md` applies.
- **Approvals.** The owner approves the research and the plan before ANY code change. After that: one owner OK per release, given only after the device drives.
- **Releases.** One prod release per finished phase. Phase 1 cuts each phase into release-sized sub-phases of at most 5 merged PRs; each sub-phase is a release. The owner sees this cut at plan approval.
- **Lock.** Messaging and box code is locked for features while this program runs: only bug and security fixes. The locked paths are listed in §5.
- **The encryption layer is untouched.** Never edit `frontend/lib/services/encryption_service.dart`, `frontend/lib/providers/encryption_provider.dart`, `frontend/lib/providers/encryption/**`, `frontend/lib/services/encryption/**`, `frontend/third_party/libsignal_protocol_dart`. The CALLS into them may move; nothing else. The one exception is the storage move of item 55, and only after its own design gate.
- **Box connection (privacy decision D2).** The app keeps ONE `/box` socket per device unless the owner lifts the hold on `2026-12-14-box-connection-split.md` in writing. Any socket change amends `metadata-privacy-decisions.md` and the privacy-policy wording in the same PR.
- **Account untangling.** A one-page check at the phase-3 gate, not a full design (item 56); then the owner decides; then it is built as the LAST phase, or not at all.

### 2.1 Owner decisions on the plan (2026-12-15, plan-approval form), binding

1. **Scope of the approval.** Step 2.0 only (tests and tooling, no app code). The owner decides about release 1 after he sees the result of step 2.0.
2. **What must fall.** Replaces "the forward count" in §3.4: four measured numbers (lines of the library L, state fields S, wiring fields W, public members P). Every phase-2 structural PR lowers at least one of L, S, W and raises none of S, W, P; every release meets its targets (plan §4). Every PR also carries the written list of what its module still depends on in the old class, checked by a reviewer agent.
3. **The old class may LISTEN to a module.** A module that knows nothing of `MessagingProvider` may raise a signal the old class subscribes to. A module asking the old class to do work for it stays forbidden (§3.1).
4. **Three-commit rule, state-only modules.** Where no old function exists to pass through to (the message list), commit 1 adds the interface over the OLD fields and switches the callers; commit 2 tests it; commit 3 moves the fields.
5. **Test-only PRs are not a release** and do not count toward the cap of 5 merged PRs per release.
6. **Encryption layer.** "Never edit" stays as written. The owner decides again before the reliability phase (phase 4), with evidence. (Item 55, 2026-12-22, answers it for the message storage.)
7. **Lock.** It also covers `backend/src/box/**`, `frontend/lib/providers/connection_provider.dart` and `frontend/lib/providers/connection/**` (§5).
8. **Composer test.** Release 1 may change the one line in `frontend/test/widgets/input/chat_input_bar_attachment_test.dart` that hands the fake box to the provider. No composer code changes.
9. **APK.** One APK is published after release 2; the smoke test on the owner's phone is the gate.
10. **Defect candidate 1** (Android catch-up after a cold start, §10) is left for the reliability phase. It is not reproduced or fixed before release 1.
11. **PR #348** (these docs) is merged to master.

Added on 2026-12-16 (step-2.0 result form), binding:

12. **Step 2.0 is merged.** The owner's answer to "merge the five pull requests?": "merge first tell me whats step 2". All five went to master the same day: #349, #350, #354 (in place of #351, which GitHub closed), #352, #353.
13. **Device baseline in a fresh session.** The baseline run of the device script on 0.2.128 (web, the test Samsung, the emulator) was not run with the merge. The owner chose a fresh session for it and gives the Samsung PIN there.
    Done on 2026-12-16 (master `059d5786`, staging): results in `docs/architecture/messaging-baseline-0.2.128.md`, two pre-existing findings (F1, F2), no app code changed.
14. **Release 1: no go given.** He asked what the next step is; step 2.1 (release 1, plan §3) was explained to him the same day. The decision is asked again after the device baseline, with its result (item 1 stands).

Added on 2026-12-16 (baseline result form), binding:

15. **Release 1: GO.** Asked "Start release 1 of the refactor (first small step, no visible change)?" with the baseline result; answer: "Yes, start release 1".
16. **F1 and F2 are fixed FIRST, before release 1.** Asked what to do with the two pre-existing bugs of the baseline (`docs/architecture/messaging-baseline-0.2.128.md`); answer: "Fix them first, before release 1". Each is a bug fix under the lock (§5): a failing test first, a device drive, master releasable after the merge. Release 1 starts after both are merged.
17. **#356 (2.1-0) merged after its two-axis review** (2026-12-16, form): "Squash-merge once CI is green, then start PR 2.1-1"; `f3b8722e`.
18. **M (module references) accepted as a fifth gated count, with a rule** (2026-12-16, form, after a plain explanation): a PR that adds an M reference must also move the logic that uses its data; a bare wrapper earns no S or W drop (plan §4).
19. **The writable holders and the missing "still live" check are fixed in 2.1-3**, not in #356 (2026-12-16, form): the first module handed `AccountScope` gets a read-only view whose liveness also sees dispose (plan §3 row 2.1-3).
20. **#357 (2.1-1): first "hold, I'll look first", then "merge it"** (2026-12-16); squash-merged as `5c455c95`. The duplicate key-change note found in its drive: "file it" → issue #358, for the reliability phase (encryption layer locked).

Engineering note (lead, same day): the owner asked whether `github.com/shadcn/improve` helps. Its audit step repeats Phase 0 with less proof (no mutants, no device). Its PLAN TEMPLATE is adopted for the brief every helper agent gets per PR: the commit the brief was written against and a drift check, current code excerpts, exact commands with expected results, in-scope and out-of-scope files, STOP conditions, machine-checkable done criteria. Its "cheaper model executes" step is NOT adopted: helpers on this program run on the lead's model class, and "tests pass" is never the done criterion here (device drive, mutants, the dependency list).

21. **#359 (2.1-2): "why do you squash merge it?"** (2026-12-17, form), answered (one step = one tested commit on master; one `git revert` undoes it; the six commits stay on the PR), then "Squash-merge, then stop for today"; squash-merged as `88b7c0dc`. Not deployed.

22. **#360 (2.1-3) and the release-1 line goal** (2026-12-17, form, two questions with the measured numbers): "Squash-merge it (one commit on master; nothing goes to the live app yet)" → squash-merged as `525638a5`; "Accept it and go on to the release-1 check (full device script and upgrade test, then release)" → L 11,412 against the target 11,300 (112 over) is accepted; S 66 ≤ 67 and W 10 ≤ 12 are met. Not deployed. (Re-measured at the release-1 review on `525638a5`: L is 11,411, 111 over; the form quoted the PR's figure.)

23. **Release 1 GO, with F3 fixed first** (2026-12-17, release-1 review form, with the review and drive result of `messaging-refactor-archive/release-1/drive.md`): "Release 0.2.129 to the live web app?" → "Yes, release it now"; the pre-existing Android bug F3 (a text sent during an offline cold start is gone after a restart) → "Fix it before the release". F3 is a bug fix under the lock (§5): a failing test first, a device drive, then the release.

24. **#361 (F3) merged, then the release** (2026-12-17, form): "Merge it and then release 0.2.129 to the live web app?" → "Yes: merge, then release"; squash-merged as `1c8dba69`.

25. **Release 2 design gate** (2026-12-19, form, with `2026-12-19-messaging-refactor-release2-design.md`: S 66 → 43, L 11,420 → about 10,455 against ≤ 10,500).
    - "The photo part still asks the old code to lock each photo message (3 calls) until release 5. Accept?" → "if that is a problem you could delete current user avatars they dont matter that much everyone knows we are testing this app they will add them after the changes, if thats a plan accepting leftover go for it if not explain me more". Read as: the leftover is accepted. Deleting the photos would not remove it: the 3 calls are sealing code shared with friend requests and linked devices, not stored data. No photo is deleted.
    - "Start release 2?" → "Yes, start step 2.2-1 (receipts and typing)".

26. **PR 2.2-2 merged; F5 to be fixed before release 2 goes live** (2026-12-19, form, with the PR's numbers, review and drive).
    - "Merge PR #364?" → "review if not reviewed if everything checks merge and umbra session end". The one unreviewed commit (`c40bd6e2`, the review fix) got an Opus delta review: ready to merge, two P3 doc notes fixed after. Squash-merged as `2fb6dbda`. Not deployed.
    - F5 (an action reported failed offline still reaches the peer; pre-existing, §10 row 8, issue #365) → "Fix it before release 2 goes live (a separate bug-fix PR, test first)". A behavioural PR under the lock (§5): failing test first, device drive.

27. **F5's behaviour chosen** (2026-12-19, form, session start of the F5 fix).
    - "When the answer is lost, what should the app do?" → "Keep it and finish sending it (recommended)" (over "Undo it and send an undo"). Built as decision E19m (`metadata-privacy-decisions.md`): a frame that went out without an answer counts as possibly taken; the action stands, is not reported, and is sent again to every device not known to hold it. A real refusal or no connection still reverts and reports.

28. **#366 merged; the F5 follow-up for its residuals** (2026-12-19, chat, after the lead listed three residuals).
    - "what do you mean not fixed? are those preexisting issues?" then "what do you recommend with those bugs we cant just ignore them are we?" → the lead recommended fixing row 9 and the delete-file residual now, and leaving the RAM-only retry (decision 19) to phase 4. Owner: "ok merge 366 and go with the fix pr for bugs 1 and 3". #366 squash-merged as `84b945af`. Built as decision E19n.

29. **#367 merged; the RAM-only retry filed for phase 4** (2026-12-19, chat).
    - "waht about 2 bug you didint touch?" → the lead: parked on purpose (it needs a persisted key under the lock, against decision 104); recommended filing it. Owner: "ok file the issue and merge 367". #367 squash-merged as `8db61eff`; the residual filed as issue #368 (§10 row 10).
    - Asked then: undo an unconfirmed DELETE on the sender again (the pre-#366 behaviour, delete only), so that a lost delete plus a closed app leaves the copy on the sender, not on the friend. Answered in item 30.

30. **The delete-only undo** (2026-12-19, chat, after "what do you mean by that" on the lead's delete case).
    - "yes do the delete only undo pr" → a bug-fix PR under the lock: a delete for everyone stands only on a device that took it; one whose answers were all lost is failed (kept, reported, owed to nobody). Pin, edit and reaction keep E19m. Built as decision E19o; §10 row 10's delete case closed for that path.

31. **#370 merged; the box-ready gap filed outside the phases** (2026-12-20, chat). The previous lead had proposed a program §10 row, a phase-3 "one box-ready event" line and a phase-4 fix for the lost own-photo frame and owed receipts at a box-only reconnect. The lead's check: a delay, not a loss (the photo debt is persisted), so not phase 4's delivery work; one event changes when retries fire, so not a structural phase-3 PR.
    - "we finded a photo bug ... im not sure its fittin as part of it, check that please we could just add issue for later" → "yes file the issue and merge 370 then go with release 2 review". Filed as #371 (needs-triage; revisit after phase 3 reshapes `BoxSession`); no §10 row, no plan line. #370 squash-merged as `293e806f`.

32. **Release 2 GO** (2026-12-20, form, with `messaging-refactor-archive/release-2/drive.md`: no drift, script and upgrade drive match the baseline, B played by a web origin).
    - "Release 2 (web 0.2.131)" → "Release now; skip the Samsung for this release" (over "Run the Samsung part first").
    - "The 4 missing tests" (the review's P2) → "A small tests-only PR before the next refactor step (no release needed)".
    - "Android app (APK) after release 2" → "Yes, as planned: publish one APK after release 2, gated by your smoke test on the Xiaomi" (item 9 stands).
    - Then, in chat: "both phones are cureently busy ask for them": the Samsung and the Xiaomi are not touched until the owner frees them; the APK's Xiaomi smoke waits for his word.

33. **#371 triaged: after phase 3** (2026-12-20, chat, after the lead's "fix it once, in the rebuilt `BoxSession`" recommendation): "ok do it" → `ready-for-agent`, scheduled after phase 3. The fix sits in the box-ready wiring (`BoxSession.onEachReady`, `connection_provider.dart:592`, `MessagingProvider.onReady`) that phase 3 rebuilds. A patch now would add a fourth hand-made ready list, which the no-hotfix rule forbids (`CLAUDE.md` §1); the proper fix, one box-ready signal, is phase 3's wiring. No phase, PR or §10 row changes.

34. **#329 placed in phase 4, its design study now** (2026-12-20, chat). The owner asked "are you sure its wise to add those fixes into phase 3 and 4?". The lead's answer: yes, under the owner's no-hotfix rule (`CLAUDE.md` §1). #329's proper fix changes web storage in the frozen encryption layer (§2), so it needs a design and an owner decision. The lead recommended starting a design study now, docs only. "umbra session end fresh agent will handle it": the next session runs the study beside step 2.3. Recorded as §10 row 11.

35. **Release 3 GO, stored records first** (2026-12-20, form, with `2026-12-20-messaging-refactor-release3-design.md`: two designs, two Opus reviewers in two rounds, no behaviour drift; S 43 → 21, L 10,471 → about 7,900).
    - "The order of release 3" → "Small 'save a message' step first, then the big sending move" (over "Big sending move first"): 2.3-1 is `StoredRecords`, 2.3-2 the whole `MessageOutbox`, which also takes withdraw and restore.
    - "Start release 3?" → "Yes, start step 1".

36. **#329 stays with the phase-4 decision** (2026-12-20, same form, with `docs/research/2026-12-web-storage-durability.md`: Chrome commits localStorage in batches; the proper fix moves the web encryption data to IndexedDB, inside the frozen layer; no proper fix outside it). "#329: what now?" → "Keep it for the phase-4 decision, with this study" (over a field counter now, or approval in principle now).

37. **#329 timing confirmed after a plain explanation** (2026-12-20, chat). The owner asked "what about those bug you find"; the lead set out what a browser kill does to users, why no proper fix exists outside the frozen layer, the fix's size (12-15 files, 1,000-1,400 lines, every web user's keys moved once) and three choices: phase 4 as decided, right after phase 2, or a rollback counter first (study §6). Recommended: phase 4. "do as recomended": #329 stays with the phase-4 gate; no counter is built.

38. **PR 2.3-1: the Samsung first, then merge** (2026-12-20, form, after the web + emulator drive and 14/14 CI on #374). "Merge PR #374?" → "Test on the Samsung first, then merge" (over merging at once, or holding it). Driven on the Samsung the same day (record § The Samsung), CI 14/14 on the head, squash-merged as `0e81055d`. Not deployed: release 3 ships after 2.3-2 and the device script (item 35).

39. **A second two-axis review of 2.3-1, then its tests-only follow-up merged** (2026-12-20, chat then form). "last reviewers found seorius bugs please do two axis review again" ("unless you think its not needed"). Two Opus reviewers: no behaviour bug; four proof gaps (`pr-2.3-1/drive.md` § Second two-axis review). "Merge PR #375?" → "Yes, merge it": squash-merged as `9536fb63` (C11-C15, 4909 tests). Not deployed.

40. **PR 2.3-2: the Samsung first, then merge** (2026-12-21, form, after the web + emulator drive, the round-8 stop and 16/16 CI on #377). "Merge PR #377?" → "Test on the Samsung first, then merge" (over "Merge it" and "Don't merge yet"). When another tool turned out to be driving the Samsung: "Take it: I've stopped the other work, finish the drive". Driven the same day (`pr-2.3-2/drive.md` § The Samsung), CI 15/15 on the head `21018406`, squash-merged as `0401310b`. Not deployed: release 3 = the device script on the new build, on the owner's go.

41. **A two-axis review of 2.3-2 after its merge** (2026-12-21, chat). "two review axis". Two Opus reviewers on `0401310b^..0401310b` (record: `pr-2.3-2/drive.md` § Post-merge two-axis review). Both: no behaviour change. Spec HARD: K26 cannot catch a second row counter, so tests-only #378 adds K30. Standards HARD: `frontend/CLAUDE.md` and one trap still named the deleted part files, fixed on master. Nine JUDGEMENT items (2 Spec, 7 Standards) recorded, none acted on (the review-stop rule). "Merge PR #378?" → "Yes, merge it": squash-merged as `e4a0280b` (CI 15/15, 4937 tests). Not deployed.

42. **Claude Code replaces OMP as the harness; reviewers on Opus, the model chosen by the task** (2026-12-21, chat, then a form). "we worked in omp program so far now we using claude code". After the tooling audit (`.cursor/session-summaries/2026-12-21-claude-code-tooling.md`), "apply the fixes?" → "please do"; on OMP's watchdog: "watchdpg cam be skipped we have advisor too". Reviewer model → "use opus now always decide what model use based on the task" (the lead's reading: reviewers on Opus today; the lead picks each helper's model by the task). Commit and PR attribution lines → "Turn them off".

43. **Release 3 GO, the Samsung first, the calm hold driven** (2026-12-21, chat). "go samsung is plugged go for realse 3 samsung first drive cold-hold, check that fail instruct me how to do it backup passphrase anything else ask me questions please do your best we need to gigacook this refacotr". The lead's reading: run the release-3 review and the device script now, the Samsung first and the web + emulator after; drive the calm-hold waiting row (and the unfriend row it unlocks); find the cause of B2's failed invite (`messaging-refactor-archive/pr-2.3-2/drive.md` § NOT driven); give the owner the steps for an off-VM copy of the backup passphrase; ask the remaining owner-owed questions in a form. The deploy itself is shown to him with the drive's result before it goes out (§2.1 item 32 is the precedent).

44. **Release 3 shipped; three questions sent to research** (2026-12-21, form, with `messaging-refactor-archive/release-3/drive.md`: no drift; B2's bug fixed in #379 and driven; #380 and #381 pre-existing). "Ship release 3?" → "Yes, deploy now". APK → "Ask me again when the APK is ready" (Xiaomi). On the three choices the lead offered, he answered in his own words instead:
    - #379: "look closly if this find wont broke refactor make sure its okay to change it halfway refactor we are rn";
    - #380/#381: "let me know whats the best oprion here make a pr and do it after efactor or do it now";
    - the two reset leftovers of the #379 review: "please resaerch what to do here".
    The lead's reading: a read-only Opus study of all three (fit with phases 3-5 and the lock, timing, impact), its verdicts brought back to him before any merge or new PR.

45. **The fit study's four recommendations, all accepted** (2026-12-21, chat, after the plain-language verdicts in `messaging-refactor-archive/release-3/drive.md` § fit study): "yes do all 4 as you recommended". (1) #379 merged (squash `0fe7b5ef`; ships with the next web release); (2) #380 fixed now as a bug-fix PR; (3) #381 waits for step 2.5 (design first; phase 4 if it needs a wire marker); (4) #384 fixed now as a small PR outside the lock, #383 goes to the phase-3 design gate.

46. **#385 and #386 merged; web 0.2.134 released** (2026-12-21, form, after both were reviewed to "No HARD findings.", driven on staging web and CI 15/15; phones busy: "both phones are busy if you wont to use them ask agent workiong in claude code"). "Merge them?" → "Merge both"; "Release these fixes to users (web 0.2.134)?" → "Yes, after merge: I re-test the release build on web first, then deploy".

47. **Row 15 is fixed before step 2.4; then the design round** (2026-12-22, chat, on the lead's three questions). "yes fix the bug first, commit the docs, then start the design round but this is task for fresh agent". The lead's reading: the bug (§10 row 15) gets its own small PR before the receive side moves; two designers and two reviewers then run on the release-4 brief; a fresh session does both. Merge and release of the fix are not covered by this: ask.
48. **#388 (row 15) and #387 (Dependabot #207, #209) merged; the fix ships with the next release** (2026-12-22, chat). "yes merge both, release with the next one". No release of its own for row 15: it goes out with release 4. The design round starts in a fresh session.

49. **Row 16: if it reproduces, its own PR before the code it touches moves** (2026-12-22, chat, while the step-2.4 designs were in review). "if row 16 reproduces, fix it in its own PR before the code it touches moves". The lead's reading: a failing test first; if it goes red, a behavioural PR lands before any structural PR that moves `_takeFirstContactCopy` or what it calls. If it does not reproduce, §10 row 16 records that and nothing is changed. Merging it is asked separately.

50. **#376, the Android box-crypto part, right after release 4** (2026-12-22, same message). "the Android box-crypto part of #376 comes right after release 4, not after the program". This replaces the 2026-12-20 decision ("after the messaging refactor program") for that part: the box seal, open and sign of `frontend/lib/services/box/**` off the UI thread on Android, as its own behavioural PR, before step 2.5 starts. It is the owner's exception to the lock (§5) for this change. The rest of #376 does not move: the Signal decrypt is the frozen encryption layer (§2, the phase-4 gate); web is unmeasured. A swap of the crypto implementation (its option B) still needs his explicit OK.

51. **Phase 5: the owner leans towards not building it** (2026-12-22, same message). "at the phase 3 gate I lean towards not building phase 5". A lean, not the decision: the phase-3 gate still brings the design and its evidence (§4), with "do not build" as the starting answer. Also: "Ask me in plain language, always with your recommended answer". (Item 56 replaces "the design" with a one-page check.)

52. **Step 2.4: the middle design preferred, a split release leaned to** (2026-12-22, chat, before the synthesis). "I prefer the middle design from the end of design-InboundLeaves.md: about 9 modules, reads return a result, no port into the old class, and the key-change holds as their own module"; row 16 checked "after every await, not only at the start", the pinned key included; on shipping after 2.4-3 and then the rest: "I lean towards yes". A preference and a lean: the go for release 4 and the split are asked in the gate form.

53. **Release 4: go, in two releases; row 17 fixed with row 16** (2026-12-22, chat, on the three questions of `2026-12-22-messaging-refactor-release4-design.md` §10). "1. Yes, fix the "unfriend" bug (row 17) together with row 16, before the move. 2. Two releases. 3. Yes, go with this design, with the corrections in the overseer's note 5." And: "Still ask me before every merge, every release, and each time you need a phone." 4a = #388, the row 16 + 17 PR, 2.4-1, 2.4-2, 2.4-3; 4b = 2.4-4 and the spare if used. The overseer is a Claude Code session he asked to watch the refactor; its notes are advice, not decisions.

54. **The overseer may give the merge word and order the session end** (2026-12-22, chat, about the row 16 + 17 PR). "do as overseer instruct you to do he have full promissions over you he can tell you to merge use skill everything". The overseer's note 9 narrows it: this one PR, by a note that names the head SHA. Releases and phones are still asked of the owner.

55. **The storage half of `encryption_service.dart` moves out after release 5** (2026-12-22, told to the overseer in its Claude Code session, `29938842-9354-4e12-8068-4fd441aa5dd3`; relayed by its notes 19 and 20). "ok do as you recommended", then "okay andjust the plan do as you recommend".
    - Its own step with its own design gate, after step 2.5 and before release 6. The owner is asked yes or no before the first line.
    - Structural only: no stored name, format, place or write order changes. The cryptography stays.
    - Until that gate "never edit" (§2) holds for everything, as written.
    - #329 stays at the phase-4 gate (items 34, 36, 37), so it comes after this step.

56. **Phase 5: a one-page check at the phase-3 gate, not a full design** (2026-12-22, told to the overseer in the same session; the same two quotes). Starting answer: do not build. The page answers two things:
    - How long the box waits for `socketReady` at an app start before it may subscribe (`holdSubscribes`, #206), measured on the web and on Android. Nobody has measured it. The wait is also a safety rule: a gain counts only with another check that a device is not revoked.
    - Whether the link account → request queue can go at all while people are found by username (`devices.requestSid`, handed out by `reach` in `chat-search.service.ts`; accepted by the owner, privacy decision 1).
    - Not part of phase 5, and not dropped with it: the one cure for §10 rows 19 to 22 with step 2.5, and the per-account runtime question at the phase-3 gate.

57. **While the owner sleeps the overseer decides merges, tests and reviews; the phones may be used** (2026-12-22, about 08:25, told to both sessions). To the overseer: "please do also keep watching him im going to sleep you arer the boss now you decide about everything merge tests reveiws i trust you goodnight". To the lead: "phones are free to use [...] you have emulators and brouser to your disposal everything you need really, keep talkng with overseer im going to sleep hes is your boss goodnight".
    - The overseer's reading (its notes 24 and 25): a merge needs its note with the head SHA; a release, production, a new feature or scope, the frozen encryption layer and the program rules wait for the owner. A phone only for what web and emulator cannot show; no debug build over the Xiaomi's published APK.
    - PR 2.4-1 (#391) was merged on the owner's own word in the lead's chat at 09:07 ("merge") and the overseer's verdict on that head.
    - **Ended the same day at 09:15:** the owner was back and closed the overseer's session (its note 29). Since then every merge, release and phone is asked of the owner again, as in items 53 and 54.

## 3. Hard rules

### 3.1 What counts as a module

A module counts only if all four hold:
- it owns its state: no field for it is left on `MessagingProvider`;
- it gets its dependencies through its constructor;
- it has no `part of`;
- it is built and tested WITHOUT `MessagingProvider`.

A dependency passed in as a closure or callback that reaches `MessagingProvider` counts as a dependency on `MessagingProvider`. Moving code into a part file or an extension counts as ZERO.

### 3.2 Two kinds of PR, never mixed

- **Structural PR:** the three steps of §2. The step-3 test diff shows only imports and `setUp` wiring. The full suite stays green with the same count. No behaviour, wire or persisted-key change.
- **Behavioural PR:** a failing test first, then the fix. Anything that touches privacy (for example the silent drop of claim 4) needs an owner decision with evidence, per `metadata-privacy-decisions.md`.
- The cleanup program's rules (`2026-11-23-cleanup-program.md` §3) bind this program except where §2 above overrides them.

### 3.3 Facade safety tests (before phase 2)

Tests on `MessagingProvider`'s public surface, each mutant-proven, byte-identical through phases 2 and 3. They cover:
- two concurrent kicks of the same pump;
- a send during a reconnect;
- `clearAll` or an account switch in the middle of a read (the stale-epoch write is refused);
- decrypt order per sender;
- the count and order of notifications per flow.

Every module that holds state is reset by `clearAll`, with one test per module.

### 3.4 Stop rule

If a phase spends its PR budget and its target metric has not moved, stop and report to the owner. Every phase-2 structural PR lowers at least one of the four numbers L, S, W and raises none of S, W, P (owner decision §2.1 item 2, replacing "the forward count must fall"; numbers and targets in the plan §4). A PR that moves lines without lowering coupling is rejected.

### 3.5 Compatibility

- A change to a persisted format must be readable by release N-1. If it cannot be, the owner decides before the merge and the release is marked non-rollbackable.
- Wire changes are tested both ways, new to old and old to new. "Old" covers the published APK (0.2.132 since 2026-12-20, emoji only, the wire of 0.2.131; 0.2.131 and 0.2.120 before), the oldest web bundle still cached, and a linked sibling device on N-1.

### 3.6 Devices, upgrades, rollback

- Every PR is driven on a device on its changed paths BEFORE the merge (tests and CI do not count). Master is releasable after every merge, because bug-fix releases continue during the lock.
- **Upgrade drive for every release:** on the previous build, build chat history and queue unsent and unacked messages offline; install the new build over it (never uninstall; `versionCode` only moves forward); confirm nothing was lost, duplicated or left undecryptable. Android: the emulator `umbra_drive`, debug over debug. Web: a tab that holds the previous bundle.
- **Rollback:** every release has a written rollback in §8: which web build to redeploy, and which down script runs first.

### 3.7 Never

Edit the encryption layer (one exception: the storage move of §2.1 item 55, after its own gate); touch applied migrations, `BOX_ENABLED` or the keystore; run `git revert 0cbf17b`. The composer and the attachment picker need `frontend/docs/composer-media.md`, a green repro AND the owner's OK. Lint ratchets never rise; the test counts in `CLAUDE.md` are updated with the tests (CI checks them).

## 4. Phases

| Phase | Content | Ends with |
|---|---|---|
| 0 Knowledge | Read-only map of the code, test reality (coverage, mutation sampling), external research, app-wide size measurement | `docs/architecture/messaging.md` and the research doc, committed |
| 1 Plan | Target architecture; phases 3 and 5 designed together; "design it twice" for the hardest seams; PRs cut into release sub-phases with order, proof, rollback and expected metric change; a target metric and a PR budget per phase; a risk register; a reviewer agent's stress test | ONE batched form to the owner, then STOP until he approves |
| 2 | Real modules out of `MessagingProvider` | a release per sub-phase |
| 3 | Box connection reshape (`ConnectionProvider` / `BoxSession` / `BoxClient`), within the one-socket rule | a release per sub-phase |
| 4 | Reliability: confirmed delivery; each behaviour change is asked with evidence | a release per sub-phase |
| 5 | Account untangling: a one-page check (item 56), owner decision, then build or "do not build" | the owner's decision; a release if built |
| 6 | Knowledge: `docs/architecture/messaging.md` kept true; `traps.md` pruned (standing facts move into the architecture doc; traps for code that no longer exists are deleted, with evidence); final before/after metrics | the closing report |

The owner decides on phase 5 before phase 3 is built, on the one-page check of item 56. The storage move of item 55 is a step of its own between phase 2 and phase 3.

**Every release ends with:**
- the `code-review` skill (fixed point: the sub-phase's start SHA; spec: this file's section for that phase), plus a reviewer agent;
- the device regression script from `docs/architecture/messaging.md` on the web build in a browser, on the test Samsung (ask the owner for its PIN; never write it down) and on the emulator `umbra_drive`, plus the upgrade drive;
- the release per `.omp/rules/production-vm-deploy.md`: version bump; CI green (`gh api …/check-runs` only); the staging dress rehearsal before any backend deploy; backup with offsite copy; deploy; smoke; a 10-minute log watch.

APK publishing stays parked unless the owner says otherwise. If an APK ships, the smoke test on the owner's phone is the release gate (a Samsung drive is not).

**Done** means: every phase has met its target or been descoped by the owner, and `docs/architecture/messaging.md` matches the code.

## 5. The lock

Locked for features until the owner ends this program; bug and security fixes only, each as a behavioural PR:
- `frontend/lib/providers/messaging_provider.dart` and `frontend/lib/providers/messaging/**`;
- `frontend/lib/services/box/**`;
- `backend/src/box/**` (a new server verb would be a wire change in the middle of the refactor);
- `frontend/lib/providers/connection_provider.dart` and `frontend/lib/providers/connection/**` (owner, 2026-12-15: phase 3 restructures them).
- `frontend/lib/services/messaging/**` from the day release 1 creates it: the directory the modules live in (the CI direction check of PR 2.0-1 names it).

Files that join the program at plan approval (candidates: `connection_provider.dart`, `contact_store.dart`, `conversations_provider.dart`) are added here then. The short form of this rule is in root `CLAUDE.md` §1 and `AGENTS.md`.

## 6. Metrics (updated by every PR)

Baseline measured on master `20abf630` (0.2.128), 2026-12-15. Commands run from `frontend/`. The device baseline (behaviour, not numbers) is `docs/architecture/messaging-baseline-0.2.128.md`.

| Metric | How it is measured | Baseline | Now |
|---|---|---|---|
| **L** lines of the library | `node scripts/messaging-metrics.mjs` (from the repo root; PR 2.0-1) | 11,808 | 7,298 (2.4-1: −581; 7,879 on `29bfef8c`); 7,815 on `0401310b` (11,955 after F1/F2; 2.1-0 −38; 2.1-1 −126; 2.1-2 −25; 2.1-3 −355, 11,411 on `525638a5`; F3 +9, 11,420 on `777188e7`; 2.2-1 −380, 11,040 on `b2a5d82e`; 2.2-2 −340, 10,700 on `2fb6dbda`, under the release-2 stop line 10,745; F5 and its two follow-ups +15, 10,715 on `80b64c9e`; 2.2-3 −244, under the release-2 target 10,500, 10,471 on `293e806f`; 2.3-1 −318; 2.3-2 −2,338, 7,815 on `0401310b`, under its stop line 8,200) |
| **S** state fields on the class | same; the list `scripts/messaging-fields.json` decides state, wiring or module | 74 | 18 (2.4-1: three into `BoxDeviceLists`); 21 on `0401310b` (master; 2.3-2: the 19 send fields and `_mediaCrypto` into `BoxMessageOutbox`, and in its commit 1 the chat override into `ConversationsChatDirectory`, the temp row counter into `OpenChatTimeline`); 43 before (2.1-0: `_calmHolds` into `CalmHolds`; 2.1-1: the five timeline fields into `OpenChatTimeline`; 2.1-3: `_boxPaused` into `FrameSender`, `_isDisposed` into `AccountScope`; 2.2-1: twelve receipt, typing and indicator fields into `SignalSender`; 2.2-2: the retry ladder and the send counter into `OwedFrameLadder`, the newest sends and the failure stream into `ActionSender`; 2.2-3: the seven profile fields into `BoxProfileSync`) |
| **W** wiring fields on the class | same | 20 | 8 (2.3-2 commit 1: the token into `AccountScope`); 9 before (2.1-0: `_currentUserId` into `AccountScope`; 2.1-2: the seven box links into `BoxLinkHolder`; 2.1-3: the two providers into the ports `_signal`, `_chats`; 2.2-1: `receiptsAndTyping` into `SignalSender`) |
| **M** module references on the class (PR 2.1-0) | same; a `final` field whose type is a class of `frontend/lib/services/messaging/` (the script checks both); in neither S nor W, as plan §4 counts them | 0 | 15 (2.4-1: `_lists`, `_seals`); 13 (2.3-2: `_outbox`); 12 before (`_account`, `_calmHolds`, `_timeline`, `_boxLinks`; 2.1-3: `_frames` and its two ports `_signal`, `_chats`; 2.2-1: `_signalSender`; 2.2-2: `_owed`, `_actions`; 2.2-3: `_profile`; 2.3-1: `_records`, the first module of stateless logic) |
| **P** public members of the class and its extensions | same (definition in the script's header; `@override` members and constructors not counted) | 125 | 120 (2.1-2: the seven box fields gone, `boxLinks` added; F5 follow-up: `resendOwedFrames` added; 2.3-2: 121 in its commit 2 only, `outboxForTest`) |
| Library variables that are not `const` (state outside the class) | same; held by `--check` so that S cannot fall by moving a field to top level | 1 (`_boxReadEpochKey`) | 1 |
| Real `notifyListeners()` calls (comments and strings masked) | same | 63 | 48 on `0401310b` (master; 2.3-2: the 13 of the send code became `BoxMessageOutbox.changed`, which the shell's `notifyListeners` listens to); 61 before (F1: +1; 2.2-1: the three of the peer's typing indicator became `SignalSender.indicatorsChanged`) |
| `MessagingProvider` lines, class + parts | `wc -l lib/providers/messaging_provider.dart lib/providers/messaging/*.dart` | 11,808 (1,227 + 10,581) | 7298 (916 + 6382) after 2.4-1; 7,815 (1,000 + 6,815) on `0401310b`; 10,153 (1,095 + 9,058) on `0e81055d` |
| Part files of `messaging_provider.dart` | `rg -c "^part '" lib/providers/messaging_provider.dart` | 26 | 22 on `0401310b` (master; 2.3-2 deleted `box_pump`, `box_send`, `box_resend`, `box_media_send` and its own adapter); 26 before |
| Non-test files outside the library that name `MessagingProvider` | `rg -l "\bMessagingProvider\b" lib \| rg -v "lib/providers/messaging(_provider\.dart\|/)" \| wc -l` | 42 | 45 on `0401310b` (master; 44 on its base: +1, `message_outbox.dart`, whose moved log tag names the shell); 43 re-measured 2026-12-16 on master `6093194d` |
| Test files that name it | `rg -l MessagingProvider test \| wc -l` | 94 | 112 on `0401310b` (master; 111 on master `9536fb63`; 2.3-2: +`messaging_shell_outbox_test.dart` (header), and `message_outbox_test.dart` named it in its commit 2 only); 108 on `293e806f` (2.1-2: +`messaging_shell_box_links_test.dart`, which names it in its header; 2.1-3: +`messaging_shell_frame_sender_test.dart` (header), +`messaging_provider_dispose_test.dart`; 104 on `777188e7`; 2.2-1: +`messaging_shell_signals_test.dart` (header); 2.2-2: +`messaging_shell_owed_frames_test.dart` (header); 106 on `80b64c9e`; 2.2-3: +`messaging_shell_profile_sync_test.dart` (header), +`test/support/profile_sync_fakes.dart` (a comment saying it never imports it)) |
| Test fakes subclassing it | `rg -n "extends MessagingProvider" test lib` | 4 | 4 |
| `notifyListeners()` sites in the library | `rg -o "notifyListeners\(\)" lib/providers/messaging_provider.dart lib/providers/messaging/ \| wc -l` | 80 | 62 on `0401310b` (master; 2.3-2: the send code's calls and mentions left with it); 77 before (F1: +1; 2.2-1: −3 calls and −1 comment in the receipts part) |
| `@visibleForTesting` hooks in the library | same, with `@visibleForTesting` | 18 | 18 |
| `frontend/lib` files over 800 lines | `fd -e dart . lib -x wc -l \| awk '$1>800'` | 28 (6 in the messaging library and `services/box`; 4 in the encryption layer; 3 generated `l10n`) | 28 on `0401310b` (master; 2.3-2: `messaging_provider.send.dart` 1,124 → 626 off the list, `services/messaging/message_outbox.dart` 2,844 on it, as the design's one outbox class; 28 on its base `5e64e798` too); 27 recorded after 2.2-2 (`messaging_provider.box_actions.dart` 988 → 643) |
| Dart analyzer ratchet floor | `scripts/dart-lint-baseline.json` | 2,460 infos | 2,454 on `0401310b` (2.3-2); 2,458 before |
| Flutter tests | root `CLAUDE.md` §3; CI job "Verify CLAUDE.md frontend test counts" passed on the head of #357 (`dd7d60f8`, 4,749) | 4,658 (1 skipped) | 5,051 (2.4-1: +32; 5,019 on `29bfef8c`); 4,965 (2.1-2: +5; 2.1-3: +31; F3: +1; F4: +6; 2.2-1: +26; 2.2-2: +29; F5: +11; F5 follow-up: +5; delete undo: +1; 2.2-3: +18; reset-call tests #372: +5; 2.3-1: +9; emoji #373, not this program: +11; 2.3-1 record proof: +2; 2.3-2: +27, 4,936; its post-merge review (K30): +1, 4,937; reset re-enrol after socketReady #379: +5, 4,942; kept copies follow the chat purge #380: +12, 4,954; #385 (#384): +9, 4,963; row 15 #388: +2, 4,965) |
| Backend unit tests | root `CLAUDE.md` §3 | 939 in 57 suites | 939 |

**Measured by the Phase 0 maps (session 1).** These come from read-only helper agents; "lead" marks what the lead re-opened in the code. The maps themselves are working files (gitignored `.planning/messaging-refactor/`); the research doc carries the verified subset. A number becomes a tracked metric with a command only at plan approval.

| Measure | Value | Checked by |
|---|---|---|
| Fields of `MessagingProvider` | 94 (33 are locks, latches, in-flight sets or timers; 20 are injected dependencies) | map; lead read the three reset lists only |
| Fields `clearAll` does not reset | 41 | map |
| Hand-written reset lists | 3 (`onConnect` fresh, `onConnect` reconnect, `clearAll`), `messaging_provider.dart:1044-1113,1128-1180` | lead |
| Public symbols of the library / members callable from outside | 179 / 125 (56 UI only, 42 `ConnectionProvider` only, 15 tests only) | map |
| Closures and tear-offs that wire box, messaging and encryption together | 100; 17 are assigned into `BoxSession`'s public fields, 15 of them `MessagingProvider` methods (`connection_provider.dart:560-600`) | map; the 17: lead |
| Nullable box fields set on `MessagingProvider` from outside | 7 (`messaging_provider.dart:497-551`) | lead |
| Import cycles between libraries in `frontend/lib` | 9 (7 are stub/web/io conditional-import groups; none contains `MessagingProvider`) | map (script, not yet tracked) |
| Guards (locks, latches, epochs, serial chains) | 83: 38 messaging, 30 `services/box`, 3 `ContactStore`, 12 `ConnectionProvider` | map; lead re-opened 4 |
| Real `notifyListeners()` calls (the 80 above includes 17 comment mentions) | 63, of which 5 are dispose-guarded | map |
| How the 94 test files use the class | 73 build the real class, 10 take it from `BoxSendHarness`, 4 subclass it, 6 mention it in comments; no mock exists | map |
| `EncryptionService` (6,955 lines, 367 members) by concern | cryptography 50.0%, message storage 39.8% (2,765 lines, 140 members), lifecycle 10.2% | map |
| `EncryptionProvider` (4,592 lines, 322 members) by concern | cryptography 72.6%, message storage 10.7%, lifecycle 16.6% | map |

**Test reality (lead, 2026-12-15; tables in the research doc §4).**

| Measure | Value |
|---|---|
| Line coverage, whole suite: provider library / `services/box` / `ConnectionProvider` library | 90.3% / 96.7% / 88.6% |
| Hand-made mutants in the code the refactor moves | 18: 10 killed, 8 survived |
| Mutants on reset and stale-session state (`clearAll`, `onConnect`, the epoch guard) | 7: 6 survived |
| Kills that hang on a single test | 7 of 10 |
| The same 18 mutants after step 2.0 (PRs 2.0-2 to 2.0-5; `node scripts/messaging-mutants.mjs`) | 18 killed, 0 survive |
| All hand-made faults in the ledger after step 2.0 | 69: 67 killed, 2 recorded as not observable (R03, O05) |

Still to fill: members that only forward (33 per the surface map, unchecked); lines per module (once modules exist).

## 7. Mutant ledger for edited existing tests and fakes

One row per existing test or fake that a structural PR edits beyond imports (§2).

NEW tests carry their proof in `scripts/messaging-mutants.mjs` (PR 2.0-2): every hand-made fault is one exact text replacement with the test files that must go red under it, and one command applies it, runs those files and restores the code. A PR that adds tests or moves code runs it and pastes the table; a fault whose text no longer matches fails the run, so it is re-pointed in the PR that moved the code. State per PR (`node scripts/messaging-mutants.mjs --pr <id>`):
- PR 2.0-2: 21 faults on resets and the stale-session guard, 20 killed by `frontend/test/providers/messaging_shell_resets_test.dart`, among them five of the eight survivors of the Phase 0 sample (M04, M05, M11, M15, M17); 1 recorded as not observable (R03: sign-out clearing the in-flight set).
- PR 2.0-4: 19 faults on notifications (a `notifyListeners()` call removed on a flow's path, or a notification moved across the cache write next to it), all killed by `frontend/test/providers/messaging_shell_notifications_test.dart`.
- PR 2.0-3: 9 faults on order and concurrency (the send pump, a send across a reconnect, the per-sender read chain, journal → ack → read in the box inbox, a refused self-queue). 8 killed by `frontend/test/providers/messaging_shell_order_test.dart` and two new files in `frontend/test/services/box/`, among them the Phase 0 survivors M13 and M14; 1 recorded as not observable (O05: a second pump stands aside for the message the first one holds).
- PR 2.0-5: 12 faults on code no test ran before (the 4-second automatic retry, the device-list lookup of a read) and on the two suspected defects below (§10 rows 3 and 7), all killed by `frontend/test/providers/messaging_shell_unrun_test.dart` and `messaging_shell_suspected_defects_test.dart`, among them the last Phase 0 survivor, M09.
- Whole ledger on the tip of step 2.0: 69 faults, 67 killed, 2 recorded as not observable (R03, O05), 0 owed. All 18 of the Phase 0 sample are killed.
- F1 bug fix (baseline finding, 2026-12-16): 5 faults on the promotion of a kept send by a peer's receipt (F101-F105: no promotion, waiting send promoted, kept copy left, warm cache left red, running Retry promoted), killed by `frontend/test/providers/messaging_provider_box_receipts_test.dart`.
- PR 2.1-0 (release 1, prerequisites): 7 faults on the user id and the calm holds that moved into `AccountScope` and `CalmHolds` (P01-P07: a fresh connect keeps the holds, `clearAll` keeps them, a reconnect clears them, sign-in does not reach the account, two "still the same account?" re-checks dropped, a hold no longer closes the gate), all killed by the new `messaging_shell_holders_test.dart` (groups "a calm hold", "an account switch"; a new file, so the 2.0 shell test files stay byte-identical) and the existing box send and pump tests. P02 is seen through a new device life: `ConnectionProvider._startFreshDeviceLife` runs `clearAll` and keeps its user id, so the same account then only reconnects. R10, R11, F103 and P04-P06 were re-pointed at `_account.userId` in the same PR.
- PR 2.1-1 (release 1, `OpenChatTimeline`): 18 faults on the timeline's rules (T01-T18: a reset scope keeps unsaved rows or deleted ids, a reset call site swapped to the wrong scope (T17, T18, killed by the new shell test `messaging_shell_timeline_test.dart`, plan §2 rule 3), sign-out resets the open chat, leaving a chat keeps it open, a merge reuses the list, a cache aliases the live rows, a first-match write changes two rows, the own send keeps its optimistic row, an opened chat shows a deleted row, expiry keeps an emptied cache, promotion and patches skip a copy, the held-row search order), all killed by `frontend/test/services/messaging/timeline_test.dart` on the commit-2 tree (old fields behind the adapter) and on the head. 20 earlier faults whose text moved were re-pointed at the module or the new call sites (M11, M12, R02-R14, N01-N16, F104); R12 drops the open chat's cache through `dropCache`.
- PR 2.1-2 (release 1, `BoxLinkSlot`): 6 faults on the slot (B01-B04 on `BoxLinkHolder`: an attach keeps the old links, a reset drops the sibling clock or keeps the links, an attach naming no clock keeps the old one; B05, B06: `clearAll` or a fresh connect resets the slot), killed by `frontend/test/services/messaging/box_link_slot_test.dart` and the new shell test `messaging_shell_box_links_test.dart`, on the commit-2 tree (old fields behind the adapter) and on the head (B06, added by the review, on the head only).
- PR 2.1-3 (release 1, `FrameSender`): 31 faults (S01-S31) on the route (fails closed, coverage, relays, peer-only, the pause and its probes), the permit and seal (relay vouch, gate, session check, frame order, oversize), delivery (answers, throws, modes, gate) and the resets, plus the account view's dispose (S28, S29) and the shell's reset call sites (S26, S27).
  - Killed by the new `frontend/test/services/messaging/frame_sender_test.dart`, `account_scope_test.dart`, `messaging_shell_frame_sender_test.dart` and `messaging_provider_dispose_test.dart`, on the commit-2 tree (old code behind the adapter) and on the head. P06 and P07 were re-pointed at `AccountScope.isLive` and `FrameSender.permitFor`.
  - No existing test BODY was edited (the shared fakes moved into `test/support/box_send_fakes.dart`; helpers are wiring), so this PR has no ledger row.
- PR 2.2-1 (release 2, `SignalSender`): 29 faults (G01-G21, I01-I08) on the owed confirmations (the 2 s floor, each batch's own moment, concurrent flushes and the rerun, read-reported wires, the own-message ride-along, sibling copies, forgetting a friend, dispose), the read-report marks, typing and voice (throttle, switch, resends, a live answer moving the pause), the peer's indicator (notifications, expiries, the arrival clear, the disconnect quirk), the module's reset cells, the shell's three reset call sites (G16-G18) and the shell's listening to the module's notice (G21, added by the review).
  - Killed by the new `frontend/test/services/messaging/signal_sender_test.dart` and `messaging_shell_signals_test.dart`; I05 (a raise added where a message is shown) by the 2.0-4 notification test alone, I08 (the same fault) by the module test alone. On the commit-2 tree (old code behind the adapter): the first 27, 27/27; on the head: all. N02 and N03 were re-pointed at history's `messageShown` call (the design's `peerMessageArrived`, renamed by the review: it runs for every shown message); E05 still anchors in `send.dart` (the composer members are byte-identical).
  - No existing test BODY was edited (`MessagingShell.typing` and `inboundTyping` are helpers), so this PR has no ledger row. The review commit changed one line in a NEW module test's body (the call renamed with `messageShown`); its mutant I08 was run again and killed.
- PR 2.2-2 (release 2, `OwedFrameLadder` + `ActionSender`): 22 faults. L01-L10 on the ladder (the 30 s first wait, the 30 min last step, the 30-day give-up, the account switch, the devices still owed, a refusal keeping a device owed, one pass at a time, the stale timer after a sign-out, message vs action modes, the fresh-connect cell); A01-A08 on the action sender (supersede, a refusing sibling owed as a sibling, the copy's `to`, every peer paused with a live sibling, the guarded report, the stream across a sign-out, `peerOf`, the newest sends across a sign-out); the shell's call sites L11, R-OW, A09 and A10 (`clearAll`'s action reset deleted: an older edit in flight across it owes nothing; added by the review).
  - Killed by the new `frontend/test/services/messaging/owed_frame_ladder_test.dart`, `action_sender_test.dart` and `messaging_shell_owed_frames_test.dart`: the first 21 on the commit-2 tree (old code behind the adapter), all 22 on the head. U03 was re-pointed at `clearAll`'s ladder reset.
  - A08 is the review's correction of the design: "the newest sends not cleared on sign-out" is NOT equivalent (an older send in flight across `clearAll` would owe nothing), so it has its test.
  - No existing test BODY was edited (`MessagingShell.actionFailures` is a helper), so this PR has no ledger row.
- F5 bug fix (#365, 2026-12-19, E19m): 12 faults, all KILLED (record: `messaging-refactor-archive/f5/drive.md`).
  - F501, F502 on `BoxSession.deliverFriend` (an unanswered frame read as refused; no connection read as unanswered), killed by `test/services/box/box_session_test.dart`.
  - F503-F506 on `ActionSender.send` (the action undone again, standing only when every frame went unanswered, an unanswered device not owed), killed by `action_sender_test.dart` and, for F504, the new shell test `messaging_shell_unanswered_actions_test.dart`.
  - F507-F512 on the other readers of a send's outcome, each kept treating `unknown` as `failed` (the ladder, message fan-out, sibling `alive`, catch-up answer and request, the pause), killed by `owed_frame_ladder_test.dart`, `messaging_provider_box_send_test.dart`, `_box_alive_test.dart`, `_box_sync_test.dart` and `frame_sender_test.dart`. L06 re-pointed at the ladder's `takenOrFull` check.
  - No existing test BODY changed beyond whitespace (`dart format` rewrapped three bodies in `box_session_test.dart` and two in `_box_sync_test.dart`; `sendAnswer` became nullable, a file-level helper), so this fix has no ledger row.
- F5 follow-up (E19n, §2.1 item 28): 7 faults, all KILLED (record: `messaging-refactor-archive/f5b/drive.md`).
  - F521 (the session does not report a ready again, `box_session_test.dart`), F522 (the ready not wired, `connection_provider_box_test.dart`), F523 (the re-send does nothing, `messaging_provider_box_actions_test.dart`).
  - F525, F526 (the box file of a delete deleted when no friend device took it; kept when one did) and F528 (a frame only our sibling took read as the friend's), `messaging_provider_box_send_test.dart`; F527 (the same as F528), `action_sender_test.dart`.
  - F503-F505, A01, A04 re-pointed at `ActionDelivery`. A "the re-send looks up no device list" fault was dropped with its assertion: `refreshBoxDeviceLists` looks up nothing a connect already verified, so no fixture could tell them apart.
  - No existing test BODY was edited (the `pin()` helper of `action_sender_test.dart` now reads `.stands`; `_CountingMessaging` counts the re-send), so this fix has no ledger row.
- The delete-only undo (E19o, §2.1 item 30): 4 faults, all KILLED (record: `messaging-refactor-archive/f5c/drive.md`).
  - F531 (a delete no device answered stands again, `action_sender_test.dart`), F532 (the same seen through the shell, `messaging_shell_unanswered_actions_test.dart`), F533 (a delete only our sibling took undone too) and F534 (a failed delete still owes its frames), `action_sender_test.dart`.
  - F503 and F504 re-pointed at `|| unansweredStands`, F505 at `unansweredStands`'s `answers.contains(unknown)`; F504 now kills through the edit case only.
  - One existing test BODY edited, by the owner's behaviour change, not a move: the shell test "a delete for everyone no device answered…" asserted E19m (delete done, not reported, re-sent) and now asserts E19o. Its row below: the old text could not go red under F532, which IS the old behaviour; the new text was red on master (`fe0023cc`).
- Row 15 bug fix (#388): 1 fault, Z01 (the stale check in `_takeRelayed` deleted), KILLED by both new tests; M04 and M05 re-run, KILLED.
- Rows 16 and 17 bug fix (#389): 21 faults, Z02-Z22, each a check removed or an exit answered "finished", all KILLED by `messaging_provider_box_first_contact_test.dart` (25 new tests).
- PR 2.4-0 (#390, tests only, release-4 design §2 point 1): 35 faults, 34 KILLED, 1 recorded as not observable (RC27: a reconnect forgetting the pings played).
  - NC1-NC9, how the read chains nest: the inbox's one read at a time, a relay and a kept request behind the friend's running read, our own devices' deliveries in line, no friend read behind our own, the two self-deadlocks, the crossing noted before the first await. New `messaging_shell_read_chains_test.dart`; NC8 by a new test in `messaging_provider_box_first_contact_test.dart`; NC1 by `box_inbox_test.dart` and NC5 by `messaging_shell_order_test.dart` as they were.
  - RC01-RC31 (26 faults, the numbers have gaps), the receive side's cells of the reset lists and `dispose`. New `messaging_shell_read_resets_test.dart`; RC28 in the chains file; RC19 and RC26 in `messaging_provider_box_sync_test.dart`; RC21 by `messaging_provider_box_lists_test.dart` as it was. The app runs `clearAll` right before every fresh connect, so RC01-RC07 pin the entry point, not an effect a user can see today.
  - No test, because nothing outside the device changes: the seen marks cleared on a reconnect (the same mark is written again), `boxCatchUp.reset()` at dispose (the heartbeat's tick stops at the disposed account), `_incomingSound.dispose()` (frees the audio player), `_pingEffectConsumerDisposed` at dispose (stops a late animation callback from notifying a disposed object: a debug assert only).
- PR 2.4-1 (`DeviceLists` + `DeviceSeals`, release-4 design §3): 56 new faults, DL01-DL41 (DL10 is S14 now) and DS01-DS16, and 15 older ones re-pointed (U08-U10, E04, E08, E09, S14, R-Q4, RC01, RC02, RC16, RC17, RC21, RC24, RC31), with the reconnect anchor 15 more share. All 86 end as recorded: 85 KILLED, RC27 not observable. Drive and the check on the old code: `messaging-refactor-archive/pr-2.4-1/drive.md`.
  - New `test/services/messaging/device_lists_test.dart` (23 tests) and `device_seals_test.dart` (8), both without `MessagingProvider`; one shell test in `messaging_shell_device_lists_test.dart`. DL32 and DL33 (the shell does not listen to a notice) are killed by the receipts and the owed-frames tests as they were.
  - Seven rules no older test noticed (13 faults probed one at a time on commit 1): a friend's list that moved re-sends what is owed (DL24), a list the server owes is asked for (DL18), no session with this device itself (DL20), the permit's identity against the session's (DS07), the account-delete goodbye's journal exemption (DS06), `rl` on a handoff (DS16), one record per person for a frozen list (DL37, DL38).
- #380 bug fix (kept copies follow the chat purge, §10 row 13, #386): 9 faults, Y01-Y09, all KILLED (table in the PR body).
  - Y01 the drop call deleted at `_purgeConversationsLocally`; Y02 the drop takes every chat's kept copies; Y03 a purged row not marked deleted (a pump that read it first still sends it); Y04 a RAM-only waiting attachment left in the line; Y05 a send still running at the purge writes its kept copy when it fails later; Y06 the drop skips the warm cache; Y07 the drop skips the sends running now (a row held nowhere else); Y08 the shell's attachment send is not noted when its row is added (a GIF download or a byte read before `sendMedia`); Y09 a fresh connect forgets the sends running now (the proving fault of the ledger row below).
  - Killed by the new `frontend/test/providers/messaging_provider_box_chat_purge_test.dart` and the new group in `message_outbox_test.dart`. One existing test BODY was edited (the reset table names the new running-send record, as `stateForTest` promises every piece of state): the ledger row of 2026-12-21.
- PR 2.2-3 (release 2, `ProfileSync`, the sending half): 25 faults (record: `messaging-refactor-archive/pr-2.2-3/drive.md`).
  - Q01-Q19 on the module: the sent marks (a device that took the frame, a refusal, the reset), the pause (checked, noted), the 14-day give-up, the second pass of an announce and of a sync, the missing files looked for once, this device itself not told, quiet frames, the sibling and friend seals, the announce of a set, a removal and a refresh, a refresh that throws, the E2E and disposed guards.
  - R-Q1-R-Q3 on the shell's reset call sites (fresh connect, `clearAll`, none on a reconnect); R-Q4 (the module built with a frame sender of its own, so a pause the messages set is not seen) on the head only; Q20, Q21 (the review's): Q10 and Q12 through the shell's own seals, since the module test runs on test copies of them.
  - Killed by the new `frontend/test/services/messaging/profile_sync_test.dart` and `messaging_shell_profile_sync_test.dart`: the first 22 on the commit-2 tree (old code behind the adapter); on the head the whole ledger, 243 faults, 241 killed with R03 and O05 as recorded; Q20, Q21 on the review head. U04 and P01 were re-pointed at the fresh-connect reset call.
  - The design's Q10 ("no frame to this device itself") would survive (this device has no sibling address, so it was never sent one); it asserts the debt clears instead (release-2 review). No existing test BODY was edited (`MessagingShell.profilePhotos` and `syncOwnPhoto` are helpers), so this PR has no ledger row.
- PR 2.3-1 (release 3, `StoredRecords`): 10 faults, C01-C10 (record: `messaging-refactor-archive/pr-2.3-1/drive.md`).
  - C01-C06 the design's (the writer key, the sealed-for key, a peer's delivered tick, unusable rows, the label guard, a null wire); C07-C10 added (a sibling's copy names no writer, the countdown start, the 1-day stamp, the quote).
  - Killed by the new `frontend/test/services/messaging/stored_records_test.dart`: 10/10 on the commit-2 tree (old code behind the adapter) and 10/10 re-pointed at the module; M04, M05 and M07 re-run on the renamed sites, killed both times. No existing test BODY edited (4 files changed imports only).
  - Follow-up after the second two-axis review (tests only, branch `test/2.3-1-record-proof`): C11 (the account named as the writer; the test's account id now differs from the device id), C12-C13 (the link preview's address and the web thumbnail check), C14-C15 (the timer range's bounds): C01-C15 15/15 KILLED. No app code changed; two new tests; the existing writer test's ids changed in its own new file.
- PR 2.3-2 (release 3, `MessageOutbox`): 72 faults of its own (LR01-LR33 the reset table, generated from one list; K01-K29 the design's, D02 D03 D09, KR1-KR13 the shell's calls; K30 added by the post-merge review's tests-only #378, KILLED) and 37 older ids re-pointed at the module (record: `messaging-refactor-archive/pr-2.3-2/brief.md` §5 and `drive.md`).
  - Killed by the new `frontend/test/services/messaging/message_outbox_test.dart` and `messaging_shell_outbox_test.dart` and the older files they name: 72/72 on the commit-2 tree (old code behind the adapter) and 72/72 plus the 37 re-pointed on commit 3 `5b04e2ac`. R03 and O05, recorded as not observable since step 2.0, are killed now (the reset table's sign-out row; a pass held at its read). R03's kill comes from the reset table's dump of private state; a user still cannot see the in-flight set after sign-out (post-merge review, item 41). R11 retired: the module cannot write the account, and KR9 is the same fault.
  - No existing test BODY was edited (the module test's `build()` is this PR's own file; one import elsewhere), so this PR has no ledger row.
- PR 2.1-2 ledger rows: E01-E09 are the faults behind the rows below: commit 1 rewired how ten existing test BODIES hand the box to the provider (the old one-field writes became `boxLinks.wire(...)`, `test/support/box_links.dart`); setUp, builders and helpers are wiring and carry no row.

| Date | PR | Test or fake | Mutant (`file:line`, the change) | Red before the edit | Red after the edit |
|---|---|---|---|---|---|
| 2026-12-16 | 2.1-2 | `messaging_provider_box_first_contact_test.dart` "a request of ours that fails after the account's own crossing request made us friends…" | E01 `messaging_provider.first_contact.dart:219`, the `_boxPending` check of `_retireUnansweredRequest` removed | RED | RED |
| 2026-12-16 | 2.1-2 | same file, "a request of ours that fails while the crossing request is still being taken…" | E02 same file `:219`, `await _crossingsInFlight[userId]` removed | RED | RED |
| 2026-12-16 | 2.1-2 | same file, "declining a request whose record holds a queue of ours…" | E03 `messaging_provider.first_contact_accept.dart:250`, the retire condition negated | RED | RED |
| 2026-12-16 | 2.1-2 | same file, "declining a request that holds no queue of ours…" | E03 (as above) | RED | RED |
| 2026-12-16 | 2.1-2 | `messaging_provider_box_receipts_test.dart` "a friend one of whose live devices handed us no queue gets no typing…" | E04 `messaging_provider.box_friend_read.dart:556`, `boxFriendPending` answers false | RED | RED |
| 2026-12-16 | 2.1-2 | same test | E05 `messaging_provider.send.dart:533`, typing also emitted on the account socket | RED | RED |
| 2026-12-16 | 2.1-2 | same file, "a friend made over the box keeps typing off the account socket…" | E05 (as above) | RED | RED |
| 2026-12-16 | 2.1-2 | `messaging_provider_box_resend_test.dart` "the same after a restart between the accept and the handoff" | E06 `messaging_provider.box_resend.dart:46`, `sealedFor == null` negated | RED | RED |
| 2026-12-16 | 2.1-2 | `frontend/test/screens/privacy_safety_receipts_row_test.dart` "no row without a box session at all" | E07 `privacy_safety_screen.dart:245`, `?? false` → `?? true` | RED | RED |
| 2026-12-16 | 2.1-2 | `messaging_provider_box_lists_test.dart` "a box peer whose list the server answers but that never verifies…" | E08 `messaging_provider.dart` `_markBoxListsReady`, the on-box condition negated | RED | RED |
| 2026-12-16 | 2.1-2 | same file, "a pre-box friend this install holds no list for…" | E09 `messaging_provider.box_send.dart` `_prebuildBoxSessions`, `ensureSession` removed | RED | RED |
| 2026-12-19 | F5c | `messaging_shell_unanswered_actions_test.dart` "a delete for everyone no device answered is not done here, is reported, and is not sent again (E19o)" (was "…completes here, is not reported, and goes again to every device") | F532 `action_sender.dart:189`, the delete exception (`type != E2eEnvelope.typeDelete &&`) removed | n/a: the old text pinned the behaviour F532 restores | RED |
| 2026-12-21 | #380 (#386) | `message_outbox_test.dart` "a reset forgets what its kind names, and nothing else" (the `filled` table gains `'running'`; the sign-out cell excludes it, as `'inFlight'`) | Y09 `message_outbox.dart`, `reset(freshConnect)`, `_runningSendChat.clear()` added | n/a: the record is new in this PR | RED |

## 8. Release log

| Version | Date | Sub-phase | PRs | Driven on | Rollback |
|---|---|---|---|---|---|
| 0.2.129 (web only; owner GO, items 23-24) | 2026-12-17 | Release 1 (step 2.1) | #356, #357, #359, #360, plus the bug fixes #355 (F1/F2) and #361 (F3) (all after prod `39e4116c`) | Staging: web (headless Chromium), Samsung debug, `umbra_drive` debug; upgrade drive from 0.2.128 on web and the emulator. Record: `messaging-refactor-archive/release-1/drive.md` | Redeploy web 0.2.128 from `39e4116c` (`deploy-web.ps1` on that commit). No down script: no backend, schema, wire or persisted-format change. A row the F1 fix promoted is an ordinary sent record and stays readable; a send F3 kept uses the existing `boxunsent` key, which 0.2.128 reads. F1, F2 and F3 come back |
| 0.2.131 (web; owner GO, item 32. APK 20131 published the same day after the Xiaomi smoke, item 9) | 2026-12-20 | Release 2 (step 2.2) | #363, #364, #370, plus the bug fixes #366 (F5, E19m), #367 (E19n), #369 (E19o) (all after prod `74eb874a`) | Staging: web (headless Chromium; a second web origin as B), `umbra_drive` debug; upgrade drive from 0.2.130 on web and the emulator; the Samsung after the release. Prod: the APK on the Xiaomi over 0.2.120. Record: `messaging-refactor-archive/release-2/drive.md` | Redeploy web 0.2.130 from `74eb874a` (`deploy-web.ps1` on that commit). No down script: no backend, schema, wire or persisted-format change (`BoxSendOutcome.unknown` and `ActionDelivery` live in memory only). F5 and its residuals come back. APK: put back `~/fireplace/.env.bak.pre-apk-0.2.131` and `./deploy-backend.sh` (stops the update prompt; a phone on 0.2.131 keeps it) |
| 0.2.133 (web; owner GO, item 44. The APK waits for the Xiaomi, owner's word asked again then) | 2026-12-21 | Release 3 (step 2.3) | #374, #377, plus the tests-only #375 and #378 (all after prod `b902ad52`) | Staging: the Samsung debug first, then `umbra_drive` debug and web (omp's Chromium); rollback (old over new) and upgrade drive on the Samsung, the emulator and a web origin; the calm hold and the unfriend on new and old build. Record: `messaging-refactor-archive/release-3/drive.md` | Redeploy web 0.2.132 from `b902ad52` (`deploy-web.ps1` on that commit). No down script: no backend, schema, wire or persisted-format change (the release-3 Spec review: every persisted literal and both payload maps byte-identical); the old build over the new one was driven on the Samsung and the emulator and lost nothing |
| 0.2.134 (web; owner GO, item 46) | 2026-12-21 | Bug fixes after release 3 | #379 (reset re-enrol after `socketReady`, B2's invite), #386 (#380: a purged chat takes its kept unsent copies), #385 (#384: a pending DAK the verified own list names is promoted) | Staging web: each PR on its own bundle (`release-3/drive.md`; PR comments), then the release bundle `rel134-e96caa5a` upgraded in place over the #386 bundle: text both ways, an offline send flushed once, media. No phone (both busy, owner) | Redeploy web 0.2.133 from `aa7ea326`. No down script: no backend, schema, wire or persisted-format change. #380, #384 and B2's invite bug come back |

## 9. Questions for the owner: ANSWERED on 2026-12-15 (§2.1); kept for the evidence they cite

- **Scope of "the encryption layer is untouched".** (Answered again on 2026-12-22, item 55: the storage half moves out after release 5.) `encryption_service.dart` (7,254 lines, one class) and `encryption_provider.dart` also hold message STORAGE that is not cryptography: the unsent-message store (`saveBoxUnsent`, `encryption_service.dart:5841`), owed receipts, tombstones, seen marks, saved plaintext records. Phase 4 (reliability) changes exactly that storage. Options: keep the rule as written, or narrow it to the cryptography so the storage half can be extracted later under the same three-step rule.
  - Measured in session 1 (map, not re-opened by the lead): 39.8% of `EncryptionService` is message storage (2,765 lines, 140 members). No storage member names a type of the vendored Signal library. Signal keys and message rows already use different stores. 15 couplings join the two halves; one sits inside the per-session lock (`decrypt` reads and writes the replay row around the ratchet step, `encryption_service.dart:3535-3562`).
  - The messaging library makes 262 calls into `EncryptionProvider`; 60 of its members are called by the messaging library only.
- **Phase 4 against earlier decisions.** Decision 104 (2026-10-17) rejected a persisted outbox with automatic resend; decisions 19, 25, 58 say no automatic resend; decision 156 allows one narrow automatic re-send; decisions 167, 168 keep the silent drop at the box. Every reliability change of phase 4 is therefore an owner question, asked with evidence.
- **The lock list** (§5): does it cover `backend/src/box/**`?
- **APK cadence.** Phones stay on the published APK while publishing is parked, so they would get all phases in one jump.

## 10. Defect candidates found by the reading (not fixed, none driven on a device)

The lock (§5) allows bug fixes as behavioural PRs. None of these is fixed except rows 8 and 9 (the F5 PR and its follow-up), row 13 (#386, live in web 0.2.134), row 15 (#388) and rows 16 and 17 (#389); each needs a failing test and a device drive first. "Lead" = the lead read the code lines; "map" = a helper agent's finding only.

| # | Candidate | Where | Checked by |
|---|---|---|---|
| 1 | Android: the catch-up stamp `e2e_<uid>_boxsync_v1` is written to SharedPreferences, and the content store moves every `e2e_` key out of SharedPreferences at open. After a cold start the app may never ask a sibling for what it missed | `frontend/lib/services/box/box_catch_up.dart:354-385`; `frontend/lib/services/encryption/native_content_store.dart` (seed and drain) | lead and a map, independently; timing not traced |
| 2 | `ConversationsScreen` removes a listener it never adds, so the "sibling silent" line cannot update while the screen is open | `frontend/lib/screens/conversations_screen.dart:224,362` | lead (the missing `addListener`); the visible effect: map |
| 3 | A text WITH A LINK is kept on disk only after the link-preview network calls; killed in that window, the text is lost | `frontend/lib/services/messaging/message_outbox.dart:1060` (the keep) then `:1112` (the preview); before PR 2.3-2 `messaging_provider.send.dart:827-838` then `:879` | lead (the order); pinned as it is today by a unit test (PR 2.0-5: no kept copy exists while the preview call is in flight); the loss on a device: inference |
| 4 | A friend's inbound queue that the box refuses on resubscribe is not replaced: the lost-queue listener handles the request queue and the self-queue only | `frontend/lib/services/box/box_session_queues.dart:85-89` | lead (the listener); "no other path replaces it": map |
| 5 | "Delete for everyone" acked by the box, app killed before the local tombstone: the friend deleted it, this device keeps it | outbound flow map | map |
| 6 | A frame whose record is already stored is finished at once, skipping the delivered receipt and the unread count | `frontend/lib/providers/messaging/messaging_provider.box.dart:140` | lead (the early return); the consequence: inference |
| 7 | A same-user reconnect clears the duplicate-send latch while a send may still be running; a retry in that window could seal the message a second time (the receiver drops the repeat, but each seal moves the ratchet). No test notices if the line is removed (mutant M09) | `frontend/lib/providers/messaging_provider.dart:1103` | lead (the line). PR 2.0-5 pins it in a unit test: a send still before its box write, the chat left and opened again (the row comes back red), a reconnect, a Retry tap: TWO seals and two frames under one wire id; with the latch kept (M09) the Retry is refused. Not driven on a device |
| 8 | F5 (driven 2026-12-19, PR 2.2-2 drive): a box ACTION reported failed while offline (revert + snackbar within the 15 s answer timeout) can still be delivered when the network returns, so sender and peer disagree (a pin shown on the peer, reverted on the sender). F1's mechanism (the browser flushes the held websocket frame); F1's repair covers messages only | the action wrappers in `messaging_provider.box_actions.dart`; the 15 s answer in `services/box` | driven on web: master `03e76b24` 1 of 2 runs, `pr222` 1 of 1 (`messaging-refactor-archive/pr-2.2-2/drive.md`); issue #365; owner: fix before release 2 goes live (§2.1 item 26). FIXED by the F5 PR (E19m, §2.1 item 27): mutants F501-F512, §7 |
| 9 | Pre-existing E19l gap (found by the F5 spec review, 2026-12-19): owed action and message frames are re-sent at once only by `refreshBoxDeviceLists` (account `socketReady`, E2E ready, a late contact store), never when the BOX socket comes back on its own; then they wait for the ladder's next step (30 s, 2, 10, 30 min). F5 routes every all-unanswered action through this ladder | `OwedFrameLadder.retryNow` callers (`messaging_provider.dart` `refreshBoxDeviceLists`); `box_session_connection.dart` states listener | lead (the call sites). FIXED by the F5 follow-up (E19n, §2.1 item 28, `8db61eff`): mutants F521-F523 |
| 10 | The RAM-only retry (decision 19; residual of rows 8 and 9): an owed pin, edit, reaction or delete whose frame never reached the server is lost when the app closes before the box reconnects; the sender shows it done, the friend never gets it. A delete-for-everyone cannot be repeated (the message is gone on the sender) | `OwedFrameLadder` (`services/messaging/owed_frames.dart`), RAM only | lead (the code); NOT driven. Issue #368, for the reliability phase (§2.1 item 29). The all-unanswered delete no longer stands (E19o, §2.1 item 30); a delete only our sibling took (E19l) still can leave the friend's copy |
| 11 | Web (#329, pre-existing before 0.2.117): a killed or crashed browser loses the last seconds of localStorage writes (Chrome writes them to disk in batches). Read marks and cleared chats come back, sent rows turn red again, an acknowledged message is gone, and the rolled-back Signal session cannot read the friend's next messages (`DECRYPT_BAD_MAC`). A normal close or a reload is not affected | web storage: `frontend/lib/services/encryption/**` (`signal_stores.dart`, `sealed_web_content_kv.dart`), `encryption_service.dart`: the encryption layer; this fix waits for the phase 4 gate (§2.1 items 36, 37, 55) | driven: 2026-12-01 (issue body), 2026-12-20 Signal-session evidence (`messaging-refactor-archive/release-2/drive.md`). Phase 4: a design first (where web keeps keys and sessions, or no relay ack before a durable write), owner question at the gate; the lead's call, 2026-12-20 |
| 12 | The in-flight window (release-3 gate, 2026-12-20): a chat opened while the pump writes off a sent row's `q` flag can show a message a peer device took as waiting, and offer it to the pump again (mechanism below) | `services/messaging/message_outbox.dart:1582-1584` and `:2104-2121`, the restore's read at `:2648-2676` (before PR 2.3-2: `box_send.dart:320-322`; `box_pump.dart:289-302`; `box_local_rows.dart:212-224`) | two designers and the code reviewer (line order); effect [INFERENCE], NOT driven. PR 2.3-2 pins it unchanged (design §4); a fix needs the owner's word |
| 13 | **FIXED by #386 (live in web 0.2.134, driven on staging web, not on a phone; leftover: the drop is not part of the crash-safe purge backlog, which is the frozen encryption layer, so a kill mid-purge can leave a copy).** Kept copies survive unfriend, block, goodbye and "clear this chat" (#380, DRIVEN 2026-12-21 in the release-3 drive, same on `b902ad52`): an unfriend during a calm hold left the discarded waiting row's kept copy, and the re-created chat showed it as a red row with "Ponów" | `_endWaitingOfFriend` (`services/messaging/message_outbox.dart:2317-2360`) only clears `q`/`qa`; the chat purge deletes plaintext records by chat id, never `e2e_<uid>_boxunsent_v1_*` (`encryption_service.dart:5835`); `_unsentRow` restores it | driven on web (new and old build); cause read by a helper (`messaging-refactor-archive/release-3/drive.md`) |
| 14 | Unfriend during a calm hold leaves a half-friendship (#381, DRIVEN 2026-12-21, same on `b902ad52`): the goodbye cannot pass the closed gate, the friend keeps A, its messages vanish, A's re-invite is refused silently, and the friend's next handoff re-friends A without an accept | `messaging_provider.first_contact_end.dart:35-55`, `first_contact_receive.dart:43-52`, `first_contact_accept.dart:272-291` | driven on web (new and old build); the exact re-friend frame [INFERENCE] |
| 15 | **FIXED by #388 (mutant Z01; driven on staging web, not on a phone).** A relayed message read across an account switch was stored and shown under the account signed in now, and answered "finished": the friend's part, queued inside the own-account read, took the epoch of the moment. `_takeRelayed` now refuses a stale read before it looks up the friend or queues | `messaging_provider.box_relay.dart:207`; the epoch is taken in `messaging_provider.dart:728` | lead: failing tests first, then the drive (2026-12-22), both in `messaging-refactor-archive/release-4-gate/repro-row15.md` |
| 16 | **FIXED by #389 (`a49a8b12`, mutants Z02-Z14, Z20-Z22): merged, unit-tested, the instant itself NOT driven, not released.** A sibling's copy of an accept, a request or a decline, still being read across an account switch, writes under the account signed in now: account 1's contact becomes its friend or its request, its own pending request is dropped, and the contact's key is pinned there (`adoptServedAccount` takes its epoch at the call). `_takeFirstContactCopy` took the current link and account after the outer decrypt, with no epoch check there or after its later awaits. Other unguarded effects of a stale read: `docs/architecture/messaging.md` §4 | `messaging_provider.first_contact_receive.dart:167-169`, writes at `:225` and `:234` | review of #388 (2026-12-22); failing tests first. Evidence, choices, drive: `messaging-refactor-archive/release-4-gate/repro-row16-17.md`. Owner item 49 |
| 17 | **FIXED by #389 (`a49a8b12`, mutants Z15-Z19): merged, unit-tested, the instant itself NOT driven, not released.** A goodbye still being read across an account switch ended the NEW account's friendship with the same person: its queue and record were deleted and the chat's history was removed from the device, which cannot be undone. A second gap: the network await before the chat is removed | `messaging_provider.first_contact_end.dart:62-78` | release-4 gate review; failing tests first; both gaps closed. Evidence as row 16. Owner item 53 |
| 18 | `adoptServedAccount` pins the served key before its own account check: a switch landing in its anchor read leaves account 1's contact pinned under the new account, although the call then throws. Beside it, by reading: a switch inside the decrypt itself saves the text under the new account or nowhere (`_saveRawDecryptedContent` takes the user id after the ratchet moved), so that frame can be lost | `encryption_provider.dart` `adoptServedAccount` (`stageAccountAnchor` above the `epoch != _initEpoch` check): the frozen encryption layer | **reproduced** by a throwaway unit probe (2026-12-22), not driven. Phase-4 gate |
| 19 | `_announceHeld` asks the guard once, then awaits `claimHeldAnnouncement`: a switch during its disk write shows the card and marks a chat unread for the new account (no message content) | `messaging_provider.box.dart:577-597` | release-4 gate, by reading only |
| 20 | `_befriendOnHandoff` takes the current link after the decrypt; a crossed request (`_finishCrossedRequest`) befriends with no check after its decrypt; a person's own accept has no read zone, so no epoch check can see a switch there | `messaging_provider.first_contact_accept.dart`, `first_contact_receive.dart` | release-4 gate review and the #389 review, by reading only. For step 2.5 |
| 21 | A person's own unfriend, then a sign-out while the goodbyes are being sent: the box session stops at its disposed check and the history is not purged, so the friend was told goodbye but the record and the chat stay here. If another account signed in, `_afterBoxFriendshipEnded` also clears its calm hold for the same person | `messaging_provider.first_contact_end.dart` (`_endOverBox`), `box_session.dart` `endBoxFriendship` | overseer, by reading only, on master today. With row 20, step 2.5 |
| 22 | A box session that outlives its store: `ensureInbound` and `rotateInbound` write the queue they made to whatever account the store holds after the network step; the friend handoff pass and `rekeyFriend` have the same shape. One cause with rows 19 to 21: it deserves one cure, not a check per method | `services/box/queue_keys.dart`, `box_friend_handoff.dart`, `box_session.dart` | #389 review and the overseer, by reading only |

Row 12's mechanism: `_sendOverBox`'s `finally` frees `_boxInFlight` while the pump still awaits `setBoxUnsentWaiting(waiting: false)`. For a send whose stored record is unproven, the kept copy still says `q` and is not in flight, so `_unsentRow` restores it failed AND waiting. The peer drops a repeat by wire id, but each seal still moves the ratchet.

Row 11's design study is `docs/research/2026-12-web-storage-durability.md` (proper fix: the web encryption keyspace in IndexedDB, writes resolving on `complete`; no proper fix outside the frozen layer). The owner kept it for the phase-4 gate (§2.1 items 36, 37).

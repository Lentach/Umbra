# Messaging refactor: lead handbook

**Written:** 2026-12-16, at the end of step 2.0, by the lead who ran Phases 0 and 1 and step 2.0. **For:** a lead who starts with no memory of them. It holds what the other program files do not say: where each piece of knowledge is, how the work is run, why the tools are built as they are, and what the tests rest on. Code wins over this file; the program doc and the plan win on rules. Update it at the end of every step.

## 0. Reading check (every session start)

Answer these from the files before any work on the program, each with the file that says it. The answers are not given here, on purpose. A question you cannot answer from the files means: read more first. If it still is not written down anywhere, fix the doc. Keep the questions current: a session that changes one of these rules updates its question.

1. Which paths are locked, and what kind of change may land in them?
2. What are the three commits of a structural PR (and of a state-only one, owner Q4), what does the review commit after them hold, and which four lists does every PR carry?
3. Which numbers must CI see EQUAL to the baseline, and how is one changed on purpose?
4. How do you prove a new test catches a bug, and what does a fault marked `survives` mean?
5. What may a shell test never name, and why must the adapter forward without `async`?
6. Which file is the device oracle, how is a release compared with it, and which surfaces did it not cover?
7. How is "frame delivered, answer lost" produced on demand, and where is the scripted drive setup?
8. What is next, in order, and what may never reach master without the owner?

## 1. Where the knowledge is

| Need | Read |
|---|---|
| The rules, the owner's decisions, the numbers, the defect candidates | `2026-12-15-messaging-refactor-program.md` (§2, §2.1, §3, §6, §7, §10) |
| What is built next, PR by PR, with its cost in tests and its mutants | `2026-12-15-messaging-refactor-plan.md` (§2 rule 7, §3, §4, appendix) |
| How the code works today, with `file:line`; the device script | `docs/architecture/messaging.md` (§10 is the script) |
| The five claims, coverage, outside patterns | `2026-12-15-messaging-refactor-research.md` |
| Raw research: 11 code maps, 9 designs, 2 reviews, helper notes | `messaging-refactor-archive/` (start with its `README.md`: the trust table) |
| What each session did and verified | `.cursor/session-summaries/2026-12-15-messaging-refactor-phase0-s1.md`, `2026-12-16-messaging-refactor-step-2.0.md`, `2026-12-16-messaging-baseline-0.2.128.md`, `2026-12-16-baseline-f1-f2-fix.md`, `2026-12-16-knowledge-handoff.md`, `2026-12-16-release1-pr-2.1-0.md`, `2026-12-16-release1-pr-2.1-1.md`, `2026-12-17-release1-pr-2.1-2.md`, `2026-12-17-release1-pr-2.1-3.md`, `2026-12-17-release1-review-0.2.129.md` |
| Standing warnings | `docs/agents/traps.md`: groups Tests, E2E, Android / push, Deploy / CI, Agent tooling |
| The lead's scratch notes and the scripts' outputs (about 5 MB) | gitignored `.planning/messaging-refactor/` in the main checkout; `lead-notes.md` there |
| The full conversation of the sessions so far | OMP (every session up to 2026-12-21, and the 2026-12-22 one): `session://` (lists past sessions of this project), `history://<agent>` for a helper. Claude Code (from 2026-12-21): `~/.claude/projects/<the checkout path with dashes>/<session id>.jsonl`, helpers under `<session id>/subagents/` |

Before a module is cut, read its rows in the archive: `locks.md` (which guards and serial chains it crosses), `fields.md` (who writes and reads each field), `notify.md` and `tools/pr-2.0-4-notes.md` (where a notification sits relative to a cache write). Re-open every cited line in the code first: the maps were made at master `20abf630`.

## 2. How a step is run

- **One worktree per PR**, `../fireplace-msg-<step>`, branch `test/…` or `refactor/…`. In a worktree the read, edit and write tools need ABSOLUTE paths. `flutter.bat` and `dart.bat` from Git Bash. Commit there with `git add -- <paths>` and `git commit -F -`. In the MAIN checkout: under OMP the eval `commit` namespace; in Claude Code the same two commands as in a worktree.
- **Three commits per structural PR** (program doc §2): interface over the old code, tests red under recorded mutants, the move. Then the PR's four lists (plan §3): members deleted or created, existing tests edited, mutants, dependencies still reaching the shell.
- **Mutants.** `node scripts/messaging-mutants.mjs --pr <id>` and paste the table into the PR. A fault whose text moved fails "NOT APPLIED": re-point it in the same PR. Nothing else may run in that worktree meanwhile (it edits `frontend/lib` in place).
- **Numbers.** A field or public member changes: list it in `scripts/messaging-fields.json`, run `node scripts/messaging-metrics.mjs --update`, commit the baseline. The diff of the baseline IS the verified metric change of the PR.
- **CI costs minutes** (free plan, 2,000 a month, spent once already: header of `.github/workflows/ci.yml`). A run is about 7 minutes of wall time and 10 jobs. Push a branch when it is finished, not as you go. A commit that touches only `docs/**` or `.cursor/**` starts no CI. A newer push cancels the run of the older one on the same ref.
- **Stacked PRs.** Before a base branch is deleted, retarget every PR stacked on it. After a squash-merge, rebase the next branch with `--onto origin/master <old base tip>` and compare trees with the head CI passed (two traps, Deploy / CI group).
- **Helper agents.** One worktree each. The brief follows the template in program doc §2.1 (drift check, code excerpts, commands with expected results, scope, STOP conditions, done criteria). Have it save verified `file:line` facts as notes. Then the lead reads every line and re-runs every test and mutant: in step 2.0 the helpers' tests named `MessagingProvider` directly and had to be moved onto `MessagingEntryPoints`.
  - **Model.** Every helper runs on a model the lead picks for the task, at high effort, never on an agent type's default (owner, program §2.1 item 42).
  - OMP: write `task:high` to `agent://<Name>/model` at spawn AND again after its first file write. It often does not take (2026-12-19, 2026-12-22), and every `reviewer` agent, configured as high, ran at medium on 2026-12-22, whatever was written to `/effort` or `/model` (omp 19.8.9): read the model AND the effort in every result header, and tell the owner.
  - Claude Code: pass the model and the effort on the Agent call, or use an agent of `.claude/agents/` that pins them (`reviewer`: Opus high; `fp-verify`: Sonnet, the gates only). The helper's first line states its model.
- **A state-only module (owner Q4, plan §6) has no old function to forward to:** commit 1 adds the interface AND an adapter part over the OLD fields AND switches every call site; commit 2 tests the interface through a `@visibleForTesting` getter on the provider; commit 3 moves the fields into the module (the adapter's code verbatim on its own fields), deletes the adapter and the getter, and changes only the test's import and `setUp`. PR 2.1-1 is the worked example: its four commits are listed on PR #357 (squashed on master as `5c455c95`).
- **Every module also needs a SHELL test of its reset table** (plan §2 rule 3): `clearAll` and a fresh connect leave it exactly as its table says, plus a mutant that swaps the scope at the call site. #357 forgot it until review (`messaging_shell_timeline_test.dart`, T17/T18).
- **A reset row with two cells needs a shell test that sees each cell, and a mutant that DELETES the call, not only one that swaps it:** in 2.2-2 a swap to `dispose` was killed through the closed stream, but deleting `_actions.reset(signOut)` survived until review added an in-flight edit across `clearAll` (A10).
- **Before a ledger run, check every fault still applies once:** a fault whose anchor text moved fails NOT APPLIED only when the run reaches it, minutes later. `node scripts/messaging-mutants.mjs --check` counts every one in a second and runs nothing.
- **The ledger edits `frontend/lib` in place and refuses an uncommitted file:** commit first, then run; build the drive in a second detached worktree (`git worktree add --detach ../fireplace-msg-<step>-build <sha>`); reviewers read through `git show`, never the working tree.
- **Before asking for a merge, run the code-review skill (Standards + Spec, Opus `reviewer` agents: built into OMP; in Claude Code `.claude/agents/reviewer.md`, named as the agent type on both calls) and fix its findings in a fourth commit;** #356, #357 and #359 each had a hard finding the builder missed.
- **Ask the Spec reviewer for a function-by-function comparison with the old line ranges** (order of calls and awaits, every early return, null modes, what each CALLER did with the answer), as a table. In #391 that found the one behaviour slip, which the lead, the tests and the overseer had all passed: a bool became a verdict, and what the callers did after a `false` was lost on one path.
- **Before writing tests, probe the faults against the OLDER tests** (one fault at a time on commit 1, a detached worktree, about a minute each): it shows which rules nobody watches. Seven of 13 in #391. Then run the final test bodies once on commit 2's tree: they must be green on the old code.
- **An existing test edited inside a `test(...)` / `testWidgets(...)` body needs a ledger row** (program §2, §7), an inline `MessagingProvider()` build there included; `setUp`, builders and helpers are wiring. #359 first missed two such bodies. The "before" run needs the master test text to COMPILE: run it on the commit-2 tree, where the old fields still exist (recipe and rows: program §7, `messaging-refactor-archive/pr-2.1-2/drive.md`).
- **A module set from outside (PR 2.1-2) follows the same layering as a state-only one:** commit 1 = interface + adapter over the old fields + every call site, the tests' wiring included.
- **A function module (PR 2.1-3, `FrameSender`) is the program's three steps as written:** commit 1 = the interface in `services/messaging/` + an adapter part that calls the old private functions (non-`async`) + every call site; commit 2 = module tests through a `@visibleForTesting` getter, with setUp-level closures (`listsReady`, `holdCalmly`) so commit 3 changes only setUp; commit 3 = the real class, ports, adapter deleted. #360's five commits are the worked example (squashed on master as `525638a5`).
- **Run the commit-2 ledger in a second detached worktree** (`git worktree add --detach ../fireplace-msg-<step>-c2 <commit-2 sha>`) and build commit 3 in the main one meanwhile: the ledger is minutes of Flutter time, the move is hours of editing.
- **A test that passes with its own fault on is deleted, not kept:** 2.1-3's first "a kick after dispose sends nothing" stayed green under S29, because a disposed `ChangeNotifier` throws in debug and the pump caught it before any frame went out. It was replaced by a direct `isDisposed` test. Read every killed-by list: a fault "killed" by only ONE of the files it names means the other file proves nothing for it.
- **A port is the ONE holder of what it wraps:** 2.1-3 first kept `_encryptionProvider` beside an `EncryptionSignalPort` holding the same provider; the review counted that as a hidden wiring field. The shell now reads the provider through a private getter on the port.
- **Module-test fakes come from a support file that never imports the provider** (`test/support/box_send_fakes.dart`, program §3.1); `box_send_harness.dart` re-exports it so no existing test changes.
- **`dart format <directory>` reformats files you never touched** (it rewrote `timeline.dart` in 2.1-3): format the files you edited, or `git checkout --` the strays.
- **Docs.** Every owner decision goes into program doc §2.1 the same day. No doc line over about 700 characters (the read tool cuts at 768). `gh --body-file` cannot read `/tmp`: use a path under the repo.
- **Claude Code (since 2026-12-21; findings: `.cursor/session-summaries/2026-12-21-claude-code-tooling.md`).**
  - Path rules (`.claude/rules/`) and the tier files load from the directory the session was started in. For work in a PR worktree, start `claude` inside that worktree, or name the tier file and the area docs by absolute path in every brief.
  - The Agent tool's own worktree isolation cuts a new branch from the default branch, not from the PR branch: make worktrees with `git worktree add` as above.
  - A shell command in the foreground ends at 10 minutes. Run the mutant ledger, a full `flutter test` and a long wait as a background command that writes a log, and read the log when it ends.
  - A background job started by a helper ends when the helper answers: servers, Chrome and the emulator are started by the lead.
  - Web drives: `messaging-refactor-archive/drive-kit.md` §3a (§3 is OMP only).
- **Session end:** skill `umbra-session-end`; then copy changed working files into `messaging-refactor-archive/` and update this handbook.

## 3. Why the tools are built this way

- **M counts module references (PR 2.1-0).** A field whose type is a class of `frontend/lib/services/messaging/` and that is `final` is listed under `modules` in `scripts/messaging-fields.json`; it is in neither S nor W, as plan §4 defines them. The script checks the type, the `final` and that it is not `static`, so a `Map` or a swappable or shared field cannot be listed there. What a module holds inside is not checked: a bag of fields is the reviewer's to catch. Owner 2026-12-16 (plan §4): a new M reference must come with the logic that uses its data; a bare wrapper does not earn the S or W drop.
- **CI wants S, W, M, P EQUAL to the baseline, not "no higher".** Every PR that changes one commits the new baseline, so a reviewer sees the change as a diff. L (lines) is printed, not gated.
- **`libraryVars` is gated too** (top-level variables that are not `const`; 1 today, `_boxReadEpochKey`). Without it S could fall by moving a field out of the class to the top of the file.
- **State, wiring or module is decided by a committed list**, `scripts/messaging-fields.json` (66 state, 10 wiring, 7 modules after PR 2.1-3), not by a guess in the script. A new field fails CI until it is listed.
- **Direction check** (`scripts/verify-messaging-direction.mjs`): nothing under `frontend/lib/services/messaging/` is a `part of`, or imports `messaging_provider.dart` or its parts, even through other files; `services/box` imports nothing from `providers/` except `box_client.dart -> chat_reconnect_manager.dart`. PR 2.1-0 created the directory (the holders and the shared types); it is locked with the rest (program doc §5).
- **The mutant ledger is a command, not a CI job**: a full run is minutes of Flutter time. A fault with `survives` is one a run proved no entry point can see; it must still survive (a kill means the note is stale). Ids: M01 to M18 the Phase 0 sample, R resets, N notifications, O order, U code that was never run, F the F1 fix, P the prerequisites of PR 2.1-0, T the timeline rules of PR 2.1-1 (module tests in `test/services/messaging/timeline_test.dart`), B the box slot of PR 2.1-2, E the behaviour behind an existing test whose body a PR edited (program §7 rows), X the four reset call sites the release-2 review found unguarded (tests-only PR after release 2, `messaging_shell_reset_calls_test.dart`), C the stored records of PR 2.3-1 (`test/services/messaging/stored_records_test.dart`).
  - Later ids: Y the chat purge (#386), Z rows 15 to 17 (#388, #389), NC and RC the tests-only PR before 2.4 (#390), DL and DS the device modules of PR 2.4-1, CR the chat rows of PR 2.4-2. `--list` prints them all with their PR. An unknown option, an id used twice and a choice that matches nothing are refused.

## 4. What the shell tests rest on

- `frontend/test/support/messaging_shell.dart` is the ONE place that builds and wires the provider. Tests get `shell.messaging`, typed `MessagingEntryPoints` (plan §2 rule 7), and never name `MessagingProvider`: the compiler holds them to the fixed entry points. When wiring changes in phase 2 or 3, the helper changes and the tests stay byte-identical.
- The adapter behind `MessagingEntryPoints` forwards WITHOUT `async`. An `async` forwarder adds one turn of the event loop and changes what the order tests see.
- `MessagingShell.signIn` copies `ConnectionProvider.connect`: `clearAll`, `onConnect(false)`, `setCurrentUserId`, `setToken`, box wired; it also re-opens the record store, because records are per account. `signOut` = `clearAll` + box unwired. `reconnect` = `onConnect(true)`. If `ConnectionProvider` changes that order, the helper must follow.
- Facts found while writing them (each is pinned by a test):
  - after a reconnect a retry fails "device list not looked up this connect" until the device lists are refreshed (the shell's `refreshDeviceLists()`);
  - the 4-second automatic retry after a timeout has one slot and no cap;
  - with the receipts switch off (the default) an inbound message to the open chat notifies twice: the second is the local read mark;
  - a chat's RAM cache entry is created only when `getMessages` runs while that chat's rows are loaded;
  - a second send pump cannot be seen from outside (fault O05); sign-out clearing the in-flight set cannot either (R03);
  - an ordinary message envelope has `type == E2eEnvelope.typeMessage` (`'msg'`).
- Line-level detail per flow: `messaging-refactor-archive/tools/pr-2.0-{3,4,5}-notes.md`.
- Two tests pin SUSPECTED DEFECTS as the code behaves today (`messaging_shell_suspected_defects_test.dart`, candidates 3 and 7 of program doc §10). They are outside the byte-identical set: the PR that fixes a defect changes its test.

## 5. Devices

- Rules and recipes are in `docs/agents/traps.md`, group "Android / push" (the Samsung and its PIN rule, the Xiaomi, the AVD `umbra_drive`, debug over release). Read the whole group before a drive.
- State after the release-3 drive (2026-12-21): the Samsung (blb1216) and the `umbra_drive` emulator (bla1216's linked device) both hold a DEBUG of `93f3bce1` (`GIT_COMMIT=rel3-93f3bce1`, build number 20139, `BASE_URL=http://localhost:3100`), built `--split-per-abi`, which adds 2000 (arm64-v8a) or 4000 (x86_64): versionCode 22139 on the Samsung, 24139 on the emulator. Build script: gitignored `.planning/messaging-refactor/rel3-build.ps1`. A next debug APK must exceed the device's own code. The Xiaomi holds the published 0.2.132 (20132) after the emoji release's prod smoke; a debug build cannot go over it, and the next published APK needs a versionCode above 20132. Check which account each device holds before a drive. The SDK is `F:\Android\Sdk` and the AVDs are in `F:\Android\avd` (the PATH lookup prints nothing).
- The Xiaomi: `traps.md` calls it the owner's real phone in an older line and a test phone in a newer one (owner, 2026-11-21). The newer line wins, but it holds the published APK and is the release-gate phone: the baseline does not need it, leave it alone.
- **The baseline was run on 2026-12-16: `docs/architecture/messaging-baseline-0.2.128.md`** (setup table, per-step results, findings F1 and F2, what was not covered). The next release repeats it on the same surfaces and compares row by row. The setup below is how it was done; deviations are in the results file (C on a second origin instead of a private window, a standalone shim for headless web).
  - Backend: the STAGING stack on this PC (`staging.ps1 up`, port 3100) on master, not prod. The script logs out, deletes local messages and registers a third account; later releases are driven on staging before any deploy, so the oracle must be on staging too.
  - Samsung: its debug 0.2.126 was built with `BASE_URL=http://localhost:3100` and reaches staging through `adb reverse`; it was last signed in as a throwaway staging account. Build the 0.2.128 debug APK the same way and install it over the app.
  - Accounts: throwaway accounts registered on staging for the run, as in those drives. No file lists standing test accounts; write the names used into the results file.
  - A2: link the emulator to account A with the app's own device-link flow (A on web must be standalone to enable linking; see traps "Headless Chromium is not a standalone PWA").
  - Steps 18 (upgrade) and 20 (server log watch after deploy) have nothing to compare on a baseline: record them as "not applicable to the baseline".
  - Results file: `docs/architecture/messaging-baseline-0.2.128.md` (new), one row per step and surface, linked from the architecture doc §10 and the program doc §6.
- **How the drives were scripted** (staging, headless web, adb helpers, the `docker pause` trick): `messaging-refactor-archive/drive-kit.md` (§3 for OMP, §3a for Claude Code). The research behind the F1/F2 fixes: `messaging-refactor-archive/baseline-f1-f2/`.

## 6. The owner

- He is not a programmer and he is afraid of regressions: messages exist only on devices. A god-class refactor was dropped by him once (2026-09-19; `.cursor/session-summaries/2026-09-19-refactor-dropped-d10-closed.md`).
- Answer him verdict first, in plain words, with numbers as proof. No jargon, no menu of technical options: ask only what only he can decide, in one short form with the recommended answer preselected.
- He answers in a few words. Record them verbatim (program doc §2.1) and act on the plain meaning.
- **The overseer (since 2026-12-22, program §2.1 item 54).** A Claude Code session he asked to watch the refactor, not an omp one: what he tells it is in `~/.claude/projects/`, never in `session://` (id in program §2.1 item 55). Mailbox, gitignored: `.planning/oversight/to-lead.md` (its notes), `from-lead.md` (your answers).
  - Start `node .planning/oversight/watch-mail.mjs` from the repo root as a background job, no timeout, `notify: "^MAIL"`; read the notes at every commit, before asking the owner, and before a merge or release.
  - Owner: releases, phones, merges he has not handed over, scope, the frozen layer, rules. Overseer: whether a PR is ready, what must be fixed first, order inside the plan; the merge word only for a PR the owner named, by a note with the head SHA. Lead: how it is built. Helpers decide nothing.
  - His own words in chat, the code and the program doc beat a note. Disagree with `file:line`; after one exchange the owner decides.
  - Its way of working (note 10): one full review per PR, then delta reviews; two helpers at a time; one heavy run at a time; hand off above about 60% context (OMP: the last `usage.totalTokens` in the session's `.jsonl` under `~/.omp/agent/sessions/`, of 1M).
- Nothing merges to master and nothing is released without his explicit OK. What has his go, and what he has handed to the overseer: program §2.1, the newest items.

## 7. Open, in order

1. ~~Device baseline on 0.2.128~~ done 2026-12-16.
2. ~~The owner's go for release 1~~ given 2026-12-16. 2a. ~~Fix F1 and F2 of the baseline first (owner, item 16)~~ done 2026-12-16, PR #355 (`999be57d`), live since 0.2.129.
3. ~~Release 1: PRs 2.1-0 to 2.1-3 (plan §3; targets S ≤ 67, W ≤ 12, L ≤ 11,300)~~ deployed 2026-12-17 as web 0.2.129.
   - 2.1-0 merged 2026-12-16 (#356, `f3b8722e`; S 73, W 19, M 2).
   - 2.1-1 merged 2026-12-16 (#357, `5c455c95`; S 68, W 19, M 3, L 11,791).
   - 2.1-2 merged 2026-12-17 (#359, `88b7c0dc`; S 68, W 12, M 4, P 119, L 11,766).
   - 2.1-3 merged 2026-12-17 (#360, `525638a5`; S 66, W 10, M 7, P 119, L 11,411). L ≤ 11,300 missed by 111 (the PR and the owner's form said 11,412 / 112); the owner accepted it (program §2.1 item 22).
   - Release-1 review done 2026-12-17 (`messaging-refactor-archive/release-1/drive.md`): no drift; F3 found and fixed first (#361, `1c8dba69`).
   - **Released 2026-12-17 as web 0.2.129 (`e507e404`)**; backend unchanged (0.2.128 / `39e4116c`); program §8 holds the rollback.
4. ~~The design gate before release 2~~ done 2026-12-19: `2026-12-19-messaging-refactor-release2-design.md`, owner's go (program §2.1 item 25).
5. PR 2.2-1 `SignalSender` merged 2026-12-19 (#363, `b2a5d82e`; S 54, W 9, M 8, P 119, L 11,040).
6. PR 2.2-2 `OwedFrameLadder` + `ActionSender` merged 2026-12-19 (#364, `2fb6dbda`; S 50, W 9, M 10, P 119, L 10,700, under the stop line 10,745; drive and finding F5 in `messaging-refactor-archive/pr-2.2-2/drive.md`).
7. The F5 fix (#365, program §10 row 8): built 2026-12-19 as decision E19m (owner's choice, program §2.1 item 27), mutants F501-F512; merged as `84b945af` (#366). Its follow-up (row 9 and the delete-file residual, E19n, §2.1 item 28): mutants F521-F523, F525-F528; merged as `8db61eff` (#367). The delete-only undo (E19o, §2.1 item 30): mutants F531-F534. The RAM-only retry (decision 19) waits for phase 4 (issue #368).
8. PR 2.2-3 `ProfileSync` merged 2026-12-20 (#370, `293e806f`; S 43, W 9, M 11, P 120, L 10,471: the release-2 targets S ≤ 48 and L ≤ 10,500 met; mutants Q01-Q21, R-Q1-R-Q4; record `messaging-refactor-archive/pr-2.2-3/drive.md`).
9. Release-2 review done 2026-12-20 on web + emulator (`messaging-refactor-archive/release-2/drive.md`): code review no drift (P2: four reset call sites without a deletion mutant; P3 comments and smells); device script and upgrade drive no difference; B played by a second web origin; the owner skipped the Samsung (item 32). **Released 2026-12-20 as web 0.2.131 (`9d34ea19`)**, with F5 and its two follow-ups; program §8 holds the rollback. APK 0.2.131 (20131) published the same day after the Xiaomi prod smoke passed; the Samsung part was driven after the release: the driven steps match; the upgrade from 20132 lost one unsent row, cause [INFERENCE] F3, absent from that build (record § The Samsung). Tests-only PR #372 (X01-X06) merged as `409e7174`.
10. ~~The outbox design gate (step 2.3)~~ done 2026-12-20: `2026-12-20-messaging-refactor-release3-design.md`, owner's go with stored records first (program §2.1 item 35). The #329 study is done (`docs/research/2026-12-web-storage-durability.md`) and waits for the phase-4 decision (item 36).
11. ~~PR 2.3-1 `StoredRecords`, then PR 2.3-2 `MessageOutbox` (plan §3 step 2.3)~~ both merged. ~~Release 3~~ **released 2026-12-21 as web 0.2.133 (`aa7ea326`)** after the review and drive of `messaging-refactor-archive/release-3/drive.md` (no drift; the Samsung first; rollback and upgrade driven; the calm hold and the unfriend driven on new and old build). Found on the way: #379 (reset re-enrol, fixed), #380 and #381 (pre-existing, §10 rows 13-14), #383 and #384 (reset leftovers).
    - Owner items 45-46: #379, #386 (#380) and #385 (#384) merged and shipped as **web 0.2.134 (`ca30e7a9`)**; #381 → step 2.5, #383 → the phase-3 gate. The §10 row 15 fix is merged (#388, `155b2d36`; record `messaging-refactor-archive/release-4-gate/repro-row15.md`), not released: it ships with release 4 (item 48). The step-2.4 design gate is done: `2026-12-22-messaging-refactor-release4-design.md`, owner's go in two releases (item 53). The row 16 + 17 fix is merged (#389, `a49a8b12`), not released. The tests-only PR of the design's §2 is merged (#390, `29bfef8c`; mutants NC1-NC9, RC01-RC31, program §7). 2.4-1 `DeviceLists` + `DeviceSeals` is merged (#391, `55ef8da9`), not released. **Next: 2.4-2.**
    - Owner items 49-51 (2026-12-22): row 16, if it reproduces, is fixed in its own PR before its code moves; the Android box-crypto part of #376 comes right after release 4, before step 2.5; phase 5 leans to "do not build", decided at the phase-3 gate.
    - Owner items 55-56 (2026-12-22): the storage half of `encryption_service.dart` moves out after release 5, as its own step with its own gate; phase 5 gets a one-page check, not a full design.
    - The release-1 review's judgement items (`release-1/drive.md` § Code review) remain candidates. Later gates: the storage move after 2.5 (item 55); the phase-5 check (item 56) and the per-account runtime before phase 3; #329 before phase 4; #371 waits for phase 3 (item 33).
    - 2.3-2 merged 2026-12-21 (#377, `0401310b`; commit 3 `5b04e2ac`, the move; S 21, W 8, M 13, P 120, L 7,815; module `services/messaging/message_outbox.dart`, 2,844 lines; mutants 72/72 + 37 re-pointed KILLED; review rounds 7 and 8, the stop met at round 8; drive on web, the emulator and the Samsung, the calm hold and the unfriend NOT driven, record `messaging-refactor-archive/pr-2.3-2/drive.md`). Live since 0.2.133.
    - 2.3-1 merged 2026-12-20 (#374, `0e81055d`; S 43, M 12, P 120, L 10,153; mutants C01-C10; drive on web, the emulator and the Samsung, record `messaging-refactor-archive/pr-2.3-1/drive.md`). A second two-axis review found no bug; its proof gaps are closed by tests-only #375 (C11-C15, merged as `9536fb63`).
- **A design gate is run as release 2's was:** one brief file, two designers per PR under opposite constraints, two Opus reviewers (rules axis, code axis) on all designs, a lead synthesis, a round-2 check of the synthesis by the same reviewers, then the owner form. Check each helper's result header for its model: a `task:high` write right after spawn did not stick for five of six designers on 2026-12-19. On 2026-12-20 the designers and reviewers ran as `reviewer` agents (Opus high as configured, every header checked): do that again; the designer returns its design as its final answer and the lead saves it.
  - In Claude Code the designers and reviewers are `reviewer` agents of `.claude/agents/`; a helper's model is in its transcript (`"model"` in `~/.claude/projects/…/subagents/`), not in a result header.

# Messaging refactor program (owner brief, 2026-12-15)

**Status:** Phase 0 (knowledge, read-only) in progress. No code has changed. Current PR: docs only (this file, the lock rule, the O-21 reversal note).

**Program files:**
- this file: the owner's decisions, the hard rules, the metrics table, the mutant ledger, the release log;
- `docs/architecture/messaging.md` (written at the end of Phase 0): the map of the code and the device regression script;
- `docs/plans/2026-12-15-messaging-refactor-research.md` (end of Phase 0): the five claims proved or disproved, external patterns with sources, baseline.

Messages exist ONLY on devices. A lost message or an undecryptable history can never be recovered. A refactor that only cuts a giant class into more files, or one that makes things worse, is a failure even if every test is green. When in doubt: do less, prove more.

## 1. Why: five claims to prove or disprove

The brief names five problems. Each is a CLAIM until Phase 0 proves or disproves it with `file:line`; the verdicts go into the research doc.

1. `MessagingProvider` is one class of about 11.8k lines: `messaging_provider.dart` plus 26 `part` files, all sharing one state. `frontend/lib/services/box/` adds about 9.4k lines. The 2026-11-24 cleanup cut `messaging_provider.box.dart` into part files: a file split, not a module split. 13 classes use the part-file pattern.
2. Everything hangs off one global box connection: `BoxClient` has one socket, one resubscribe set, one state, and `holdSubscribes` coupled to the account socket. `ack`, `subscribe` and `deleteQueue` are signed over the current socket id.
3. The box sits on top of the account system. Example: the request queue is published with `setRequestQueue` over the ACCOUNT socket.
4. Reliability works by "re-send on next connect" (sibling swap, friend `queue_handoff`, first contact). A send to an unknown or deleted sid answers `{ok:true}` and drops the message.
5. Knowledge sprawl: `docs/agents/traps.md` is 728 lines; the 2026-12-14 connection-split plan was wrong in five places because it was written from memory.

Web-only code in messaging and box is small (3 `*_web.dart` files, 378 lines of 21,197). The PWA cannot be retired: real users are on it and iOS is on hold. So every PR that touches shared paths is driven on the web too.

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
- **The encryption layer is untouched.** Never edit `frontend/lib/services/encryption_service.dart`, `frontend/lib/providers/encryption_provider.dart`, `frontend/lib/providers/encryption/**`, `frontend/lib/services/encryption/**`, `frontend/third_party/libsignal_protocol_dart`. The CALLS into them may move; nothing else.
- **Box connection (privacy decision D2).** The app keeps ONE `/box` socket per device unless the owner lifts the hold on `2026-12-14-box-connection-split.md` in writing. Any socket change amends `metadata-privacy-decisions.md` and the privacy-policy wording in the same PR.
- **Account untangling.** Design it fully, then the owner decides, then build it as the LAST phase, or not at all.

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

If a phase spends its PR budget and its target metric has not moved, stop and report to the owner. The forward count (§6) must fall in every phase-2 PR. A PR that moves lines without lowering coupling is rejected.

### 3.5 Compatibility

- A change to a persisted format must be readable by release N-1. If it cannot be, the owner decides before the merge and the release is marked non-rollbackable.
- Wire changes are tested both ways, new to old and old to new. "Old" covers the published APK (0.2.120 on 2026-12-15), the oldest web bundle still cached, and a linked sibling device on N-1.

### 3.6 Devices, upgrades, rollback

- Every PR is driven on a device on its changed paths BEFORE the merge (tests and CI do not count). Master is releasable after every merge, because bug-fix releases continue during the lock.
- **Upgrade drive for every release:** on the previous build, build chat history and queue unsent and unacked messages offline; install the new build over it (never uninstall; `versionCode` only moves forward); confirm nothing was lost, duplicated or left undecryptable. Android: the emulator `umbra_drive`, debug over debug. Web: a tab that holds the previous bundle.
- **Rollback:** every release has a written rollback in §8: which web build to redeploy, and which down script runs first.

### 3.7 Never

Edit the encryption layer; touch applied migrations, `BOX_ENABLED` or the keystore; run `git revert 0cbf17b`. The composer and the attachment picker need `frontend/docs/composer-media.md`, a green repro AND the owner's OK. Lint ratchets never rise; the test counts in `CLAUDE.md` are updated with the tests (CI checks them).

## 4. Phases

| Phase | Content | Ends with |
|---|---|---|
| 0 Knowledge | Read-only map of the code, test reality (coverage, mutation sampling), external research, app-wide size measurement | `docs/architecture/messaging.md` and the research doc, committed |
| 1 Plan | Target architecture; phases 3 and 5 designed together; "design it twice" for the hardest seams; PRs cut into release sub-phases with order, proof, rollback and expected metric change; a target metric and a PR budget per phase; a risk register; a reviewer agent's stress test | ONE batched form to the owner, then STOP until he approves |
| 2 | Real modules out of `MessagingProvider` | a release per sub-phase |
| 3 | Box connection reshape (`ConnectionProvider` / `BoxSession` / `BoxClient`), within the one-socket rule | a release per sub-phase |
| 4 | Reliability: confirmed delivery; each behaviour change is asked with evidence | a release per sub-phase |
| 5 | Account untangling: design, owner decision, then build or "do not build" | the owner's decision; a release if built |
| 6 | Knowledge: `docs/architecture/messaging.md` kept true; `traps.md` pruned (standing facts move into the architecture doc; traps for code that no longer exists are deleted, with evidence); final before/after metrics | the closing report |

The owner decides on phase 5 before phase 3 is built.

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
- `backend/src/box/**` (the lead's reading of "box code": a new server verb would be a wire change in the middle of the refactor).

Files that join the program at plan approval (candidates: `connection_provider.dart`, `contact_store.dart`, `conversations_provider.dart`) are added here then. The short form of this rule is in root `CLAUDE.md` §1 and `AGENTS.md`.

## 6. Metrics (updated by every PR)

Baseline measured on master `20abf630` (0.2.128), 2026-12-15. Commands run from `frontend/`.

| Metric | How it is measured | Baseline | Now |
|---|---|---|---|
| `MessagingProvider` lines, class + parts | `wc -l lib/providers/messaging_provider.dart lib/providers/messaging/*.dart` | 11,808 (1,227 + 10,581) | 11,808 |
| Part files of `messaging_provider.dart` | `rg -c "^part '" lib/providers/messaging_provider.dart` | 26 | 26 |
| Non-test files outside the library that name `MessagingProvider` | `rg -l "\bMessagingProvider\b" lib \| rg -v "lib/providers/messaging(_provider\.dart\|/)" \| wc -l` | 42 | 42 |
| Test files that name it | `rg -l MessagingProvider test \| wc -l` | 94 | 94 |
| Test fakes subclassing it | `rg -n "extends MessagingProvider" test lib` | 4 | 4 |
| `notifyListeners()` sites in the library | `rg -o "notifyListeners\(\)" lib/providers/messaging_provider.dart lib/providers/messaging/ \| wc -l` | 80 | 80 |
| `@visibleForTesting` hooks in the library | same, with `@visibleForTesting` | 18 | 18 |
| `frontend/lib` files over 800 lines | `fd -e dart . lib -x wc -l \| awk '$1>800'` | 28 (6 in the messaging library and `services/box`; 4 in the encryption layer; 3 generated `l10n`) | 28 |
| Dart analyzer ratchet floor | `scripts/dart-lint-baseline.json` | 2,460 infos | 2,460 |
| Flutter tests | root `CLAUDE.md` §3; CI job "Verify CLAUDE.md frontend test counts" passed on `39e4116c` | 4,658 (1 skipped) | 4,658 |
| Backend unit tests | root `CLAUDE.md` §3 | 939 in 57 suites | 939 |

Filled in at the end of Phase 0, from the verified map: field count; public member count; members that only forward; callbacks injected into modules; dependency cycles (measured with a script recorded here; the target is 0); lines per module (once modules exist).

## 7. Mutant ledger for edited existing tests and fakes

One row per existing test or fake that a structural PR edits beyond imports (§2).

| Date | PR | Test or fake | Mutant (`file:line`, the change) | Red before the edit | Red after the edit |
|---|---|---|---|---|---|

## 8. Release log

| Version | Date | Sub-phase | PRs | Driven on | Rollback |
|---|---|---|---|---|---|

## 9. Open questions for the owner (asked on the plan-approval form, with the Phase 0 evidence)

- **Scope of "the encryption layer is untouched".** `encryption_service.dart` (7,254 lines, one class) and `encryption_provider.dart` also hold message STORAGE that is not cryptography: the unsent-message store (`saveBoxUnsent`, `encryption_service.dart:5841`), owed receipts, tombstones, seen marks, saved plaintext records. Phase 4 (reliability) changes exactly that storage. Options: keep the rule as written, or narrow it to the cryptography so the storage half can be extracted later under the same three-step rule. Phase 0 measures the split and the coupling first.
- **The lock list** (§5): does it cover `backend/src/box/**`?
- **APK cadence.** Phones stay on the published APK while publishing is parked, so they would get all phases in one jump.

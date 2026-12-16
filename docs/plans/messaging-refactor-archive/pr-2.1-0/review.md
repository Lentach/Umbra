# PR 2.1-0 (#356): independent review, verbatim, with what was done

**Reviewer:** `reviewer` agent, Opus high, 2026-12-16, on branch `refactor/2.1-0-prerequisites` at `6c26dfeb` (before the fixes; that sha is gone, the fixes were rebased into the three commits). **Status:** every item resolved in the three commits (rebased; head `a63108b9`), except item 5, which is an owner item in the PR description.

| # | Finding | Done |
|---|---|---|
| 1 | P02's `survives` reason false: `clearAll` also runs in `ConnectionProvider._startFreshDeviceLife` (link adopt, stale restore, reset disposal), which keeps its user id, so the next connect is a reconnect and the holds would live on | P02 now KILLED by a new test "a full reset ends it even when the same account then only reconnects"; program doc §7 corrected |
| 2 | Uncommitted doc-comment edits in two library files would be a 4th commit | folded into commit 1 |
| 3 | Root `CLAUDE.md` §1 lock list misses `frontend/lib/services/messaging/**` | added |
| 4 | M guard: `static final` fields passed; the class scan was not self-tested; handbook overstated the guard | static rejected; `classesIn` self-tested; handbook says what is checked |
| 5 | The owner should see M before merge | owner item in the PR description |
| 6 | No mutant on the gate check the calm-hold tests rely on | P07 (`box_friend_read.dart` `_calmHolds.containsKey`) added, KILLED |

## The report

**Verdict: fix before merge.** Commits 1 and 3 change no behaviour. One mutant the plan requires is recorded as unobservable for a reason that is false.

Major 1. P02's "survives" reason is false, so a mutant the plan requires has no test that kills it. Plan §3 says the 2.1-0 tests must be red when "the calm holds survive a fresh connect or `clearAll`". P02 is the `clearAll` case, recorded as `survives` because "every sign-in after a sign-out is a fresh connect". But `clearAll` does not run only at logout. `ConnectionProvider._startFreshDeviceLife` (`connection_provider.dart:872-876`) runs on a link adopt, a stale restore or a reset's disposal; it calls `_releaseAccountState()`, which calls `_messagingProvider?.clearAll()` (`connection/connection_provider.box.dart:160`), and it never nulls `ConnectionProvider._currentUserId`. The connect that follows for the same user gets `isReconnect == true` (`connection_provider.dart:355`), and `onConnect(true)` keeps the holds on purpose (P03 pins that). Under P02 a calm hold from the old device life lives on into the new one; `box_friend_read.dart:460` keeps that friend's write gate closed and sends stay `waitingToSend`.

Minor 2. `account_scope.dart:3` and `calm_holds.dart:1` had uncommitted doc-comment edits; program doc §2 allows exactly three commits.

Minor 3. Root `CLAUDE.md:28` lock bullet does not list `frontend/lib/services/messaging/**`, which program doc §5 locks from the day release 1 creates it.

Minor 4. What the M guard checks is right (a `Map`, a non-final field, a nullable or prefixed type fail closed). Gaps: a `static final CalmHolds _x` passes (state shared across instances); any class under `services/messaging/` qualifies, including the value class `CalmHold` or a bag of mutable fields, so state can hide there and plan §4 leaves the bag-of-fields check to reviewers. `readModuleTypes`' class regex is not covered by `--self-test`.

Minor 5. M matches §4's S definition ("not references to modules, ports"); without it `_account` and `_calmHolds` would stay in S/W and the 2.1-0 target (S −1, W −1) would not be met. But §4 says a change to the committed classification is restated "in a docs PR the owner sees", and every later target rests on it: put it as an explicit owner item in the PR description.

Minor 6. The control test and the reconnect test depend on `_calmHolds.containsKey` closing the gate; commit 3 re-points that call at `CalmHolds`, yet no mutant targets it. Add P07.

Checked and clean: commit 3 re-derived per file as `sed 's/\b_currentUserId\b/_account.userId/g'` of its parent, equal except the import, the field, `'$_currentUserId'` → `'${_account.userId}'` and `Map<int, CalmHold>` → `CalmHolds()`; writes only in `setCurrentUserId` and `clearAll`, `clearBoxUnsent(signedOut)` still before the null; calm-hold call sites unchanged (`[]`, `[]=`, `containsKey`, `remove`, `clear`, identity kept); no `async` added; no wire name, stored key or notification moved; commit 1 changes only the moved types, the imports and the flow-log rename (same body and step strings); existing tests edited for imports only; dependencies reaching the shell: none; R10, R11, F103 re-pointed correctly; encryption layer untouched; `failed_send_retry.dart` gained one import only.

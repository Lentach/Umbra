# Release 4 is designed and approved in two releases; the two account-switch bugs (rows 16, 17) are merged

**Date:** 2026-12-22 · **Version:** unchanged (web 0.2.134) · **Tiers deployed:** none

## What was done
- Step 2.4's design gate closed: brief re-based, two designs, two reviewers in two rounds, synthesis `docs/plans/2026-12-22-messaging-refactor-release4-design.md`. Four structural PRs and a spare, nine modules, reads return a result, no call into the old class.
- Owner decisions recorded as program §2.1 items 49-54: two releases (4a, 4b); #376's Android crypto right after release 4; phase 5 leans to "do not build"; the overseer and its merge word.
- #389 (`a49a8b12`, squash of `a1a3ea7b`): `_takeFirstContactCopy`, `_openKept`, `_befriendServed`, `_dropKeptReplays`, `_dropBoxRequest`, `_takeGoodbye` stop on a stale read; `BoxSession.endBoxFriendship`, `retireFirstContact`, `_takeHandoff` stop once the contact store changed hands. Merged on the overseer's word (note 16), which the owner allowed.
- Program §10 rows 18 to 22 added: what is still open of this class.
- Handbook §6: the overseer, its mailbox and who decides what.
- Out of repo: staging accounts `r389a`-`r389d` made; the row 16 worktrees removed, the branch kept. The staging stack was already running and still is.

## Key files
- Edited: `messaging_provider.first_contact_{receive,accept,end}.dart`, `box_session.dart`, `box_session_deliver.dart`, `box_friends.dart`, `docs/architecture/messaging.md` §4, program, plan, handbook, `traps.md`
- New: the release-4 design; in `release-4-gate/`: two designs, four reviews, `repro-row16-17.md`
- Read only (load-bearing): `encryption_provider.dart` `adoptServedAccount`, `connection_provider.box.dart` `_retireOwnQueues`, `queue_keys.dart` `ensureInbound`

## Verification
- CI: success on `a49a8b12` (master after the merge), all 14 jobs.
- #389 before the merge: CI 15/15 on `a1a3ea7b`. Full frontend suite green on `891a9c82` (4977 passed, 14 skipped on this PC), not re-run here on `a1a3ea7b`, which changes two lint lines of one test. Dart ratchet 2454, at the baseline.
- Mutants Z02-Z22: 21 of 21 KILLED on `891a9c82`. No survivors.
- Reviews: two axes, then two delta reviews. The last one, by `Row16Standards` only: "No HARD findings."; the lint commit had no review. Every helper ran on Opus 5.6 at MEDIUM effort: omp did not take `high`.
- Live drive on staging web, bundle `pr389-891a9c82`: `repro-row16-17.md` § Device drive.
- Blind quiz: 12/12 from repo files (`reviewer`, Opus 5.6, medium). Its confirmed stale lines were fixed in the program, plan, design and handbook.
- NOT verified: the exact instant of the switch on a device (unit tests only); an accept or decline copy across a switch on a device; a phone; rows 19 to 22 (by reading only).

## Notes for next session
- **Next action:** the tests-only PR of the release-4 design §2 point 1 (nested chain order, uncovered reset cells by `clearAll` then reconnect, the crossing registered before the first await), in its own worktree from `origin/master`. Then PR 2.4-1.
- **Overseer mailbox:** start `node .planning/oversight/watch-mail.mjs` from the repo root as a background job, no timeout, `notify: "^MAIL"`, then read `.planning/oversight/to-lead.md` (handbook §6).
- 4a has two merged PRs of five (#388, #389); 2.4-1 to 2.4-3 fill it. A sixth is asked of the owner.
- Merges, releases and phones: ask the owner each time. The merge word he gave the overseer was for #389 only.
- Owner-owed: the APK for these releases (Xiaomi); the backup passphrase into a password manager; the Xiaomi's account. When 4a ships, confirm that #376 comes after 4b.
- For the phase-4 gate, ONE question: row 18 and #329, both in the frozen encryption layer.
- Issue #376's text still says "after the refactor program"; program §2.1 item 50 replaced that. Not edited.
- Flaky backend test `box.int-spec.ts` "operator purge": not seen today.
- Worktrees from earlier sessions still present: `fireplace-rel3-old`, `-rel3-new`, `-fix-reenroll`, `-fix-380`, `-fix-384`, `-emoji`.
- Transcript: `omp session 01a29c09-36e1-77eb-b992-df13384dfc8a`.
- Traps: seven lines in `traps.md` (old device entry blocks sends; `_disposed` is not "account gone"; decrypt gate; clipboard; parallel batches; eval timeout; effort).

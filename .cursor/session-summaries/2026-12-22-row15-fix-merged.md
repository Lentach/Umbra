# A relayed message read across an account switch is refused (row 15); step 2.4's design round is next

**Date:** 2026-12-22 · **Version:** unchanged (web 0.2.134) · **Tiers deployed:** none

## What was done
- #388 (`155b2d36`): `_takeRelayed` (`messaging_provider.box_relay.dart`) asks `_boxReadStale` before it looks up the friend or queues the inner read. Before, the relayed message was stored and shown under the account signed in now. Program §10 row 15.
- Fix choice: a check at the nested call, not a zone-inherited epoch (why: `repro-row15.md`).
- Two tests in `messaging_provider_box_relay_test.dart`, red before the fix; mutant Z01 in `scripts/messaging-mutants.mjs`.
- Review found a pre-existing sibling gap: `_takeFirstContactCopy` has no epoch check after its outer decrypt. Recorded as program §10 row 16 for the step-2.4 design. Not reproduced, not fixed.
- #387 (`4dd90137`): `css-what` 8.1.0 and `http-cache-semantics` 4.3.0 in `scripts/smoke` (Dependabot #207, #209).
- Owner decision recorded as program §2.1 item 48: both merged, the fix is released with the next release (release 4).
- Out of repo: worktrees `fireplace-fix-row15` and `fireplace-fix-smoke-deps` made and removed (branches kept). Staging accounts `r388a`-`r388d` made; `r388a` is secured and has a linked web device.

## Key files
- Edited: `messaging_provider.box_relay.dart`, `docs/architecture/messaging.md` §4, program doc, lead handbook, `traps.md`
- New: none
- Read only (load-bearing): `messaging_provider.first_contact_receive.dart:167-234`, `messaging_provider.dart` `_runDecryptSerialized`

## Verification
- CI: all jobs success on `4dd90137` (master with both merges). On `155b2d36` alone the first run was cancelled by the second merge; its rerun failed one test of `backend/src/box/box.int-spec.ts:2583` (operator purge, dry run counted 0 queues, expected 1). The backend code is identical and passed on `4dd90137`: a flake, cause not found.
- PR heads before merge: #388 `eb00b708` 15/15, #387 `d2aeba8b` 11/11. Master's tree equals #388's head plus #387's two files.
- Mutants: Z01 KILLED by both new tests; M04 and M05 re-run, KILLED. No survivors.
- Live drive (staging web, bundle `pr388-42de8631`): setup, observations, limits and recipes in `docs/plans/messaging-refactor-archive/release-4-gate/repro-row15.md` § Device drive.
- #387: the load-test tool ran with the new versions; the full post-deploy smoke was NOT run with them.
- Blind quiz: 10/10 from repo files (`reviewer`, Opus 5.6, medium). Its stale-line list was checked by the lead: handbook, `repro-row15.md` and `traps.md` lines fixed; the brief's stale lines (its lines 3, 5, 11, 26, 49, 88, 90, 93, 132) are left for the re-base.
- NOT verified: the fix on a phone; that the driven logout hit the exact instant (unit tests cover it); row 16.

## Notes for next session
- **Next action:** re-base `docs/plans/messaging-refactor-archive/release-4-gate/brief.md` on `155b2d36` (its first note lists what; also add §10 row 16 to its hard points and to the row list in its §1), then start the design round.
- **Design round:** `InboundDeep` and `InboundLeaves` in parallel, then two reviewers, the synthesis as `docs/plans/<date>-messaging-refactor-release4-design.md`, one owner form. Run all four as `reviewer` agents: `task` agents ignored the model setting again. But this session's quiz helper, a `reviewer` configured as high, ran at medium: check model and effort in the first header before relying on the round (handbook §2).
- Row 15's fix is merged but not live: the next web release carries it.
- Observed in the drive, cause not looked into: after logout and another account's login, `r388a` signing in again on its linked web device got the device-link gate ("Klucze tutaj są nieaktualne"), whose text says relinking drops the old messages there. #388 does not touch that code.
- Flaky backend test: `box.int-spec.ts` "operator purge (plan D2 O2)" (see CI above). No issue filed; if it fails again, find the cause instead of rerunning.
- The first full post-deploy smoke after #387 is also its test. `npm audit` lists 10 more findings in `scripts/smoke` with no GitHub alert; left alone.
- Dependabot's own PR #382 (`http-cache-semantics`) is made redundant by #387: check that it closed itself.
- Owner-owed: the APK for these releases (ask when ready, Xiaomi); the backup passphrase into a password manager; the Xiaomi's account (he does it).
- Phones: last known busy (2026-12-21); ask the owner before touching either.
- NOT verified, carried over: the 0.2.134 fixes on a phone (web only); #384's lost-answer case.
- Worktrees still present from earlier sessions: `fireplace-rel3-old`, `-rel3-new`, `-fix-reenroll`, `-fix-380`, `-fix-384`, `-emoji`.
- Transcript: `omp session 01a29a90-e789-71c4-ab97-5c3d175a9d96` (same conversation as the previous summary).
- Traps: two quick merges cancel the first CI run; the contacts-backup sheet swallows taps after a reload.

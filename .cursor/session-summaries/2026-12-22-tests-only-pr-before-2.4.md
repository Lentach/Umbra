# The receive side is pinned by tests before step 2.4 (#390); the plan gains the storage move and a one-page phase-5 check

**Date:** 2026-12-22 · **Version:** unchanged · **Tiers deployed:** none

## What was done
- PR #390 (tests only, no app code), merged on the owner's word ("yes merge it") at `185b974d`, squash `29bfef8c`. 29 new tests, `CLAUDE.md` §3 count 4990 → 5019.
- New `frontend/test/providers/messaging_shell_read_chains_test.dart`: how the reads nest (own devices → friend, never back), design orders (a)-(d), and a friend's running read kept across a reconnect.
- New `frontend/test/providers/messaging_shell_read_resets_test.dart`: the receive side's cells of the reset lists and `dispose`. Two cells more in `messaging_provider_box_sync_test.dart`; the crossing request noted before the first await in `messaging_provider_box_first_contact_test.dart`.
- `frontend/test/support/messaging_shell.dart`: `linkSibling`, `links` (`ShellLinks`), `inboundOf`, `relayed`, `siblingSent`, `keptRequest`, `siblingAccepted`, `inboundHandoff`. 2.4-1 to 2.4-4 can use them.
- Program §2.1 items 55 and 56 and every line that depends on them (program, plan, handbook): the storage half of `encryption_service.dart` moves out after release 5 at its own gate; phase 5 gets a one-page check at the phase-3 gate.
- Release-4 design: §2 marked done with the corrected reset recipe; §9 has one more case for the 4a drive (#176).
- Out of repo: none. Worktree `fireplace-msg-2.4-0`, the probe worktree and the branch `test/2.4-0-receive-side-net` are removed.

## Key files
- Edited: `scripts/messaging-mutants.mjs`, `docs/plans/2026-12-15-messaging-refactor-{program,plan,lead-handbook}.md`, `docs/plans/2026-12-22-messaging-refactor-release4-design.md`, `docs/agents/traps.md`
- New: the two test files above
- Read only (load-bearing): `docs/plans/messaging-refactor-archive/release-4-gate/design-InboundDeep.md` §3, §5

## Verification
- CI: `14 of 14 green on 29bfef8c` (master, the merge). PR head `185b974d`: 11 of 11 green.
- Mutants: 35 faults, 34 KILLED. Survivor RC27 (a reconnect forgets the pings played), recorded as `survives`: a ping offered again is already stored or held unsaved, so nobody can see it. The overseer ran all 35 again in its own clones: same result.
- Probe of the older tests, each fault alone: caught already were NC1, NC5, RC21, and NC6 and NC7 only by tests that hang to their timeout. No test was added for those five.
- Full suite on `fddbcda4`: 5006 passed, 14 skipped (13 need native webcrypto, this PC). Analyze: no error, no warning. Dart lint ratchet 2454. `messaging-metrics --check` and `verify-messaging-direction` OK.
- Review: two Opus 5.6 reviewers at high effort (header checked), one delta review; every finding fixed. The last commit (NC9, NC5 re-pointed, one comment moved) was read by the overseer only.
- Live drives: none, no app code changed. Not tested because nobody can see the loss: four cells and RC27, listed with reasons in program §7 "PR 2.4-0".
- Blind quiz: 13/13 from repo files; two of them (items 7 and 10) partly answered by the memory summary the helper was given. It ran on Opus 5.6 `xhigh`. Its confirmed stale lines are fixed (two "never edit" lines without item 55, the reset-list line numbers in `messaging.md` §6, L 7,879 in the design, Deep's NC ids against the ledger's).

## Notes for next session
- **Next action:** PR 2.4-1 (`DeviceLists` + `DeviceSeals`, release-4 design §3), in its own worktree from `origin/master`, three commits. It is the third of the five PRs of 4a.
- **Overseer mailbox:** start `node .planning/oversight/watch-mail.mjs` from the repo root as a background job, no timeout, `notify: "^MAIL"`, then read `.planning/oversight/to-lead.md` from Note 17 on (handbook §6).
- **Read sections, not whole files** (overseer note 18; the start of this session cost 43% of the context). Design §3 "2.4-1", §4, §6, §9; Deep §1 and the DL rows of §10; `traps.md` by grep. Largest reads here: `traps.md` groups, the program doc, the handbook, `frontend/CLAUDE.md`, Deep.
- Line numbers in the designs are on `155b2d36`. #389 moved lines in the three `first_contact_*` parts and in `services/box`: find those by symbol. `messaging_provider.dart` has not changed since.
- Merges, releases and phones: ask the owner each time.
- Recipe, which faults do older tests already catch: a detached scratch worktree on master, apply one fault, run `test/providers test/services/messaging --timeout 15s` (about 45 s per fault), restore. A fault that goes red needs a ledger entry, no new test.
- `messaging-mutants.mjs` accepts unknown flags silently and runs everything; 2.4-1 edits that file anyway and can make it refuse them.
- Owner-owed: the APK for these releases (Xiaomi); the backup passphrase into a password manager; the Xiaomi's account. When 4a ships, confirm that #376 comes after 4b. Phase-4 gate, ONE question: row 18 and #329.
- NOT verified: the exact instant of an account switch on a device; a phone; program §10 rows 19-22 (by reading only).
- Transcripts, this PC only, may hold PINs: this session `omp session 01a29c72-9860-73d3-a5fb-8a72e746171f`. The overseer is a Claude Code session, not an omp one: `claude --resume 29938842-9354-4e12-8068-4fd441aa5dd3`; the owner's words for items 55 and 56 are there.
- Traps: three lines in `traps.md` (fresh-connect list; a hang counted as KILLED; `--help` runs the ledger).

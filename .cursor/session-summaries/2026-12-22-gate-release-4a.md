# Release 4a is live as web 0.2.135, after its gate passed on staging

**Date:** 2026-12-22 · **Version:** 0.2.134 → 0.2.135 · **Tiers deployed:** web

## What was done
- **Web 0.2.135 (`f355feae`) is live since 21:06:30Z**, on the owner's word in chat (program §2.1 item 62). Backend untouched. Issue #176 closed on the same word.
- **The red row on `f355feae` was Dependabot's own job** (alerts 211, 214, 215: `domutils` under `artillery` in `scripts/smoke`). By `traps.md` the deploy decision went to the owner, who said "yes, publish web 0.2.135 now".
- **The load test in `scripts/smoke` is dead** (5 of 5 connections fail: it asks for `getConversations`, removed in Phase 4 step 5), and `domutils` 4 breaks it (`adapter.isTag is not a function`). Local branch `chore/smoke-drop-dead-socket-test` in `../fireplace-smoke-domutils` removes it: 463 packages become 3, audit clean, deploy smoke 8 of 8. NOT pushed.
- The gate of release 4a (`ca30e7a9..a70228ce`: #388, #389, #391, #392, #393, #394, plus #387 and #390): review, upgrade, device script, account switch, issue #176, way back. **No difference from the live builds that was not written down before.** Record: `docs/plans/messaging-refactor-archive/release-4a/drive.md`.
- No app code changed. Program: Status, item 62, §8 row with its rollback, §10 rows 33 and 34 (new old bugs), §7 note on RW07. Handbook §7 state, release-4 design §3 and §8 (the PROPOSED order after 4a), `docs/architecture/messaging.md` (counts, lines, what does not ask about an account switch).
- **Row 33:** two awaits of an import do not ask whether another account signed in (by reading). **Row 34:** the badge of a chat whose friend has a new key is wrong, 5 for 4 texts live and 2 after a restart (driven, the same on 0.2.134 and 0.2.132). Neither is fixed.
- New tools for a drive outside OMP: `docs/plans/messaging-refactor-archive/tools/gate-driver.mjs` and `gate-drive-lib.js` (web clients, staging server, Android emulator).
- Out of repo: new AVD `umbra_gate4a` (`F:\Android\avd`), eight throwaway staging accounts, worktree `../fireplace-rel3-new` moved to `a70228ce`; the staging stack was paused and restarted several times and is left running. Three debug APKs and the Chrome profiles in the gitignored `.planning/release-4a/`.

## Key files
- New: `release-4a/drive.md`, `tools/gate-driver.mjs`, `tools/gate-drive-lib.js` (all under `docs/plans/messaging-refactor-archive/`)
- Edited: program, lead handbook, release-4 design, `docs/architecture/messaging.md`, `drive-kit.md`, `messaging-baseline-0.2.128.md`, `pr-4a-rows-23-24-27/drive.md`
- Read only (load-bearing): `messaging_provider.box_sync.dart`, the six `first_contact` parts, `chat_rows.dart`, `read_chains.dart`

## Verification
- CI: 14 of 14 of our own checks green on `f355feae` (the release) and on `a70228ce` (the code the gate judged; the same app code but for the version line). The one red row on `f355feae` is Dependabot's.
- **Production:** smoke 8 of 8; the live app opened upright in a fresh browser: login screen, footer `f355feae`; ten minutes of server log (21:06 to 21:17Z): no line at all, health ok, no restart. No client was connected in that time, so this says the server is well, not that people use the new bundle yet.
- Reviews (three Opus 5.6 `reviewer` agents): no finding in shipped code. Two HARD in documents: RW07's proof is half (planted: 52 passed, 2 failed, the sign-in group stays green), and stale counts in `messaging.md` (corrected).
- Live drive on staging: six web clients (4a beside 0.2.134) and an emulator (0.2.132, then 4a, then 0.2.132, then 4a, each installed over the last). Script steps 1 to 19 there, step 20 after the deploy.
- **NOT verified:** any real phone; the iPhone; waking a closed Android app by push (staging has no Firebase key); the account switch on Android; steps 13, 14 and 17 on 0.2.132 as a direct comparison.
- Blind quiz (Opus 5.6, high): 12 of 12 from repo files. It found that the work AFTER 4a stood in no program file, a tool that fell back to another project's emulator, and a dozen stale lines: each checked, all fixed but the label of RW07 in `messaging-mutants.mjs` (goes with its missing test).

## Notes for next session
- **Next action: ask the owner for the order after 4a** (release-4 design §8, the proposed table: cure of rows 19 to 22 and 33, then catch-up and first contact, then the reader alone). Nothing of 2.4-4 starts before that answer.
- **Waiting for the owner:** push and merge of `chore/smoke-drop-dead-socket-test`.
- Rollback: web 0.2.134 from `ca30e7a9`, no down script. Rows 15, 16, 17, 23, 24 and 27 come back.
- The APK stays 0.2.132 until the owner gives the Xiaomi; its gate then drives the push wake-up and the account switch.
- New rule from the overseer for everything tracked, issues and PRs included: no names or account numbers of users, no network addresses, not who is friends with whom. Old places are not cleaned up without the owner's plan.
- Owner-owed: the APK (Xiaomi); the backup passphrase into a password manager; row 28; the FreeDNS login before 2027-01-08.
- Recipes: `release-4a/drive.md` § Recipes.
- Traps: four new lines in `docs/agents/traps.md` (slow pages, focus and "read", a page woken from a CDP freeze, HOME or BACK before a card test), two corrected.
- Transcript: `claude --resume cdddb592-74e2-44ad-8860-852539cb15ca` (this PC only).

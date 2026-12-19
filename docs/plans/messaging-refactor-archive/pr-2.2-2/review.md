# PR 2.2-2: review record (2026-12-19)

Both reviewers were Opus `reviewer` agents (model confirmed in the result header), read-only, reading through `git show` only while the ledger ran in the worktree.

## Round 1: two-axis review of `03e76b24..938fc69f`
- **Drift, both axes: none.** `ActionSender.send` and `OwedFrameLadder` are the old `_sendBoxAction` and the old ladder, statement for statement. The seq is still taken first. `peerOf` reads the same provider, so `no_box` is unchanged. Reset order and places are unchanged: sign-out runs the ladder then the actions; dispose runs the ladder at its old line and the close at its old line. The supersede map is now cleared at dispose about 4 synchronous lines later, which design §3 allows.
- **Minor (both axes, the same finding), fixed:** plan §2 rule 3 wants a shell test for each cell of `clearAll`'s reset table. The ActionSender test pinned only "the failure stream stays open". Deleting `_actions.reset(SendReset.signOut)` from `clearAll` survived every test. Fixed by a new shell test: an older edit held in flight across `clearAll` + `reconnect`, a newer one taken before it, and a refusing device that must get the older edit again. Mutant A10 (that line deleted) names it.
- **P3, fixed:** program §7 said "22 faults" while listing 21 (it is 22 with A10). The §6 "test files that name it" cell still said 105; it is 106.
- **Judgement calls, left as they are:**
  - the seven-field `owe(...)` bundle, the string retry keys and the local `send` that shadows the method are all carried over verbatim from the old code;
  - `failures` / `reportFailure` is fed only by the shell's wrappers until 2.4 (design §3).
- **Mutants traced by the Spec reviewer through the test code, all red:** L04, L08, A01, A04, A08, R-OW, A09.

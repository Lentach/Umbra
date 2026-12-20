# PR 2.2-3: review record (2026-12-20)

Both reviewers were Opus `reviewer` agents (model confirmed in the result header), read-only, reading through `git show` only while the whole ledger ran in the worktree. Fixed point `80b64c9e`, head `d447efb8`.

## Standards axis
- **Verdict: correct to merge on the code.** Every Q, R-Q, U04 and P01 anchor applies once; `messaging-metrics.mjs --check` and the direction check pass on an extract of the head. Commit 3's test diff is imports and setUp only; the shell test is untouched by it.
- **Non-rename differences in the move, all behaviour-equal:** `enc == null || !enc.isE2EReady` became `!_signal.isE2EReady` (the port reads `provider?.isE2EReady ?? false`); `_fanOut` reads `cachedDeviceList` through the port per peer instead of a captured `enc` (the provider is never set back to null); the unused `enc` parameter of `_sendFrame` went; the seals are tear-offs with their optional parameters at their defaults; `_deliver` has `_deliverFriend`'s body.
- **Should-fix, fixed:** the drive record held a placeholder for the head ledger, and program §7 claimed "all 23 on the head" before the run. Filled with the run: 243 faults, 241 killed, R03 and O05 as recorded.
- **Judgement 1, fixed:** the module test runs on test copies of the three seals (`ProfileSeals`), so Q10 and Q12 were killed only against the copy. A new shell test drives a sibling and the friend through the shell's own `ownLiveDevices`, `encryptForOwnDevice` and `_sealFriend`; Q20 and Q21 (Q10 and Q12 again) name it.
- **Judgement 4, done:** the shell test file with R-Q4's test (and the new sibling test) ran green on the commit-2 tree.
- **Judgement 5, fixed:** plan row 2.2-3 shortened under the 700-character limit.
- **Left as they are:** `@visibleForTesting` on the getter of the `profilePhotoScaler` pair only (the program's precedent, `boxOwedRandom`, and design §1); the `scale` get/set on the interface (design §1: the shell's setter forwards to it).

## Spec axis
- **Verdict: the code matches the spec;** no drift found line by line (null provider, disposed checks and await order unchanged; reset cells at the old lines only; Q10 retargeted, Q05 on real time, R-Q2 through `clearAll` + reconnect, U04 and P01 re-pointed; ΔS −7, ΔW 0, ΔM +1, ΔP 0, L 10,471).
- **Should-fix, fixed:** the same placeholder and claim as above.
- **Should-fix, fixed in the drive record:** the drive's "sends swallowed" stands in for design §9's "friend's device offline" (an offline device's box queue still takes frames, so that leaves no debt); step 8 shows the module working after a sign-out and sign-in, not the reset's effect (a new photo's frames go either way). Both are now written down; the reset's effect on a device is NOT verified (these accounts cannot make a partly taken debt).
- **Beyond the spec, justified:** R-Q4 (design §9 risk 4 said Q03/Q04 would catch a module with its own frame sender; the module test builds its own, so only a shell test can), R-Q3, Q15-Q19.
- **Nits, left:** `_profile` is typed `BoxProfileSync`, as the shell's other module fields are typed by their class.

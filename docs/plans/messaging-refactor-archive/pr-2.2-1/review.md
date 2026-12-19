# PR 2.2-1 and the whole refactor so far: review record (2026-12-19)

All reviewers were Opus `reviewer` agents, read-only (code and `git show`, no test runs). Every finding below was fixed in the commit named, or is recorded as accepted.

## Round 1: two-axis review of 2.2-1 (`b2c688c3..67e8d0f8`)
- Standards: no behaviour drift. MAJOR: no test saw the shell listening to `SignalSender.indicatorsChanged` (removing `..indicatorsChanged.listen(notifyListeners)` would freeze the typing dots). Fixed in `2ae35ec2`: shell test "a typing frame taken from the peer notifies the shell's listeners once" + mutant G21. Judgement calls: `peerMessageArrived` misnamed (it runs for every shown message) → `messageShown`; a local list `send` shadowing the `send` method → `toSend`; the seven shell forwards (allowed by the design); the shell's own owed drop in the read report (left: no field forces it, design §2).
- Spec: requirements met. Gap: mutant I05 named the module test and the notification test together, so its kill proved nothing about the latter. Fixed in `2ae35ec2`: I05 names the notification test alone, I08 the module test.

## Round 2: two-axis review of the final PR head (`b2c688c3..64117094`), on the owner's request
- Both axes: no blocker, no major, no drift. P3s, fixed in `c6f3972a`: `_signals` beside `_signal` (renamed `_signalSender`), a duplicated inbound helper in `MessagingShell`, a stale mutant list in the test header, `frontend/docs/e2e-invariants.md` naming the old home of the owed confirmations, one program §7 sentence.

## Round 3: bug hunt over the whole refactor (`28d325a8..c6f3972a`), on the owner's request
Four reviewers, one slice each, asked for regressions a device or the wire can notice, with the old and the new line for each claim.
- 2.1-0 + 2.1-1 (AccountScope, CalmHolds, OpenChatTimeline): clean. 2.1-0 diffed mechanically (token rename, then `diff -r`: only declarations, moved types and imports left); 2.1-1 read line by line (writes by temp id hit the same row, list identity, cache timing, notify-before-cache order). Doc drift: `docs/architecture/messaging.md` §3 still named `_messages` (fixed in the docs commit after `c6f3972a`).
- 2.1-2 + 2.1-3 (BoxLinkSlot, FrameSender, ports): clean. Two minors with no visible effect: the 2.1-3 squash message says `friendPermitForTest` was deleted (it stays as a forward); `ConnectionProvider` now builds all links before one `attach` where it assigned them one by one (a null `_boxMedia` would wire none instead of five; it cannot be null there).
- 2.2-1 (runtime angle: E2E not wired yet, lazy init in dispose, timers after dispose, account switch mid-flush, the `onBoxReadsIdle` tear-off, wiring order): clean.
- Cross-cutting (every lifecycle method cell by cell with all module resets, `ConnectionProvider` call order on connect, reconnect, logout, revoked retire and a new device life, `late final` first touch, notify count and order per flow): clean. Minors with no visible effect: `Random.secure()` for the owed delay is built at the first touch of the module; route and seal read the provider on each call (it is never replaced or nulled); some clears run earlier inside one synchronous reset.

Result: no blocker and no major left after round 3.

# PR 2.2-1 (`SignalSender`): device drive and ledger record

## Device drive (2026-12-19, staging `:3100`, backend `059d5786`)

- **Web:** a release web build of the review-fix head `2ae35ec2` (`GIT_COMMIT=pr221`, footer `0.2.130 · pr221 · 2026-12-19T04:18:09Z`), built in a second detached worktree (`../fireplace-msg-2.2-1-build`), in headless Chromium with the standalone shim. Each origin was upgraded in place from `pr213`: service worker and Cache Storage dropped, site data kept.
  - Origins: `:8303` d210a (A), `:8304` d210b (B), the chat between them.
  - The receipts-and-typing switch turned ON on both for the drive, OFF again at the end (as found).

| # | Surface | Step | Path through `SignalSender` | Result |
|---|---|---|---|---|
| 1 | A | Settings footer after the upgrade | | `0.2.130 · pr221` |
| 2 | A → B | A types in the open chat, does not send | `typing` → `send` (live) on A; `_takeBoxSignal` → `showTyping` → `indicatorsChanged` → shell notify on B | B's header shows "pisze…" |
| 3 | B | 7 s later | the 6 s typing expiry timer raises | "pisze…" gone |
| 4 | A → B | A sends "typing probe" with B's chat open | own message; B's read scan → `markReadReported` → `send` (`rcpt r`) | A's tick turns ✓✓ in the read colour |
| 5 | A → B | B leaves the chat; A sends "pr221 delivered only" | B's store → `owe`; drain end → `onReadsIdle` → owed timer → `flushOwed` (`rcpt d`) | A: ✓ at 3 s, ✓✓ neutral (arrived) by 50 s |
| 6 | B | B opens the chat | read report of the shown chat | A's tick turns read colour |
| 7 | A | offline 5 s, online again, types | the reconnect, then `typing` | B shows "pisze…" again |
| 8 | A → B | A sends "after reconnect" while B shows the dots | `messageShown` in history | the message shows on B and the dots are gone |
| 9 | B | reload (a new app start), open the chat; A types | a fresh connect, then `showTyping` | B shows "pisze…" |
| 10 | A | switch OFF, types again past the 5 s throttle | `typing` returns on the switch | B shows nothing |

NOT driven:
- the voice-recording indicator (no microphone attached to this PC): pinned by the module tests (G09, I04) and the existing receipts tests;
- a logout and login (the drive accounts' passwords are not on file) and the owed confirmations across a sign-out: pinned by G16, G19 and the shell test;
- a paused (full) device after a typing frame (G10), Android (emulator and Samsung), the Xiaomi, iPhone.

## Mutant ledger
- Commit 2 (`4cc486b6`, old code behind the adapter): `--pr 2.2-1`, G01-G20 and I01-I07: 27 KILLED.
- Commit 3 (`67e8d0f8`): the whole ledger, 173 faults: see the PR.
- Review fixes (`2ae35ec2`): G21, I05 (notification test alone), I08 (module test alone), I03, N02, N03, E05: 7 KILLED.

## Recipes
- The web build: `.planning/build-web-2.2-1.ps1` (the 2.1-0 script with the worktree and label changed), served on `:8303`/`:8304` so the drive accounts' site data is reused.
- Typing on a Flutter web composer: `clickAt(220, 811)`, then `page.keyboard.type(...)` WITHOUT Enter keeps the text in the composer, which is what sends typing.

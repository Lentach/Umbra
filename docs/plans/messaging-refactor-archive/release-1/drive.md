# Release 1 (0.2.129): review and device drive, 2026-12-17

The release-1 review of program §4: the code review from the sub-phase start `f3b8722e^`, the device script of `docs/architecture/messaging.md` §10 compared row by row with `docs/architecture/messaging-baseline-0.2.128.md`, and the upgrade drive of program §3.6. Master `06012c16` (code = `525638a5`), built as 0.2.129 with `GIT_COMMIT=rel1-06012c16`. Nothing deployed by this drive.

## Code review (three Opus `reviewer` agents, diff `f3b8722e^...06012c16`)

| Axis | Verdict | Findings |
|---|---|---|
| Behaviour (old vs new code, reset tables, ordering, liveness, box links) | No drift | Two unreachable edge orderings (`seal` null-check order; box-link handover order when `_boxMedia!` throws); one stray import (`box_device_pause.dart` in `messaging_provider.dart`, comments only) |
| Spec (plan §3 rows 2.1-0 to 2.1-3, program §2.1) | All four rows met; no behaviour, wire or persisted-key change | W −2 and S −1 of 2.1-3 are partly wrappers (the shell still reads both providers through the ports and `_account.disposed`): without them W 12, S 67, still on target with no margin. L is 11,411 on `525638a5`, not 11,412 (docs fixed) |
| Standards (CLAUDE.md, program §3, handbook) | No code-rule breach | Plan row 2.1-1 claimed captured indexes stay (`replaceAt`); the send paths search again with `replaceFirst` (doc fixed). Judgement smells, left for later PRs: 5 hand copies of `conversationWith` beside `ChatDirectory`; 2 hand copies of `isLive` in `box_receipts.dart`; `TimelineRead` unused as a type; `boxFrameMode` public with no outside caller; `OpenChatTimeline.seedCache` test-only without `@visibleForTesting`; a stale comment inside a test body of `messaging_provider_cache_test.dart` |

No finding changes behaviour, so no code was changed for the release.

## Setup

| Item | Value |
|---|---|
| Backend | Staging `:3100` (`/version` 0.2.128 / `059d5786`); no backend change since prod `39e4116c` |
| Previous build | Prod 0.2.128 `39e4116c` (web release bundle; debug APK) |
| New build | 0.2.129 from `06012c16`: release web bundle; debug APK, build numbers 20131/20132 (20132 carries the Giphy key) |
| Web | Headless Chromium 420×860; A `bla1216` on `:8301`, C `blc1216` on `:8302`, a new first-contact account `rel1c1217` on `:8311` (staging CORS allows `:8301-8304`, `:8311` only) |
| Samsung | B `blb1216`; debug 20131 then 20132 installed over debug `88b7c0dc` (never uninstalled) |
| Emulator | A2 = `bla1216`'s linked device; old 39e4116c debug over `pr213`, then the new build |
| Switch | Receipts + typing ON on A and B at the start (left on by the baseline); turned OFF for steps 1-5 as in the baseline, ON again for step 6 onwards |

## Upgrade drive (program §3.6; script step 18)

On the previous build (web A, emulator A2): history from the baseline and the PR drives (50+ messages, media, voice notes); B sent `u1` and `u4` (unread 1 on both); web A queued `u2` offline (red "Ponów"); A2 queued `u3b` during an offline cold start. Then the new bundle was served on the same origin and reloaded, and the new APK installed over the old one.

| Surface | Shows |
|---|---|
| web A | Footer `0.2.129 · rel1-06012c16`. Unread 1 kept; whole history intact; `u2` still red. "Ponów" sent it once (new time, ✓✓). New messages both ways, once each |
| emulator A2 | No re-login; `firstInstallTime` unchanged; `u4` arrived as unread 1; history intact; an old voice note plays to the end; new messages both ways; still linked (gets A's sends) |
| Samsung B | `u2`, `u7`, `u8` once each, in order |

**F3 (pre-existing, not a regression).** On Android, a text sent during an offline COLD start (the server unreachable from launch) turns red and is GONE after the app restarts; it never reaches the peer. The chat also shows none of its history in that state. Reproduced three times on `umbra_drive`: sent and restarted on 0.2.128 → 0.2.129 (`u3b`), 0.2.129 → 0.2.129 (`u5b`) and 0.2.128 → 0.2.128 (`u6b`, the old build reinstalled with build number 20130). Not in the baseline (its step 9 ran on web only).

**F3 fixed before the release** (owner, program §2.1 item 23). Cause, from the emulator's diag log: `SEND_START {e2eInitialized: false}`. E2E is initialised only after `socketReady`, and `_encryptAndSend` failed a not-ready send BEFORE it wrote the decision-104 kept copy, so the red row lived in RAM only. The fix writes the kept copy first (`keep()` in `messaging_provider.send.dart`); test "a text sent before encryption is ready (an offline cold start, F3)…" in `messaging_provider_no_route_test.dart`, fault F301 (killed). Driven on `umbra_drive` (debug 20133): offline cold start, "F3 fixed 1" red; restart online: still red with "Ponów"; the tap sent it once; B got it once. The empty history during an offline cold start is unchanged (not part of F3).

## Device script, compared with the baseline

| # | Result | Difference from the baseline |
|---|---|---|
| 1 | Both arrive; A ✓ then ✓✓; A2 own copy ✓✓ (switch off) | none. With the switch ON, A2's own copies stay ✓ (the baseline shows the same from step 8 on) |
| 2 | Preview card on A, B, A2; text once | none |
| 3 | Photo, video, file, GIF, voice each way, once each, in order | web voice now plays on Android (0:02/0:09, 0:06/0:09): the F2 fix. A `*` tap sent one extra PING by mistake |
| 4 | Edit + "edytowano", ❤️ 1, reply quote, pin bar, unpin on B and A2 | none |
| 5 | "For me" stays on B and A2; "for everyone" gone everywhere | none |
| 6 | Off: no typing line. On: "pisze..." within 1 s, gone after B cleared; "Nagrywanie głosu..." shown, gone after cancel | none (the typing line of #360 is now driven) |
| 7 | Chip "Znikające · 10 sekund" on all three; the message gone on all | none |
| 8 | Red "Ponów" by 22 s; after the network came back the three went out WITHOUT a tap, once each, in order, and turned ✓✓ | differs, explained: offline about 27 s lets the browser flush the held frames (baseline F1); the F1 fix promotes a red row when the peer's receipt names it |
| 9 | Closed offline, reopened online: rows still red, nothing goes out (20 s); "Ponów" sends each once | none. A first try released the tab handle instead of closing the page: the rows went out and were promoted (F1 path, a tool artefact) |
| 10 | 5.2 MB video, offline 0.4 s after the pick: one row, one copy on B and A2 | none (cut not reproducible on localhost, as in the baseline) |
| 11 | New account invites B; B accepts ("Czat gotowy"); messages both ways once each | none; C's own copy stays ✓ (the baseline shows C ✓ too) |
| 12 | A2: ONE card "Umbra / You have a new message"; web reopened: unread 5, all five in order; B's ticks reach ✓✓ | none |
| 13 | Web sends appear on A2 | none |
| 14 | A2 force-stopped 10 min 25 s; at 5 s the row "s14 b2" unread 2; chat complete, in order | none; candidate 1 not seen |
| 15 | Run as `rel1c1217` ↔ `d210c` on `:8311` (the baseline passwords are not on file): the other account sees no chats; back: history intact, the unsent row gone (decision 104); B still got it (F1 leak, as in the baseline) | none |
| 16 | Hold-to-clear on B's chat → "Brak wiadomości"; "delete all local messages" → toast; rows stay without preview; a new message arrives | none |
| 17 | Muted on A2: no notification posted; list row with the muted bell, no count | none |
| 18 | See the upgrade drive above | n/a in the baseline |
| 19 | Web A: `SEND_DUPLICATE_BLOCKED`, `BOX_UNKNOWN_TYPE`, `DECRYPT_REFUSED_REVOKED_ORIGIN`, `BOX_RETRY_NO_ROUTE`, `BOX_HELD` all 0 (25 events, 0 failures; `BOX_UNSENT_CONFIRMED` 1). A2: 32 events, 0 failures. B: 89 events, 0 failures | none |
| 20 | Server log watch: at deploy | — |

An extra probe of the F1 path after a reload: a red row whose frame leaked when the page closed was promoted to ✓✓ on the reopened page (A, `f1x probe`).

## Not covered

- Web Push on web (headless), iPhone, the Xiaomi (published 0.2.120, left alone).
- A full queue and its probe, the relay and `rl`, a revoked device, a new device life, daily `alive` (the NOT-verified list of #360 minus first contact and the typing line).

## Recipes learnt here

- The web diag "Copy" cannot be read back with `navigator.clipboard.readText()` in headless Chromium (empty). Hook `navigator.clipboard.writeText` in the page before the tap and read the hooked value.
- An Android offline state for a drive: `adb reverse --remove tcp:3100` plus a force-stop (`svc wifi/data disable` does not cut `adb reverse`).
- `browser.close({name})` only releases the handle: close the page with `page.close()` inside `tab.run` while it is still offline.

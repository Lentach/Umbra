# Messaging refactor: archive of the lead's working files

A copy, made on 2026-12-16, of the lead's gitignored working folder `.planning/messaging-refactor/` (main checkout only). It is here so the research survives a lost disk or a new checkout. The live folder may be newer; if it is missing, read this copy.

**Trust.** These files are RAW research, written by helper agents in Phase 0 and Phase 1 against master `20abf630` (0.2.128). Line numbers drift as code moves. Code wins, then the committed program files (`../2026-12-15-messaging-refactor-program.md`, `-plan.md`, `-research.md`, `docs/architecture/messaging.md`), which carry only what the lead re-opened in the code. A claim found only here is a hypothesis: re-open the code before it enters a decision or a committed doc.

| File | What it maps | Trust |
|---|---|---|
| `claims.md` | The lead's own verdicts on the five claims, 16 map claims re-opened in code, and a "not verified by the lead" list | lead |
| `coverage.md`, `mutants.md` | Line coverage per file; the 18-mutant Phase 0 sample | lead (superseded by `scripts/messaging-mutants.mjs`) |
| `reading-notes.md` | Digests of the required reading (rules, decisions, traps) | lead |
| `fields.md` | Every field of `MessagingProvider`: writers, readers, clusters, the not-reset list | helper, with its own `## Verification pass` |
| `locks.md` | 83 locks, latches, epochs and serial chains; what breaks if one is lost; 9 SUSPECT rows | helper, with pass |
| `flows-outbound.md`, `flows-inbound.md`, `flows-topology.md` | Send, receive, first contact, handoff, sibling queues, step by step | helper, with pass |
| `keys-wire.md` | Persisted names, wire names, backend behaviours, delta since 0.2.120 | helper, with pass |
| `encryption-map.md` | The encryption layer by concern (cryptography, message storage, lifecycle) | helper, with pass |
| `surface.md` | Public members with their callers, the 18 test hooks, the 4 fakes, the 94 test files | helper, NO pass |
| `wiring.md`, `notify.md`, `external-research.md` | Box wiring and closures; the `notifyListeners()` sites; outside patterns | helper on a low-tier model, NO pass: least trusted |
| `designs/` | 9 designs for the three hardest seams (3 each: Timeline, Outbound, Wiring), 2 reviews of the plan, and the two reviewers' transcripts (round 2 is only there) | helper; the plan §2.1 and §7 say what was chosen and why |
| `tools/` | The scripts that produced the maps, and `pr-2.0-{3,4,5}-notes.md`: line-level facts the step-2.0 tests rest on; `web-drive-lib.js` and `web-drive-serve.mjs` (2026-12-22): the helpers of the OMP web drives; `gate-driver.mjs` and `gate-drive-lib.js` (the gate of 4a): the same from any shell, plus the staging server and an Android emulator; `hide-window.js` (2026-12-23): a web window that is really hidden; `slow-line.mjs` (2026-12-24): a slow, breaking or silent line for ONE device | scripts; notes verified by the helper and re-run by the lead |
| `drive-kit.md` | How the 2026-12-16 device drives were scripted: staging, release web in headless Chromium (standalone shim, mic, CDP websocket capture), adb helpers, Samsung quirks. No secrets | lead, used in the baseline and the F1/F2 drives |
| `pr-2.1-0/` | `review.md`: the independent review of PR #356 (release 1, prerequisites), verbatim, with what was done; `drive.md`: its device drive (calm line on demand, account switch, upgrade in place) and the recipes it added | lead; review by an Opus reviewer, every item resolved |
| `release-4-gate/` | The step-2.4 design gate (the receive side): the designers' brief, written 2026-12-21 on `34f93474`, and `repro-row15.md` (the account-switch bug, fixed by #388: cause, tests, device drive and its recipes); the designs, the reviews and their second round | lead; most cited lines re-opened on that tree after writing, not all |
| `release-3-gate/` | The step-2.3 design gate (2026-12-20): the brief, two designs of the outbox (one deep class vs a synchronous ledger under an async outbox), the two Opus reviews of both and their round-2 check of the synthesis. The choice is `../2026-12-20-messaging-refactor-release3-design.md` | designers and reviewers all on Opus high (result headers checked); every design claim re-opened by a reviewer |
| `release-2-gate/` | The step-2.2 design gate (2026-12-19): the designers' brief, six designs (two per PR, opposite constraints), the two Opus reviews of all six and their round-2 check of the chosen synthesis. The choice is `../2026-12-19-messaging-refactor-release2-design.md` | designers mostly on a smaller model than set (see that file §1); reviews by Opus reviewers who re-opened the code |
| `pr-2.2-1/` | `review.md`: the three review rounds (two-axis twice, then a four-slice bug hunt over the whole refactor) and what was fixed; `drive.md`: the device drive of PR 2.2-1 (`SignalSender`: typing shown and expired, read and arrived ticks, reconnect, a fresh start, the switch off) and its ledger state | lead |
| `pr-2.1-1/` to `pr-2.4-3/`, `pr-2.5-1/` to `pr-2.5-3/`, `pr-4a-rows-23-24-27/`, `pr-row-1/`, `-25/`, `-26/`, `-36/`, `-47/`, `-54/`, `-65/` and `-66/`, `pr-rows-32-34/`, `release-1/` to `release-3/`, `release-4a/`, `f5*/` | One folder per PR or release: `drive.md` is its device drive with the recipes it added, `review.md` its reviews where kept | lead |
| `release-0.2.137/` | `drive.md`: the web version as a whole; `android.md`: the Android version over 0.2.132 on Android 11, 15 and 16 and on a real Xiaomi, and over 0.2.120 by the app's own offer, with the recipe for the next one; `way-back.md`: what older code does with newer data, and how a way back is built | lead |
| `release-0.2.139/` | `drive.md`: the web version as a whole, over a profile of 0.2.137 and back; the recipe for driving the very bundle that is published | lead |
| `release-0.2.140/` | `android.md`: the Android version over the published 0.2.137 on Android 11, 15 (a real Samsung) and 16, the message box before and after its cure, five recipes; `way-back.md`: why the plain code of 0.2.137 is enough this time | lead |
| `release-0.2.142/` | `drive.md`: the web version over a profile of 0.2.139 and back, a device whose waiting messages ran out, the first tap before and after; recipes: a tap with the accessibility tree off, a device that misses messages | lead |
| `release-0.2.143/` | `drive.md`: the web version over a profile of 0.2.142 and back, the passcode while the server is away before and after, the friendship code that moved; recipe: a passcode typed before the server answers | lead |
| `issue-376/` | `drive.md`: #433 on a Samsung, before and after: how long the thread that draws works for a message (from the kernel) and how the frames came (from the display); what its everyday part was, and what the next Android gate still has to play | lead; whoever measures smoothness or makes the next Android version |
| `baseline-f1-f2/` | `findings.md`: the evidence (websocket capture, MP4 box dump, logcat), options weighed and dead ends behind PR #355; `review.md`: the code review of that PR, verbatim, with what was done | lead; review by an Opus reviewer, every item resolved |

Not copied: the scripts' JSON and text outputs (about 5 MB, reproducible) and `lead-notes.md` (working memory; its lasting content is in `../2026-12-15-messaging-refactor-lead-handbook.md`).

Chosen from `designs/` (plan §2.1): timeline = `TimelineMin` as written; sending = layered (`OutboundLayered`); wiring = constructor ports (`WiringPorts`). A "SendLedger" PR was removed after review as a bag of fields.

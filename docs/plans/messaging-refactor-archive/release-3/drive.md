# Release 3: review and device drive, 2026-12-21

The release-3 review of program §4 (owner's go, §2.1 item 43: "go for release 3, samsung first, drive the calm hold"): the code review from the live release `b902ad52` (web 0.2.132) to master `93f3bce1` (app code = `e4a0280b`: PRs 2.3-1 #374, #375, 2.3-2 #377, #378), the device script of `docs/architecture/messaging.md` §10 compared with `messaging-baseline-0.2.128.md` and `../release-2/drive.md`, the upgrade and rollback drive of program §3.6, and the calm-hold and unfriend rows that `../pr-2.3-2/drive.md` could not drive. Nothing deployed by this drive.

## Code review (three Opus `reviewer` agents, diff `b902ad52...93f3bce1`)

| Axis | Scope | Verdict |
|---|---|---|
| Behaviour | old vs new send code joined and diffed (`message_outbox.dart` vs the four deleted parts), stored records, reset arms, notifications, kept-copy and record keys, wire, liveness, F1/F3/F5 | No drift; five JUDGEMENT notes (a per-provider temp id counter, the open chat read once, a lazy `_outbox` built at teardown, reset order inside one synchronous method), none visible |
| Spec | plan §3 step 2.3, §4 (S 21, W 8, M 13, P 120, L 7,815: equal to the baseline), release-3 design, §2.1 items 35-43, §3.5 | Met. Every persisted string literal and both payload maps are byte-identical, so web 0.2.132 reads what this release writes (rollback safe) |
| Standards | CLAUDE.md, program §3, handbook §2-§4, direction check, stale names | One HARD: `traps.md:90` pointed at a deleted file. Fixed with this record, with three stale lines in `docs/architecture/messaging.md` and two program §6 headlines |

## Setup

| Item | Value |
|---|---|
| Backend | Staging `:3100`, `/version` 0.2.128 / `059d5786`; no backend change in the range |
| Old build | `b902ad52` (web 0.2.132, live): web `rel3old-b902ad52`; debug APK build number 20138 (Samsung 22138, `umbra_drive` 24138). Worktree `../fireplace-rel3-old` |
| New build | `93f3bce1`: web `rel3-93f3bce1`; debug APK 20139 (22139 / 24139). Worktree `../fireplace-rel3-new`. Footer `0.2.132 · rel3-93f3bce1` |
| Samsung | `R8YW3175YJY`, B = `blb1216`, debug 22137 (`5b04e2ac`) before the drive; never uninstalled (`firstInstallTime` 2026-11-26 kept) |
| Emulator | `umbra_drive`, A2 = `bla1216`'s linked device, 24137 before; `firstInstallTime` 2026-12-01 kept |
| Web | omp's Chromium, 420×860. New build: `ch3a` (:8311), `ch3b` (:8312), `ch3c` (:8303 after its upgrade). Old build: `ch3c` (:8303 before the upgrade), `ch3d` (:8304), `ch3e` (:8302). All five are throwaway staging accounts, never enrolled; password in gitignored `.planning/messaging-refactor/drive-rel3-accounts.json` |
| Switches | A2's receipts and typing were OFF (default) for steps 1-5, turned ON for step 6 on; the Samsung's were ON |

## Rollback and upgrade drive (program §3.6; script step 18), the Samsung first

| Step | Samsung (B) | Emulator (A2) |
|---|---|---|
| Rollback: old 22138 / 24138 installed OVER the 2.3-2 debug | history intact (pictures, o/p/q/k232 rows), no re-login; the list preview loads a few seconds late, as on the new build | history intact, no re-login |
| On the old build | `u0` both ways once. Backend paused 55 s, then `u2-red-old` sent: red "Ponów" at 15 s; after unpause it stayed red and did not go | `u1-unread-old` sent while B sat on the list: B's list "1". Backend paused 55 s, `u3-red-old-A2`: red |
| New 22139 / 24139 installed OVER, backend still paused, then unpaused | no re-login; unread 1 kept; `u2` still red, not sent by itself | no re-login; `u3` still red, not sent by itself |
| "Ponów" on each | `u2` sent once; A2 shows it once | `u3` sent once; B shows it once |
| Web (`ch3c` :8303) | on the old bundle: `x1`/`x2` both ways with the new-build `ch3a` (first contact old → new, accepted on new); backend paused 58 s, `x3` red. The new bundle served on the same origin, browser cache cleared, reloaded: footer `rel3-93f3bce1`, `x3` still red, nothing sent by itself; "Ponów" sent it once (ch3a: unread 1) | |

## Device script on the new build, compared with the baseline and release 2

| # | Result | Difference |
|---|---|---|
| 1 | Text both ways once (Samsung ↔ A2; web ch3a ↔ ch3b; old ↔ new web) | none |
| 2 | Web: "a1 link https://example.com" → card "Example Domain" on the receiver; text once | none |
| 3 | Samsung → A2: voice 0:27 (plays on A2, 0:11/0:25 mid-play), photo from the Google photo picker, GIF (Giphy); each once on A2. A2 → Samsung media not driven (emulator microphone) | none on the driven half |
| 4 | Samsung: ❤️ on a row, edit (+ "edytowano"), reply quote, pin: all on A2. Unpin from A2: gone on the Samsung | none |
| 5 | "Usuń u mnie": gone on the Samsung, kept on A2. "Usuń dla wszystkich": gone on both | none |
| 6 | With A2's switch OFF the Samsung showed no "pisze…" (both must be on: by design). Switch ON: "pisze…" on the Samsung, gone after clearing. Recording: "Nagrywanie głosu…" on A2 (and in the Samsung's own header, `header.dart:111`) | none |
| 7 | 9 s timer from the Samsung: chip "Znikające · 9 sekund" on both, countdown on A2 (6 s left), gone on both; timer off again | none |
| 8 | Samsung, three runs: backend paused 52 s, three texts → red "Ponów"; 35 s after unpause still red, nothing by itself; "Ponów" on each → ✓✓ once each, in tap order, on both sides | none vs `../pr-2.3-2/drive.md` S8 |
| 9 | Samsung, three runs: backend paused, two texts red, app force-stopped, backend back, relaunched: both rows back red (kept copies), nothing by itself; "Ponów" each → once each | none |
| 10 | Web ch3a → ch3c, three runs: a 0.5 MB video, the browser offline 400, 100 and 1,500 ms after the pick, back after 20 s. Runs 1 and 3: out before the cut, one copy each. Run 2: the row failed ("Ponów"), C had nothing; one "Ponów" → exactly one copy | none vs 2.3-2 row 4 |
| 11 | New build: ch3a ↔ ch3b and ch3c (old) → ch3a (new): invite by handle, accept, messages both ways | none; old ↔ new also works |
| 12 | A2 at home: the Samsung sent five; ONE notification record (`when=` 18:37:56); A2 reopened on the chat: all five, in order | none |
| 13 | NOT driven: web A `bla1216` is not on this machine's browser profile | — |
| 14 | A2 force-stopped 19:10; the Samsung's five went at 19:15-16; cold start 19:23 (the backend was down, see below): list at once; after the backend came back, all five once, in order, the Samsung's ticks orange ✓✓ | none |
| 15 | Web ch3a: a red "a15 unsent" (backend paused); logout keeping data → `ch3e` logged in on the same tab: none of A's chats (its own-key banner, as the baseline's C); back to A: history intact, `a15` gone (decision 104) | none |
| 16 | Samsung: hold-to-clear on the empty `blc1216` chat → "Brak wiadomości". Web ch3c: "Usuń trwale wszystkie lokalne wiadomości" → chats kept, messages gone; ch3a's next two messages arrive | none |
| 17 | A2 muted `blb1216` for 1 h; the Samsung sent two: no new notification record (only 18:37:56); list row with the muted bell and the count 2 before opening (the baseline did not observe the count before opening) | none |
| 19 | Samsung current session 74 events / 0 failures; durable: `BOX_ROUTES`, `STORAGE_NOT_PERSISTENT {supported:false}`, `SEND_FAIL device list not looked up this connect` (a step-9 red row). Web persisted logs: `SEND_DUPLICATE_BLOCKED`, `BOX_UNKNOWN_TYPE`, `DECRYPT_REFUSED_REVOKED_ORIGIN`, `BOX_RETRY_NO_ROUTE`, `BOX_HELD` 0 on ch3a, ch3b, ch3c | none |
| 20 | Server log watch: at deploy | — |

## Calm hold and unfriend (not drivable in PR 2.3-2; recipe: `../pr-2.1-0/drive.md` § Recipes)

Driven on the new build (ch3a/ch3b) and, as the oracle, on the old build (ch3c/ch3d, then ch3d/ch3e).

| Step | New build | Old build |
|---|---|---|
| B's backup forced up (`contact_backups.rev` 2), B "reinstalled" (origin data cleared), logged in | A shows "ch3b pisze z nowego urządzenia lub przeglądarki. Dotknij, aby odebrać." | same |
| A sends without tapping the line | calm waiting row: clock, "Czeka: dotknij linii o nowym urządzeniu", no "Ponów"; B gets nothing; kept across a reload | same |
| A: profile → "Usuń kontakt" → "Usuń" | chat and line gone, list empty; a red snackbar "Nie możesz pisać do tego użytkownika" flashes from the chat screen's auto-pop (`chat_detail_screen.dart:525-537`) | same, snackbar included |
| A re-invites B | pending on A; B never shows it; B still lists A, and B's "b3 after unfriend" never shows on A | same |
| Later | B is back on A's list with no accept from B; the chat holds ONLY the discarded "a2 waits", now red with "Ponów" | same (`o2 waits old`, after a reload) |

Both are pre-existing defects, filed as #380 (kept copies survive unfriend and clear) and #381 (half-friendship after an unfriend during a calm hold), program §10 rows 13 and 14. Not a release-3 difference. "Ponów" on the resurrected row was not tapped.

## B2's failed invite (`../pr-2.3-2/drive.md` § NOT driven): a product bug, fixed in PR #379

Cause (helper, from staging logs, the DB and B2's own persisted diag): after the reset ceremony the client emitted `enrollDeviceAuthority` on the new socket before `socketReady`; the server dropped it unanswered, the client timed out after 20 s, and its in-flight guard threw away the valid second offer. While the enrolment is owed the server refuses the account's own device list, so the invite failed at once. Not caused by the hand-shortened deadline.

PR #379 sends the owed enrolment once from the `socketReady` handler, settles a pending answer as `socket_lost` when the socket goes, and never emits on a socket lost during the mint; two Opus review rounds, the last "No HARD findings."; CI 15/15 on `469eabdd`. Not merged.

Device drive of #379 (helper, staging web, bundle `pr379-469eabdd` on :8302/:8304, 2026-12-21 19:25-19:29 local): `r379a` enrolled (12 words), its origin wiped, "Rozpocznij reset" with the words, `deadlineAt` moved to now by hand, the server completed the request, and the client finished the reset without a reload. Same second: backend `REPLACED orphaned enrollment … version=2` (no REFUSED after it), client `RESET_REENROLL_PROMOTED {deviceId: 3, version: 2}` (no REFUSED or timeout); `account_authorizations` version 1 → 2, new DAK, devices `[3]`. The invite to `r379t` went out 19 s after the reset ended, was accepted, and one message each way arrived once. Evidence in gitignored `.planning/messaging-refactor/drive-379/`.

## Incidents during the drive

- Docker Desktop died twice (about 19:11 and 19:19): the first cause is unknown; the second was this session's own `Docker Desktop.exe` started as a bash background job, killed by the job's deadline. Staging was restarted with `docker start` (same containers, same 0.2.128 image). Sends in flight went red and were retried once each; step 14's cold start fell into the outage and was read after the restart.

## After the release: the fit study (Opus `reviewer`, read-only, owner item 44)

- **#379 fits the program.** A behavioural bug fix in `connection/**` (§5 allows it: failing test first, driven, CI green); `messaging-metrics.mjs --check` and the direction check pass on its tree (the metrics count only `MessagingProvider`); the only ledger fault in its files, F522, still applies and is KILLED. It adds one per-account field and one call at the single account-ready site (`connection_provider.dart:780`), which phase 3's per-account rebuild absorbs; no conflict with #371 (box-ready, not account-ready). Pre-merge conditions done on `ddbda7e0`: rebased, PR body rewritten, ledger faults F541-F543 (all KILLED), CI 15/15.
- **#380: fix now, small bug PR.** It also follows plain "clear this chat" (`_clearChatLocally` → `_purgeConversationsLocally`, `messaging_provider.events.dart:13-14, 63-71`; restore `_unsentBoxRows`, `message_outbox.dart:2635-2645`) [INFERENCE, not driven]. Fix without the frozen layer: a `MessageOutbox` member dropping one chat's kept copies through the existing port (`signal_port.dart:112, 130`), called from `_purgeConversationsLocally`; keep `_endWaitingOfFriend` (K19); reword `e2e-invariants.md:39`. About 40-60 lines, 3-4 tests.
- **#381: design first, build in step 2.5** (it moves the six first-contact files). Rare (the friend unenrolled, warnings off, a reinstall with restore, unfriend before the tap). Binding an accept to our request needs a wire marker (owner, metadata-privacy log) or a session rule [INFERENCE]; B's side changes E15c. If a marker: phase 4.
- **#383** (one-time pre-keys before ready): users see nothing, self-heals via `preKeysLow`; not seen in either staging reset (keys arrived 0.12-0.18 s after the bundle). Proper fix = one "account messages wait for ready" rule: the phase-3 design gate, as #371.
- **#384** (lost enrolment answer → pending DAK never promoted): does not heal; link/revoke fail until another 72 h reset. Fix outside the lock and the frozen layer: promote the pending DAK in `link_ceremony_controller.devices.dart:148-166` when it equals the verified list's `dakPub`. About 15 lines; likely not drivable.

## The fixes, shipped as web 0.2.134 (owner items 45-46)

| PR | Issue | Review | Drive (staging web) | Merged |
|---|---|---|---|---|
| #379 | B2's invite | 2 rounds, "No HARD findings."; ledger F541-F543 | reset → invite 19 s later | `0fe7b5ef` |
| #386 | #380 | 4 rounds (round 2 HARD: a send still running off screen; round 3: the attachment window, `stateForTest`), last "No HARD findings."; mutants Y01-Y09 and N06 re-pointed, all KILLED | calm-hold unfriend → re-invite → the re-created chat opens empty, 0 `boxunsent` keys (on 0.2.133 the discarded row came back red); offline red row → hold-to-clear → reload: nothing, the peer never got it; final head: text, video, GIF once each | `9727ea9a` |
| #385 | #384 | 2 rounds (round 1 HARD: the signer not re-armed), last "No HARD findings." | reset → link a second web device (stage signed under the post-reset DAK) → revoke → invite and messages; the lost answer itself cannot be staged | `e96caa5a` |

Release `ca30e7a9` (0.2.134): the release bundle upgraded in place over the #386 bundle; text both ways and an offline send flushed once. No phone (both busy).

## Recipes learnt here

- **Samsung/emulator by content-desc** (helpers in gitignored `.planning/messaging-refactor/rel3/adbh.py`, `runs.py`): send = the node "Wyślij wiadomość"; an empty composer has no desc, tap right of "Otwórz panel emoji"; a long-press is `input swipe x y x y 900`; the message menu reads "Odpowiedz / Kopiuj / Edytuj / Przypnij / Usuń"; delete offers "Usuń u mnie / Usuń dla wszystkich"; the chevron left of the composer opens the tray (clear, timer "Znikające wiadomości", Załącznik → Galeria/Aparat/Plik, GIF).
- **Timer wheel:** `input swipe 898 1800 898 1000 2000` on the seconds column set 9 s ("Wybrany czas: 9 sekund").
- **Android diag:** Settings → Prywatność → long-press the top shield 1.5 s → hacker mode; scroll to "E2E Diagnostic Log" ("Current session: N events · failures: M", durable list).
- **Rollback check on Android:** build the OLD tree with a HIGHER build number than the device's and `install -r` it; then the new tree with a higher one again.
- **Web on canvas (omp's Chromium):** `tab.clickAt` with the `../pr-2.1-0/drive.md` coordinates; scroll with `page.mouse.wheel` inside `tab.run` (`tab.scroll` does nothing on the canvas); a video goes in through `page.waitForFileChooser` around a click on the tray's paperclip (236, 807); the persisted web diag is `localStorage['flutter.e2e_diag_persist_v1']`, per ORIGIN, not per account.

## Not covered

- Step 13; A2 → Samsung media; Web Push (headless); the Xiaomi (release gate for the APK, after the release); iPhone.
- "Ponów" on a row resurrected by #381.

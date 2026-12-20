# Release 2: review and device drive, 2026-12-20

The release-2 review of program §4: the code review from the sub-phase start `74eb874a` (web 0.2.130, live), the device script of `docs/architecture/messaging.md` §10 compared row by row with `docs/architecture/messaging-baseline-0.2.128.md` and `../release-1/drive.md`, and the upgrade drive of program §3.6. Master `94ba4468` (code = `293e806f`), built with `GIT_COMMIT=rel2-94ba4468` (footer `0.2.130 · rel2-94ba4468`; the version bump comes with the release). Nothing deployed by this drive.

## Code review (three Opus `reviewer` agents, diff `74eb874a...94ba4468`)

| Axis | Scope | Verdict |
|---|---|---|
| Behaviour | old vs new code, reset tables, liveness, notification order, the F5 fixes across the moves, persisted and wire shapes | No drift; no P1/P2 |
| Spec | plan §3 rows 2.2-1 to 2.2-3, §4 targets, program §2.1 items 25-31, E19m/n/o, #365, #368, #371 | Met; no P1/P2 |
| Standards | CLAUDE.md, program §3, handbook §2-§4, the smell baseline | No hard breach; one P2 |

Behaviour:
- No new finding. Out of range: `ActionSender.send` owes a frame without re-checking the account after the await (the old `_sendBoxAction` had the same gap; `box_send.dart` checks it).
- [INFERENCE] On an account reconnect the box may turn ready before `refreshBoxDeviceLists`: `retryNow` then throws "not looked up" and the retry moves one ladder step; the next refresh sends anyway.

Spec:
- Numbers at `94ba4468`: S 43 ≤ 48, L 10,471 ≤ 10,500 (29 to spare), W 9, M 11, P 120; `--check` and the direction check pass; all 245 mutant anchors match once.
- P3: `BoxSession` callbacks went 17 → 18 (`onEachReady`, #367) while plan §4 and the architecture doc said 17; the architecture doc named `_announcingProfile` / `_syncingProfile` as shell fields. Both fixed with this record.
- P3: three of the four new M modules still depend on the shell (the seals as closures, `_boxLists` via `FrameSender`): accepted by item 25 and listed on each PR; the release form must not read M 11 as eleven finished modules.
- P3: the release holds six merged PRs against the cap of five; three were the owner's bug fixes (items 26-30), release 1 also had six.

Standards:
- P2: four reset call sites have no deletion mutant and no shell test: `_signalSender.reset(SignalReset.disconnect)`, `_signalSender.reset(SignalReset.dispose)`, `_owed.reset(SendReset.dispose)`, `_actions.reset(SendReset.dispose)` (handbook §2: "a mutant that DELETES the call").
- P3 stale comments after E19m: the react/edit/pin docs in `box_actions.dart`, `boxActionFailures`, `box_outbox.dart:25`, the `resendOwedFrames` doc; stale test headers in `action_sender_test.dart` and `owed_frame_ladder_test.dart`.
- P3 duplication: the liveness check in `SignalSender` beside `AccountView.isLive`; "peer of a chat" in `box_pump.dart` / `box_receipts.dart` beside `ChatDirectory.peerOf`; the owed-peers / owed-siblings split loop three times; the `_deliver` copy in `ProfileSync` (accepted until release 5).
- P3 speculative: the `ProfileSync` interface unused as a type; unused `random:` / `scale:` parameters; `SendReset` now shared by three modules. The release-1 judgement list all still stands.

No finding changes behaviour, so no code was changed for the release. Doc drift fixed in the same commit as this record (architecture doc callback count and moved fields, plan §4 baseline). The P2 test gap: tests-only PR #372 (owner, item 32; mutants X01-X06 killed). The P3 comment/smell items stay candidates for the PRs that touch those files.

## Setup

| Item | Value |
|---|---|
| Backend | Staging `:3100` (`/version` 0.2.128 / `059d5786`); no backend change in the range, none since prod `39e4116c` |
| Previous build | `74eb874a` (web 0.2.130, live): release web bundle `rel2old-74eb874a`; debug APK build number 20134 |
| New build | `94ba4468`: release web bundle `rel2-94ba4468`; debug APK 20135. Both built in detached worktrees (`../fireplace-rel2-old`, `../fireplace-rel2-new`) |
| Web | Headless Chromium 420×860 with the standalone shim and the box-send hook of `../f5b/drive.md`. A `bla1216` on `:8301`; **C `blc1216` on `:8302` stands in for B** (the Samsung is busy, owner); `d210a` / `d210c` on `:8303` for steps 11 and 15 (their password is on file; bla1216's is not) |
| Emulator | A2 = `bla1216`'s linked device; debug 20134 over 20133, then 20135 over 20134 (never uninstalled; `firstInstallTime` 2026-12-01 kept) |
| Friendship | A and C were not friends: C looked up `bla1216#4278` on the OLD build and A accepted ("Czat gotowy"); this is the first contact the upgrade drive carries over |
| Switch | Receipts + typing ON on A; OFF on C for steps 1-5 (no read receipt from C), ON from step 6 |

## Upgrade drive (program §3.6; script step 18)

On the previous build: u0 both ways; A sent `u2` with its box sends swallowed (red "Ponów" at 15 s); C sent `u1`, `u4` (A's list unread 2); A2 sent `u3` during an offline cold start (red; the chat showed "Brak wiadomości" in that state, the known pre-existing empty history). Then the new bundle was served on the same origins (browser cache cleared, site data kept) and the new APK installed over the old one while A2 was still offline.

| Surface | Shows |
|---|---|
| web A | Footer `0.2.130 · rel2-94ba4468 · 2026-12-20T00:16:49Z`. Unread 2 kept; history intact; `u2` still red and not sent by itself; "Ponów" sent it once (new time 01:26, ✓✓); C got it once |
| emulator A2 | No re-login; unread 3 (u0 reply, u1, u4, never read on A2); all rows plus A's own `u2`; `u3` still red, "Ponów" sent it once; the old history with blb1216 intact (links, file, image, video); an old image opens full screen |
| web C | `u2`, `u3`, then `u5` back to A: once each, in order |

## Device script, compared with the baseline and release 1

| # | Result | Difference |
|---|---|---|
| 1 | s1 both ways once; A ✓ then ✓✓ (C's switch off) | none |
| 2 | Preview card on A, C, A2; text once | none |
| 3 | Photo, 4 s video, `.txt`, GIF (C after the one-time Giphy consent), voice each way; once each, in order, on A, C, A2; a web voice plays on A2 (0:01/0:03 → 0:03/0:03) | none |
| 4 | Edit + "edytowano", ❤️ 1, reply quote, pin bar on C ("Ty") and A2; C's unpin removes it on A and A2 | none |
| 5 | "For me" gone on A, kept on C and A2; "for everyone" gone on A, C, A2 | none |
| 6 | "pisze..." within 1 s, gone after clearing; "Nagrywanie głosu..." gone after cancel; with both switches on, A's row turns orange ✓✓ (read) | none |
| 7 | Chip "Znikające · 10 sekund" on A, C, A2; the message counted down and is gone on all three | none |
| 8 | Offline ~22 s: three red "Ponów"; network back: out WITHOUT a tap, once each, in order, orange ✓✓ | none vs release 1 (CDP offline keeps the socket; the browser flushes; F1 promotes) |
| 9 | With box sends swallowed: two red rows, page closed, reopened: still red, nothing out in 20 s; "Ponów" sent each once, in tap order | none. A first try with CDP offline + `page.close()` leaked both frames (they reached C and were promoted on reopen): the release-1 tool artefact, see Recipes |
| 10 | 5.2 MB video, offline 0.4 s after the pick: one row, one copy | none (the cut is not reproducible on localhost) |
| 11 | On the NEW build: `d210a` looked up `blc1216#5252`, C accepted ("Czat gotowy"), d210a's profile photo showed on C right after the accept, messages both ways once | none; the photo after an accept is the 2.2-3 path |
| 12 | A2 at home: ONE card "Umbra / You have a new message"; A's tab reopened: unread 5, all five in order; C's ticks orange ✓✓ | none |
| 13 | Every A send appears on A2 | none |
| 14 | A2 force-stopped 10.5 min; cold start: splash at 3 s, row "s12 msg5" unread 5 at 6 s, "s14 c2" unread 7 by 10 s (5 never opened on A2 + 2); chat complete, once each, in order | none; candidate 1 not seen |
| 15 | On `d210a`: a swallowed "s15 unsent" red; logout (data kept) → `d210c`: no d210a chats (d210c's own-key banner: it re-mints on a new origin, as the baseline's C); back to d210a: history intact, the unsent row gone (decision 104); C never got it | none |
| 16 | On C: hold-to-clear → "Brak wiadomości"; "delete all local messages" → toast; rows stay without preview; A's next message arrives | none (the baseline saw no toast; this run did) |
| 17 | A2 muted for 1 h: no notification record; list row with the muted bell, no count | none |
| 18 | See the upgrade drive above | n/a in the baseline |
| 19 | Current sessions: web A 36 events / 0 failures, C 132 / 0, d210a 71 / 0, A2 34 / 0; `SEND_DUPLICATE_BLOCKED`, `BOX_UNKNOWN_TYPE`, `DECRYPT_REFUSED_REVOKED_ORIGIN`, `BOX_RETRY_NO_ROUTE`, `BOX_HELD` 0 on each | none |
| 20 | Server log watch: at deploy | — |

## The release's own behaviour changes, on the release build

| Probe | Result |
|---|---|
| E19m + E19n: A pins with box sends swallowed, then only the box socket is closed | The pin stands on A past 18 s with no snackbar, C has none; after the box-only reconnect the first box send went 2.0 s later and C shows the pin |
| E19o: A deletes for everyone with box sends swallowed | The message stays on A and on C; at ~16 s the snackbar "Nie udało się usunąć wiadomości u wszystkich. Spróbuj ponownie." |

## APK 0.2.131: the Xiaomi smoke on prod (release gate, item 9)

The signed `umbra-0.2.131.apk` (tag `v0.2.131` on `9d34ea19`, SHA256 `c17f423ab027…`) went over the Xiaomi's published 0.2.120 with `install -r` (versionCode 20131, `firstInstallTime` 2026-12-02 kept). Two throwaway prod accounts, the Xiaomi and a headless web tab, both deleted afterwards ("Usuń konto"; prod DB rows for both usernames: 0).

| Check | Result |
|---|---|
| Invite + accept, text both ways | once each |
| Push with the app killed (`am kill`) | "You have a new message" arrived; the tap opened the app |
| Voice both ways | played on both (web 0:02/0:09; Xiaomi logcat ExoPlayer/AudioTrack) |
| Photo both ways | once each (MIUI gallery picker) |
| Delete for everyone | gone on both sides |
| 5 s timer | counted down ("2s") and gone |
| Xiaomi diag | 52 events, 0 failures |

Published after the pass: `~/fireplace/apk/umbra-0.2.131.apk` + `.sha256` (`sha256sum -c` OK, HTTPS 200 `application/vnd.android.package-archive`); `ANDROID_APK_VERSION_CODE=20131`, `_NAME=0.2.131`, `_URL` set in the VM `.env` (old file: `~/fireplace/.env.bak.pre-apk-0.2.131`), `./deploy-backend.sh` (backend code unchanged since `39e4116c`; `/version` 0.2.131 / `1ffa2f5b`, android block 20131); post-deploy smoke PASSED, 10-minute log watch 0 lines. The Xiaomi is left on 0.2.131 at the login screen.

## The Samsung, after the release (owner freed both phones)

Post-release evidence, not a gate (item 32). B = the Samsung `blb1216` on staging, debug 20135 (`rel2-94ba4468`) installed over 20132 (`rel1-06012c16`) with `install -r` (`firstInstallTime` 2026-11-26 kept); A = web `bla1216` (release bundle `rel2-94ba4468`, `:8301`), A2 = `umbra_drive` 20135.

| # | Result | Difference |
|---|---|---|
| 18 | On 20132, offline: a cold start kept the list; A's `bu1` unread; `bu2`, sent during that offline cold start, went red. `install -r` of 20135 about a minute later: history and the unread `bu1` kept, no re-login; **`bu2` gone on B and never reached A** | `bu2` lost; cause below |
| 1 | Text both ways once | none |
| 3 | Voice both ways (played), photo both ways (Google photo picker on the Samsung) | none |
| 4 | ❤ reaction, edit + "edytowano", pin and unpin seen on A and A2 | none |
| 5 | Delete for everyone gone on A, A2, B | none |
| 6 | "pisze…" then cleared; "Nagrywanie głosu…" on A | none |
| 8 | Web A, first run: CDP offline, three red rows; network back: still red after ≥ 32 s; "Ponów" sent each once. Rerun at 22 s offline: two red rows went out without a tap, once each | the first run differs from row 8, the rerun matches it. [INFERENCE] the first offline lasted long enough to drop the socket, and a row whose frame never left waits for "Ponów" (row 9); its length was not recorded |
| 9 | B: a red row from an offline cold start survived a force-stop and a restart; "Ponów" delivered it once | none |
| 12 | A2 in the background: B's five messages left ONE notification record | none |
| 16 | B: hold-to-clear → "Brak wiadomości"; "Usuń trwale wszystkie lokalne wiadomości" → rows without preview; A's next message arrives | none (no toast seen) |
| 17 | A2 muted blb1216 for 1 h ("Wyciszono"); B sent two: no new notification record; list row with the muted bell, no count | none |
| 19 | B current session 14 events / 0 failures; durable since the build: `ENCRYPT_OVERLAP` ×1 (the serialized-encrypt overlap probe, not a failure), `STORAGE_NOT_PERSISTENT {supported: false}`, `BOX_ROUTES` | none |

**The lost `bu2` (row 18).** Cause [INFERENCE, not verified on the device]: F3. 20132 is `rel1-06012c16`, and the F3 fix `1c8dba69` ("a send made before E2E is ready is kept on the device") is not its ancestor (`git merge-base --is-ancestor`). Before that fix, an app started with no network never initialised E2E, `_encryptAndSend` failed the send before writing the kept copy, and the red row lived in RAM only (the commit message); `bu2` is that case. Not read: 20132's diag (`SEND_START {e2eInitialized: false}` would prove it).
- Control on 20135: a red row from an offline cold start survived `install -r` of the same APK, an offline relaunch and the reconnect; "Ponów" sent it once.
- Not isolated: whether 20135 loads a kept row that 20132 DID save (A2's `u3` above covers 20134 → 20135 only).

Not driven on the Samsung: steps 2, 7, 10, 11, 13, 14, 15.

**The web crash rollback reaches the Signal session (#329, evidence comment 7878901730).** Closing web A's last headless tab ended the browser process. On reopen, A showed its three delivered rows red again, and B's next five messages read "Nie można odczytać tej wiadomości na tym urządzeniu" (`DECRYPT_BAD_MAC`, `BOX_DECRYPT_FAILED {rule: badMac}`, `SESSION_RESET_SKIPPED {reason: boxOnly}` ×5). The next message decrypted; A2 holds all five. Not a 0.2.131 regression: release 2 changed no storage code.

## Not covered

- The Samsung steps listed above; the release itself used a second web origin as B (item 32).
- Web Push on web (headless), iPhone, the in-app update prompt on a device still on 0.2.120.
- A linked sibling for the profile photo, the sign-out reset's effect on a device, the refresh before a friend request (the NOT-driven list of `../pr-2.2-3/drive.md`).
- #371 (the box-ready gap) and #368 (RAM-only action retry) are known, filed, and not part of this release.

## Recipes learnt here

- **A never-sent row on web: swallow the box sends**, do not rely on CDP offline: with `page.setOfflineMode(true)` and `page.close()` inside `tab.run`, the two held frames still reached the peer (release 1's recipe says otherwise). The hook keeps the frame in the page, so the row stays red across close and reopen.
- **Hold-to-clear in headless Chromium needs a ~3 s mouse hold** (500 ms long-press, then the 1.5 s ring); 1.9 s showed only the tooltip, and puppeteer `touchscreen` did nothing.
- **Upgrade a web origin in place:** stop the old `http.server`, serve the new `build/web` on the same port, `Network.clearBrowserCache` over CDP, reload; check the footer label.
- **A2's diag:** Settings → Prywatność → long-press the shield → scroll → Copy; the emulator syncs its clipboard to Windows (`Get-Clipboard -Raw`).
- **An Android offline start:** `adb reverse --remove tcp:3100` alone keeps the live socket (a send still went out); force-stop, then launch with the reverse removed.
- **Keep a second tab open in the headless browser:** closing the last one ends the process, which the web app takes as a crash (the #329 rollback above).

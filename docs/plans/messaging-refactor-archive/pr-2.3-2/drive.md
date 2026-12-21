# PR 2.3-2 (`MessageOutbox`, the send code): device drive, ledger and the four lists

## Device drive (2026-12-20, staging `:3100`, backend 0.2.128 / `059d5786`)

- **Web:** a release web build of commit 3 `5b04e2ac` (`GIT_COMMIT=r232-5b04e2ac`, footer `r232-5b04e2ac` on every origin), built in the detached worktree `../fireplace-msg-2.3-2-build`, served on `:8301` (A = `r232a#2579`), `:8302` (B = `r232b#4448`) and `:8303` (B2, see the calm hold below). Headless Chromium with the standalone shim and a `WebSocket` proxy (offline = `setOfflineMode(true)` + close every socket, the CDP trap). The earlier staging accounts could not be used: this browser profile held none of their site data, and a login on a new device needs the old one. A and B are fresh throwaway accounts, registered and befriended for this drive (password in gitignored `.planning/messaging-refactor/drive-2.3-2-accounts.json`).
- **Emulator** `umbra_drive` (bla1216, the linked device of the release-2 drives): a debug APK of `5b04e2ac` installed OVER the 2.3-1 debug (20136, never uninstalled). The all-ABI debug APK (133 MB) did not fit the AVD's `/data`; the system-app updates of YouTube, Maps and Gmail were removed (`pm uninstall-system-updates`, our app's data untouched) and the `--split-per-abi` x86_64 APK installed: **versionCode 24137** (the split adds 4000 for x86_64), versionName 0.2.132.
- Commits 4 and 4b change no app behaviour (a test seam's device id, docs, comments), so the drive on `5b04e2ac` stands for the head.

| # | Surface | Step | Result |
|---|---|---|---|
| 1 | A ↔ B | a text each way | both arrive once; A ✓✓ |
| 2 | A → B | step 8, three runs: offline, 3 texts, online | each run as the baseline: the rows go red with "Ponów" while offline and stay red after the network is back (nothing goes by itself); "Ponów" on each sends it once; B shows all nine once each, in tap order; A ✓✓ |
| 3 | A → B | step 9, three runs: offline, 2 texts, the tab closed (`about:blank`) while offline, reopened online (page age 27-33 s) | both rows back, red, kept; nothing goes by itself; "Ponów" sends each once; B shows all six once each, in order |
| 4 | A → B | step 10, three runs: a 0.5 MB video, the network cut 150, 600 and 300 ms after the pick, back after 20 s | run 1: the row failed ("Ponów"), B had nothing; one Retry → exactly one copy on B, it plays. Runs 2 and 3: the video went out before the cut (✓✓), exactly one copy each on B |
| 5 | A → B | a photo picked while offline, then Retry online | the row failed ("Nie udało się załadować obrazu", "Ponów"); Retry → one copy on B |
| 6 | A → B | a text with a link (web, the `AccountView.token` proxy path) | preview card "Example Domain" on both; text once |
| 7 | emulator | first start on the new build (upgrade over 20136) | chat list as before (blb1216: 3 unread voice notes; blc1216: "d3 sent from A"), the pinned message, history and media |
| 8 | emulator → blc1216 | 3 texts in airplane mode | they went out (✓, timer 59m): airplane mode does not cut `adb reverse` (nor does `adb reverse --remove-all`: the open tunnel survives) |
| 9 | emulator → blc1216 | the backend paused (`docker pause`), 3 texts, unpaused after 30 s | as the web baseline: red "Ponów", nothing goes by itself after the backend is back; "Ponów" on each → ✓ once each |
| 10 | emulator | force-stop and relaunch | every row once, ✓, the countdowns not restarted (56-59m), last message "e8r3 three" |
| 11 | emulator → blc1216 | step 9 on Android: backend paused, 2 texts, the app killed, backend back, relaunched | both rows back red (kept copies); nothing by itself; "Ponów" each → ✓ once each |

### NOT driven

- **A calm-hold waiting row and an unfriend with waiting rows.** Both need the friend write gate closed for a friend; the only device path is a friend coming back under a new identity. B was put through the reset ceremony on `:8303` with its words (the staging `identity_reset_requests.deadlineAt` shortened by hand: a key younger than 6 h waits the full 6 h): B2 got new keys and the old B was logged out (`device_revoked`), as designed. B2 holds no contacts after the reset, and its invitation to A by handle failed at once ("Nie udało się wysłać zaproszenia"), so no frame under the new identity reached A and no calm hold formed. First-contact code is not touched by this PR; the failure is recorded here as an observation, cause not looked for. The moved code these two drives would reach (`SealFailure.calmHeld` → `_holdForGate`, `_retryJoinsLine`, `_endWaitingOfFriend`) is pinned by the pump, calm-send and friend-end tests and by K10, K11, K13, K19, O01, O04, O05, M06 (all KILLED on `5b04e2ac`).
- The receiving side of the emulator's sends (blc1216 has no live device; the box took every frame, ✓).
- The Xiaomi (holds the published APK). The Samsung was driven after the owner's word (§ The Samsung).
- Step 18 (the upgrade with a waiting row): no waiting row could be made (above). The upgrade itself is row 7.

### The Samsung (owner, program §2.1 item 40: "Test on the Samsung first, then merge")

2026-12-21. A debug APK of `5b04e2ac` (`--split-per-abi` arm64-v8a, **versionCode 22137**, versionName 0.2.132) installed OVER the 2.3-1 debug (20136, never uninstalled) on the Samsung `R8YW3175YJY` (blb1216). `adb reverse tcp:3100`. The peer is the emulator `umbra_drive` (bla1216, 24137). Offline means `docker pause fireplace-staging-backend-1`, checked with `docker inspect -f '{{.State.Paused}}'` (see the note under S7).

| # | Surface | Step | Result |
|---|---|---|---|
| S1 | Samsung | first start on the new build (upgrade) | chat list as before (bla1216 "b1 sent while Samsung off", 1 unread), history, voice, photo; no sheet |
| S2 | Samsung ↔ emulator | a text each way | both arrive once; ✓✓ |
| S3 | Samsung ↔ emulator | 🔥 and an edit from the Samsung; ❤️ and an edit from the emulator | both sides show "EDITED", "edytowano" and the reaction |
| S4 | Samsung → emulator | voice note (the phone's microphone, 0:15) | arrives as a 0:14 voice note on the emulator; it plays |
| S5 | Samsung → emulator | photo from the system picker | arrives and renders |
| S6 | Samsung → emulator | 14 s timer, then two texts from the emulator | the timer syncs to the emulator; the Samsung got both, the countdown started when the chat was opened, both gone 14 s later; timer switched off again |
| S7 | Samsung → emulator | step 8: backend paused 3 s, 3 texts | red "Ponów" at 13 s; after unpause all three went out and turned ✓✓. This is the F1 repair (baseline, `_promoteConfirmedUnsent`): the paused container still ACKs TCP, so the frames waited in its socket buffer, and the peer's receipts promoted the red rows. Live order on the emulator was 1, 3, 2 (the server processed the buffered frames after unpause); 1, 2, 3 after reopening the chat |
| S8 | Samsung → emulator | step 8: backend paused 50 s (socket down), 3 texts, unpaused, 40 s online | red "Ponów" at 9 s; still red after 40 s, nothing on the emulator; "Ponów" on each → sent once each, emulator shows 1, 2, 3 once |
| S9 | Samsung → emulator | step 9: backend paused 50 s, 2 texts (red), app force-stopped, backend back, relaunched | both rows back red; nothing by itself; "Ponów" each → once each on the emulator |
| S10 | Samsung | force-stop and relaunch | every row once (o/p/q/k 3/3/3/2), edits and reactions kept, the timed rows absent |

- A first `docker pause` issued from the eval shell never reached docker (no `pause` event in `docker events`), so the "o232" run went out online (✓✓); it counts only as S2.
- Another tool was driving the Samsung from 01:55 (`pl.defendu.dzwonek.debug` installed and in front; three `UiAutomationService already registered` crashes from colliding uiautomator clients). Umbra did not crash. The drive resumed after the owner's word.

### Cleanup

- Emulator stopped (its `adb reverse` went with it; `svc power stayon usb` stays set in the AVD, as after the earlier drives); the YouTube, Maps and Gmail updates stay removed (the AVD is a drive device). The next debug APK on it needs a versionCode above 24137.
- Web services on `:8301`-`:8303` stopped. Staging left up (it was up before).
- Samsung (2026-12-21): holds 22137; `adb reverse` removed; `stay_on_while_plugged_in` reset to 0.

## Post-merge two-axis review (owner, program §2.1 item 41: "two review axis")

2026-12-21, two `reviewer` agents (Opus high, headers checked) on `0401310b^..0401310b`. **Both: no behaviour change.** Spec diffed every old part file against its module region and found no `await` added or moved, the reset arms equal cell by cell, and 14 `changed.raise()` = 13 moved + the own sent row.

| Axis | Finding | Done |
|---|---|---|
| Spec, HARD | K26 kills a counter that never moves, not a second counter: with the restore counting apart, `messaging_shell_outbox_test.dart:162` stays green (restored −1, new −2), while after a restart both would be −1 | tests-only #378 (merged as `e4a0280b`): a restart test in `messaging_provider_box_send_test.dart` and mutant K30, KILLED by it alone |
| Standards, HARD | `frontend/CLAUDE.md:37` still listed `send`, `media send`, `resend`, `pump` as part files; `traps.md` placed `_markMessageFailed`'s sites in `send.dart` | fixed on master |
| Spec, JUDGEMENT | `_showSent` reads the open chat before notifying; the old code read it after | no listener switches chats inside a notify: not observable |
| Spec, JUDGEMENT | the early `_encryptionProvider!` in `_sendOverBox` is gone: a null provider would throw after the seal | the provider is never null once set: not observable |
| Standards, JUDGEMENT | calm hold and unfriend with waiting rows not driven on a device | owner-owed (item 40's summary) |
| Standards, JUDGEMENT | `sendTimer: sendBoxChatTimer` still reaches the shell | the known debt, PR 2.5 |
| Standards, JUDGEMENT | `_friendOfConversation` duplicates `ChatDirectory.peerOf` | a mutant anchor; collapse in a later PR |
| Standards, JUDGEMENT | four test members on `MessageOutbox`, and `mediaCrypto` without `@visibleForTesting` | recorded |
| Standards, JUDGEMENT | R03 killed by a private-state dump, D02 by a log-tag text | R03's record corrected (program §7 ledger); D02 recorded |
| Standards, JUDGEMENT | the moved log tag `[MessagingProvider] Voice retry failed` | verbatim move; recorded |

- Found while adding K30: an id named `K27` already existed ("a message shown in the chat does not notify"), and the mutant script does not reject a duplicate id. K30 took the next free one.

## Mutant ledger

- Before the ledger: every `find` applies once, 337/337 (R11 retired).
- Commit 3 `5b04e2ac`, detached worktree `../fireplace-msg-2.3-2-c3`: `--pr 2.3-2` 72/72 KILLED; the 37 re-pointed older ids (M01 M02 M03 M06 M08 M09 M10 M16 M17 R01-R03 N04 N05 N07 N16 O01 O02 O04 O05 O06 U01-U07 U11 F102 F103 F105 F301 P05 E06 E09 F508) 37/37 KILLED.

## The four lists

1. **Members deleted or created.** Deleted from the shell: the parts `box_pump`, `box_send`, `box_resend`, `box_media_send` and the adapter `outbox_adapter` (`_OutboxAdapter`), `outboxForTest`, the 19 send fields and `_mediaCrypto`, and the send code of `send.dart` (`_retryFailed` … `_retrySendInPlace`), `box_local_rows.dart` (`_settleUnsent`, `_keepBoxUnsent`, `_unsentBoxRows`, `_unsentRow`, `_keptSendModel`, `_promoteConfirmedUnsent`, `_showPromoted`) and `actions.dart` (`_withdrawUnsent`). Created: `BoxMessageOutbox` (with `kBoxResendCap`, `_pickBoxResend` and the private types, moved), `ChatTimerSend`, `MessageRows` += `isWired`, `recordExists`, `cacheDecryption` and the kept-copy store, `SignalPort` += `accountAnchorSync`, `clearPendingPreKeyFetch`, `ChatDirectory` += `all`, `updateLastMessage`. Moved inside the shell: `_prebuildBoxSessions` to `messaging_provider.dart`, `_boxOnlyPeer` to `box.dart`, `sendWaitReason`, `_friendOfConversation`, `kickSendPump`, `kickSendPumps` to `send.dart`. S 41 → 21, W 8, M 13, P 121 → 120, L 7,815.
2. **Existing tests edited.** No existing test BODY. `message_outbox_test.dart` (this PR's own file): `build()` and its imports; `messaging_provider_box_resend_test.dart`: an import (`kBoxResendCap`); `animated_emoji_test.dart`: a comment. No ledger row.
3. **Mutants.** 72 of this PR, 37 older ids re-pointed (file, and text where a port read changed), R11 retired (KR9 is the same fault), KR11 on the construction; all KILLED.
4. **Still reaching the shell.** `sendTimer` (`sendBoxChatTimer`, 2.5) and `changed.listen(notifyListeners)`. Inherited: `_boxLists` through `FrameSender` (2.4).

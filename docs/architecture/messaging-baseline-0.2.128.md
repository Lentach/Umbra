# Messaging device baseline: 0.2.128 (master `059d5786`), 2026-12-16

This file is the ORACLE for every release of the messaging refactor program. It records the run of the device script in `docs/architecture/messaging.md` §10 on the build before any refactor code. A later release runs the same script on the same surfaces and compares it with this file. Any difference is a regression until someone explains it.

Each row says what the step SHOWED. "Same as" points at another row of the same step. Times are local (UTC+1) on 2026-12-16.

## Setup

| Item | Value |
|---|---|
| Build | 0.2.128, master `059d5786` (= origin/master at run time). Samsung footer: `0.2.128 · 059d5786 · 2026-12-16T02:50:17Z` |
| Backend | STAGING stack on the lead's PC (`staging.ps1 up`, `:3100`, DB container `fireplace-staging-db-1`), `/version` = 0.2.128 / `059d5786`. Throwaway VAPID pair. Not prod |
| Web | Release web build (`--no-web-resources-cdn`, `BASE_URL=http://127.0.0.1:3100`, staging VAPID key, Giphy key) served by `python -m http.server` on `127.0.0.1:8301` (A) and `:8302` (C). Headless Chromium 420×860, driven by script |
| Samsung | SM-A145R, Android 15. Debug APK 0.2.128 (`BASE_URL=http://localhost:3100`, `adb reverse tcp:3100`) installed OVER debug 0.2.126 (`install -r`, never uninstalled) |
| Emulator | AVD `umbra_drive` (`F:\Android\avd`), `emulator-5560`, the same debug APK, installed over 0.2.126 |
| Accounts | **A** `bla1216#4278` on web (primary; enrolled at registration). **A2** = A linked on the emulator as android device #2 (match code shown on both sides and matched). **B** `blb1216#6282` registered on the Samsung. **C** `blc1216#5252` on web origin `:8302` (recovery words skipped with "Później"). Passwords and recovery words are NOT in the repo |
| Receipts + typing | Default OFF on every device. Turned ON by hand on A and B for the step-6 re-run and left on after that; A2 left OFF |

Run notes that affect the comparison:
- Headless Chromium is not an installed PWA. An init script makes `matchMedia('(display-mode: standalone)')` match. Without it the tab cannot enable device linking, and A2 could not be linked.
- "Offline" on web = Chrome DevTools offline emulation (`page.setOfflineMode`). It cuts requests and new connections; corrected 2026-12-22: a websocket that is open stays open (`messaging-refactor-archive/drive-kit.md`).
- C runs on a second origin rather than in a private window. The headless profile had no incognito route, and a separate origin gives the same isolated storage.

## Results

### 1. A sends B a text; B answers

| Surface | Shows |
|---|---|
| web A | "s1 hello": grey ✓ at once, grey ✓✓ (delivered) by the time B answered. "s1 reply" arrived once. No read colour (receipts off by default). With receipts ON on A and B (later, "s6 read test"): ✓✓ turned orange (read) within 6 s while B had the chat open; older rows stayed grey ✓✓ |
| Samsung B | List row `bla1216 / s1 hello 04:00` with unread 1 before opening. Message once. Reply: ✓ then grey ✓✓ |
| emulator A2 | The chat appeared after B accepted. Both messages in order, once each; own copy grey ✓✓ |

### 2. A sends a text with a link

| Surface | Shows |
|---|---|
| web A | Preview card "Example Domain / https://example.com" under the text at once; text once. Tick stayed ✓ for more than 6 s, then ✓✓ |
| Samsung B | Arrived once with the same card |
| emulator A2 | Own copy with the same card, ✓✓ |

### 3. Photo, video, file, voice note, GIF each way

| Surface | Shows |
|---|---|
| web A sends | Photo, 4 s video, `.txt` file, GIF (after the one-time "Włączyć GIF-y z Giphy?" consent), voice note (tap mic → recording bar, title line "Nagrywanie głosu...", send). Each row once, ✓ then ✓✓. Video autoplays muted. Voice shows 0:00/0:09 |
| Samsung B receives | All five once, in send order. Video tap: full-screen player, progress moves. File tap: "Pobrać dokument?" → Pobierz, no visible confirmation within 3 s. **Web-recorded voice does NOT play:** play shows pause, the label turns 0:00/0:00, back to play after about 2 s, no progress |
| emulator A2 | Own copies of all five, ✓✓. The web-recorded voice does not play here either (0:00/0:00) |
| Samsung B sends | Photo and video (system photo picker), file (Files app), GIF (same consent), voice (0:13). Each row once, ✓ then ✓✓ |
| web A receives | All five once, in order. B's voice plays (0:02/0:12 after 3 s; total 0:12 against 0:13 on the sender) |
| emulator A2 receives | All five once; B's voice plays (0:02/0:12) |

### 4. Reply, edit, react, pin and unpin

| Surface | Shows |
|---|---|
| web A | Long-press menu on own text: emoji row + Odpowiedz / Kopiuj / Edytuj / Przypnij / Usuń. Edit → "s4 base edited" + "edytowano". ❤️ chip "❤️ 1". Pin bar under the title "Ty / s4 base edited". Reply quotes "blb1216 / bl_file.txt". × unpins. "s4 base" stayed ✓ for about 20 s, then ✓✓ |
| Samsung B | Same: pin bar "bla1216 / s4 base edited", edited text + "edytowano", ❤️ 1, reply with quote. Unpin removed the bar within 2 s |
| emulator A2 | Same: pin bar "Ty / s4 base edited", edited text, ❤️ 1, reply with quote. Unpin within 2 s |

### 5. Delete for me; delete for everyone

| Surface | Shows |
|---|---|
| web A | Dialog "Usunąć wiadomość?" with "Usuń u mnie" / "Usuń dla wszystkich" / "Anuluj". Both rows gone here at once |
| Samsung B | "s5 me" still shown; "s5 all" gone within about 3 s |
| emulator A2 | "s5 me" **still shown** (delete-for-me does not reach the sibling); "s5 all" gone |

### 6. B types, then records a voice note

| Surface | Shows |
|---|---|
| all, default (switch OFF) | B typed about 10 s: no typing line on A or A2. B's own header shows "Nagrywanie głosu..." while B records |
| web A, switch ON (A and B) | "pisze..." under the title within 2 s; gone within 6 s after B stopped. B tapped mic → "Nagrywanie głosu..."; B cancelled (toast on B "Nagrywanie głosu anulowane") → gone within 2 s |

### 7. Chat timer

| Surface | Shows |
|---|---|
| web A | Sheet "Znikające wiadomości", wheel, "Od 5 sekund do 30 dni". 10 s → chip "Znikające · 10 sekund" above the composer. "s7 timer" had a countdown badge and was gone after about 12 s |
| Samsung B | Same chip; countdown; gone after about 12 s |
| emulator A2 | Same chip; own copy with countdown; gone after about 12 s |

### 8. A offline, 3 texts, network on

| Surface | Shows |
|---|---|
| web A | Each row: clock icon, then red "Ponów" with ! by 18 s. Network on: rows STILL red after 12 s and after 32 s; **nothing goes out by itself**. "Ponów" on each sends it: the row moves to the bottom with a new time (04:13), ✓✓ |
| Samsung B | Nothing while A's rows were red. After the taps: one, two, three, once each, in tap order |
| emulator A2 | Same; own copies once each, ✓ |

### 9. A offline, 2 texts, close the tab, reopen, network on

| Surface | Shows |
|---|---|
| web A | Red "Ponów" within 60 s; tab closed. Reopen while offline: the page does not load (`net::ERR_INTERNET_DISCONNECTED`, no offline shell). Reopened online: both rows still there, red, time 04:14; they did NOT go out on their own (20 s). "Ponów" sent each once |
| Samsung B | Nothing until the taps; then both once, in tap order |
| emulator A2 | Same; own copies once each |

### 10. Network off and on during a video send

| Surface | Shows |
|---|---|
| web A | **Not reproduced as specified.** Against the local stack a 5.2 MB video was out in under 0.4 s, and DevTools upload throttling (200 KB/s) did not slow it. Offline 0.4 s after picking: the row already showed ✓, stayed ✓ offline, ✓✓ 25 s after the network came back. One row per send |
| Samsung B | Each video exactly once |
| emulator A2 | Each own copy exactly once |

### 11. C finds B by handle; B accepts; both send

| Surface | Shows |
|---|---|
| web C | Search "blb1216#6282" → card → "Wyślij zaproszenie" → "Wysłane 1 / Oczekuje". There is no first message: the invite IS the first contact. After the accept: row "s11 from B" with unread 1; C's reply ✓ |
| Samsung B | Red badge 1 on +. Sheet "Czeka na Ciebie 2" lists C (Oczekuje) and the old accepted A card ("Czat gotowy"). Zaakceptuj → "Czat gotowy" → empty chat; messages flow both ways, once each |

### 12. B sends 5 while A's tab is closed and A2 is in the background

| Surface | Shows |
|---|---|
| Samsung B | After 10 s: msg2 ✓✓, the other four ✓. After A opened the chat: all five ✓✓ orange |
| emulator A2 | ONE system card "Umbra / You have a new message" (tag `fireplace-message`, id 0): no chat name, no count. Relaunch resumed into the open chat: msg1-msg5 once each, in order |
| web A | No Web Push (headless). Reopened: row "blb1216 / s12 msg5" with unread **5** (A2 showing them did not clear it). Chat: all five once, in order |

### 13. A sends from the web

| Surface | Shows |
|---|---|
| emulator A2 | "s13 from web" appeared within 4 s, own side, ✓ |

### 14. A2 closed more than 10 minutes, A and B exchange 5, cold start A2

| Surface | Shows |
|---|---|
| emulator A2 | Force-stopped 04:21:43; A sent 3, B sent 2. Cold start after 10 min 20 s: splash 2 s; at 5 s the row read "s15 unsent 04:22" with no unread; at 10 s "s14 b2 04:22" with unread 2. Chat complete, once each, in order, ending with own "s15 unsent" ✓. **Defect candidate 1 (catch-up gap) not seen** |

### 15. Log out A, log in C in the same tab, back to A

| Surface | Shows |
|---|---|
| web | "Wylogować się?" with the box "Usuń też dane Umbry z tej przeglądarki", left unchecked. C logs in: "Zabezpiecz konto" → Później → "Brak czatów". None of A's chats; C's own chat with B is not shown either (C's data lives on origin `:8302`). Server: 1 `identity_change_audit` row for C (an un-enrolled account re-mints on a new origin). A back in: whole history intact; "s15 unsent" gone from the sender (decision 104), see F1 |

### 16. Clear one chat; delete all local messages; open a chat

| Surface | Shows |
|---|---|
| Samsung B | Run on B (chat with C) so A's web history stays intact. The trash tile "Usuń czat na tym urządzeniu" needs a 1.5 s HOLD ("Trzymaj — usuwa tutaj"); a tap does nothing. → "Usunąć ten czat na tym urządzeniu?" → "Usuń tutaj" → toast "Czat usunięty na tym urządzeniu", "Brak wiadomości". Then Prywatność → "Usuń trwale wszystkie lokalne wiadomości" → "Usuń trwale" (no toast seen). Both chat rows stay, without a preview. A then sent "s16 after wipe": arrived once and showed |

### 17. Mute a chat; B sends

| Surface | Shows |
|---|---|
| emulator A2 | Chat card → Wycisz → "Wycisz na 1 godzinę" → "Wyciszono". App at home; B sent 2. **No notification posted** (step 12 is the unmuted control). The relaunch went into the chat, so the list unread count before opening was not observed. The list row then shows a muted-bell icon and no count |

### 18. Upgrade over the previous release

Not applicable to the baseline: there is no earlier run to compare. Side observation: debug 0.2.128 installed over debug 0.2.126 kept the Samsung's signed-in session (old account, first install 2026-11-26) and the emulator's install. Old message bodies were not opened.

### 19. Diagnostic log counts

| Surface | `SEND_DUPLICATE_BLOCKED` | `BOX_UNKNOWN_TYPE` | `DECRYPT_REFUSED_REVOKED_ORIGIN` | `BOX_RETRY_NO_ROUTE` | `BOX_HELD` | Other markers worth comparing |
|---|---|---|---|---|---|---|
| web A | 0 | 0 | 0 | 0 | 0 | Live log only since the tab reopened at 04:21 (102 events, 0 failures). Durable: `IDENTITY_GUARD_UNLOCKED_REMINT`, `IDENTITY_MINTED` (C's login), `OWN_IDENTITY_REPLACED_IS_SELF` |
| Samsung B | 0 | 0 | 0 | 0 | 0 | 169 events, 0 failures. `BOX_DUPLICATE` ×1 (04:33:47, the F1 retry), `BOX_NOTIFIER_NO_CODE` ×3, `CONTACT_BACKUP_UNREACHABLE` (durable), `STORAGE_NOT_PERSISTENT`. The durable part still holds entries from the account used on 12-15: it survives logout and account switch |
| emulator A2 | 0 | 0 | 0 | 0 | 0 | 58 events since the step-14 cold start. `BOX_DUPLICATE` ×1 (04:33:47, the F1 retry), `BOX_SIGNAL_DROPPED` ×24 (`why: switch_off`, A2 keeps receipts off) |

The web export redactor rewrites small numbers as peer labels (`accepted: peer#D`, `frames: peer#C`). The in-app live panel on Android shows the real numbers.

### 20. Server log watch after deploy

Not applicable to the baseline: nothing was deployed.

## Findings (pre-existing on 0.2.128; F1 and F2 fixed after the run)

**F1. A web text that turned red "Ponów" can still be delivered.** FIXED after this run (owner: "fix them first", program doc §2.1 item 16): a peer's receipt now turns such a row into a sent one; see the end of this section. Reproduced twice. A text typed while offline for about 25 s turns red. When the network returns it IS delivered: "s15 unsent" at 04:22, and "probe x1" at 04:32, on B within 4 s of going online. A2 got its own copy with ✓. The web sender kept showing red. Details:
- After a logout and login the sender's copy is gone (decision 104); B and A2 keep it.
- "Ponów" on "probe x1" re-sent the message (web `BOX_SEND` 04:33:48). Both receivers dropped it as a duplicate (`BOX_DUPLICATE` 04:33:47 on B and A2), so nobody saw it twice. The sender row became "04:33 ✓" and stayed single ✓.
- This is the shape defect candidate 7 (program doc §10) describes: two seals and two frames under one wire id, with the receiver dropping the repeat. Here it came from a box send that was reported failed, not from a reconnect.
- Step 8 (offline about 14 to 20 s) did not leak; the leak needs a longer offline window.
- Web diag: `SEND_START` 04:32:52, `BOX_SEND` 04:33:07 (15 s later), and no account-socket disconnect in that window. [INFERENCE] The box send gives up at 15 s while its frame is still queued on the box socket, and the frame goes out on reconnect. Not traced in code.

**F2. A voice note recorded on web does not play on Android.** On B and A2 it shows 0:00/0:00 and no progress. Voice notes recorded on Android play on web and Android. Corrected after the run: the sound DOES play (logcat: 7.3 s of audio written); the length and the position are what break. FIXED after this run, see below.

**The fixes (2026-12-16, after the run; the next release's script compares against them, not against F1/F2 above):**
- F1: Chrome DevTools proved the mechanism: the old box websocket closed only when the network came back, so the browser had held the frame and flushed it. Whether a send whose answer never came went out cannot be known on the sender, only confirmed by the receiver. A peer's `rcpt` naming the wire id of a kept red send now makes it the sent record at that tick (`_promoteConfirmedUnsent`; wire.md decision-104 bullet). Driven: staging backend frozen with `docker pause` during a web send → red "Ponów" at 15 s → unpaused → B got it → the web row turned "✓✓" (read) within 10 s, one row after a reload. A truly undelivered red row ("f1probe") stayed red. Re-driven after the code review (warm-cache replace, atomic guard against a running Retry, no promotion of a deleted row): "f1 rev" red at 15 s → B got it → "✓✓" in place; leaving and reopening the chat, then a full reload, each showed one row.
- F2: Chrome's MediaRecorder writes a fragmented MP4 whose header claims only the first 0.2 s fragment, and ExoPlayer trusts it. `utils/fragmented_mp4_duration.dart` writes the real length in place: at the web send, and before Android playback for older notes. Driven: a new web note on the OLD APK counted 0:01 → 0:03/0:05; an old web note on the NEW APK counted 0:00 → 0:07/0:07; Android-recorded notes and web playback unchanged. Re-driven after the review (bounds checks, no loop over a file-named sample count, 32-bit halves): the old note again counted 0:00 → 0:07/0:07 on B.

**Side observations:**
- Offline sends never go out by themselves on web: every red row needs a "Ponów" tap (steps 8, 9).
- Unread on web counts messages a sibling already showed (step 12).
- Delete-for-me stays on the device where it was done; the sibling keeps the message (step 5).
- The web app does not load offline (step 9).

## Not covered by this run

- Web Push on web (headless browser, nothing subscribed). Step 12 web side has no notification row.
- iPhone; the Xiaomi (holds the published 0.2.120 and is the release-gate phone, left alone).
- Defect candidates 3 and 7 (program doc §10). They are pinned by `messaging_shell_suspected_defects_test.dart` and were not driven here.
- Step 10 as specified: a localhost backend uploads too fast to cut the network mid-send.
- Step 17: the unread count before opening.

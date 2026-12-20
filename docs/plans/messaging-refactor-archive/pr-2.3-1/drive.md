# PR 2.3-1 (`StoredRecords`, the record writer and reader): device drive, ledger and the four lists

## Device drive (2026-12-20, staging `:3100`)

- **Web:** a release web build of `1fc5642a` (`GIT_COMMIT=r231-1fc5642a`, footer `0.2.131 · r231-1fc5642a · 2026-12-20T05:03:02Z` on both origins), built in a detached worktree (`../fireplace-msg-2.3-1-c3`), served on `:8301` (A = bla1216) and `:8302` (here "B" = blc1216, the second web origin that played the baseline's B in the release-2 review; the baseline's B is blb1216 on the Samsung), headless Chromium with the standalone shim. Both origins still held the release-2 review's site data, so the first load is also an upgrade: every row shown at the start was written by the old record code and read by the new one.
- **Emulator** `umbra_drive` (A2, bla1216's linked device): a debug APK of `1fc5642a` (build number 20136, `BASE_URL=http://localhost:3100`) installed over the release-2 debug (20135), `adb reverse tcp:3100`.

| # | Surface | Step | Path | Result |
|---|---|---|---|---|
| 1 | A, B | open the chat (upgrade) | `rowsOf` → `rowOf` → `restore` over old records | the whole history, ticks, the reaction ❤️ and the pin as before |
| 2 | B → A | a text | B: `persist` (sent, `writtenHere`); A: the reader's `persist` | A shows it; B ✓✓ |
| 3 | B → A | edit | `_replaceBoxRow` → `persist` | A shows the new text, "edytowano" |
| 4 | B → A | reaction on A's message | `persist` with `reactions` | ❤️ 1 on both |
| 5 | B → A | delete for everyone | record purged | gone on both |
| 6 | B → A | photo (file picker) | `persist` with the media fields | A shows the image |
| 7 | B → A | voice note (PC microphone) | same | A shows a 0:06 voice note |
| 8 | A → B | a text | `persist(writtenHere)` | ✓✓ on A (B had the chat open), B shows it |
| 9 | A → B | a message with a 1-hour timer | `ttlFrom` written at send; B starts its countdown when shown | 59m on both |
| 10 | A, B | 2 min later, both pages reloaded (app restart) | `applyStoredBoxLastMessages` → `rowOf`; the chat → `rowsOf` | chat lists: last message "d4 disappearing from A" on both; every row once, edit, reaction, image, voice, ticks kept, the deleted one absent; the countdown at 57m on both (the same deadline, not restarted) |
| 11 | A2 | app started on the new build (it was off during 2-9) | the reader stores the queued frames and our own sent copies | d1 (edited), image, voice, d3 and d4 (sibling copies, ✓, 54m) |
| 12 | A2 | force-stop and relaunch | Android record store → `rowsOf` | list: "d4 disappearing from A"; rows once, edit, reaction, image, voice; countdown 53m |

### The Samsung (owner, program §2.1 item 38: "Test on the Samsung first, then merge")

The same debug APK (20136) installed over the release-2 debug (20135) on the Samsung `R8YW3175YJY` (blb1216, "B" of the baseline), `adb reverse tcp:3100`; web A (bla1216) on `:8301`.

| # | Surface | Step | Result |
|---|---|---|---|
| S1 | Samsung | first start on the new build (upgrade) | chat list and the chat with bla1216 as before |
| S2 | Samsung → A | text, then edit | A shows "s1 edited on Samsung", "edytowano" |
| S3 | Samsung → A | 👍 on A's message, a text deleted for everyone | A shows 👍 1; the deleted text gone on both |
| S4 | Samsung → A | voice note (the phone's microphone) | A shows a 0:11 voice note |
| S5 | A → Samsung | photo, then a message with a 1-hour timer | the Samsung shows both; countdown 59m |
| S6 | Samsung | force-stop and relaunch | list: "a5 disappearing to Samsung"; rows once, edit, 👍, voice, photo, ticks; the deleted one absent; countdown 58m |

### After merging master (#373, the emoji PR) into the branch

- Head `18f22c9e`: analyze 0 errors/warnings, Dart ratchet 2,457 (master's floor 2,458), full `flutter test` +4894 ~14 (4,907 with CI's native webcrypto), metrics and direction checks OK, every `find` applies once (261/261).
- #373 animates a reaction chip only when a reaction APPEARS on a mounted row, so it relies on a restored row carrying its reactions in its first frame (`restore`). Web A on a release build of `18f22c9e` (footer `r231-18f22c9e`), page reloaded, chat opened, scrolled up 110 px at a time with frames at 30, 150 and 450 ms after each step: the stored ❤️ chip had the same pixels in all three frames of the step it came into view (no entrance). Caveat: the list builds rows ahead of the viewport, so the row's first build may have come a step earlier, off screen. The record's reactions in the restored row are also pinned by the round-trip test.
- Countdown across restarts on web A: d4 (1 hour from 06:07) showed 26m at about 06:41.

### NOT driven

- the Xiaomi, the iPhone;
- a received quote (reply), pinned by C10; a link preview, pinned since the follow-up PR by C12 (its address) and C13 (the thumbnail kept out of web storage), never driven;
- a received unread disappearing message's 1-day stamp (C09 pins it).

### Second two-axis review (owner's request, after the merge)

Two Opus `reviewer` agents (Standards, Spec) on `0e81055d`: no behaviour bug; every moved body matches the old one apart from the planned port reads. Proof gaps found and closed by a tests-only follow-up PR (branch `test/2.3-1-record-proof`, no app code):
- the test's account id equalled the device id (1), so a record naming the ACCOUNT as its writer passed, and `box_resend.dart:69` would then skip every unconfirmed send: account 5, device 1 now; C11;
- no test stored and read back a link preview: C12 (address dropped), C13 (the web check inverted: thumbnails into localStorage, none off web);
- `rowOf`'s timer range had no bound test: C14 (a 30-day timer dropped), C15 (a 5-second one);
- design §5's "a sent text whose record is stored" had been driven only with the peer's chat open (✓✓). Driven 2026-12-20 on master `d3d11702` (web `r231b-d3d11702` on `:8301`, bla1216): the Samsung app force-stopped, A sent "b1 sent while Samsung off" (no timer) → ✓; 70 s later the page reloaded: the chat list's last message is b1, the row is there once at ✓;
- 31 shell sites renamed, not 32 (`messageTypeOfWire` has 6 shell callers; the seventh sits in `restore`).
- Left for 2.3-2 (judgement calls, not bugs): `ChatDirectory.chat` repeats `ConversationsProvider.getConversationById`'s body; `rowOf`'s `conversation` argument is always the chat of its `conversationId`, which the module could look up itself. `encryption_service.dart:4301` still says the labels live in `messaging_provider.dart` (frozen layer, not edited). No test covers the second label of the guard (`kEncryptionNotInitializedLabel`): nothing writes that label into a row today.
- Ledger on the follow-up branch: C01-C15 15/15 KILLED.

## Mutant ledger

- Before any edit, every `find` applied exactly once (251/251); none named a renamed function or sat in a moved range.
- Commit 2 (`f94e9eaa`, old code behind the adapter), detached worktree `../fireplace-msg-2.3-1-c2`: `--pr 2.3-1` C01-C10: 10 KILLED; M04, M05, M07 (next to the renamed sites): 3 KILLED.
- Commit 3 (`1fc5642a`, C01-C10 re-pointed at `stored_records.dart`), detached worktree `../fireplace-msg-2.3-1-c3`: C01-C10: 10 KILLED; M04, M05, M07: 3 KILLED. Every `find` applies once: 261/261.
- C03 (a peer's delivered message stored with a tick) is killed on the record itself: no row shows the difference today, because a peer's row reads `delivered` with or without the tick. The test pins the documented format (`kBoxTickKey`: absent = delivered for a peer).

## The four lists

1. **Members deleted or created.** Deleted from the shell: `_persistDecryptedContent`, `_hasUsableDecryptedContent`, `_restoreFromPersistedPayload`, `_recordReactions`, `_wireKey` (decrypt part), `_localBoxRows`, `_boxRowFrom`, `_boxCountdownFromKey`, `_boxTickKey` (local rows part), `_boxRecordExpiry` (store part), `_parseMessageTypeString` (class). Created: `StoredRecords`, `BoxStoredRecords`, `kBoxTickKey`, `messageTypeOfWire`, `MessageRows` (on `EncryptionSignalPort`), `ChatDirectory.chat`; field `_records` (M +1, a module of stateless logic). Moved, not in the design: the five sentinel labels and `neutralizeSentinelText` into `models/message_labels.dart` (the record code reads them; a module may not import the shell). P 120 (121 in commit 2 only, `storedRecordsForTest`).
2. **Existing tests edited.** Imports only, no ledger row: `messaging_provider_box_test.dart`, `messaging_provider_box_actions_test.dart`, `conversation_tile_sentinel_preview_test.dart`, `text_message_content_unreadable_reason_test.dart` (the labels' new home). New: `test/services/messaging/stored_records_test.dart` (9 tests).
3. **Mutants.** C01-C10 new (C01-C06 the design's, C07-C10 for the four tests the design's six left without one); M04, M05, M07 re-run. None re-pointed in commit 1.
4. **Still reaching the shell.** Nothing new. Inherited: `_boxLists` through `FrameSender` (2.4).

Numbers: S 43, W 9, M 11 → 12, P 120, L 10,471 → 10,153 (−318), notify sites 61, library files over 800 lines 27.

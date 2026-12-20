# PR 2.3-2 (`MessageOutbox`): the brief

**Written:** 2026-12-20, by the lead, on base master `331b8215` (line numbers below are that tree's unless a commit is named). **For:** every session and helper working on this PR. Read this instead of the gate's designs; it holds their outcome. **Authority:** `docs/plans/2026-12-20-messaging-refactor-release3-design.md` §3-§5 (the synthesis), then this file, then `release-3-gate/design-OutboxDeep.md` (detail only). Code wins over all three.

- Worktree `../fireplace-msg-2.3-2`, branch `refactor/2.3-2-message-outbox`. Read/edit/write tools need ABSOLUTE paths there.
- Owner: "go with 2.3-2" (2026-12-20). Merge only on his OK after the device drive (program §3.6). Not a release by itself: release 3 ships after this PR and the device script.
- Commits (handbook §2, function + state pattern): 1 interface + adapter + every call site; 2 tests red under recorded mutants (via `outboxForTest`); 3 the move; 4 review fixes. Plan the work as three sessions, one per commit; hand off with a baton at each boundary.

## 1. What moves, what stays

- **Into `services/messaging/message_outbox.dart` (`BoxMessageOutbox`, commit 3):** the 19 send fields under their own names (MP:168-169 slot; 184 `_emittedSendTempIds`; 195 `_identityRefusedSendTempIds`; 225-226 `_pumping`/`_pumpAgain`; 229 `_pumpOwned`; 234 `_ramWaiting`; 238 `_sendNeverGoes`; 242 `_timerOwed`; 247 `_userDeletedTempIds`; 256 `_boxResendDue`; 262-263 `_boxSendSeq`/`_boxSentSeq`; 283 `_sendTokenByTempId`; 289 `_boxTempIds`; 293 `_boxInFlight` (a Set, reset by no arm); 298 `_boxUnsentTempIds`; 576 `_boxMediaBodies`) plus `_mediaCrypto` (MP:135).
- **Functions moved verbatim** (only port reads change): `send.dart:564-1120` (retry, `_retryNow`, `_sendTokenFor`, `_encryptAndSend`, `_markMessageFailed`, the 4 s slot, `_retrySendInPlace`); all of `box_pump.dart` except `sendWaitReason`/`_friendOfConversation` (:40-55, stay, move to `send.dart`); `box_send.dart` except `_boxOnlyPeer` (:10-15, to `box.dart` or `decrypt.dart`) and `_prebuildBoxSessions` (:26-57, to MP next to `_boxLists`); all of `box_resend.dart` (`kBoxResendCap` exported from the module) and `box_media_send.dart`; from `box_local_rows.dart` `_keepBoxUnsent` (:84-147), `_unsentBoxRows`/`_unsentRow`/`_keptSendModel` (:149-253), `_promoteConfirmedUnsent`/`_showPromoted` (:255-341) and the settle loop of `_mergeLocalBoxRows` (:33-47); `deleteMessage`'s unsent branch (`actions.dart:38-56`).
- **Deleted part files (commit 3):** `box_pump`, `box_send`, `box_resend`, `box_media_send`, and the adapter `outbox_adapter`. **Kept:** `send.dart` (entry points + non-`async` forwards), `box_local_rows.dart` (chat-open merge, 2.4/2.5), `actions.dart`.
- **Holder moves (done in commit 1):** `_tokenForReconnect` → `AccountScope.token` (`AccountView.token`), W −1; `_activeConversationIdOverrideForTest` → `ConversationsChatDirectory.activeConversationIdOverride` behind `ChatDirectory.activeConversationId`; static `_tempIdSeq` → `OpenChatTimeline` instance counter `Timeline.nextRowId()` serving all four mint sites (send.dart ×2, MP `_buildOptimisticMediaMessage`, the restore). S 43 → 21 at commit 3.
- **The own sent row (commit 3):** `_addMessageToState(sent)` (box_send.dart:309) is inlined as `_showSent`: `putRow(viewing: chats.activeConversationId ?? timeline.openConversationId, ownUserId: account.userId)` → `chats.updateLastMessage` → `signalSender.messageShown` → `changed.raise()` → `refreshCacheIfWarm` when viewing. Listed as debt until 2.5.
- **Still reaching the shell at merge:** `sendTimer` (`sendBoxChatTimer`, both ways, 2.5) and `changed.listen(notifyListeners)`. Inherited: `_boxLists` through `FrameSender` (2.4). Nothing else.

## 2. Interface and ports

- `message_outbox.dart` (written in commit 1): `OutboxReset {freshConnect, reconnect, disconnect, signOut}`; `MessageOutbox`: `changed`, `send`, `sendMedia`, `fail`, `retry`, `withdraw(int messageId)`, `kick`, `kickAll`, `oweTimer`, `endFriend`, `promoteConfirmed`, `unsentRows`, `settleUnsent`, `refusedForIdentity`, `reset`, `mediaCrypto` get/set, `markRefusedForIdentityForTest`, `retryInPlaceForTest`, `@visibleForTesting stateForTest()` / `fillForTest(own:, friend:, tempId:)` (the LR seam, review2-rules M3; keys: emitted, refused, pumping, pumpAgain, pumpOwned, ramWaiting, neverGoes, timerOwed, userDeleted, resendDue, sendSeq, sentSeq, wireIds, boxTempIds, inFlight, kept, mediaBodies, retrySlot).
- `BoxMessageOutbox({account, signal, rows, box, chats, timeline, frames, owed, signals, api, records, sendTimer, mediaCrypto})`. Name the private fields as the shell does (`_account`, `_signal`, `_rows`, `_boxLinks`, `_chats`, `_timeline`, `_frames`, `_owed`, `_signalSender`, `_api`, `_records`) so moved text stays verbatim and mutant anchors only change file.
- Port additions in commit 3: `MessageRows` += `isWired`, `saveBoxUnsent`, `boxUnsent`, `boxUnsentWaiting`, `setBoxUnsentWaiting`, `dropBoxUnsent`, `clearBoxUnsent`, `dropBoxOwedOfPeer`, `recordExists`, `cacheDecryption` (keep each site's null mode: `provider?.` where the code reads `_encryptionProvider?.`); `SignalPort` += `accountAnchorSync`, `clearPendingPreKeyFetch` (`provider?.` for the latter); `ChatDirectory` += `all` (`provider?.conversations ?? const []`), `updateLastMessage` (`provider?.`; its doc becomes "reads and the last-message write"). `_gateOpenFor`'s `_encryptionProvider?.cachedDeviceList` → `_signal.isWired ? _signal.cachedDeviceList(f) : null`.
- Shell construction: `late final MessageOutbox _outbox = …..changed.listen(notifyListeners);` (commit 1: `_OutboxAdapter(this)`).

## 3. Reset table (one call per site at the site's LAST moved line)

Sites (commit 1, MP): fresh `_outbox.reset(freshConnect)` after `_profile.reset(ProfileReset.freshConnect)`; reconnect after `_boxLists.reset()`; disconnect first line of `onDisconnect` (dispose reaches it); signOut before `_owed.reset(SendReset.signOut)` (the user id is nulled later). Cells (LR01-LR31, one delete-fault each):

| Field | fresh | reconnect | disconnect | signOut |
|---|---|---|---|---|
| emitted, refused | clear | clear | keep | clear |
| pumping, pumpAgain, pumpOwned, timerOwed, userDeleted, resendDue, sentSeq | keep | keep | keep | clear |
| ramWaiting, neverGoes | clear | keep | keep | clear |
| wireIds | clear | keep only `boxTempIds`' | keep | clear |
| boxTempIds, kept, mediaBodies | clear | keep | keep | clear |
| kept copies in the store (`clearBoxUnsent(own)`) | keep | keep | keep | clear |
| retrySlot | cancel | cancel | cancel | cancel |
| sendSeq, inFlight, mediaCrypto | keep | keep | keep | keep |

## 4. Notifications

13 moved `notifyListeners()` become `changed.raise()` in place (done in commit 1 through the adapter's notice): `_retryNow` ×5, `_markMessageFailed` (always), the slot (always), `_retrySendInPlace`, `_dropWaiter` (only when a row went), `_setRow` (only when found), upload done (only when found), withdraw, `_showPromoted`; plus the inlined own-row raise in commit 3. Library sites 61 → 48 at commit 3.

## 5. Mutants

- **Text changed by commit 1 (re-point in commit 1):** `RECONNECT_END` (`_cancelDelayedRetryIfAny();` → `_outbox.reset(OutboxReset.reconnect);`, carries R01 R04 R08 R12 O06 P03 R-Q3 U05 via `inReconnect`); U03/U04/U05/U06 → the adapter's arm cancels (their meaning: "that arm does not cancel the slot"); M08 M09 M10 M17 O02 → the adapter's arms; N05 N07 N16 (raise instead of notify; N16 now `_withdrawUnsent`); F101 (`_outbox.promoteConfirmed`); U07 (`_retryFailed`).
- **Commit 2:** delete the `survives` notes of R03 and O05 once the LR / pump tests kill them (a kill under a note fails the run, `messaging-mutants.mjs:1456`). New: K01-K26 (design-OutboxDeep §9, K04 replaced by Ledger D03), D02 (`SEND_DUPLICATE_BLOCKED` in `E2eDiagLog`), D09 (write order `[keep, nextLocalId, cacheShown, storeSent, recordExists, drop, showSent]`), LR01-LR31 (generate them from one table + a FILE/PREFIX constant so commit 3 re-points by editing two constants), KR1-KR11 shell calls (swap AND delete per site; KR9 = sign-out call below `_account.userId = null`, KR10 = dispose loses `onDisconnect()`, KR11 = `..changed.listen` removed), H02 H03 H05 H06 H08 H11 (Ledger §9; H08 needs the DEFECTS latch pattern), the own-row raise mutant. Shell tests go in a NEW file `test/providers/messaging_shell_outbox_test.dart`; module tests in `test/services/messaging/message_outbox_test.dart`; the in-flight window (program §10 row 12) pinned as a suspected defect, not a contract.
- **Commit 2b (the two-axis review of commits 1-2, 2026-12-20):** the ids commit 2 left out, and where each design id lives.
  - K map (design-OutboxDeep §9 → ledger): K01 K03 K05 K08 K14 K15 K17 K18 have their own ids on `MO` alone, repeating the fault of U02 M01 R01 M16 M10 O01 N07 F102. K21 is on `SO`. K04 → D03; K06 = LR29; K07 = LR10; K09 = LR17-LR25 (the sign-out pump cells).
  - K22 (the own sent row) = N04/P05, re-pointed to `_showSent` in commit 3. K27 (the shown row's notice, `NOTIFY`) goes to `_showSent`'s raise in commit 3. K25 is dropped: it mutated only the test override, and its test set rows of one chat while another was active, a state where no cache choice shows. That test now opens a second chat for real; K28 mutates the production condition (`if (sent.conversationId == viewing)` → `if (true)`: another chat's warm cache is rebuilt from the open chat's rows and lost).
  - H map (Ledger §9 → KR): H01 KR1, H02 KR12, H03 KR2, H04 KR3, H05 KR4, H06 KR13, H07 KR5, H08 KR6, H09 KR7, H10 KR8, H11 KR10. H03's test exists in `RESETS` ("a fresh connect and a reconnect keep them"), and H05's in `messaging_provider_box_send_test.dart` (the wire id kept across a same-user reconnect) and `ORDER`; no copy was written.
  - LR14 empties the disconnect arm, so it now leaves `break;` (an empty Dart 3 case falls through to the sign-out arm). Repeated faults stay (LR09/LR13/LR14 = U04/U05/U06, LR10 = M09, LR29 = M08, R01 = O06 = K05): each proves a different test file.
  - `markRefusedForIdentityForTest`, `retryInPlaceForTest` and `activeConversationIdOverride` carry `@visibleForTesting` (their shell callers carry it too, so the analyzer accepts them). The 4 s retry tests run in fake time.
  - The Dart lint ratchet floor stays at 2,458 while the count is lower; it is lowered once, in the PR's last commit.
- **Commit 2c (the second review round):** the module test's account is 5, not 1 (this device is 1; traps.md, the 2.3-1 equal-ids trap); K29 deletes the refresh of the chat on screen (K28 proves only the other chat); the shell's dispose test now decides on the 4 s timer still pending after dispose, not on the debug throw of a notice on a disposed provider.
- **Commit 2d (the third review round):** the shell outbox test's Alice is account 5 and Bob's device is 4 (its file cannot change after commit 3); the module test's old row is id 7, not the account's 5; `fillForTest`'s doc names the second wire id; every LR, K05 and K14 text comes from `LR_FILE`, `LR_M` and `LR_STORE`, so commit 3 re-points them by editing those three.
- **Commit 3:** every mutant in the moved code re-pointed at `message_outbox.dart` (file change; text where a port read changed):
  - Older ids: M01 M02 M03 M06 M16 N04 N05 N07 N16 O01 O04 O05 U01 U02 U07 U11 F102 F103 F105 F301 P05 E06 E09 F508, and the adapter-arm ones (M08 M09 M10 M17 O02 U03-U06).
  - This PR's ids: K01 K02 K03 K08 K10 K11 K12 K13 K15 K16 K17 K18 K19 K20 K23 K24 K28 K29 D02 D03 D09. D09's replace and K28/K29's find name `_addMessageToState(sent)` and `_updateCacheIfWarm`: they become `_showSent` and its cache refresh.
  - The own row inlined as `_showSent`: K21 → `_showSent` loses `messageShown` (the own row no longer passes `history.dart`); K27 → `_showSent`'s `changed.raise()`; K22 = N04/P05 → `_showSent(sent);`.
  - LR01-LR33, R01-R03, O06, K05, K14: by editing `LR_FILE`, `LR_M` and `LR_STORE`; R01-R03/O06 then read "an arm clears in-flight". R11 retires: the module cannot write the account, and KR9 (the shell's sign-out call below `_account.userId = null`) is the same fault.
  - Tests: in `message_outbox_test.dart` only `build()` (the setUp body) changes; `messaging_shell_outbox_test.dart` does not change. The module's `fillForTest` names a friend device other than this device's (1) in the re-send marks.
- Before every ledger run: count each `find` (the one-liner in `pr-2.1-1/drive.md` § Recipes); commit first; run the ledger in a detached worktree; `--pr` and ids are two separate calls.

## 6. Tests, docs, numbers, drive

- Existing test bodies edited: 0. One import (`kBoxResendCap`, `messaging_provider_box_resend_test.dart`); check `dart format --set-exit-if-changed` on that file before touching it.
- Docs in the PR: `frontend/docs/e2e-invariants.md` (names of moved functions), `frontend/docs/composer-media.md:49-50` (`_boxMayCarryMedia` does not exist; the first await is `_friendQueueBusy`); plan §3 row 2.3-2, program §6/§7, root `CLAUDE.md` §3 count, `messaging-fields.json` + baseline, handbook §7.
- Targets after commit 3: S 21, W 8, M 13, P 120 (121 in commit 2 only, `outboxForTest`), L ≤ 8,200 (stop rule: report to the owner if above before review).
- Checks per commit: `flutter analyze --no-fatal-infos`, `node scripts/dart-lint-ratchet.mjs`, `node scripts/messaging-metrics.mjs --check`, `node scripts/verify-messaging-direction.mjs`, the four test directories; the full suite before the PR.
- A phone held by another session: ask that session (`agent://peers`, then write to it) — the owner, 2026-12-20: "if phones are busy talk to the other agents they will cooperate with you".
- Drive (design §5): web + emulator `umbra_drive` (+ the Samsung only on the owner's word): device-script steps 8-10 three times each, a calm-hold waiting row, an unfriend with waiting rows, a photo sent offline then Retry, a link preview on web (`AccountView.token`, not unit-testable), and the upgrade drive at the release. Record in `pr-2.3-2/drive.md`.

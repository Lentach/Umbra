# Messaging refactor: release 3 design gate (step 2.3)

**Written:** 2026-12-20, master `0f1df481` (app code = `9cc9f585`; web 0.2.131 live). **Status:** lead synthesis with the reviewers' round-2 findings applied (`review2-rules.md`, `review2-code.md`: no blocker; four must-fixes each, all applied below). **Owner's go on 2026-12-20 (program §2.1 item 35): this order, step 2.3-1 next.** Code wins over this file; the program doc and the plan win on rules.

## 0. Verdict

Go: phase 2 does not stop after release 2. Both designers and both reviewers found the proof can be made as strong as release 2's, and no design changes behaviour in its move. Release 3 is two PRs, **in the order the rules reviewer and the deep designer both prefer: the stored-record code first, then the whole outbox.** That is the one cut where, at every merge, no shell code writes send-guard state and the outbox reaches the shell only through the two leftovers plan §3 allows.

| Number | Now (`9cc9f585`, measured) | After 2.3-1 `StoredRecords` | After 2.3-2 `MessageOutbox` | Target |
|---|---|---|---|---|
| S state fields | 43 | 43 | **21** | ≤ 30 |
| W wiring fields | 9 | 9 | **8** | never up |
| M module references | 11 | 12 | **13** | each with its logic |
| P public members | 120 | 120 | **120** | never up |
| L library lines | 10,471 | ≈ 10,200 | **≈ 7,870 to 7,920** | ≤ 8,200 |

- L estimates are counted line ranges (±100); measured on each PR's baseline diff. **Stop rule:** if 2.3-2's branch measures above 8,200 before review, the lead reports to the owner then, not at the release (program §3.4).
- Two changes to the plan's rows, both for the owner (§6): the PR order, and 2.3-2's old content ("withdraw and restore") moving into the outbox PR, because those flows write the guards (rule 2).

## 1. How it was decided

- Two designs from one brief (`messaging-refactor-archive/release-3-gate/brief.md`), under opposite constraints: one deep class (`design-OutboxDeep.md`) vs a synchronous ledger under an async outbox (`design-OutboxLedger.md`). Both ran on Opus high (result headers checked).
- Two Opus reviewers on both: rules (`review-rules.md`) and code (`review-code.md`). Neither found behaviour drift in either move: reset cells, notification count rules (`_markMessageFailed` always, `_setRow` only when found, the 4 s slot always), no added `async` hop, both claim steps one synchronous step.
- Both reviewers chose Deep's move. Ledger's cut leaves the shell driving guard writes through a public `ledger` getter for one release (the "bag of fields" handle plan §2.1 B rejected) and asks the shell to show the sent row (`showSent`, owner item 3: a module may not ask the old class to do work). Ledger's test apparatus is better and is taken whole.
- New facts the plan did not have: a **second claim step** (`_promoteConfirmedUnsent`, `box_local_rows.dart:310-319`, the F1 fix) reads all four guards; the send fields are 19 plus `_mediaCrypto` (`MP:165`, only reader `box_media_send.dart:158`); `_timerOwed` is written outside the send code (`first_contact_friend.dart:34`); the send needs three shell functions the plan did not name (`_persistDecryptedContent`, `_localBoxRows`, `_addMessageToState`).

## 2. PR 2.3-1: `StoredRecords` (stateless record code)

**Chosen:** Deep's 2.3-2 content, moved first (review-rules §2 D1). `services/messaging/stored_records.dart`, a stateless module over the existing ports, three-commit function pattern (handbook §2, the 2.1-3 precedent).

- **Moves:** `_persistDecryptedContent` (`decrypt.dart:250-336`), `_hasUsableDecryptedContent` (`:340-356`), `_restoreFromPersistedPayload` with `_recordReactions` (`:424-474`), `_wireKey` (`:198-199`), `_boxRowFrom` and `_localBoxRows` (`box_local_rows.dart:97-113, 373-430`), `_boxRecordExpiry` (`box_store.dart:142-149`), `_boxCountdownFromKey`, the persisted key `_boxTickKey` as one public `kBoxTickKey`, and `_parseMessageTypeString` (`MP:965-984`) as a top-level `messageTypeOfWire` in `services/messaging/` (`_restoreFromPersistedPayload` calls it, `decrypt.dart:429`; review2 both). They read `_account.userId`, the encryption provider and the chat list only.
- **Ports:** `MessageRows` (plan rule 6's name) on `EncryptionSignalPort`, the one holder; each member keeps today's null mode (`provider?.` where the code reads `_encryptionProvider?.`; `ownDeviceId` behind an `isWired` guard, because `SignalPort.ownDeviceId` is `provider!`, `signal_port.dart:73`, and `decrypt.dart:275-276` null-checks it). It gains `saveDecryptedContent` here and the unsent-copy members in 2.3-2; one records port, not two (review-rules N8). `ChatDirectory.chat(id)` lands here (`_localBoxRows` reads the chat, `box_local_rows.dart:105-107`).
- **Call sites that stay on the shell in 2.3-1 (renames only; the send code is still there):** `_persistDecryptedContent` ×8 (`actions.dart:134`, `box_actions.dart:144,421`, `box_store.dart:186,314`, `box_sync.dart:379`, `box_send.dart:291`, `box_local_rows.dart:339`).
  - `_wireKey` ×8 (`box_actions.dart:305,440,482,533,607`, `box_local_rows.dart:483`, `box_store.dart:247`, `events.dart:100`); `_restoreFromPersistedPayload` ×1 (`box_store.dart:119`); `_boxRowFrom` ×4 (`box_actions.dart:118,419`, `box_local_rows.dart:476`, `box_sync.dart:472`); `_localBoxRows` ×2 (`box_local_rows.dart:27`, `box_pump.dart:358`); `kBoxTickKey` ×2 (`box_resend.dart:54,68`); `messageTypeOfWire` ×7 (`decrypt.dart:219,243`, `box_store.dart:58`, `box_local_rows.dart:208,247`, `box_send.dart:260`). Mutants M04, M05, M07 sit next to these sites (`messaging-mutants.mjs:145-170`): count every `find` before the ledger run.
- **State:** none (S 0). M +1 (`_records`, with ~270 lines of its logic): the first stateless module reference, so the `modules` description in `scripts/messaging-fields.json` and plan §4's M rule are updated in the same PR to say "moved state, wiring or stateless logic", and the four lists say so (review2-rules N1). ΔL ≈ −260 to −280.
- **Still reaching the shell at merge:** nothing new.
- **Mutants:** C01-C06 of Deep (§9): written-here entry dropped, `sealedFor` dropped, tick written for a peer's row, unusable rows kept, the label guard removed, a null wire keyed. No ledger fault names these functions today, so the commit-2 run must show all six killed; M04, M05, M07 re-run on the renamed sites.

## 3. PR 2.3-2: `MessageOutbox` (the whole send)

**Chosen:** `design-OutboxDeep.md` §1-§8, with the fixes below.

```dart
// services/messaging/message_outbox.dart
enum OutboxReset { freshConnect, reconnect, disconnect, signOut }   // dispose reaches disconnect via MP:1129
abstract interface class MessageOutbox {
  ShellNotice get changed;                         // rule 4; the shell: ..changed.listen(notifyListeners)
  Future<bool> send({...});                        // _encryptAndSend (send.dart:762), same parameters
  Future<bool> sendMedia({...});                   // _sendMediaOverBox (box_media_send.dart:40)
  void fail(String tempId, String reason);         // _markMessageFailed (send.dart:1022)
  Future<void> retry(String tempId);               // retryFailedMessage's body (send.dart:564-583)
  bool withdraw(int messageId);                    // deleteMessage's unsent branch (actions.dart:41-56)
  void kick(int friend, {int? addressChangedDevice});   void kickAll();
  void oweTimer(int own, int friend);              // first_contact_friend.dart:34
  Future<void> endFriend(int friend, Iterable<int> conversationIds);   // box_pump.dart:498
  Future<void> promoteConfirmed(int conversationId, int own, String wireId,
      MessageDeliveryStatus status, {required Map<String, Map<String, dynamic>> kept});   // box_local_rows.dart:295
  Future<List<MessageModel>> unsentRows(int conversationId);           // box_local_rows.dart:183
  List<MessageModel> settleUnsent(List<MessageModel> unsent,
      {required Set<String> sentWires, required Set<String> heldTempIds});   // box_local_rows.dart:46-58
  bool refusedForIdentity(String? tempId);
  void reset(OutboxReset kind);
  MediaCryptoService mediaCrypto;                  // test seam behind setMediaCryptoForTest
}
final class BoxMessageOutbox implements MessageOutbox {
  BoxMessageOutbox({required AccountView account, required SignalPort signal, required MessageRows rows,
      required BoxLinkSource box, required ChatDirectory chats, required Timeline timeline,
      required FrameSender frames, required OwedFrames owed, required SignalSender signals,
      required ApiService api, required StoredRecords records, required ChatTimerSend sendTimer,
      MediaCryptoService? mediaCrypto});
}
```

- **Leaves the class:** the 19 send fields under their own names (code moved verbatim, so mutant anchors change file, not text), `_mediaCrypto`, `_activeConversationIdOverrideForTest` with its `??` logic into `ConversationsChatDirectory`, and `_tempIdSeq` (S −22). `_tokenForReconnect` into `AccountScope` (W −1; a holder move on the 2.1-0 precedent of the user id, stated in the four lists, review-rules N3). `_clearPumpState` is deleted; its body is the signOut arm.
- **`_tempIdSeq` becomes an INSTANCE counter of `OpenChatTimeline`** (`int nextRowId()`), serving all four mint sites (`send.dart:51,90`, `MP:773`, `box_local_rows.dart:217`): one counter, never two, or negative ids collide (review2 both: the shell cannot re-id a finished row, `MessageModel.copyWith` has no `id`, `message_model.dart:322-351`, so leaving the mint in the shell needs a callback or a model edit). A static moved elsewhere earns no S (review-rules D2); an instance member does, and is behaviour-equal in the app, which builds one provider (`main.dart:197`). K26 proves one counter: optimistic and restored rows never share an id. S is 43 − 22 = 21.
- **Deleted part files:** `box_pump`, `box_send`, `box_resend`, `box_media_send`. **Kept:** `send.dart` (entry points + non-`async` forwards, ≈ 620 lines), `box_local_rows.dart` (the chat-open merge, 2.4/2.5), `actions.dart` (the other actions). `_boxOnlyPeer` and `_prebuildBoxSessions` relocate to the shell (they serve the reader and `_boxLists`, not the send).
- **The own sent row:** `_showSent` inlined in the outbox (owner item 3; review-rules B1): `putRow` → `chats.updateLastMessage` → `signals.messageShown` → `raise` → warm-cache refresh, today's order (`history.dart:92-118`, `box_send.dart:308-318`; the peer branch is dead on this path, `box_send.dart:308`). Listed as debt (a copy of the own-row half of `_addMessageToState`) until the reader and history move (2.4 / 2.5) and the two become one.
- **`ChatDirectory`** gains `updateLastMessage` (also needed by `_showPromoted`, review-code §3 item 4; `provider?.` as `box_local_rows.dart:369`; a write on the conversations provider, not the shell, so the port's doc changes from "as a module reads it" to "reads and the last-message write", review2-rules N2), `all` and `activeConversationId` (`chat(id)` already came in 2.3-1); no second "chat with peer" member: the nullable-owner lookups (`send.dart:817-825`, `box_media_send.dart:72-77`) stay verbatim over `all` (review-rules N7).
- **Reset table** (Deep §3, verified cell by cell by both reviewers): one call per site at the site's LAST moved line (`MP:1025`, `1043`, `1051`, `1087`), which keeps the SHAPE of `RECONNECT_END`, U03 and U04; their anchor text changes, so all three are re-pointed and listed (review2-rules N3). Sign-out reads the user id before `MP:1092` nulls it. `_boxInFlight`, `_boxSendSeq`, `mediaCrypto` are reset by no arm; `_boxInFlight` stays a `Set`.
- **Notifications:** 13 sites become `changed.raise()` in place (send ×8, pump ×2, media ×1, `actions.dart:54`, `box_local_rows.dart:370`) plus the inlined own-row raise; library sites 61 → 48. Commit 1 already routes them through the adapter's notice (2.2-1 precedent). Notification counts are wired in `setUp`, never in test bodies (`ShellNotice` takes one listener; review-rules N5).
- **Still reaching the shell at merge:** the chat-timer debt (`sendTimer` → `sendBoxChatTimer`, both ways, 2.5) and the rule-4 signal: exactly plan §3's two. Inherited: `_boxLists` through `FrameSender` (2.4).
- **Call sites:** `send.dart` 19 (the two mints included), `messaging_provider.dart` ≈ 14, `box.dart:619,633`, `box_receipts.dart:209`, `first_contact_friend.dart:34`, `box_local_rows.dart` 2, `actions.dart` 1. `ConnectionProvider` 0 (the regex at `connection_provider_labelled_wiring_test.dart:17-30` still matches), screens 0, composer test 0. **Existing test bodies edited: 0**; one import (`kBoxResendCap`, `messaging_provider_box_resend_test.dart:444`).
- **Docs in the same PR** (code wins): `frontend/docs/e2e-invariants.md:39,78,81,144` and `frontend/docs/composer-media.md:49-50` (names `_sendMediaOverBox` and a `_boxMayCarryMedia` that does not exist; the first await is `_friendQueueBusy`, `box_media_send.dart:81`).

## 4. Tests and mutants (both PRs follow the handbook's three commits)

From Deep (K01-K03, K05-K24, KR1-KR11) and Ledger (the rest), with the reviewers' fixes:

- **Tests first:** the 4 s slot (K01; U02 exists at shell level, `messaging_shell_unrun_test.dart:129-151`); the duplicate block asserted by its log line `SEND_DUPLICATE_BLOCKED` in `E2eDiagLog` (Ledger D02; 0 hits in `test/` today); the in-flight window as Ledger's D03 (in-flight behaving like a count), not Deep's K04. The window's answer today ("failed and waiting" while the pump writes) is pinned as a **suspected defect** in `messaging_shell_suspected_defects_test.dart` style and filed as program §10 row 12, not as a contract.
- **Per-cell reset table:** Ledger's LR table (fill every field, reset one kind, assert the table exactly; one fault per cell), plus R01-R03/O06 re-pointed as "an arm clears in-flight" (today they insert `_boxInFlight.clear();` into `MP`, which no longer compiles once the field leaves, `messaging-mutants.mjs:251-256,454-455`) and "a kind resets the send number". The table needs a `@visibleForTesting` state snapshot and fill seam on both the commit-1 adapter and `BoxMessageOutbox` (not on `MessagingProvider`, so not P), so commit 3 changes only `setUp`; some cells (`_sendNeverGoes`, `_boxResendDue`) cannot be seen through behaviour (review2-rules M3).
- **Shell rows, swap AND delete per call** (handbook §2): KR1-KR11 plus Ledger's H02, H03, H05, H06, H11. H08 builds the red latched row with the DEFECTS pattern (`afterKeepHold`, leave and reopen; `messaging_shell_suspected_defects_test.dart:41-55`), or the swap survives on the `sending` status check (`send.dart:569`); KR6 kills its swap through the identity verdict the reconnect arm clears (`MP:1036`) and needs no such pattern. KR9 (sign-out call below `_account.userId = null`) covers R11.
- **Write order (M16):** Ledger's D09 log `[keep, nextLocalId, cacheShown, storeSent, recordExists, drop, showSent]` (`box_send.dart:288-299`).
- **Own sent row:** a mutant removing `_showSent`'s `raise` (review-code §2 item 3), plus K21, K22.
- **Fixed or dropped:** K25 rewritten so the override differs from the provider's active chat (the harness sets both alike, `messaging_shell.dart:481-487`); Ledger D08 and W03 dropped (unobservable / does not compile).
- **Ledger housekeeping:** the `inReconnect` helper (`messaging-mutants.mjs:119`, anchored on `_cancelDelayedRetryIfAny();`) is re-pointed, or R01, R04, R08, R12, O06, P03, R-Q3 turn into no-ops; the `survives` notes of R03 and O05 are deleted (module tests kill both; a kill under a `survives` note fails the run, `:1375`); every re-pointed id is listed in the PR; every `find` is counted before the run.

## 5. Risks (device)

| Risk | Caught by |
|---|---|
| An `async` forward adds a turn (image before caption; two quick sends) | `chat_input_bar_attachment_test.dart:422`; `messaging_shell_order_test` |
| A notification count changes | K12, K13, the slot test, `messaging_shell_notifications_test` |
| Kept copies survive sign-out (reset after the user id is nulled) | M08, KR9 |
| `_boxInFlight` cleared or counted | D03, LR "an arm clears in-flight" |
| The claim split across an await | K10, K11, box_pump tests `:613`, `:655` |
| The inlined own-row display drifts from `_addMessageToState` | K21, K22, the raise mutant |
| The web link preview reads `AccountView.token` (`send.dart:889`, `kIsWeb` false in VM tests) | NOT unit-testable: device drive on web, send a link, see the card |
| The record writer's renamed sites (2.3-1) drift | M04, M05, M07 and the inbound suites |

Device drive per PR on web, the emulator `umbra_drive` and the Samsung (ask the owner before touching a phone):
- **2.3-1 (`StoredRecords`)** is the record writer and reader of BOTH directions: drive a received text, photo and voice; a received edit, delete and reaction; a sent text whose record is stored (✓, then the chat reopened and the app restarted, the row stays sent and appears once); a disappearing message's countdown after a restart (`kBoxTickKey`); and the chat list's last message after a restart (`applyStoredBoxLastMessages`).
- **2.3-2 (`MessageOutbox`)**: steps 8-10 of the device script three times each (plan §3), plus a calm-hold waiting row, an unfriend with waiting rows, a photo sent offline then Retry, a link preview on web, and the upgrade drive at the release.

## 6. Owner questions

1. **The order of release 3.** "Release 3 first moves the small piece that saves a received or sent message on the phone (no visible change), then the big sending move. In the other order, the big move would run on phones for one step while still asking the old code to do two jobs, and it would land before the piece it needs. Do it in this order?" Recommended: **yes**. The cost: the first PR touches the receiving code, by renames only.
2. **Go for release 3** with this design (2 PRs, each merged only on his OK after its device drive; the release on his OK after the full device script). The plan's "withdraw and restore" PR no longer exists separately: it is inside the big PR, because those steps change the same send state.

Not asked (technical, allowed by the rules): one class vs a ledger, the kept forwards, `_tempIdSeq`.

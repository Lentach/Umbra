# Design `OutboxLedger`: a synchronous `SendLedger` under an async `MessageOutbox` (release 3, step 2.3)

**Verdict.** The design fits in 2 PRs and reaches both release targets: S 43 → 23 after 2.3-1, and L ≈ 8,160 after 2.3-2 against ≤ 8,200. The L margin is about 40 lines, inside the estimate error. There is one honest cost. At 2.3-1's merge, **three shell callbacks remain beyond the two that plan §3 names**: the record writer, the stored-row read and the sent-row display. All three live in code that moves in 2.4 or 2.5, and avoiding them would mean copying shell code. I recommend **go, with one owner question**, not stopping after release 2. The constraint pays off for the reset table and the two claim steps; its cost is a wide ledger API (§10). Everything below was read on `9cc9f585`. I did not edit or run anything except `node scripts/messaging-metrics.mjs`, which printed S 43, W 9, M 11, P 120, L 10,471 and 61 notify sites.

## 1. Interface

```dart
// services/messaging/send_ledger.dart: no Future, Timer or IO; the clock is injected and read only when a wire id is minted.
enum OutboxReset { freshConnect, reconnect, disconnect, signOut }   // SendReset (frame_sender.dart:49) has no reconnect/disconnect
typedef HeldBody = ({Uint8List ciphertext, String key, String iv, String? recording});   // today _BoxMediaBody (box_media_send.dart:9)
abstract interface class SendLedger {
  // the four per-message guards (plan rule 2) and the two claim steps
  bool latch(String t); void release(String t); bool isLatched(String t);           // send.dart:866, :1024
  void enterFlight(String t); void leaveFlight(String t); bool inFlight(String t);  // a Set, never cleared
  bool isPumpOwned(String t); void ownForPump(String t); void disownForPump(String t);
  bool isUserDeleted(String t);
  bool busy(String t);                              // box_pump.dart:225-227
  bool claimWaiter(String t);                       // box_pump.dart:342-348 (the row flip is the caller's next statement)
  bool claimKept(String t, {required bool waits});  // box_local_rows.dart:311-318 (F1's claim)
  bool withdraw(String t);                          // actions.dart:48-50, non-short-circuit `|`, then userDeleted.add
  // identity verdict, wire-id pin, kept marks
  bool refusedForIdentity(String? t); void noteRefused(String t); void clearRefused(String t);
  String wireIdFor(String t);                       // send.dart:746-756, mints once
  void pinWire(String t, String wire, {required bool kept}); void handedToBox(String t);   // box_pump.dart:256-258; box_send.dart:199
  void keep(String t); bool isKept(String t); void stored(String t);                      // box_local_rows.dart:144; box_send.dart:299
  void forget(String t);                            // box_pump.dart:366-369
  bool settleIfStored(String t, Set<String> sentWires);     // box_local_rows.dart:47-54 (the in-flight + wire half)
  bool restorePin(String t, String wire);           // box_local_rows.dart:209-211, answers inFlight
  // pump flags, RAM waiters, never-goes, timer debt, re-send marks, send numbers, held bodies
  bool startPump(int own, int friend); void pumpPass(int own, int friend);
  bool again(int own, int friend); void endPump(int own, int friend); bool isPumping(int own, int friend);
  void waitInRam(String t, {required int conversationId, required int at}); bool stopRam(String t);
  bool ramWaitsIn(int conversationId);
  Iterable<({String tempId, int conversationId, int at})> get ramWaiters;   // insertion order kept
  Set<String> endRamWaitingIn(Set<int> conversationIds);
  void neverGoes(String t); bool takeNeverGoes(String t);
  void oweTimer(int own, int friend); bool takeOwedTimer(int own, int friend); Iterable<int> owedTimers(int own);
  void markResend(int friend, Map<int, int> devices); Map<int, int>? takeResend(int friend);
  Iterable<int> get resendFriends; void forgetResend(int friend);
  int nextSendNumber(); int get sendNumber; void noteSent(String wire, int seq); Map<String, int> get sentNumbers;  // live view
  HeldBody? bodyOf(String t); HeldBody holdBody(String t, HeldBody b); void dropBody(String t);
  void reset(OutboxReset kind);
}
final class MessageSendLedger implements SendLedger { MessageSendLedger({int Function()? micros}); }

// services/messaging/message_outbox.dart: the async pipeline; it owns every await.
abstract interface class MessageOutbox {
  ShellNotice get changed;                               // rule 4: the shell listens with notifyListeners
  Future<bool> send({required int recipientId, required String content, required String tempId,
      int? effectiveExpiresIn, int? effectiveReplyToId, String messageType = 'TEXT', String? mediaUrl,
      int? mediaDuration, String? mediaKey, String? mediaIv, int? mediaWidth, int? mediaHeight, String? mediaThumbHash});  // _encryptAndSend
  Future<bool> sendMedia({required int recipientId, required String tempId, required String messageType,
      Uint8List? bytes, String? recording, String content = '', /* …as today's _sendMediaOverBox */});
  Future<void> retry(String tempId);                     // retryFailedMessage body (send.dart:565-580)
  void kick(int friend, {int? addressChangedDevice}); void kickAll();
  void markFailed(String tempId, String errorMsg);
  bool refusedForIdentity(String? tempId);
  void oweTimer(int own, int friend);                    // first_contact_friend.dart:34
  Future<void> endWaitingOfFriend(int friend, Iterable<int> conversationIds);   // box.dart:619,633
  MediaCryptoService mediaCrypto;                        // test seam behind setMediaCryptoForTest
  @visibleForTesting void retryInPlace(String tempId); @visibleForTesting void noteRefusedForTest(String tempId);
  void reset(OutboxReset kind);
  // 2.3-1 only, removed in 2.3-2:
  SendLedger get ledger; bool claimKept(String tempId, {required bool waits});
  // 2.3-2 adds: bool withdraw(int messageId); ({MessageDeliveryStatus status, bool waiting})? restore(String t, Map<String, dynamic> kept);
  //   List<MessageModel> settleRestored(...); Future<void> promoteConfirmed(int conv, int own, String wire, MessageDeliveryStatus s, {required Map<String, Map<String, dynamic>> kept});
}
typedef ShowSent = void Function(MessageModel sent);
typedef StoreSent = Future<void> Function(MessageModel sent, {String? sealedFor});
typedef StoredRows = Future<List<MessageModel>> Function(int conversationId);
typedef SendChatTimer = Future<void> Function(int peer, int? seconds, DateTime at);
final class BoxMessageOutbox implements MessageOutbox {
  BoxMessageOutbox({required SendLedger ledger, required AccountView account, required SignalPort signal,
      required SendStore store, required ChatDirectory chats, required BoxLinkSource box, required FrameSender frames,
      required OwedFrames owed, required SignalSender signals, required Timeline timeline, required ApiService api,
      required ShowSent showSent, required StoreSent storeSent, required StoredRows storedRows,
      required SendChatTimer sendChatTimer, MediaCryptoService? mediaCrypto});
}
// services/messaging/box_resend_pass.dart: the third small class (box_resend.dart nearly verbatim), stateless,
// built by the outbox from its own ports; pickBoxResend top-level; kBoxResendCap, kBoxTickKey exported.
```

**Ports.** All are reused except one new interface.
- **New: `SendStore`.** One interface, implemented by `EncryptionSignalPort`, the one holder, as `OwedReceiptStore` was in release 2. Each member uses today's operator:
  - `provider?.`: `keep` → `saveBoxUnsent` (box_local_rows.dart:160), `markWaiting` → `setBoxUnsentWaiting` (box_pump.dart:289,419,485), `waiting` → `boxUnsentWaiting` (box_pump.dart:385), `drop` → `dropBoxUnsent`, `clearKept` → `clearBoxUnsent` (MP:1081), `forgetPendingPreKeyFetch` (send.dart:976), `dropOwedOf` → `dropBoxOwedOfPeer` (box_pump.dart:507).
  - `provider!.`: `anchorOf` → `accountAnchorSync` (box_send.dart:194, box_resend.dart:166), `cacheShown` (box_send.dart:290), `recordExists` (:296), `recordsOf` → `localMessageRecords` (box_resend.dart:160).
  - `cachedDeviceList` keeps `_encryptionProvider?.` (box_pump.dart:129) as `_signal.isWired ? _signal.cachedDeviceList(f) : null`.
- **`ChatDirectory` gains 3 members** returning the model, so every `getOtherUserId(c, nullableOwn)` stays textually identical:
  - `byId` = `provider?.getConversationById`, which is the same `where(id).firstOrNull` (conversations_provider.dart:477-478);
  - `withPeer(peer, {int? own})`, needed for send.dart:817 and box_media_send.dart:72-77, where own may be null;
  - `all`.
- **`AccountView` gains `token`.** `_tokenForReconnect` (MP:181) moves into `AccountScope`; the shell writes it in `setToken` (MP:906) and `clearAll` (MP:1093). That is W −1, and the web link-preview fetch (send.dart:889-895) no longer reaches the shell.
- **Who constructs it.** The shell, as `late final _outbox = BoxMessageOutbox(ledger: MessageSendLedger(), …)..changed.listen(notifyListeners)`, the same pattern as `_signalSender` (MP:~515). M +1. The ledger is not a shell field.

## 2. State it owns

| Field | On `9cc9f585` | Goes to |
|---|---|---|
| `_emittedSendTempIds`, `_identityRefusedSendTempIds` | MP:214, :225 | ledger |
| `_pumping`, `_pumpAgain`, `_pumpOwned`, `_ramWaiting`, `_sendNeverGoes`, `_timerOwed`, `_userDeletedTempIds` | MP:255, 256, 259, 264, 268, 272, 277 | ledger |
| `_boxResendDue`, `_boxSendSeq`, `_boxSentSeq` | MP:286, 292, 293 | ledger |
| `_sendTokenByTempId`, `_boxTempIds`, `_boxInFlight` (a Set; no reset clears it), `_boxUnsentTempIds` | MP:313, 319, 323, 328 | ledger |
| `_boxMediaBodies` | MP:597 | ledger (sync data; its reset is in the table) |
| `_delayedRetryTimer`, `_delayedRetryTempId` | MP:198-199 | outbox (a Timer cannot go in the ledger) |
| `_mediaCrypto` (S list; its only reader is box_media_send.dart:158) | MP:165 | outbox; `setMediaCryptoForTest` (MP:168) stays as a forward |

- Readers verified by grep: the 7 part files in play plus `first_contact_friend.dart:34`, which writes `_timerOwed`. `_clearPumpState` (MP:295-305) is deleted; its body becomes the ledger's signOut arm.
- **Stays on the shell:**
  - `_tempIdSeq` and `_tempIdMint` are statics shared with every optimistic row (send.dart:49, `_unsentRow` box_local_rows.dart:221). Moving them would change static semantics.
  - `_calmHolds` and `hasCalmHold` belong to the gate (CP:572).
  - `_boxLists` moves in 2.4.
  - `_api` (W) is shared with the anti-quantum note (send.dart:485) and passed to the outbox in its constructor.
  - `sendWaitReason` (box_pump.dart:40-47) reads no send state. It stays by name and uses `_chats.peerOf`.

## 3. Reset table

There is one call per shell site, placed at the site's first moved line. Every line it crosses is synchronous, with no notify and no await.

| Kind (site) | Clears (the shell line it reproduces) | Keeps |
|---|---|---|
| freshConnect (`MP:998`) | latch :998, verdicts :999, RAM waiters :1002, never-goes :1003, tokens :1004, box temp :1005, kept marks :1006, held bodies :1007; 4 s slot :1025 | in-flight, pump flags and owned, user-deleted, timer debt, resend marks, sent numbers, send number |
| reconnect (`MP:1035`) | latch :1035, verdicts :1036, tokens not in box temp :1039-1041; slot :1043 | everything else |
| disconnect (`MP:1051`) | slot :1051 | all ledger state |
| signOut (`MP:1071`) | latch :1071, verdicts :1072, the 9 pump fields :1073 (MP:296-304), tokens :1074, box temp :1075, kept marks :1076; `store.clearKept(userId)?.ignore()` :1079-1082 (userId is nulled only at :1092); bodies :1083; slot :1087 | in-flight, send number |
| dispose | through `onDisconnect()` at MP:1129 → disconnect arm | — |

Order inside each arm: ledger clears, then kept-copy sweep, then bodies, then slot, which is today's relative order. The fresh-connect slot cancel moves from :1025 to :998, and the signOut cancel from :1087 to :1071. Both cross only synchronous resets (`BoxDeviceListRefresh.reset` box_device_list_refresh.dart:79-85 clears maps and a timer), so the move cannot be observed.

## 4. The PR cut (2 PRs; no third)

- **2.3-1 moves:**
  - `send.dart:561-1120` (retry, `_retryNow`, `_sendTokenFor`, `_encryptAndSend`, `_markMessageFailed`, the slot, `_retrySendInPlace`);
  - all of `box_pump.dart`, **including `_endWaitingOfFriend` (box_pump.dart:498-541)**;
  - `box_send.dart` (`_boxQuoteOf`, `_sendOverBox`, `_peersAllPaused`);
  - `box_resend.dart`, which becomes `BoxResendPass`;
  - `box_media_send.dart`;
  - `_keepBoxUnsent` (box_local_rows.dart:116-176);
  - all 20 fields.
- **Deleted part files:** `box_pump`, `box_send`, `box_resend`, `box_media_send`.
- **Relocated, not moved:** `_boxOnlyPeer` (box_send.dart:9-14; used by decrypt.dart:361,401, box_store.dart:219, box_friend_read.dart:155) goes to decrypt.dart, which moves in 2.4. `_prebuildBoxSessions` (box_send.dart:26-57; used by `_boxLists` at MP:379) goes next to `_boxLists` in MP.
- **`send.dart` keeps** its entry points plus forwards for `kickSendPump`, `kickSendPumps` and `sendWaitReason`. They stay extension methods, so `connection_provider_labelled_wiring_test.dart:5-30` still matches `messaging.kickSendPumps`.
- **Deviation from the plan's row: "ending a friend's waiting rows" moves in 2.3-1, not 2.3-2.** It is pump state in `box_pump.dart`. Leaving it on the shell would need 3 more transitional members and keep that part file alive.
- **2.3-2 moves** (restated row: withdraw, restore and the F1 promotion):
  - the unsent branch of `deleteMessage` (actions.dart:40-57);
  - the settle loop of `_mergeLocalBoxRows` (box_local_rows.dart:44-58);
  - the pin and status part of `_unsentRow` (:196-226; the shell keeps minting `-++_tempIdSeq`);
  - `_keptSendModel`, which becomes a top-level `keptSendModel`;
  - `_promoteConfirmedUnsent` and `_showPromoted` (:283-371).
- **Why rule 2 holds:** all four guards enter one object in 2.3-1. In the window between the PRs, the shell's not-yet-moved code reaches them only through ledger methods (`withdraw`, `settleIfStored`, `restorePin`, `isUserDeleted`, `stored`, `pinWire`) and `_outbox.claimKept`. Both claim steps stay one synchronous method plus the row flip, with no await between them. The second claim step, `box_local_rows.dart:311-319`, is not in any Phase-1 design (Facts 1).
- **Commits for 2.3-1** (the handbook's state-only plus function pattern):
  1. Interfaces, `SendStore`, `ChatDirectory`, `AccountView.token`, and an adapter part with `_LegacySendLedger` over the **old fields** and `_LegacyOutbox` with non-`async` calls to the old private functions. Every one of about 150 field accesses in the 7 part files switches to `_ledger.x`. Entry points and resets call `_outbox`. Adds `sendLedgerForTest` and `outboxForTest`.
  2. Tests (§9), with the mutant run in a detached worktree.
  3. The real classes; the adapter, getters and the 4 part files are deleted. The test diff is imports and setUp only.
- **2.3-2** follows the same three commits. The `ledger` getter and `claimKept` become private in its commit 3.

## 5. Call sites changed

- **2.3-1:**
  - `send.dart` entry points: 7 call sites. `_encryptAndSend` at :72 and :107 becomes `_outbox.send`; `_sendMediaOverBox` at :160, :256, :341, :406, :458 becomes `_outbox.sendMedia` with the same `await`.
  - `_markMessageFailed` stays as a 1-line private forward, so its 13 entry-point callers are unchanged.
  - Kept by name as forwards: `retryFailedMessage`, `encryptAndSendForTest`, `retrySendInPlaceForTest`, `kickSendPump`, `kickSendPumps`, `sendWaitReason`, `sendRefusedForIdentity`, `markSendRefusedForIdentityForTest`, `setMediaCryptoForTest`.
  - MP: 4 reset sites, `setToken`, the token line in `clearAll`, and `_parseMessageTypeString` (MP:964-984), which becomes a forward to a top-level `messageTypeOfWire` that the outbox also uses.
  - Other parts: `box.dart:619,633`; `first_contact_friend.dart:34`; `actions.dart:47-50`; `box_local_rows.dart` 4 groups (:47-55, :209-223, :311-319, :325/:344/:348-349); `send.dart:485`.
  - `ConnectionProvider` 0, screens 0 (`failed_send_retry.dart:60,67,154` read the shell), the composer test 0.
  - **Existing test bodies edited: 0.** One import line goes into `messaging_provider_box_resend_test.dart`, because `kBoxResendCap` is asserted at :444. `test/support/messaging_shell.dart` gains a `setBoxUnsentWaiting` recorder, which is a helper change only.
- **2.3-2:** `actions.dart` 1, `box_local_rows.dart` 3, `box_receipts.dart:209` 1. Test bodies edited: 0.

## 6. Still reaching the shell at merge

| Dependency | Why | Removed by |
|---|---|---|
| `showSent` → `_addMessageToState` + warm-cache refresh (history.dart:92-119; box_send.dart:309-318) | shared display code (also inbound: box_store.dart:374) | 2.5 |
| `storeSent` → `_persistDecryptedContent(writtenHere: true, sealedFor:)` (decrypt.dart:254) | the one record writer; every inbound store uses it | 2.4 |
| `storedRows` → `_localBoxRows` (box_local_rows.dart:101; used at box_pump.dart:356-359) | stored-row decoding (`_boxRowFrom`, `_hasUsableDecryptedContent`) | 2.5 |
| `sendChatTimer` → `sendBoxChatTimer` (first_contact_friend.dart:15) | the chat-timer debt (plan-named) | 2.5 |
| `changed` → `notifyListeners` | rule-4 signal (plan-named) | — |
| inherited `_boxLists` through `FrameSender` | | 2.4 |
| 2.3-1 only: shell code still calling ledger methods (withdraw, settle, restore pin, promotion) | not yet moved | 2.3-2 |

At 2.3-2's merge the table is the same minus the last row.

**Owner question:** three callbacks more than plan §3 names. Removing them now means pulling decrypt, history and stored-row code into a send PR. Recommended answer: accept, like release 2's three seals (program §2.1 item 25).

## 7. Notifications

- **2.3-1:** 11 `notifyListeners()` sites move, and each becomes `changed.raise()` at the same place.
  - `_retryNow` ×5 (send.dart:612, 635, 659, 689, 727): unconditional after `replaceFirst`.
  - `_markMessageFailed` (:1029): always, even when the row is gone; the latch is released first (:1024).
  - Slot callback (:1061): unconditional, after `_retrySendInPlace`.
  - `_retrySendInPlace` (:1111).
  - `_dropWaiter` (box_pump.dart:372): only if a row was removed.
  - `_setRow` (:478): only if the row was found.
  - Upload row (box_media_send.dart:250): only if the row was replaced.
- **Stay in the shell:** the entry points (send.dart:69, 105, 141, 190, 241, 316, 382, 450) and `history.dart:118`, which is reached through `showSent` in the same stack. Library sites go 61 → 50.
- **2.3-2:** actions.dart:54 and box_local_rows.dart:370 move to `raise()`, giving 48. box_local_rows.dart:84 stays with the merge.
- **The composer fake:** `_ThrowingVideoMessaging.notifyListeners` (chat_input_bar_attachment_test.dart:223-237) throws at send.dart:316, which stays. `listen(notifyListeners)` binds the override in any case.

## 8. Numbers

| | Now | 2.3-1 | 2.3-2 | Target |
|---|---|---|---|---|
| S | 43 | **23** (−20) | 23 | ≤ 30 ✓ |
| W | 9 | **8** (−1: `_tokenForReconnect`) | 8 | never up ✓ |
| M | 11 | **12** (+1 `_outbox`, with its logic) | 12 | |
| P | 120 | 120 (every public name kept as a forward; the test getters exist in commits 1-2 only) | 120 | never up ✓ |
| L | 10,471 | **≈ 8,342** (ΔL ≈ −2,129) | **≈ 8,157** (ΔL ≈ −185) | ≤ 8,200 ✓, margin ≈ 40 |

**How ΔL for 2.3-1 was counted (lines from `wc` and the cited ranges):**

| Item | Lines |
|---|---|
| 4 part files deleted (542 + 336 + 312 + 282) | −1,472 |
| 4 `part` lines | −4 |
| `_boxOnlyPeer` and `_prebuildBoxSessions` relocated | +50 |
| pump forwards | +25 |
| `send.dart:561-1120` | −560 |
| kept forwards in `send.dart` | +34 |
| `box_local_rows.dart` (`_keepBoxUnsent` 61, claim block 7, others 4) | −72 |
| `actions.dart` | −1 |
| MP fields and docs :209-328 | −105 |
| MP :590-597 | −9 |
| MP :165 and the token | −4 |
| MP resets (−10, −7, −13) | −30 |
| `_parseMessageTypeString` | −19 |
| construction and the `showSent` helper | +38 |

**ΔL for 2.3-2:** deleteMessage −17, settle loop −14, `_unsentRow` −15, `_keptSendModel` −58, promotion and `_showPromoted` −81.

**Stop rule:** if 2.3-1 measures above 8,385, 2.3-2 cannot reach 8,200. The lead then reports to the owner at that point, not at the release.

## 9. Mutants (commit 2)

- **Module tests** go through `outboxForTest` and `sendLedgerForTest`, with fakes from `box_send_fakes.dart`.
- **Shell tests** go into a new file, `messaging_shell_outbox_test.dart`.
- **Re-pointed in the same PR:** M01-M03, M06, M08-M10, M16, M17, R01-R03, O01, O02, O04-O06, U01-U07, U11, F102, F103, F105, F301, N04, N05, N07, P05, E06, E09, F508, and the `RECONNECT_END` constant (which carries R04, R08, R12, P03 and U05).

**2.3-1:**

| Id | Fault | Goes red |
|---|---|---|
| D01 (4 s slot, U02 at module level) | `_schedule` loses `_slot?.cancel()` | "a second timeout replaces the first: only the newest fires, at its own time" (fakeAsync) and unrun_test:129 |
| D02 (duplicate block, M01 at module level) | `if (!_ledger.latch(t) && false)` | "a second attempt while latched encrypts nothing and logs `SEND_DUPLICATE_BLOCKED`" (`E2eDiagLog.entries`; today asserted nowhere) |
| D03 (in-flight window during a pump write) | send's `finally` becomes `if (!_ledger.isPumpOwned(t)) _ledger.leaveFlight(t)` (in-flight behaves like a count) | "while the pump's `markWaiting(false)` is pending (gated), `inFlight` is false and `restorePin` answers failed" (box_send.dart:321 vs box_pump.dart:289-301) |
| D04 / M16 | `if (true \|\| await _store.recordExists(id) == true)` | write-log test: an unproven record keeps its kept copy (no `drop`, `isKept` true) |
| D05 | `markFailed` raises only when the row was found | "a failed send whose row left the open chat raises once" |
| D06 | `_setRow` raises when the row is missing | claim of a waiter with no row raises 0 |
| D07 | the slot raises only when its row is found | "the slot raises once when it fires, row gone" |
| D08 | `_holdForGate` loses `!isPumpOwned(t)` before its kick | "the pump's own refusal does not kick itself" (one pump run) |
| D09 | `showSent` moved above `await _storeSent` | write-log order `[keep, nextLocalId, cacheShown, storeSent, recordExists, drop, showSent]` |
| D10 / U07 | `retry` does not cancel the slot | module test and unrun_test:153 |
| K01, K02, K03 | `claimWaiter` loses the user-deleted read / the in-flight read / the `enterFlight` | ledger: "withdrawn ⇒ refused", "in flight ⇒ refused", "claimed ⇒ in flight and pump-owned" |
| K04 | `withdraw` uses `\|\|` | "withdraw forgets the kept mark AND the RAM wait" |
| K05 | `wireIdFor` re-mints when present | "same tempId ⇒ same wire id" |
| K06 / O05 | `startPump` starts while running | "a kick while running is marked again, not started" (O05 survives at the shell, mutants:449; dies here) |
| K07 | `markResend` keeps the newest instead of the highest | ledger |
| K08 / F102, K09 / F105 | `claimKept` ignores `waits` / ignores in-flight, latch and pump-owned | ledger and the receipts tests |
| M08 | `clearKept` removed from signOut | outbox reset test and RESETS |
| M09 | latch clear removed from the reconnect arm | ledger table and DEFECTS |
| M17 | pump clears removed from signOut | ledger table and RESETS |
| LR01-LR31 | one per reset cell of §3: delete that arm's line | one table test per kind (fill everything, reset, assert exactly §3). R01-R03 and O06 become "an arm clears in-flight"; another fault: "a kind resets the send number" |

**Shell tests, one per reset row, each with a swap mutant and a delete-the-call mutant:**

| Id | Fault | Goes red |
|---|---|---|
| H01 | fresh-connect call deleted | U04's test |
| H02 | fresh → reconnect | new: "a fresh connect forgets a RAM-only waiting picture: the next kick writes nothing for it" |
| H03 | fresh → signOut | new: "a fresh connect keeps the kept copies; the reopened chat shows the red row" |
| H04 | reconnect call deleted | U05 |
| H05 | reconnect → fresh | new: "a box send's Retry after a reconnect carries the same wire id" |
| H06 | reconnect → disconnect | DEFECTS (M09's two seals) |
| H07 | disconnect call deleted | U06 |
| H08 | disconnect → reconnect | new: "a disconnect keeps the latch of a running send: the Retry is refused, one seal" |
| H09 | signOut call deleted | U03 and RESETS |
| H10 | signOut → fresh | RESETS (M08, M17) |
| H11 | `onDisconnect()` deleted from dispose | new: "dispose cancels the 4 s slot: no encrypt after it" |

**2.3-2:**

| Id | Fault | Goes red |
|---|---|---|
| W01 | `withdraw` does not mark user-deleted | box_pump_test:613 and a module test |
| W02 / N16 | its `raise()` removed | "deleting an unsent row raises once" |
| W03 | the `owner != null` check dropped | "signed out: nothing withdrawn" |
| W04 | settle keeps the stored send's copy (`drop` removed) | chat-open test |
| W05 | `restore` reads in-flight as false | "restored while in flight ⇒ sending, not waiting" |
| W06 | the promotion skips its user-deleted re-check (box_local_rows.dart:324-326) | "deleted during `nextLocalId` ⇒ not promoted" |
| W07 | the promotion's `finally` does not fail the row | "Retry after an unproven promotion seals again" |
| W08 / F103 | the promotion keeps its kept copy | receipts tests |

## 10. Risks and verdict

| Device risk | Caught by |
|---|---|
| The commit-1 rewrite of about 150 field accesses picks the wrong method | K and LR tests; box_pump, box_send, media and resend suites; DEFECTS and RESETS |
| An `async` forward adds a turn | "image before caption" (chat_input_bar_attachment_test.dart:422); `messaging_shell_order_test` |
| A notify count changes (always / when found / unconditional) | D05-D07; `messaging_shell_notifications_test` |
| The kept copies survive sign-out (reset after `userId = null`) | M08 |
| `_boxInFlight` turned into a count or cleared | D03; R01-R03 re-pointed |
| The claim split across an await | K01-K03; box_pump_test:613, :655 |
| Kick order changes (Set iteration) | the ledger keeps insertion order; ORDER tests |
| **Web link preview reads `AccountView.token`** (send.dart:889: `kIsWeb` is false in VM tests) | NOT unit-testable. Device drive on web: send a link and see the preview card |
| Media retry or upload under a closed gate | `messaging_provider_media_send_test`; drive: photo while offline, then Retry |

Device drive: steps 8-10 three times each on web, the emulator and the Samsung (plan), plus a calm-hold waiting row and an unfriend with waiting rows.

**Verdict on the constraint.** It is partly worth it.
- **What it buys:**
  - The reset table becomes a 31-cell table test that runs in microseconds.
  - O05, which survives through every entry point today, dies at the ledger.
  - Both claim steps become synchronous ledger methods whose atomicity is a property of a method, not a convention across 7 files.
- **What it costs:**
  - About 48 ledger members, of which about 35 are one-line accessors the outbox calls at about 150 sites. That is the "bag of fields" shape the plan's reviewers rejected (plan §2.1 B). It is saved here only because both halves ship in one PR.
  - About +200 lines, which is most of the L margin.
- **Without the constraint**, I would keep a ledger with only the decisions (`latch`/`release`, `claimWaiter`, `claimKept`, `withdraw`, `wireIdFor`/`pinWire`, `markResend`, `startPump`/`endPump`, `reset`; about 14 members) and leave the plain bookkeeping maps (RAM waiters, never-goes, timer debt, re-send marks, held bodies) as private outbox fields, with the outbox's `reset` calling `ledger.reset`. That gives up "one reset table in the ledger" but halves the API.
- **No new defect candidates were found.** Candidates 3 and 7 move verbatim with their DEFECTS tests byte-identical; row 10 is untouched.

## Facts (verified on `9cc9f585`; the plan or the old designs get these wrong)

1. **There is a second claim step.** `_promoteConfirmedUnsent` (box_local_rows.dart:311-319, the F1 fix) reads four guard sets (`_userDeletedTempIds`, `_boxInFlight`, `_emittedSendTempIds`, `_pumpOwned`) plus the record's waiting flag, then writes the latch. It is in no Phase-1 design. Plan rule 2 cites `box_pump.dart:351-365`; the claim is now at :341-353.
2. **The plan row says "18 guard and queue fields"; it is 19, plus a 20th.** `_mediaCrypto` (MP:165) has its only reader in moving code (box_media_send.dart:158).
3. **`_timerOwed` is written outside the send files**, at first_contact_friend.dart:34. Layered's "stays" breaks hard rule 1.
4. **Plan §3's "two leftovers" cannot hold without copying shell code.** The send also needs `_persistDecryptedContent` (decrypt.dart:254, called at box_send.dart:291), `_addMessageToState` (history.dart:92, called at box_send.dart:309) and `_localBoxRows` (box_local_rows.dart:101, called at box_pump.dart:358).
5. **`box_send.dart` holds two functions that are not send code:** `_boxOnlyPeer` (:9-14) and `_prebuildBoxSessions` (:26-57, used by MP:379). Deleting the file means relocating them.
6. **Program §10 row 3's line numbers are stale.** It cites `send.dart:827-838, :879`; now `keep()` is at :815, the link preview at :879-908, and the kept copy is written at :923.
7. **Two of the "tests first" already exist at the shell level.** The 4 s slot: messaging_shell_unrun_test.dart:64-216, including "a second timeout takes the one slot" at :129 (U02). The duplicate block: M01 is killed by no_route_test.dart:192-228 through the delivery count. `SEND_DUPLICATE_BLOCKED` is still asserted nowhere in `test/`. No test exists for the pump-write window.
8. **The in-flight set really is a Set, not a count.** box_send.dart:321 removes the id while the pump still awaits `setBoxUnsentWaiting(waiting:false)` (box_pump.dart:289-293); the pump's `finally` removes it again (:300-301).
9. **`SendReset` (frame_sender.dart:49) has only 3 kinds**, and `ChatDirectory.conversationWith` needs a non-null `own` (chat_directory.dart:10). The send sites pass a nullable id (send.dart:817; box_media_send.dart:72-77).
10. **`kickSendPumps` is an extension method** (box_pump.dart:83), pinned by source regex (connection_provider_labelled_wiring_test.dart:5-30). It must stay an extension member by name.
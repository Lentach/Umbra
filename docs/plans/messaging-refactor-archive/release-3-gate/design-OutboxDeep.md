# Design OutboxDeep — release 3 (step 2.3), master `9cc9f585`

**Verdict:** the design works, but the constraint costs more than the plan says. One `BoxMessageOutbox` (the class behind the interface `MessageOutbox`) can own all 19 send fields, plus `_mediaCrypto`. It is then about 2,550 lines in one file, has 14 verbs and needs 13 constructor ports.

Rule 1 and rule 2 force the plan's 2.3-2 work (withdraw, ending a friend's rows, restore) into 2.3-1, because each of those flows writes moved guard state. So 2.3-2 is re-scoped. It moves the stored-record code out of the shell. That removes the one shell leftover this design adds beyond the two the plan allows.

Expected result: **S 43 → 21 and L ≈ 8,090 after 2.3-1; L ≈ 7,850 after 2.3-2.** Both targets (S ≤ 30, L ≤ 8,200) are met. Go; do not stop phase 2. The proof can be made as strong as release 2's (§9).

## 1. Interface

```dart
// frontend/lib/services/messaging/message_outbox.dart
enum OutboxReset { freshConnect, reconnect, disconnect, signOut }   // dispose reaches disconnect, as today (MP:1129)
typedef PersistSentRecord = Future<void> Function(MessageModel row, {bool writtenHere, String? sealedFor});
typedef StoredRowsOf = Future<List<MessageModel>> Function(int conversationId);
typedef ChatTimerSend = Future<void> Function(int peer, int? seconds, DateTime at);

abstract interface class MessageOutbox {
  ShellNotice get changed;                                   // the 13 moved notifyListeners() (§7)
  Future<bool> send({required int recipientId, required String content, required String tempId,
      int? effectiveExpiresIn, int? effectiveReplyToId, String messageType = 'TEXT', String? mediaUrl,
      int? mediaDuration, String? mediaKey, String? mediaIv, int? mediaWidth, int? mediaHeight,
      String? mediaThumbHash});                              // today _encryptAndSend (send.dart:762)
  Future<bool> sendMedia({required int recipientId, required String tempId, required String messageType,
      Uint8List? bytes, String? recording, String content = '', int? effectiveExpiresIn,
      int? effectiveReplyToId, int? mediaDuration, int? mediaWidth, int? mediaHeight,
      String? mediaThumbHash});                              // today _sendMediaOverBox (box_media_send.dart:40)
  void fail(String tempId, String reason);                   // today _markMessageFailed (send.dart:1022)
  Future<void> retry(String tempId);                         // retryFailedMessage's body (send.dart:564-583)
  bool withdraw(int messageId);                              // deleteMessage's unsent branch (actions.dart:41-56)
  void kick(int friend, {int? addressChangedDevice});        // box_pump.dart:64
  void kickAll();                                            // box_pump.dart:83
  void oweTimer(int own, int friend);                        // first_contact_friend.dart:34
  Future<void> endFriend(int friend, Iterable<int> conversationIds);    // box_pump.dart:498
  Future<void> promoteConfirmed(int conversationId, int own, String wireId,
      MessageDeliveryStatus status, {required Map<String, Map<String, dynamic>> kept}); // box_local_rows.dart:295
  Future<List<MessageModel>> unsentRows(int conversationId);            // box_local_rows.dart:183
  List<MessageModel> settleUnsent(List<MessageModel> unsent,
      {required Set<String> sentWires, required Set<String> heldTempIds});  // the loop at box_local_rows.dart:46-58
  bool refusedForIdentity(String? tempId);                   // MP:229
  void reset(OutboxReset kind);
  // test seams behind today's @visibleForTesting members
  MediaCryptoService mediaCrypto;                            // get/set; MP:165-170
  void markRefusedForIdentityForTest(String tempId);         // MP:242
  void retryInPlaceForTest(String tempId);                   // send.dart:1066
}

final class BoxMessageOutbox implements MessageOutbox {
  BoxMessageOutbox({required AccountView account, required SignalPort signal, required MessageRows rows,
      required BoxLinkSource box, required ChatDirectory chats, required Timeline timeline,
      required FrameSender frames, required OwedFrames owed, required SignalSender signals,
      required ApiService api, required PersistSentRecord persist, required StoredRowsOf storedRows,
      required ChatTimerSend sendTimer, MediaCryptoService? mediaCrypto});
}
```

**Verb count.** There are 14 verbs, not the ≤ 8 the constraint aimed for. The outbox serves five callers of different shapes:

- the UI entry points;
- the wake-ups;
- the receipt promotion;
- the friend end;
- the chat open.

Merging any of them would hide two behaviours behind one flag. Example: `unsentRows` + `settleUnsent` cannot merge, because the settle step runs only after the shell's `disposed` / `viewing` checks (box_local_rows.dart:29-32).

**Ports.** Everything reuses existing modules. The extensions are:

- **`AccountView`** gains `String? get token`. `_tokenForReconnect` (MP:181) moves into `AccountScope`. Its readers are `setToken` (MP:905), `clearAll` (MP:1093), the anti-quantum note (send.dart:485) and the link preview (send.dart:889-895).
- **`ChatDirectory`** gains four members:
  - `List<ConversationModel> get all` (`provider?.conversations ?? const []`);
  - `ConversationModel? chat(int id)` (= `getConversationById`, which is the same `where…firstOrNull` the send code uses: `conversations_provider.dart:477-478`);
  - `int? get activeConversationId`, the test override `?? provider?.activeConversationId`. `_activeConversationIdOverrideForTest` (MP:192) moves into `ConversationsChatDirectory`;
  - `void updateLastMessage(int, MessageModel)`.

  The outbox keeps today's `conv_helpers.getOtherUserId(conv, userId)` expressions verbatim, so a null user still yields 0 (`conversation_helpers.dart:6-9`).
- **`Timeline`** gains `int nextTempId()`, with `static int _tempIdSeq` moved from MP:439. It stays static: one counter per process, as today.
- **`MessageRows`** is a new interface on `EncryptionSignalPort` (plan §2 rule 6's name; precedent: `OwedReceiptStore`, `signal_port.dart:43`). It covers 12 members: `saveBoxUnsent`, `boxUnsent`, `boxUnsentWaiting`, `setBoxUnsentWaiting`, `dropBoxUnsent`, `clearBoxUnsent`, `dropBoxOwedOfPeer`, `localMessageRecords`, `accountAnchorSync`, `recordExists`, `cacheDecryption`, `clearPendingPreKeyFetch`.
  - Each member keeps the null mode of today's site: `provider?.` where the code reads `_encryptionProvider?.`; `provider!` where it reads `enc!` (box_send.dart:136) or uses `enc` after a null return.
  - `cachedDeviceList` at box_pump.dart:129 is a `?.` read, so its site checks `signal.isWired` before calling `SignalPort.cachedDeviceList`, which uses `provider!` (`signal_port.dart:80-81`).
- **`ShellNotice`** is the one rule-4 type (`shell_notice.dart:6`); the outbox owns its own instance.

**Who constructs it.** The shell, after `_profile`: `late final BoxMessageOutbox _outbox = BoxMessageOutbox(account: _account, signal: _signal, rows: _signal, box: _boxLinks, chats: _chats, timeline: _timeline, frames: _frames, owed: _owed, signals: _signalSender, api: _api, persist: _persistDecryptedContent, storedRows: _localBoxRows, sendTimer: sendBoxChatTimer)..changed.listen(notifyListeners);`. This follows the precedent at MP:526-531.

## 2. State it owns

All 19 fields move, under their current names: the code is moved verbatim, so ledger anchors change file, not text.

| Field | Declared | Readers verified (moved code only) |
|---|---|---|
| `_delayedRetryTimer`, `_delayedRetryTempId` | MP:198-199 | send.dart:1039-1062 |
| `_emittedSendTempIds` | MP:214 | send.dart:866, 1024; box_pump.dart:227, 344; box_local_rows.dart:313, 318 |
| `_identityRefusedSendTempIds` | MP:225 | MP:229, 243; send.dart:876, 989 |
| `_pumping`, `_pumpAgain` | MP:255-256 | box_pump.dart:73-74, 108-118, 381, 448 |
| `_pumpOwned` | MP:259 | box_pump.dart:225-453; send.dart:928; box_media_send.dart:80; box_local_rows.dart:314 |
| `_ramWaiting` | MP:264 | box_pump.dart (12 sites); actions.dart:49 |
| `_sendNeverGoes` | MP:268 | box_pump.dart:255-330; send.dart:970; box_send.dart:178; box_media_send.dart:119 |
| `_timerOwed` | MP:272 | box_pump.dart:97, 173; **first_contact_friend.dart:34** (→ `oweTimer`) |
| `_userDeletedTempIds` | MP:277 | actions.dart:50; box_pump.dart:248, 342; box_local_rows.dart:311, 325 |
| `_boxResendDue` | MP:286 | box_pump.dart:100, 152, 505; box_resend.dart:128; send.dart:919 |
| `_boxSendSeq`, `_boxSentSeq` | MP:292-293 | box_pump.dart:68; send.dart:921; box_send.dart:233; box_resend.dart:169 |
| `_sendTokenByTempId` | MP:313 | send.dart:746; box_pump.dart:256, 369; box_local_rows.dart:48, 54, 209, 348 |
| `_boxTempIds` | MP:319 | MP:1040; box_send.dart:199; box_pump.dart:257, 368; box_local_rows.dart:53, 210, 349 |
| `_boxInFlight` (a `Set`, never reset) | MP:323 | box_send.dart:131, 321; box_pump.dart:226-348; box_media_send.dart:55, 147; box_local_rows.dart:47, 218, 223, 312 |
| `_boxUnsentTempIds` | MP:328 | actions.dart:48; box_send.dart:299; box_pump.dart:258, 367, 403; box_local_rows.dart:52, 144, 211, 344 |
| `_boxMediaBodies` | MP:597 | send.dart:604; box_pump.dart:318; box_media_send.dart:108, 159, 228 |
| `_mediaCrypto` (not in the brief's 19) | MP:165 | only box_media_send.dart:158 and its setter MP:168-170 |

**Moved with the outbox's needs, not into it:**

- `_tempIdSeq` → `Timeline`. The restore mints from it (box_local_rows.dart:217).
- `_activeConversationIdOverrideForTest` → `ConversationsChatDirectory`. Read at box_send.dart:315 and history.dart:93.
- `_tokenForReconnect` → `AccountScope`.

**Stays on the shell, and why:**

- **Row creation and the first notification of every entry point** (send.dart:22-111, 121-472). They read UI state the shell owns (`_replyingToMessage`, `_buildReplyPreviewFromReplyingTo`).
- **`_applyMediaPreview`** (send.dart:179-191). It writes only geometry.
- **`sendWaitReason` and `_friendOfConversation`** (box_pump.dart:40-55). They read calm holds and chats, no send state. They move into `send.dart` with the `kickSendPump(s)` forwards.
- **`_prebuildBoxSessions` and `_boxOnlyPeer`** (box_send.dart:10-56). The list refresh and the reader use them, not the send. They move to `messaging_provider.dart` next to `_boxLists` (MP:349) and to `box.dart`.
- **`_mergeLocalBoxRows`, `_localBoxRows`, `_boxRowFrom`, `applyStoredBoxLastMessages`, `_markBoxChatSeen`** (box_local_rows.dart:26-112, 373-529). These are the chat-open merge and the stored-row reader (2.3-2 / 2.5). So `box_local_rows.dart` is kept.
- **`actions.dart`**, minus the unsent branch. It holds the other actions.

## 3. Reset table (`reset(OutboxReset)`, one exhaustive switch)

Each shell call sits at the site's **last** moved line. That keeps the shapes of `RECONNECT_END` (mutants.mjs:114) and U04 (only the call text changes). Every line it crosses is a synchronous clear, and `BoxDeviceListRefresh.reset` calls nothing (box_device_list_refresh.dart:79-85).

| Kind (call site) | Clears (shell lines reproduced) | Keeps |
|---|---|---|
| `freshConnect` (at MP:1025) | emitted, refused, `_ramWaiting`, `_sendNeverGoes`, tokens, `_boxTempIds`, `_boxUnsentTempIds`, `_boxMediaBodies` (MP:998-1007); cancels the 4 s slot (MP:1025) | the pump state (MP:1000-1001: "a pump running for the same account goes on"), `_boxInFlight`, both seqs |
| `reconnect` (at MP:1043) | emitted, refused (MP:1035-1036); tokens not in `_boxTempIds` (MP:1039-1041); cancels the slot (MP:1043) | everything else |
| `disconnect` (MP:1051) | cancels the slot (MP:1051) | everything else |
| dispose | no call of its own: `dispose` → `onDisconnect()` (MP:1129) → `disconnect`, after `_account.dispose()` (MP:1123) | everything else |
| `signOut` (at MP:1087) | emitted, refused (MP:1071-1072); `_clearPumpState` (MP:1073 → MP:295-305: pumping, pumpAgain, pumpOwned, ramWaiting, sendNeverGoes, userDeleted, timerOwed, resendDue, sentSeq); tokens, `_boxTempIds`, `_boxUnsentTempIds` (MP:1074-1076); `rows.clearBoxUnsent(own)?.ignore()` with `own = account.userId`, read before MP:1092 nulls it (MP:1079-1082); `_boxMediaBodies` (MP:1083); cancels the slot (MP:1087) | `_boxSendSeq`, `_boxInFlight`, `mediaCrypto` |

Also unchanged: the chat override is never reset; the shell still nulls `AccountScope.token` at MP:1093.

## 4. The PR cut

**2.3-1: `MessageOutbox`, the whole send.** Every function that reads or writes the 19 fields moves. Rule 1 forbids leaving a writer behind a handle (plan §2.1 B: the "ledger" was rejected as a bag of fields). That pulls the plan's 2.3-2 work into 2.3-1:

- `deleteMessage` writes the guard `_userDeletedTempIds` (actions.dart:50), which the claim reads (box_pump.dart:342).
- `_endWaitingOfFriend` lives in `box_pump.dart:498-541` and writes `_ramWaiting` and `_boxResendDue`.
- The restore writes three sets (box_local_rows.dart:209-211) and reads `_boxInFlight` (box_local_rows.dart:218-223).
- `_promoteConfirmedUnsent` is a **second claim step**: it reads all four guards plus the record's `q` and writes the latch and the row (box_local_rows.dart:310-319).

All four rule-2 guards (`_claimWaiter` reads three and writes two, box_pump.dart:341-355) and every reader and writer of them land in one class in one commit, so rule 2 holds by construction.

**Part files deleted** (4):

- `box_pump.dart`
- `box_send.dart`
- `box_resend.dart` (its `kBoxResendCap` moves to the module)
- `box_media_send.dart`

**Part files kept** (with reasons):

- `send.dart`: the entry points, now about 620 lines (under 800).
- `box_local_rows.dart`: the stored-row reader, 2.5.
- `actions.dart`: the other actions.

**Shared definitions move out of the shell:**

- The persisted key `_boxTickKey` (box_local_rows.dart:16) becomes one public `kBoxTickKey` in the module. The shell's four uses are renamed (decrypt.dart:287, 294; box_local_rows.dart:396, 413), so the key never has two copies.
- `_parseMessageTypeString` (MP:965-984) becomes `messageTypeOfWire` in `services/messaging/message_type_wire.dart`. Four shell sites are renamed. `MessageModel._parseMessageType` (message_model.dart:303-320) has different semantics, so it is not reused.

**2.3-2: re-scoped to "closing the outbox".** `StoredRecords` (`services/messaging/stored_records.dart`) is the stateless record code:

- `_persistDecryptedContent` (decrypt.dart:250-336);
- `_hasUsableDecryptedContent` (decrypt.dart:340-356);
- `_restoreFromPersistedPayload` (decrypt.dart:424-474; reads no shell state);
- `_boxRowFrom` and `_localBoxRows` (box_local_rows.dart:97-113, 373-437);
- `_boxRecordExpiry` (box_store.dart:142-149);
- `_wireKey` (decrypt.dart:198-199);
- `_boxCountdownFromKey`.

`MessageRows` gains `saveDecryptedContent`. The outbox's `persist` / `storedRows` tear-offs become one `StoredRecords` port. The shell's reader calls the same object.

This holds no send state, so it does not break the one-module constraint. If the lead keeps the plan's 2.3-2 content instead, this design cannot serve it: those lines are already in 2.3-1.

## 5. Call sites changed (2.3-1)

| Where | Change | Lines |
|---|---|---|
| `send.dart` entry points | `_encryptAndSend(` → `_outbox.send(` (:72, :107); `_sendMediaOverBox(` → `_outbox.sendMedia(` (:160, :256, :341, :406, :458); `_markMessageFailed(` → `_outbox.fail(` (:146, :173, :268, :320, :328, :355, :419, :454, :469); `-(++MessagingProvider._tempIdSeq)` → `_timeline.nextTempId()` (:51, :90); `_tokenForReconnect` → `_account.token` (:485) | 19 |
| `send.dart` forwards (non-`async`) | `retryFailedMessage`, `encryptAndSendForTest`, `retrySendInPlaceForTest`, plus the moved `kickSendPump`, `kickSendPumps`, `sendWaitReason` | 6 members |
| `messaging_provider.dart` | four reset calls; construction; forwards `sendRefusedForIdentity`, `markSendRefusedForIdentityForTest`, `setMediaCryptoForTest`, `setActiveConversationIdForTest`, `setToken`; `_effectiveActiveConversationId => _chats.activeConversationId`; MP:773 `nextTempId`; MP:1093 `_account.token = null` | ~14 |
| `box.dart` | `_endWaitingOfFriend(` → `_outbox.endFriend(` (:619, :633) | 2 |
| `box_receipts.dart` | `_promoteConfirmedUnsent(` → `_outbox.promoteConfirmed(` (:209) | 1 |
| `first_contact_friend.dart` | `_timerOwed.add((own, peerUserId))` → `_outbox.oweTimer(own, peerUserId)` (:34) | 1 |
| `box_local_rows.dart` | `_unsentBoxRows` → `_outbox.unsentRows` (:28); loop :46-58 → `_outbox.settleUnsent(...)` | 2 |
| `actions.dart` | `if (_outbox.withdraw(messageId)) return;` replaces :41-56 | 1 |
| decrypt / box_store renames | `kBoxTickKey` ×4, `messageTypeOfWire` ×4 | 8 |
| `ConnectionProvider` | **0**: `kickSendPump(s)`, `sendBoxChatTimer` stay on the shell; the regex at `connection_provider_labelled_wiring_test.dart:17-30` still matches `connection_provider.dart:594,597` | 0 |
| `failed_send_retry.dart` | **0** (:60, :66, :154 read shell forwards) | 0 |
| Tests | `messaging_provider_box_resend_test.dart`: one import for `kBoxResendCap` (:444). **Test bodies edited: 0; ledger rows: 0.** The four `MessagingProvider` fakes override nothing that moves: `connection_provider_box_test.dart:112-123`; `chat_detail_header_status_test.dart:30-40`; the composer fake at `chat_input_bar_attachment_test.dart:222-237` overrides only `notifyListeners`, and the `changed.listen(notifyListeners)` tear-off binds to that override | 1 import |
| Scripts | `messaging-fields.json` (−22 state, −1 wiring, +`_outbox`); baseline; about 35 ledger faults re-pointed, plus the `RECONNECT_END` constant (counted with the find-check one-liner before the run) | — |

## 6. Still reaching the shell at merge

| PR | Dependency | Removed by |
|---|---|---|
| 2.3-1 | `sendTimer: sendBoxChatTimer`. The debt is two-way: the shell writes it (first_contact_friend.dart:34) and the pump calls the shell (box_pump.dart:178) | 2.5 (allowed leftover) |
| 2.3-1 | `changed.listen(notifyListeners)` | permanent by design (rule-4 signal, allowed) |
| 2.3-1 | `persist: _persistDecryptedContent` (box_send.dart:291; box_local_rows.dart:339) | 2.3-2 (**not** allowed by plan §3: owner question) |
| 2.3-1 | `storedRows: _localBoxRows` (`_ownCopyStored`, box_pump.dart:357-361) | 2.3-2 (same) |
| inherited | `_boxLists` through `FrameSender` | 2.4 |
| 2.3-2 | only the two allowed ones | — |

`ApiService` (`_api`, MP:164) is a service object, not a closure into the shell.

## 7. Notifications

There are 13 `notifyListeners()` calls in moved code; each becomes `_changed.raise()` at its exact place (no `try`, same stack). The listed `send.dart` lines are where each call sits today:

| Site | Rule | Line(s) |
|---|---|---|
| `_markMessageFailed` | unconditional, row gone or not | send.dart:1029 |
| 4 s slot | unconditional, after `_retrySendInPlace` | send.dart:1061 |
| `_retrySendInPlace` | after its flip | send.dart:1111 |
| `_retryNow`'s five flips | each unconditional | send.dart:612, 635, 659, 689, 727 |
| `_setRow` | only when the row is found | box_pump.dart:467-479 (raise at 478) |
| `_dropWaiter` | only when a row was removed | box_pump.dart:372 |
| upload done | only when its row is found | box_media_send.dart:250 |
| `_showPromoted` | unconditional | box_local_rows.dart:370 |
| withdraw | — | actions.dart:54 |

**The own sent row.** `_addMessageToState` (history.dart:92-118) stays for the reader. The send inlines its own-row half as `_showSent`, in the same order:

1. `putRow` with viewing = `chats.activeConversationId ?? openConversationId`;
2. `chats.updateLastMessage`;
3. `signals.messageShown` (history.dart:117);
4. `raise` (history.dart:118);
5. then the warm-cache refresh (box_send.dart:314-318).

The peer branch is dead on this path: box_send.dart:308 returns when `userId != ownUserId`, and `sent.senderId == ownUserId`.

**Commit 1** already converts the 13 calls through an adapter-owned notice, as 2.2-1 did. Library `notifyListeners()` calls go from 61 to 48.

## 8. Numbers

L is counted from the line ranges opened above; S, W, M, P from `messaging-fields.json`.

**2.3-1 ΔL ≈ −2,377** (estimate, ±60):

| File | ΔL |
|---|---|
| `send.dart` (557 out; +27 forwards; +31 relocated; −4) | −503 |
| `box_pump.dart` | −542 |
| `box_send.dart` (−336; +50 relocated) | −286 |
| `box_resend.dart` | −312 |
| `box_media_send.dart` | −282 |
| `box_local_rows.dart` | −277 |
| `actions.dart` | −15 |
| `messaging_provider.dart` (fields −140, resets −31, parse −23, construction +22) | ≈ −160 |

| PR | ΔL | ΔS | ΔW | ΔP | ΔM | After |
|---|---|---|---|---|---|---|
| 2.3-1 | ≈ −2,377 | −22 (the 19, `_mediaCrypto`, the chat override, `_tempIdSeq`) | −1 (`_tokenForReconnect`) | 0 (+1 `outboxForTest` in commits 1-2, deleted in 3) | +1 | S 21, W 8, M 12, P 120, **L ≈ 8,094** |
| 2.3-2 | ≈ −245 | 0 | 0 | 0 | +1 (`_records`, logic included) | **L ≈ 7,850** |

- **S ≤ 30: met** (21).
- **L ≤ 8,200: met** after 2.3-1 alone by about 100 lines (inside the estimate error), and with about 350 to spare after 2.3-2.
- W and P never rise.
- Files over 800 lines: unchanged (`send.dart` drops below 800; `message_outbox.dart`, about 2,550 lines, enters).

## 9. Mutants

`MO` is the new `test/services/messaging/message_outbox_test.dart` (through `outboxForTest` in commit 2; `setUp` builds `BoxMessageOutbox` over `box_send_fakes.dart` plus a new `outbox_fakes.dart` in commit 3; the notification count comes from `addListener` in commit 2 and from `changed.listen` in commit 3). `SO` is the new `test/providers/messaging_shell_outbox_test.dart`, using the `clearAll(); reconnect(); refreshDeviceLists()` pattern.

**2.3-1, module (26):**

1. **K01** (tests first; U02 re-pointed): `_scheduleDelayedRetry` loses `_delayedRetryTimer?.cancel();`. Red: MO "a second timeout takes the one slot: only the newest goes again, at its own 4 s" (plus unrun :129).
2. **K02**: the slot raises only if `_timeline.rowWhere(tempId)` finds its row. Red: MO "the slot notifies once even when its row left the chat".
3. **K03** (tests first; M01): `!_emittedSendTempIds.add(tempId)` → `… && false`. Red: MO "a second send of one tempId while the first is in its route seals nothing and answers false".
4. **K04** (tests first; the `_boxInFlight` window): `_sendOverBox`'s finally loses `_boxInFlight.remove(tempId);`. Red: MO "while the pump writes off the `q` of a sent row whose record is unproven, `unsentRows` shows it failed and waiting". See Facts §12.
5. **K05** (R01/O06): `_boxInFlight.clear();` is added to the reconnect arm. Red: MO "no reset kind touches the in-flight set".
6. **K06** (M08): the sign-out arm loses `clearBoxUnsent(own)`. Red: MO "sign-out destroys the signed-out account's kept copies" (plus RESETS).
7. **K07** (M09): the reconnect arm keeps `_emittedSendTempIds`. Red: MO "a reconnect releases the latch of a send before its box write: a Retry seals it again (defect 7, pinned)" (plus DEFECTS).
8. **K08** (M16): `if (await …recordExists(localId) == true)` → `if (true || …)`. Red: MO "an unproven sent record keeps the kept copy".
9. **K09** (M17): the sign-out arm loses `_clearPumpState();`. Red: MO "sign-out forgets an owed timer: the same account signed in again sends none" (plus RESETS).
10. **K10**: `_claimWaiter` loses `_userDeletedTempIds.contains(tempId) ||`. Red: MO "a row withdrawn after the pump read its record is never sealed".
11. **K11**: `withdraw` loses `_userDeletedTempIds.add(…)`. Red: the same MO test.
12. **K12**: `_markMessageFailed` raises only `if (replaceFirst(…))`. Red: MO "a failed send notifies once with its row gone".
13. **K13**: `_setRow` loses its early `return;`. Red: MO "the waiting flip of a row not shown notifies nothing".
14. **K14** (M10): the reconnect `removeWhere(…)` becomes `clear()`. Red: MO "a retry after a reconnect reuses the wire id of a send a device took".
15. **K15** (O01): `kick` loses `_pumpAgain.add(key);`. Red: MO "a kick during a pass makes the pump look once more".
16. **K16**: `_holdBoxMedia` returns the record without storing it. Red: MO "an upload refused once: Retry uploads the same ciphertext (1 encrypt, 2 uploads)".
17. **K17** (N07): the raise after the url attach is removed. Red: MO "an upload done notifies once" (plus NOTIFY).
18. **K18** (F102): promote loses its `boxUnsentWaits(match.value)` clause. Red: MO "a receipt for a waiting send promotes nothing".
19. **K19**: `endFriend` loses `_boxResendDue.remove(friend);`. Red: MO "an ended friendship forgets its re-send mark".
20. **K20**: `_sendOwedTimer` uses `contains` instead of `remove`. Red: MO "an owed timer is sent once when the gate opens".
21. **K21** (head only): `_showSent` loses `_signals.messageShown`. Red: MO "our own sent message clears the peer's typing dots".
22. **K22** (N04/P05, re-pointed to `_showSent(sent);`): red under the existing NOTIFY test and the `box_send` test.
23. **K23**: `_unsentRow` status is always `failed`. Red: MO "a chat opened while its send runs shows it sending".
24. **K24**: `settleUnsent` loses `_boxInFlight.contains(tempId) ||`. Red: MO "a running send's kept copy is never dropped at chat open".
25. **K25**: `ChatDirectory.activeConversationId` ignores the override. Red: MO "a sent row in the viewed chat refreshes its warm cache".
26. **K26**: `nextTempId()` does not advance. Red: SO "optimistic and restored rows never share a local id".

**2.3-1, shell reset calls (11):**

1. **KR1**: the fresh call is deleted. Red: unrun "a fresh connect cancels it" and SO "a fresh connect forgets an attachment held in RAM".
2. **KR2**: fresh → `signOut`. Red: RESETS (R10's test) and SO "a fresh connect keeps the kept copies".
3. **KR3**: the reconnect call is deleted. Red: unrun, DEFECTS.
4. **KR4**: reconnect → `freshConnect`. Red: RESETS (M10's test) and SO.
5. **KR5**: the disconnect call is deleted. Red: unrun.
6. **KR6**: disconnect → `reconnect`. Red: SO "a disconnect keeps a row's key-change verdict" (`encryptError = AccountIdentityMismatch(userId: 2, deviceId: 1)`).
7. **KR7**: the sign-out call is deleted. Red: unrun, RESETS (M08, M17).
8. **KR8**: sign-out → `freshConnect`. Red: RESETS (M08, M17) and SO.
9. **KR9**: the sign-out call moves below `_account.userId = null;`. Red: RESETS (R11).
10. **KR10**: dispose loses `onDisconnect();` (MP:1129). Red: SO "a dispose with the slot armed sends and notifies nothing after it".
11. **KR11**: `..changed.listen(notifyListeners)` is removed. Red: NOTIFY (N05 and others).

**2.3-2 (6),** in `SR`, the new `test/services/messaging/stored_records_test.dart`:

1. **C01**: the `writtenHereKey` entry is dropped. Red: SR and `messaging_provider_box_resend_test.dart`.
2. **C02**: `sealedForKey` is dropped. Red: SR and the resend test.
3. **C03**: the tick is written for a peer's delivered row. Red: SR.
4. **C04**: `rowsOf` keeps unusable rows. Red: SR "a failed-decrypt record is no row".
5. **C05**: the label guard at the top of persist is removed. Red: SR.
6. **C06**: `wireKeyOf` keys a null wire. Red: SR.

`StoredRecords` has no reset cells.

## 10. Risks and verdict

| Risk on a device | Test that catches it |
|---|---|
| A hop added. Forwards are non-`async`; the entry points keep their own `async` bodies and call the moved function itself | `chat_input_bar_attachment_test.dart` image-before-caption; ORDER |
| The inlined `_showSent` drifts from `_addMessageToState` | K21, K22, P05 |
| A port changes null mode (`enc!` throws into `_encryptAndSend`'s catch at send.dart:978-993, `?.` does not) | the no-route and `box_send` suites |
| A reset moved across `_boxLists.reset()` | unrun :193-224, KR1-KR10 |
| Two temp-id counters | K26 |
| The provider is re-read through the port instead of a captured local. [INFERENCE] There is one provider, wired once (conversations_screen.dart:282) | — |
| The outbox is built early by `setMediaCryptoForTest` (messaging_shell.dart:348) | the full suite |

Device script steps 8-10 (messaging.md:148-150) are run three times each.

**Verdict on the constraint.** For the state, yes, I would choose one module without the constraint. The guards cannot be split: `_claimWaiter` → `_encryptAndSend` → `_sendOverBox`, and `_sendRamWaiter` → `_retryNow` → `_sendMediaOverBox` → `_encryptAndSend` all share them.

The cost is a 2,550-line file, 14 verbs and 13 ports. That is a smaller, tested, shell-free god-object, but still one. Without the constraint I would change three things:

1. Lift the pure parts out as top-level functions: `_pickBoxResend` (box_resend.dart:37-115), `_byWaitingOrder` (box_pump.dart:209-217), and the kept-copy payload and model (`_keepBoxUnsent` / `_keptSendModel`). That brings the file under about 2,100 lines.
2. **Ship the record-code PR first**, so the outbox merges with only the two allowed leftovers (risk register row 7: dependencies land first).
3. Accept that 2.3-2 as the plan words it cannot exist. Owner question: accept the two tear-offs at 2.3-1, or swap the order.

**Defect candidate** (§10 style, not fixed): the in-flight window in Facts §12 can show a message a peer device already took as a red waiting row. That happens when the record is unproven and the chat is opened during the pump's write. [INFERENCE], not driven.

## Facts (checked on `9cc9f585`)

1. Plan §2 rule 2 cites `box_pump.dart:351-365` for the claim; it is now `:341-355`.
2. There is a second claim step: `_promoteConfirmedUnsent` (box_local_rows.dart:310-319) reads all four guards. Neither plan row names it.
3. `deleteMessage` writes a guard (actions.dart:50). `_endWaitingOfFriend` sits in `box_pump.dart` (:498-541). The restore writes moved sets (box_local_rows.dart:209-211). So the plan's 2.3-2 cannot trail 2.3-1 under rules 1 and 2.
4. `_timerOwed` is written outside the send code (first_contact_friend.dart:34). The timer-debt leftover is two-way (box_pump.dart:178).
5. `_mediaCrypto` (MP:165) is send-only state that is missing from the 19. The plan's "18 fields" (plan §3, row 2.3-1) is stale.
6. The send path reads shell test state through `_effectiveActiveConversationId` (MP:187-192; box_send.dart:315), and the shared static `_tempIdSeq` (MP:439; box_local_rows.dart:217).
7. `_markMessageFailed` never reads `errorMsg` (send.dart:1022-1030).
8. `_addMessageToState`'s peer branch is dead for own sends (box_send.dart:308-309).
9. `frontend/docs/composer-media.md:49-50` names a synchronous `_boxMayCarryMedia` with "no extra await". No such function exists. The first await can be `_friendQueueBusy`'s store read (box_media_send.dart:77-81 → box_pump.dart:380-388). The doc needs fixing in the PR that touches it.
10. The 4 s slot and the duplicate latch are already pinned at shell level: U02 by `messaging_shell_unrun_test.dart:129-151`, M01 by `messaging_provider_no_route_test.dart`. `SEND_DUPLICATE_BLOCKED` still has 0 hits by name in `test/`.
11. OutboundDeep §3 still lists the three action fields that left in 2.2-2, and puts `sendWaitReason` behind a gate port. It reads only calm holds and chats (box_pump.dart:40-55).
12. The in-flight window: `_sendOverBox`'s finally frees the id (box_send.dart:320-322) before the pump's `setBoxUnsentWaiting(waiting: false)` (box_pump.dart:289-293) and the pump's own finally (:299-302). During that write the id is in `_pumpOwned` but **not** in `_boxInFlight`. OutboundDeep §6 expects "inFlight as today"; today's answer is "not in flight".

The checks to run are the four tier suites, `node scripts/messaging-mutants.mjs --pr 2.3-1`, and `node scripts/messaging-metrics.mjs --check`.